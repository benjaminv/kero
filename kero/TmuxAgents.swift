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
    var name: String
    /// False when the pane has no title and `name` is its session's name:
    /// `claude attach`, which Claude's own restart runs, never sets one.
    let isTitled: Bool
    /// What the agent is doing. Waiting and error come from the Claude Code
    /// hooks Set Up tmux installs, which mark the pane's `@lys_agent_state`.
    let state: State
    /// Claude Code redraws its spinner many times a second while it works and
    /// prints nothing while it waits. Its title keeps `✳` either way in
    /// current releases; older ones put the spinner in the title.
    var isWorking: Bool { state == .working }

    enum State: Hashable {
        case idle
        case working
        /// Claude asked for permission or asked the user a question.
        case waiting
        /// The last turn ended on an API error (rate limit, server error).
        case error
    }
    /// The pane's current folder.
    var folder: String = ""

    /// How recent the window's last output must be for its agent to count as
    /// working. Typing into an idle agent also counts, briefly.
    static let workingWindow: TimeInterval = 3

    /// One line per pane, tab-separated. Tabs never appear in session names
    /// or Claude's titles, unlike spaces and colons.
    static let listFormat = [
        "#{session_name}", "#{window_index}", "#{pane_id}",
        "#{pane_current_command}", "#{window_activity}", "#{pane_current_path}",
        "#{@lys_agent_state}", "#{pane_title}",
    ].joined(separator: "\t")

    /// `now` is the machine's own clock, as window_activity uses it.
    static func parse(_ output: String, now: TimeInterval) -> [TmuxAgent] {
        // Grouped sessions list a shared pane once per session; keep one,
        // from the session the user made rather than one Kero linked to it.
        var seen = Set<String>()
        let lines = output.split(whereSeparator: \.isNewline)
        let ordered = lines.filter { !isKeroSession(String($0.prefix { $0 != "\t" })) }
            + lines.filter { isKeroSession(String($0.prefix { $0 != "\t" })) }
        return ordered.compactMap { line -> TmuxAgent? in
            // The title is last: it is the one field that may hold anything.
            let fields = line.split(separator: "\t", maxSplits: 7, omittingEmptySubsequences: false)
            guard fields.count == 8, let window = Int(fields[1]),
                  isClaude(command: String(fields[3]))
            else { return nil }
            guard seen.insert(String(fields[2])).inserted else { return nil }
            let title = String(fields[7])
            let titleName = displayName(title: title, fallback: "")
            let lastOutput = TimeInterval(fields[4]) ?? 0
            let spinner = title.unicodeScalars.first.map { (0x2800...0x28FF).contains($0.value) } ?? false
            return TmuxAgent(
                sessionName: String(fields[0]),
                windowIndex: window,
                paneID: String(fields[2]),
                name: titleName.isEmpty ? String(fields[0]) : titleName,
                isTitled: !titleName.isEmpty,
                state: state(mark: String(fields[6]),
                             working: spinner || now - lastOutput <= workingWindow),
                folder: String(fields[5])
            )
        }
    }

    /// An error or a question outranks working: the user has to act on it.
    static func state(mark: String, working: Bool) -> TmuxAgent.State {
        switch mark {
        case "error": .error
        case "waiting": .waiting
        default: working ? .working : .idle
        }
    }

    /// Kero shows tmux through its own session linked to the user's, so
    /// changing windows never moves the user's other views of that session.
    /// Linked sessions share the windows but each has its own current one.
    /// Named after the user's session even when only Kero's are left, so a
    /// link of a link never grows the name.
    static func linkedSessionName(for session: String) -> String {
        userSessionName(session) + "-kero-" + String(format: "%04x", UInt16.random(in: .min ... .max))
    }

    /// `cto-kero-ab12-kero-cd34` -> `cto`.
    static func userSessionName(_ name: String) -> String {
        var name = name
        while let range = name.range(of: #"-kero-[0-9a-f]{4}$"#, options: .regularExpression) {
            name.removeSubrange(range)
        }
        return name
    }

    static func isKeroSession(_ name: String) -> Bool {
        name.range(of: #"-kero-[0-9a-f]{4}$"#, options: .regularExpression) != nil
    }

    static func isKeroSession(_ name: String, linkedTo session: String) -> Bool {
        isKeroSession(name) && userSessionName(name) == userSessionName(session)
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

/// What tmux on one machine reported: its Claude panes, and every client
/// attached to it with the pane that client is showing.
struct TmuxScan: Equatable {
    struct Client: Equatable {
        let pid: pid_t
        /// Only reported over ssh, where pids are matched to Kero's shells.
        let parentPid: pid_t?
        let tty: String
        let paneID: String
        /// The session the client shows, and how many clients show it.
        let sessionName: String
        let sessionAttached: Int
    }

    var agents: [TmuxAgent] = []
    var clients: [Client] = []
    /// Sessions Kero linked that no client shows any more, such as ones
    /// tmux-resurrect brought back after a reboot.
    var staleKeroSessions: [String] = []
    /// Remote only: the terminal of each Kero login shell, by pid.
    var shellTTYs: [pid_t: String] = [:]

    /// Pane lines start with "P", client lines with "C" (pid, parent pid or
    /// "-", tty, pane, clients on its session, session), session lines with
    /// "K" (clients, group or "-", name), shell lines with "S" (pid, tty). Fields are
    /// tab-separated.
    static func parse(_ output: String) -> TmuxScan {
        var scan = TmuxScan()
        var paneLines: [Substring] = []
        var clock: TimeInterval?
        // Kero sessions with no client, and the groups holding a session
        // the user made.
        var unattachedKero: [(name: String, group: String)] = []
        var groupsWithUserSession = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            switch fields.first {
            case "P":
                paneLines.append(line.dropFirst(2))
            case "C" where fields.count >= 7:
                guard let pid = pid_t(fields[1]) else { continue }
                scan.clients.append(Client(
                    pid: pid, parentPid: pid_t(fields[2]),
                    tty: String(fields[3]), paneID: String(fields[4]),
                    sessionName: fields[6...].joined(separator: "\t"),
                    sessionAttached: Int(fields[5]) ?? 0
                ))
            case "K" where fields.count >= 4:
                let group = String(fields[2])
                let name = fields[3...].joined(separator: "\t")
                guard group != "-" else { continue }
                if !TmuxAgent.isKeroSession(name) {
                    groupsWithUserSession.insert(group)
                } else if fields[1] == "0" {
                    unattachedKero.append((name, group))
                }
            case "T" where fields.count == 2:
                clock = TimeInterval(fields[1])
            case "S" where fields.count == 3:
                if let pid = pid_t(fields[1]) { scan.shellTTYs[pid] = String(fields[2]) }
            default:
                continue
            }
        }
        // Only while the user's own session still holds the windows: killing
        // the last session in a group closes its windows and their agents.
        scan.staleKeroSessions = unattachedKero
            .filter { groupsWithUserSession.contains($0.group) }
            .map(\.name)
        // A remote reports its own clock; this Mac's scan has no T line.
        scan.agents = TmuxAgent.parse(
            paneLines.joined(separator: "\n"),
            now: clock ?? Date().timeIntervalSince1970
        )
        return scan
    }

    static let paneFormat = "P\t" + TmuxAgent.listFormat
    /// Clients, then the group sharing its windows ("-" when not grouped),
    /// then the name.
    static let sessionFormat =
        "K\t#{session_attached}\t#{?session_grouped,#{session_group},-}\t#{session_name}"
}

/// A tmux client running in a Kero terminal.
struct KeroTmuxClient {
    let client: TmuxScan.Client
    let project: Project
    let session: TerminalSession
}

/// Keeps what tmux reports on each machine for the sidebar: this Mac by
/// running tmux, each connected remote over its existing ssh control socket.
/// Polls only while the sidebar is on screen.
@MainActor
final class TmuxAgentScanner: ObservableObject {
    /// Keyed by `SidebarMachine.key` (`nil` for this Mac).
    @Published private(set) var scans: [String?: TmuxScan] = [:]

    private let manager: TerminalManager
    private var timer: Timer?
    private var inFlight: Set<String?> = []
    /// Each remote poll starts the remote login shell, so remotes are asked
    /// on every other tick.
    private var tick = 0
    /// Tabs Kero opened to attach to an agent, with the name Kero gave each.
    /// A click that switches one renames it, unless the user renamed it.
    private var agentTabNames: [UUID: String] = [:]
    /// Panes a Kero terminal shows, by machine key, matched when a scan is
    /// stored so the sidebar's frequent reloads cost nothing.
    /// Each shown tmux pane, with the Kero terminal showing it.
    @Published private(set) var shownPanes: [String?: [String: UUID]] = [:]
    /// Each pane's last titled name, by machine key and pane id, kept while
    /// the pane lives so a restarted agent keeps its name.
    private var lastNames: [String?: [String: String]] = [:]
    /// Counts finished edits by machine key. A scan that started before an
    /// edit ended is dropped, since it may show tmux from before the edit.
    private var editGenerations: [String?: Int] = [:]
    /// The edit generation each stored scan started in.
    private var scanGenerations: [String?: Int] = [:]

    init(manager: TerminalManager) {
        self.manager = manager
    }

    /// Hosts Kero is setting up tmux on: no scan runs there meanwhile, since a
    /// scan's tmux process during the reload stops tmux-continuum's save.
    /// Counted, so two setups on one host don't end each other's pause.
    private static var pauseCounts: [String?: Int] = [:]
    static var pausedMachineKeys: Set<String?> { Set(pauseCounts.filter { $0.value > 0 }.keys) }
    static func pause(_ key: String?) { pauseCounts[key, default: 0] += 1 }
    static func resume(_ key: String?) {
        let count = (pauseCounts[key] ?? 1) - 1
        pauseCounts[key] = count > 0 ? count : nil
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
        let remotes = remoteMachines()
        let live = Set<String?>([nil] + remotes.map(\.key))
        if scans.keys.contains(where: { !live.contains($0) }) {
            scans = scans.filter { live.contains($0.key) }
            shownPanes = shownPanes.filter { live.contains($0.key) }
            lastNames = lastNames.filter { live.contains($0.key) }
        }
        tick += 1
        let machines = tick % 2 == 1 ? [SidebarMachine.local] + remotes : [.local]
        for machine in machines where !Self.pausedMachineKeys.contains(machine.key) {
            guard inFlight.insert(machine.key).inserted else { continue }
            let generation = editGenerations[machine.key, default: 0]
            Task { [weak self] in
                guard let self else { return }
                let scan = await self.scan(machine)
                self.inFlight.remove(machine.key)
                guard generation == self.editGenerations[machine.key, default: 0] else {
                    self.refresh()
                    return
                }
                self.store(scan, for: machine)
                self.scanGenerations[machine.key] = generation
            }
        }
    }

    private func store(_ result: TmuxScan?, for machine: SidebarMachine) {
        var result = result
        lastNames[machine.key] = Self.carryNames(&result, remembered: lastNames[machine.key] ?? [:])
        let scan = result ?? TmuxScan()
        if scans[machine.key] != scan { scans[machine.key] = scan }
        var shown: [String: UUID] = [:]
        var clientSessions: [UUID: String] = [:]
        for client in keroClients(on: machine, in: scan) {
            shown[client.client.paneID] = client.session.id
            clientSessions[client.session.id] = client.client.sessionName
        }
        // The pane headers' "tmux: client" chip reads this.
        LysTmuxClients.shared.update(machine: machine.key, sessions: clientSessions)
        if shownPanes[machine.key] != shown { shownPanes[machine.key] = shown }
    }

    /// Names untitled agents from `remembered`; returns the names to keep.
    /// A failed scan (nil) keeps them all: a slow ssh is not a closed pane.
    nonisolated static func carryNames(_ scan: inout TmuxScan?, remembered: [String: String]) -> [String: String] {
        guard var agents = scan?.agents else { return remembered }
        var kept: [String: String] = [:]
        for index in agents.indices {
            let pane = agents[index].paneID
            if agents[index].isTitled {
                kept[pane] = agents[index].name
            } else if let name = remembered[pane] {
                agents[index].name = name
                kept[pane] = name
            }
        }
        scan?.agents = agents
        return kept
    }

    private func remoteMachines() -> [SidebarMachine] {
        var seen = Set<SidebarMachine>()
        var machines: [SidebarMachine] = []
        for project in manager.projects {
            for connection in project.remoteConnections where connection.state == .connected {
                let machine = SidebarMachine(connection: connection)
                if seen.insert(machine).inserted { machines.append(machine) }
            }
        }
        return machines
    }

    /// Kero terminals connected to `machine`, by their remote login shell.
    private func remoteShells(on machine: SidebarMachine)
        -> (connection: RemoteConnection?, shells: [pid_t: (Project, TerminalSession)]) {
        var connection: RemoteConnection?
        var shells: [pid_t: (Project, TerminalSession)] = [:]
        for project in manager.projects {
            for session in project.sessions {
                guard let remote = session.location.remoteConnection,
                      remote.state == .connected,
                      SidebarMachine(connection: remote) == machine
                else { continue }
                connection = connection ?? remote
                if let shell = remote.shellProcessID, shells[shell] == nil {
                    shells[shell] = (project, session)
                }
            }
        }
        return (connection, shells)
    }

    private func scan(_ machine: SidebarMachine) async -> TmuxScan? {
        if machine.isLocal {
            let output = await Task.detached {
                Self.runLocalTmux([
                    "list-panes", "-a", "-F", TmuxScan.paneFormat, ";",
                    "list-sessions", "-F", TmuxScan.sessionFormat, ";",
                    "list-clients", "-F",
                    "C\t#{client_pid}\t-\t#{client_tty}\t#{pane_id}\t#{session_attached}\t#{session_name}",
                ])
            }.value
            return output.map(TmuxScan.parse)
        }
        let (connection, shells) = remoteShells(on: machine)
        guard let connection else { return nil }
        let script = Self.remoteScanScript(shells: Array(shells.keys))
        let result = try? await connection.run([script], stdin: nil, timeout: 5)
        guard let result, result.status == 0 else { return nil }
        return TmuxScan.parse(String(data: result.stdout, encoding: .utf8) ?? "")
    }

    /// One login-shell round trip: the panes, each client with its parent
    /// pid, and the terminal of each Kero shell. `-u` because Kero runs ssh
    /// with LC_ALL=C, ssh forwards it, and tmux in the C locale prints every
    /// tab and non-ASCII character as `_`.
    nonisolated private static func remoteScanScript(shells: [pid_t]) -> String {
        let shellList = shells.map(String.init).joined(separator: " ")
        return """
            command -v tmux >/dev/null 2>&1 || exit 0; \
            T=$(printf '\\t'); \
            printf 'T%s%s\\n' "$T" "$(date +%s)"; \
            tmux -u list-panes -a -F \(RemoteCommands.quote(TmuxScan.paneFormat)) 2>/dev/null; \
            tmux -u list-sessions -F \(RemoteCommands.quote(TmuxScan.sessionFormat)) 2>/dev/null; \
            tmux -u list-clients -F '#{client_pid} #{client_tty} #{pane_id} #{session_attached} #{session_name}' 2>/dev/null | \
            while read -r p t pane n s; do \
            printf 'C%s%s%s%s%s%s%s%s%s%s%s%s\\n' "$T" "$p" "$T" "$(ps -o ppid= -p "$p" | tr -d ' ')" "$T" "$t" "$T" "$pane" "$T" "$n" "$T" "$s"; done; \
            for s in \(shellList); do \
            printf 'S%s%s%s/dev/%s\\n' "$T" "$s" "$T" "$(ps -o tty= -p "$s" | tr -d ' ')"; done; \
            exit 0
            """
    }

    /// Clients on `machine` that run in a Kero terminal. On this Mac a
    /// client is matched by process id; over ssh, by being Kero's login
    /// shell, its child, or on its terminal. Clients in other apps or on
    /// other computers never match.
    func keroClients(on machine: SidebarMachine, in scan: TmuxScan? = nil) -> [KeroTmuxClient] {
        guard let scan = scan ?? scans[machine.key] else { return [] }
        if machine.isLocal {
            var byPid: [pid_t: (Project, TerminalSession)] = [:]
            for project in manager.projects {
                for session in project.sessions where session.location.remoteConnection == nil {
                    if let pid = session.surface.foregroundPid, byPid[pid] == nil {
                        byPid[pid] = (project, session)
                    }
                }
            }
            return scan.clients.compactMap { client in
                byPid[client.pid].map { KeroTmuxClient(client: client, project: $0.0, session: $0.1) }
            }
        }
        let shells = remoteShells(on: machine).shells
        let shellByTTY = Dictionary(
            scan.shellTTYs.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first }
        )
        return scan.clients.compactMap { client in
            let shell = [client.pid, client.parentPid, shellByTTY[client.tty]]
                .compactMap { $0 }
                .first { shells[$0] != nil }
            guard let shell, let (project, session) = shells[shell] else { return nil }
            return KeroTmuxClient(client: client, project: project, session: session)
        }
    }

    // MARK: Switching to an agent

    /// Shows `agent` in a Kero terminal attached to its tmux server, the one
    /// in the selected project first, and focuses that terminal. On this Mac
    /// with no Kero terminal attached, a new tab named after the agent
    /// attaches; on a remote, the new tab connects over ssh first.
    func activate(_ agent: TmuxAgent, on machine: SidebarMachine) {
        Task { [weak self] in
            guard let self else { return }
            // The last scan answers at once; a new one, a remote round trip,
            // only when it lacks the pane or a Kero terminal to show it in.
            // A scan from before an edit has the old window indices.
            let generation = self.editGenerations[machine.key, default: 0]
            var scan = self.scans[machine.key]
            if self.scanGenerations[machine.key] != generation
                || scan?.agents.contains(where: { $0.paneID == agent.paneID }) != true
                || self.keroClients(on: machine, in: scan).isEmpty {
                scan = await self.scan(machine)
                self.store(scan, for: machine)
                self.scanGenerations[machine.key] = generation
            }
            // The row may be older than the scan: the window may have moved.
            guard let agent = scan?.agents.first(where: { $0.paneID == agent.paneID }) else {
                NSSound.beep()
                return
            }
            let clients = self.keroClients(on: machine, in: scan)
            let chosen = clients.first { $0.project.id == self.manager.selectedProjectID }
                ?? clients.first
            guard let chosen else {
                if machine.isLocal {
                    self.attachInNewTab(agent)
                } else if let tab = self.manager.newTab(on: machine, named: agent.name, typing: Self.attachCommand(agent)) {
                    self.agentTabNames[tab] = agent.name
                } else {
                    NSSound.beep()
                }
                return
            }
            let arguments = Self.showCommands(agent, in: chosen.client, removing: scan?.staleKeroSessions ?? [])
            if machine.isLocal {
                _ = await Task.detached { Self.runLocalTmux(arguments) }.value
            } else if let connection = self.remoteShells(on: machine).connection {
                _ = try? await connection.run([Self.remoteTmux(arguments)], stdin: nil, timeout: 5)
            }
            self.focus(chosen.session, in: chosen.project, naming: agent)
            self.refresh()
        }
    }

    /// Shows `agent` in `client` without changing what any other client of
    /// the agent's session shows. A client alone on a session Kero linked to
    /// the agent's changes window in place; any other client moves to a new
    /// linked session, which tmux deletes once no client shows it.
    nonisolated static func showCommands(
        _ agent: TmuxAgent, in client: TmuxScan.Client, removing stale: [String]
    ) -> [String] {
        // tmux stops at a failed command. Without this, new-session -t on a
        // session killed since the scan makes a new, empty group of that name.
        var commands: [[String]] = [["has-session", "-t", "=\(agent.sessionName)"]]
        if client.sessionAttached == 1,
           TmuxAgent.isKeroSession(client.sessionName, linkedTo: agent.sessionName) {
            commands.append(["select-window", "-t", "=\(client.sessionName):\(agent.windowIndex)"])
        } else {
            let linked = TmuxAgent.linkedSessionName(for: agent.sessionName)
            // destroy-unattached deletes a session no client shows at once,
            // so it is set only after the client has moved over. keep-group
            // (tmux 3.4) keeps it while it is the last session holding the
            // windows; older tmux rejects it after the switch has happened.
            commands += [
                ["new-session", "-d", "-t", "=\(agent.sessionName)", "-s", linked],
                ["select-window", "-t", "=\(linked):\(agent.windowIndex)"],
                ["switch-client", "-c", client.tty, "-t", "=\(linked)"],
                ["set-option", "-t", "=\(linked):", "destroy-unattached", "keep-group"],
            ]
        }
        // Selecting a pane changes its window, never a session's window.
        commands.append(["select-pane", "-t", agent.paneID])
        commands += stale.map { ["kill-session", "-t", "=\($0)"] }
        return Array(commands.joined(separator: [";"]))
    }

    private func focus(_ session: TerminalSession, in project: Project, naming agent: TmuxAgent) {
        manager.selectedProjectID = project.id
        for tab in project.tabs {
            guard let pane = tab.allPanes.first(where: {
                if case .session(let candidate) = $0.content { return candidate === session }
                return false
            }) else { continue }
            project.selectedTabID = tab.id
            tab.focusedPaneID = pane.id
            if let given = agentTabNames[tab.id], tab.customName == given {
                tab.customName = agent.name
                agentTabNames[tab.id] = agent.name
            }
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
        manager.selectedProjectID = project.id
        let session = project.newSession()
        if let tab = project.selectedTab {
            tab.customName = agent.name
            agentTabNames[tab.id] = agent.name
        }
        TerminalManager.sendWhenShellReady(session, command: Self.attachCommand(agent) + "\r", attemptsLeft: 50) { _ in }
    }

    /// A new client on a session linked to the agent's, showing its pane.
    nonisolated static func attachCommand(_ agent: TmuxAgent) -> String {
        let linked = TmuxAgent.linkedSessionName(for: agent.sessionName)
        return [
            "tmux", "new-session", "-t", "=\(agent.sessionName)", "-s", linked, ";",
            "select-window", "-t", "=\(linked):\(agent.windowIndex)", ";",
            "select-pane", "-t", agent.paneID, ";",
            // Last, since tmux before 3.4 rejects keep-group and stops here.
            "set-option", "-t", "=\(linked):", "destroy-unattached", "keep-group",
        ].map(RemoteCommands.quote).joined(separator: " ")
    }

    // MARK: Editing

    struct EditResult {
        let succeeded: Bool
        /// What went wrong, or what to know.
        let message: String?
        /// The script's exit status; nil when it never ran.
        var status: Int32? = nil
        /// Lines the script printed besides `ok`.
        var lines: [String] = []

        /// The value of a `key=value` line.
        func value(_ key: String) -> String? {
            lines.first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
        }
    }

    /// Runs one of `TmuxEdit`'s scripts on `machine`, with its scan paused,
    /// then rescans.
    /// `isEdit` false: a read that changes nothing, so the scan runs on.
    func runEdit(_ script: String, _ arguments: [String], on machine: SidebarMachine, isEdit: Bool = true) async -> EditResult {
        let command = TmuxEdit.command(script, arguments)
        if isEdit { Self.pause(machine.key) }
        let result: (status: Int32, stdout: Data, stderr: Data)?
        var failure: String?
        if machine.isLocal {
            result = await Task.detached { Self.runLocalShell(command) }.value
        } else if let connection = remoteShells(on: machine).connection {
            do {
                result = try await connection.run([command], stdin: nil, timeout: 30)
            } catch {
                result = nil
                failure = error.localizedDescription
            }
        } else {
            result = nil
        }
        if isEdit {
            Self.resume(machine.key)
            editGenerations[machine.key, default: 0] += 1
            refresh()
        }
        guard let result else {
            return EditResult(succeeded: false, message: failure ?? String(localized: "Lys is not connected to \(machine.label)."))
        }
        let stdout = String(data: result.stdout, encoding: .utf8) ?? ""
        let lines = stdout.split(whereSeparator: \.isNewline).map(String.init)
        if result.status == 0, lines.contains("ok") {
            return EditResult(
                succeeded: true,
                message: lines.contains("saved=failed")
                    ? String(localized: "Done, but tmux-resurrect could not save. The next automatic save picks up the change.")
                    : nil,
                status: 0, lines: lines.filter { $0 != "ok" }
            )
        }
        let stderr = (String(data: result.stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return EditResult(
            succeeded: false,
            message: stderr.isEmpty ? String(localized: "tmux did not make the change (exit \(result.status)).") : stderr,
            status: result.status, lines: lines
        )
    }

    nonisolated private static func runLocalShell(_ command: String) -> (status: Int32, stdout: Data, stderr: Data)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let watchdog = DispatchWorkItem { [process] in
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: watchdog)
        defer { watchdog.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, data, errorData)
    }

    // MARK: Running tmux

    /// The remote login shell finds tmux on its own PATH; a machine without
    /// tmux answers with nothing instead of an error.
    nonisolated private static func remoteTmux(_ arguments: [String]) -> String {
        "command -v tmux >/dev/null 2>&1 && tmux -u "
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
        // A GUI app may start without a UTF-8 locale; see remoteScanScript.
        process.arguments = ["-u"] + arguments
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
        // list-clients fails with no server running, after list-panes printed.
        return String(data: data, encoding: .utf8)
    }
}

#if DEBUG
extension TmuxScan {
    /// Logic checks for the sidebar's tmux reading and project naming, run at
    /// launch in Debug builds.
    static func runSelfCheck() {
        let sample = [
            "T\t1000",
            "P\tcto-kero-ab12\t1\t%0\t2.1.329\t900\t/w\t\t✳ cto-m3",
            "P\tcto\t1\t%0\t2.1.329\t900\t/w\t\t✳ cto-m3",
            "P\tcto\t2\t%1\tclaude\t900\t/w\t\t⠂ contextman-builder",
            "P\tcto\t3\t%3\tclaude\t998\t/w\t\t✳ kero-builder",
            "P\tdc\t1\t%2\tzsh\t1000\t/w\t\tbenhu@pi:~",
            "P\tgrouped\t1\t%1\tclaude\t900\t/w\t\t⠂ contextman-builder",
            "C\t812\t-\t/dev/ttys004\t%1\t2\tcto",
            "C\t900\t899\t/dev/pts/3\t%0\t1\tcto-kero-ab12",
            "K\t1\tcto\tcto-kero-ab12",
            "K\t2\tcto\tcto",
            "K\t0\tdc\tdc-kero-0f0f",
            "K\t0\tdc\tdc",
            "K\t0\tgone\tgone-kero-1234",
            "K\t0\tgone\tgone-kero-5678",
            "K\t0\t-\tlone-kero-9abc",
            "S\t899\t/dev/pts/3",
        ].joined(separator: "\n")
        let scan = parse(sample)
        precondition(scan.agents.map(\.name) == ["cto-m3", "contextman-builder", "kero-builder"], "agents")
        precondition(scan.agents.map(\.isWorking) == [false, true, true], "working")
        precondition(TmuxAgent.parse("s\t1\t%9\tclaude\t0\t/w\twaiting\t⠂ a", now: 1)[0].state == .waiting, "waiting outranks working")
        precondition(TmuxAgent.parse("s\t1\t%9\tclaude\t0\t/w\terror\t✳ a", now: 1000)[0].state == .error, "error")
        precondition(TmuxAgent.parse("s\t1\t%9\tclaude\t0\t/w\t\t✳ a\twith tab", now: 1000)[0].name == "a\twith tab", "title keeps tabs")
        precondition(scan.clients.count == 2 && scan.clients[1].parentPid == 899, "clients")
        precondition(scan.agents[0].sessionName == "cto", "linked sessions hidden")
        precondition(scan.staleKeroSessions == ["dc-kero-0f0f"], "stale sessions")
        let agent = scan.agents[2]
        precondition(
            TmuxAgentScanner.showCommands(agent, in: scan.clients[1], removing: [])
                == ["has-session", "-t", "=cto", ";", "select-window", "-t", "=cto-kero-ab12:3", ";", "select-pane", "-t", "%3"],
            "switch inside own linked session"
        )
        let moved = TmuxAgentScanner.showCommands(agent, in: scan.clients[0], removing: ["dc-kero-0f0f"])
        precondition(
            moved.first == "has-session" && moved[4] == "new-session" && moved.contains("/dev/ttys004")
                && !moved.contains("=cto:3") && moved.suffix(3) == ["kill-session", "-t", "=dc-kero-0f0f"],
            "shared session moves to a new linked one"
        )
        precondition(!TmuxAgent.isKeroSession("cto-kero-ab12", linkedTo: "ct"), "linked prefix")
        precondition(TmuxAgent.isKeroSession("board-kero-aed4-kero-ffc4", linkedTo: "board-kero-aed4"), "link of a link")
        precondition(TmuxAgent.linkedSessionName(for: "board-kero-aed4-kero-ffc4").hasPrefix("board-kero-")
            && TmuxAgent.linkedSessionName(for: "board-kero-aed4-kero-ffc4").count == "board-kero-0000".count, "no nested names")
        precondition(scan.shellTTYs[899] == "/dev/pts/3", "shells")
        precondition(TmuxAgent.displayName(title: "", fallback: "cto") == "cto", "fallback")
        var restarted: TmuxScan? = parse("P\tSupport\t6\t%9\tclaude\t1\t/w\t\t\nP\tSupport\t7\t%8\tclaude\t1\t/w\t\t")
        let untitled = restarted
        precondition(restarted?.agents.map(\.name) == ["Support", "Support"], "untitled falls back")
        var kept = TmuxAgentScanner.carryNames(&restarted, remembered: ["%9": "ap #1035", "%5": "gone"])
        precondition(restarted?.agents.map(\.name) == ["ap #1035", "Support"] && kept == ["%9": "ap #1035"], "restart keeps name")
        var failed: TmuxScan? = nil
        kept = TmuxAgentScanner.carryNames(&failed, remembered: kept)
        restarted = untitled
        kept = TmuxAgentScanner.carryNames(&restarted, remembered: kept)
        precondition(failed == nil && restarted?.agents.first?.name == "ap #1035", "failed scan keeps names")
        precondition(!TmuxAgent.isClaude(command: "2.1"), "version")
        let hosts = SSHConfigAliases.machines(fromConfig: """
            Host pi
              HostName pi.local
            Host github.com.dc
              HostName github.com
              User git
            Host gitlab.com
              User bgit
            Host box *.lan
              HostName 10.0.0.2
              Port 2222
            """, localUser: "me")
        precondition(hosts.map(\.label) == ["pi", "box"], "config hosts skip git hosting and patterns")
        precondition(hosts.map(\.key) == ["me@pi.local:22", "me@10.0.0.2:2222"] && hosts[0].sshArguments == ["pi"], "config host keys")
        func name(_ custom: String?, _ pinned: String?, _ launch: String?, _ remote: String?) -> String {
            Project.automaticName(
                customName: custom, customDirectory: pinned, launchDirectory: launch,
                remoteMachine: remote, fallback: "Project 1", home: "/Users/me"
            )
        }
        precondition(name(nil, nil, "/Users/me/Codes/Dc", nil) == "Dc", "folder name")
        precondition(name(nil, nil, "/Users/me/Codes/Dc", "pi") == "Dc", "repo then ssh")
        precondition(name(nil, nil, "/Users/me", "pi") == "pi", "home then ssh")
        precondition(name(nil, nil, "/Users/me", nil) == "me", "home")
        precondition(name("  Work ", "/tmp", nil, nil) == "Work", "custom name")
        precondition(name(nil, "/srv/site", "/Users/me", "pi") == "site", "pinned")
        precondition(name(nil, nil, "/", nil) == "Project 1", "fallback name")
        NSLog("kero self-check: sidebar ok")
    }
}
#endif
