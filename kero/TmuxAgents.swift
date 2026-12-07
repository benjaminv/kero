//
//  TmuxAgents.swift
//  kero
//

import AppKit
import Combine

/// A Claude Code pane inside tmux on one machine. Several agents often share
/// one Kero pane that runs `tmux attach`, so Kero's own agent detection sees
/// only the tmux client; tmux itself knows each pane.
struct TmuxAgent: Hashable {
    let sessionName: String
    let windowIndex: Int
    /// tmux's stable pane id (`%12`), a valid target for every command.
    let paneID: String
    let name: String
    /// Claude Code shows a braille spinner in its title while it works and
    /// `✳` when it waits.
    let isWorking: Bool

    /// One line per pane, tab-separated. Tabs never appear in session names
    /// or Claude's titles, unlike spaces and colons.
    static let listFormat = [
        "#{session_name}", "#{window_index}", "#{pane_id}",
        "#{pane_current_command}", "#{pane_title}",
    ].joined(separator: "\t")

    static func parse(_ output: String) -> [TmuxAgent] {
        // Grouped sessions list a shared pane once per session; keep one.
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line -> TmuxAgent? in
            let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let window = Int(fields[1]),
                  isClaude(command: String(fields[3]))
            else { return nil }
            guard seen.insert(String(fields[2])).inserted else { return nil }
            let title = String(fields[4])
            return TmuxAgent(
                sessionName: String(fields[0]),
                windowIndex: window,
                paneID: String(fields[2]),
                name: displayName(title: title, fallback: String(fields[0])),
                isWorking: title.unicodeScalars.first.map { (0x2800...0x28FF).contains($0.value) } ?? false
            )
        }
    }

    /// Claude's process is `claude` on Linux and its version (`2.1.337`) on
    /// macOS, where the binary is named after the release.
    static func isClaude(command: String) -> Bool {
        command == "claude"
            || command.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    }

    /// Drops the status glyph Claude puts before the session name.
    static func displayName(title: String, fallback: String) -> String {
        var name = title.trimmingCharacters(in: .whitespaces)
        if let first = name.unicodeScalars.first,
           !CharacterSet.alphanumerics.contains(first),
           let space = name.firstIndex(of: " ") {
            name = String(name[name.index(after: space)...])
                .trimmingCharacters(in: .whitespaces)
        }
        return name.isEmpty ? fallback : name
    }
}

/// Keeps a list of tmux agents per machine for the sidebar: this Mac by
/// running tmux, each connected remote over its existing ssh control socket.
/// Polls only while the sidebar is on screen.
@MainActor
final class TmuxAgentScanner: ObservableObject {
    /// Keyed by `SidebarMachine.key` (`nil` for this Mac).
    @Published private(set) var agents: [String?: [TmuxAgent]] = [:]

    private let manager: TerminalManager
    private var timer: Timer?
    private var inFlight: Set<String?> = []
    /// Each remote poll starts the remote login shell, so remotes are asked
    /// on every other tick.
    private var tick = 0

    init(manager: TerminalManager) {
        self.manager = manager
    }

    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        var remotes: [String: RemoteConnection] = [:]
        for project in manager.projects {
            for connection in project.remoteConnections where connection.state == .connected {
                let machine = SidebarMachine(connection: connection)
                if let key = machine.key, remotes[key] == nil {
                    remotes[key] = connection
                }
            }
        }
        // A machine whose connection went away drops its agents.
        let live = Set<String?>([nil] + remotes.keys.map(Optional.some))
        if agents.keys.contains(where: { !live.contains($0) }) {
            agents = agents.filter { live.contains($0.key) }
        }

        scan(machineKey: nil) {
            Self.runLocalTmux(["list-panes", "-a", "-F", TmuxAgent.listFormat])
        }
        tick += 1
        guard tick % 2 == 1 else { return }
        for (key, connection) in remotes {
            scan(machineKey: key) {
                let result = try? await connection.run(
                    [Self.remoteTmux(["list-panes", "-a", "-F", TmuxAgent.listFormat])],
                    stdin: nil,
                    timeout: 5
                )
                guard let result, result.status == 0 else { return nil }
                return String(data: result.stdout, encoding: .utf8)
            }
        }
    }

    private func scan(machineKey: String?, _ run: @escaping @Sendable () async -> String?) {
        guard inFlight.insert(machineKey).inserted else { return }
        Task { [weak self] in
            let output = await Task.detached { await run() }.value
            guard let self else { return }
            self.inFlight.remove(machineKey)
            let found = output.map(TmuxAgent.parse) ?? []
            if self.agents[machineKey] ?? [] != found {
                self.agents[machineKey] = found
            }
        }
    }

    // MARK: Switching to an agent

    /// Shows `agent` in the Kero pane attached to its tmux server: switches
    /// that tmux client to the agent's pane, then focuses the Kero pane. Only
    /// a client running in a Kero pane is ever switched, never one in another
    /// app or on another computer attached to the same server. On this Mac a
    /// client is matched by process id; on a remote, by being the login shell
    /// Kero's ssh opened, a child of it, or on its terminal.
    func activate(_ agent: TmuxAgent, on machine: SidebarMachine) {
        if machine.isLocal {
            activateLocal(agent)
        } else {
            activateRemote(agent, on: machine)
        }
    }

    private func activateLocal(_ agent: TmuxAgent) {
        var byPid: [pid_t: (Project, TerminalSession)] = [:]
        for project in manager.projects {
            for session in project.sessions where session.location.remoteConnection == nil {
                if let pid = session.surface.foregroundPid, byPid[pid] == nil {
                    byPid[pid] = (project, session)
                }
            }
        }
        Task { [weak self] in
            let output = await Task.detached {
                Self.runLocalTmux(["list-clients", "-F", "#{client_pid} #{client_tty}"])
            }.value
            guard let self else { return }
            let match = (output ?? "").split(whereSeparator: \.isNewline).lazy.compactMap {
                line -> (tty: String, project: Project, session: TerminalSession)? in
                let fields = line.split(separator: " ")
                guard fields.count == 2, let pid = pid_t(fields[0]),
                      let (project, session) = byPid[pid] else { return nil }
                return (String(fields[1]), project, session)
            }.first
            guard let match else { return self.attachInNewTab(agent) }
            _ = await Task.detached {
                Self.runLocalTmux(["switch-client", "-c", match.tty, "-t", agent.paneID])
            }.value
            self.focus(match.session, in: match.project)
        }
    }

    private func activateRemote(_ agent: TmuxAgent, on machine: SidebarMachine) {
        var byShell: [pid_t: (Project, TerminalSession)] = [:]
        var connection: RemoteConnection?
        for project in manager.projects {
            for session in project.sessions {
                guard let remote = session.location.remoteConnection,
                      remote.state == .connected,
                      SidebarMachine(connection: remote) == machine
                else { continue }
                connection = connection ?? remote
                if let shell = remote.shellProcessID, byShell[shell] == nil {
                    byShell[shell] = (project, session)
                }
            }
        }
        guard let connection, !byShell.isEmpty else { return NSSound.beep() }
        let shells = byShell.keys.map(String.init).joined(separator: " ")
        // "C pid ppid tty" per client, then "S pid tty" per Kero login shell.
        let script = """
            command -v tmux >/dev/null 2>&1 || exit 0; \
            tmux list-clients -F '#{client_pid} #{client_tty}' 2>/dev/null | \
            while read -r p t; do echo "C $p $(ps -o ppid= -p "$p" | tr -d ' ') $t"; done; \
            for s in \(shells); do echo "S $s /dev/$(ps -o tty= -p "$s" | tr -d ' ')"; done
            """
        Task { [weak self] in
            let result = try? await connection.run([script], stdin: nil, timeout: 5)
            guard let self else { return }
            let lines = (result.flatMap { String(data: $0.stdout, encoding: .utf8) } ?? "")
                .split(whereSeparator: \.isNewline).map { $0.split(separator: " ").map(String.init) }
            var shellByTTY: [String: pid_t] = [:]
            for fields in lines where fields.count == 3 && fields[0] == "S" {
                if let pid = pid_t(fields[1]) { shellByTTY[fields[2]] = pid }
            }
            let match = lines.lazy.compactMap { fields -> (tty: String, shell: pid_t)? in
                guard fields.count == 4, fields[0] == "C",
                      let pid = pid_t(fields[1]) else { return nil }
                let parent = pid_t(fields[2])
                if byShell[pid] != nil { return (fields[3], pid) }
                if let parent, byShell[parent] != nil { return (fields[3], parent) }
                if let shell = shellByTTY[fields[3]] { return (fields[3], shell) }
                return nil
            }.first
            guard let match, let (project, session) = byShell[match.shell] else {
                return NSSound.beep()
            }
            _ = try? await connection.run(
                [Self.remoteTmux(["switch-client", "-c", match.tty, "-t", agent.paneID])],
                stdin: nil, timeout: 5
            )
            self.focus(session, in: project)
        }
    }

    private func focus(_ session: TerminalSession, in project: Project) {
        manager.selectedProjectID = project.id
        for tab in project.tabs {
            guard let pane = tab.allPanes.first(where: {
                if case .session(let candidate) = $0.content { return candidate === session }
                return false
            }) else { continue }
            project.selectedTabID = tab.id
            tab.focusedPaneID = pane.id
            return
        }
    }

    /// New terminals start on this Mac, so any project can hold the tab;
    /// prefer the selected one, then one already working locally.
    private func attachInNewTab(_ agent: TmuxAgent) {
        let hasLocal: (Project) -> Bool = { project in
            project.sessions.contains { $0.location.remoteConnection == nil }
        }
        let project = manager.selectedProject.flatMap { hasLocal($0) ? $0 : nil }
            ?? manager.projects.first(where: hasLocal)
            ?? manager.newProject()
        let session = project.newSession()
        let command = ["tmux", "attach", "-t", agent.paneID]
            .map(RemoteCommands.quote)
            .joined(separator: " ")
        TerminalManager.sendWhenShellReady(session, command: command + "\r", attemptsLeft: 50) { _ in }
    }

    // MARK: Running tmux

    /// The remote login shell finds tmux on its own PATH; a machine without
    /// tmux answers with nothing instead of an error.
    nonisolated private static func remoteTmux(_ arguments: [String]) -> String {
        "command -v tmux >/dev/null 2>&1 && tmux "
            + arguments.map(RemoteCommands.quote).joined(separator: " ")
            + " 2>/dev/null"
    }

    /// GUI apps start with a minimal PATH, so look where package managers
    /// install tmux.
    nonisolated private static let localTmuxPath: String? = [
        "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux",
    ].first { FileManager.default.isExecutableFile(atPath: $0) }

    nonisolated private static func runLocalTmux(_ arguments: [String]) -> String? {
        guard let path = localTmuxPath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A wedged tmux server must not hold a pool thread forever.
        let watchdog = DispatchWorkItem { [process] in
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: watchdog)
        defer { watchdog.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
