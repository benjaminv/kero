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
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let window = Int(fields[1]),
                  isClaude(command: String(fields[3]))
            else { return nil }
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
    /// that tmux client to the agent's pane, then focuses the Kero pane. On
    /// this Mac the client is matched to its Kero pane by process id; over
    /// ssh, where pids mean nothing here, the most recently used client wins.
    /// With no client attached on this Mac, a new tab attaches to it.
    func activate(_ agent: TmuxAgent, on machine: SidebarMachine) {
        let clientFormat = "#{client_pid}\t#{client_tty}\t#{client_activity}"
        if machine.isLocal {
            let localSessions = manager.projects.flatMap { project in
                project.sessions.filter { $0.location.remoteConnection == nil }
                    .map { (project, $0) }
            }
            let byPid = Dictionary(
                localSessions.compactMap { pair in pair.1.surface.foregroundPid.map { ($0, pair) } },
                uniquingKeysWith: { first, _ in first }
            )
            Task { [weak self] in
                let output = await Task.detached {
                    Self.runLocalTmux(["list-clients", "-F", clientFormat])
                }.value
                guard let self else { return }
                let clients = Self.parseClients(output ?? "")
                let client = clients.first { byPid[$0.pid] != nil } ?? clients.first
                guard let client else {
                    self.attachInNewTab(agent)
                    return
                }
                _ = await Task.detached {
                    Self.runLocalTmux(["switch-client", "-c", client.tty, "-t", agent.paneID])
                }.value
                if let (project, session) = byPid[client.pid] {
                    self.focus(session, in: project)
                }
            }
        } else {
            guard let connection = manager.projects.lazy
                .flatMap(\.remoteConnections)
                .first(where: { SidebarMachine(connection: $0) == machine && $0.state == .connected })
            else { return NSSound.beep() }
            Task { [weak self] in
                let listed = try? await connection.run(
                    [Self.remoteTmux(["list-clients", "-F", clientFormat])], stdin: nil, timeout: 5
                )
                let clients = Self.parseClients(
                    listed.flatMap { String(data: $0.stdout, encoding: .utf8) } ?? ""
                )
                guard let self else { return }
                guard let client = clients.first else { return NSSound.beep() }
                _ = try? await connection.run(
                    [Self.remoteTmux(["switch-client", "-c", client.tty, "-t", agent.paneID])],
                    stdin: nil, timeout: 5
                )
                let project = self.manager.selectedProject.flatMap { selected in
                    selected.sessionsByMachine.contains { $0.machine == machine } ? selected : nil
                } ?? self.manager.projects.first { project in
                    project.sessionsByMachine.contains { $0.machine == machine }
                }
                guard let project else { return }
                self.manager.selectedProjectID = project.id
                project.focusSession(on: machine)
            }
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

    private func attachInNewTab(_ agent: TmuxAgent) {
        let project = manager.selectedProject ?? manager.newProject()
        let session = project.newSession()
        let command = ["tmux", "attach", "-t", agent.paneID]
            .map(RemoteCommands.quote)
            .joined(separator: " ")
        TerminalManager.sendWhenShellReady(session, command: command + "\r", attemptsLeft: 50) { _ in }
    }

    // MARK: Running tmux

    private struct Client {
        let pid: pid_t
        let tty: String
        let activity: Int
    }

    /// Most recently used first.
    private static func parseClients(_ output: String) -> [Client] {
        output.split(whereSeparator: \.isNewline).compactMap { line -> Client? in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let pid = pid_t(fields[0]) else { return nil }
            return Client(pid: pid, tty: String(fields[1]), activity: Int(fields[2]) ?? 0)
        }.sorted { $0.activity > $1.activity }
    }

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
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
