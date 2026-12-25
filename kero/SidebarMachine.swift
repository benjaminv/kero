//
//  SidebarMachine.swift
//  kero
//

import AppKit

/// The machine a project row is grouped under in the left sidebar.
///
/// A project has no machine of its own: a pane becomes remote only when the
/// user types `ssh` in it. The sidebar lists projects on their own and
/// machines in a section below, highlighting the focused pane's machine.
struct SidebarMachine: Hashable {
    /// `nil` for this Mac; `user@host:port` for a remote.
    let key: String?
    /// What the header shows: the `~/.ssh/config` alias when one names this
    /// host, else the destination ssh resolved.
    let label: String
    /// What `ssh` is given to open another project there.
    let sshArguments: [String]?

    var isLocal: Bool { key == nil }

    static let local = SidebarMachine(
        key: nil,
        label: String(localized: "This Mac", comment: "Sidebar group heading for projects on this computer."),
        sshArguments: nil
    )

    @MainActor
    init(connection: RemoteConnection) {
        key = "\(connection.destination):\(connection.port)"
        let alias = SSHConfigAliases.shared.alias(
            user: connection.user, hostName: connection.host, port: connection.port
        )
        // The alias carries the config's user, port and keys; without one,
        // reach the host the same way the original ssh did, and label it with
        // the user so two accounts on one host never share a name.
        if let alias {
            label = alias
            sshArguments = [alias]
        } else if let host = HostStore.shared.host(matchingKey: "\(connection.destination):\(connection.port)") {
            // A hand-added host's name means nothing to ssh: + reaches it by
            // its stored destination, port and jump hosts.
            label = host.name
            sshArguments = HostStore.shared.sshArguments(for: host)
        } else {
            label = connection.destination
            sshArguments = connection.port == 22
                ? [connection.destination]
                : ["-p", String(connection.port), connection.destination]
        }
    }

    /// A host added by hand on the Hosts page.
    @MainActor
    init(host: HostDefinition) {
        self.init(key: host.machineKey, label: host.name, sshArguments: HostStore.shared.sshArguments(for: host))
    }

    /// A `user@host` typed into "Connect Once", saved nowhere.
    static func temporary(destination: String, port: Int) -> SidebarMachine {
        let parts = destination.split(separator: "@", maxSplits: 1).map(String.init)
        let user = parts.count == 2 ? parts[0] : NSUserName()
        let host = parts.count == 2 ? parts[1] : destination
        return SidebarMachine(
            key: "\(user)@\(host):\(port)",
            label: destination,
            sshArguments: port == 22 ? [destination] : ["-p", String(port), destination]
        )
    }

    /// A made-up remote for drawings, such as the welcome window's sidebar.
    static func illustration(label: String) -> SidebarMachine {
        SidebarMachine(key: "\(label):22", label: label, sshArguments: nil)
    }

    fileprivate init(key: String?, label: String, sshArguments: [String]?) {
        self.key = key
        self.label = label
        self.sshArguments = sshArguments
    }

    // Only the key identifies a machine; the label can change when the user
    // edits ~/.ssh/config, and that must not split one machine in two.
    static func == (lhs: SidebarMachine, rhs: SidebarMachine) -> Bool {
        lhs.key == rhs.key
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(key)
    }
}

/// Maps a resolved host back to the alias the user wrote in `~/.ssh/config`.
///
/// Kero's ssh helper reports the host `ssh -G` resolved (`161.33.66.204`),
/// which is not how anyone thinks of the machine. Re-read only when the file
/// changes, since the sidebar asks on every refresh.
@MainActor
final class SSHConfigAliases {
    static let shared = SSHConfigAliases()

    private struct Entry {
        let alias: String
        let hostName: String
        let user: String?
        let port: Int?
    }

    private var entries: [Entry] = []
    private var loadedModification: Date?
    /// The sidebar asks once per remote project on every reload, which a
    /// terminal title tick can trigger; stat the file at most once a second.
    private var lastCheck: Date?

    private var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/config")
    }

    /// An alias names a connection only when host, port and user all agree.
    /// Matching on host alone would label a second account on the same
    /// machine with the first account's alias, and its + would then log in
    /// as the wrong user. An alias without `User` stands for the local login.
    func alias(user: String, hostName: String, port: Int) -> String? {
        reloadIfChanged()
        let localUser = NSUserName()
        return entries.first { entry in
            (entry.hostName.caseInsensitiveCompare(hostName) == .orderedSame
                || entry.alias.caseInsensitiveCompare(hostName) == .orderedSame)
                && (entry.port ?? 22) == port
                && (entry.user ?? localUser) == (user.isEmpty ? localUser : user)
        }?.alias
    }

    /// Whether `name` is a `Host` alias in `~/.ssh/config`.
    func isAlias(_ name: String) -> Bool {
        reloadIfChanged()
        return entries.contains { $0.alias == name }
    }

    /// Every alias with its resolved identity, for the Hosts page.
    func configuredHosts() -> [(alias: String, key: String)] {
        configuredMachines().compactMap { machine in machine.key.map { (machine.label, $0) } }
    }

    /// Every `~/.ssh/config` alias a terminal can open on, for the + menu.
    func configuredMachines() -> [SidebarMachine] {
        reloadIfChanged()
        return Self.machines(from: entries, localUser: NSUserName())
    }

    nonisolated static func machines(fromConfig text: String, localUser: String) -> [SidebarMachine] {
        machines(from: parse(text), localUser: localUser)
    }

    /// Git hosting aliases only accept git commands, never a shell.
    nonisolated private static let gitHosts: Set<String> = [
        "github.com", "gitlab.com", "bitbucket.org", "ssh.dev.azure.com", "vs-ssh.visualstudio.com",
    ]

    /// Keyed like a connection to the same host (`user@host:port`), so a
    /// connected host is not listed twice.
    nonisolated private static func machines(from entries: [Entry], localUser: String) -> [SidebarMachine] {
        entries.compactMap { entry in
            guard entry.user != "git", !gitHosts.contains(entry.hostName.lowercased()) else { return nil }
            return SidebarMachine(
                key: "\(entry.user ?? localUser)@\(entry.hostName):\(entry.port ?? 22)",
                label: entry.alias,
                sshArguments: [entry.alias]
            )
        }
    }

    private func reloadIfChanged() {
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 1 { return }
        lastCheck = Date()
        let attributes = try? FileManager.default.attributesOfItem(atPath: configURL.path)
        let modified = attributes?[.modificationDate] as? Date
        guard modified != loadedModification || (modified == nil && !entries.isEmpty) else {
            return
        }
        loadedModification = modified
        entries = (try? String(contentsOf: configURL, encoding: .utf8))
            .map(Self.parse) ?? []
    }

    /// Reads only `Host` / `HostName` / `User` / `Port`. Patterns (`*`, `?`,
    /// `!`) are not names a person would recognise, so they never become
    /// labels, but a `Host *` block's `User` and `Port` fill in aliases that
    /// leave them out, as ssh itself would. `Include` is not followed; an
    /// unmatched host falls back to its address.
    nonisolated private static func parse(_ text: String) -> [Entry] {
        struct Block {
            var aliases: [String] = []
            var isCatchAll = false
            var hostName: String?
            var user: String?
            var port: Int?
        }
        var blocks: [Block] = []
        var current: Block?

        func flush() {
            if let current { blocks.append(current) }
            current = nil
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(
                maxSplits: 1,
                whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }
            )
            guard parts.count == 2 else { continue }
            let keyword = parts[0].lowercased()
            let value = unquoted(parts[1].trimmingCharacters(in: .whitespaces))
            switch keyword {
            case "host":
                flush()
                let patterns = value.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    .map { unquoted(String($0)) }
                current = Block(
                    aliases: patterns.filter {
                        !$0.contains("*") && !$0.contains("?") && !$0.hasPrefix("!")
                    },
                    isCatchAll: patterns.contains("*")
                )
            case "match":
                flush()
            case "hostname":
                if current?.hostName == nil { current?.hostName = value }
            case "user":
                if current?.user == nil { current?.user = value }
            case "port":
                if current?.port == nil { current?.port = Int(value) }
            default:
                break
            }
        }
        flush()

        let catchAll = blocks.first(where: \.isCatchAll)
        return blocks.flatMap { block in
            block.aliases.map { alias in
                Entry(
                    alias: alias,
                    hostName: block.hostName ?? alias,
                    user: block.user ?? catchAll?.user,
                    port: block.port ?? catchAll?.port
                )
            }
        }
    }

    nonisolated private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        return String(value.dropFirst().dropLast())
    }
}

extension Project {
    /// The machine of the focused pane. The sidebar highlights this project's
    /// row under that machine.
    @MainActor
    var sidebarMachine: SidebarMachine {
        selectedSession.map(sidebarMachine(of:)) ?? pendingSidebarMachine ?? .local
    }

    /// A local shell in a project opened from a machine heading is about to
    /// `ssh` there, so it counts as that machine until the attempt settles.
    @MainActor
    func sidebarMachine(of session: TerminalSession) -> SidebarMachine {
        if let connection = session.location.remoteConnection {
            return SidebarMachine(connection: connection)
        }
        return pendingSidebarMachine ?? .local
    }

    /// This project's terminals split by the machine each is on, in the order
    /// the machines first appear across its tabs.
    @MainActor
    var sessionsByMachine: [(machine: SidebarMachine, sessions: [TerminalSession])] {
        var order: [SidebarMachine] = []
        var members: [SidebarMachine: [TerminalSession]] = [:]
        for session in sessions {
            let machine = sidebarMachine(of: session)
            if members[machine] == nil { order.append(machine) }
            members[machine, default: []].append(session)
        }
        if order.isEmpty { return [(pendingSidebarMachine ?? .local, [])] }
        return order.map { ($0, members[$0] ?? []) }
    }

    /// Every remote connection this project's sessions hold, so the sidebar
    /// can follow their state for the group's status dot.
    @MainActor
    var remoteConnections: [RemoteConnection] {
        sessions.compactMap(\.location.remoteConnection)
    }

    /// Focuses the most recently used terminal on `machine`: the focused pane
    /// of the latest tab that has one there, else that tab's first pane there.
    @MainActor
    func focusSession(on machine: SidebarMachine) {
        guard sidebarMachine != machine else { return }
        for tab in tabsByRecency {
            let panes = tab.allPanes.filter { pane in
                if case .session(let session) = pane.content {
                    return sidebarMachine(of: session) == machine
                }
                return false
            }
            guard let pane = panes.first(where: { $0.id == tab.focusedPaneID }) ?? panes.first
            else { continue }
            selectedTabID = tab.id
            tab.focusedPaneID = pane.id
            return
        }
    }
}

/// A machine heading in the sidebar's Machines section.
struct SidebarMachineEntry {
    let machine: SidebarMachine
    let connections: [RemoteConnection]
    /// A project opened from this machine's + is still connecting.
    let isConnecting: Bool
}

extension TerminalManager {
    /// This Mac, then every remote a terminal is connected to, in the order
    /// they first appear across the user's projects. Focus never changes it.
    var sidebarMachines: [SidebarMachineEntry] {
        var order: [SidebarMachine] = [.local]
        var connections: [SidebarMachine: [RemoteConnection]] = [:]
        var connecting = Set<SidebarMachine>()
        for project in projects {
            if let pending = project.pendingSidebarMachine {
                connecting.insert(pending)
                if !order.contains(pending) { order.append(pending) }
            }
            for session in project.sessions {
                guard let connection = session.location.remoteConnection else { continue }
                let machine = SidebarMachine(connection: connection)
                if !order.contains(machine) { order.append(machine) }
                connections[machine, default: []].append(connection)
            }
        }
        return order.map {
            SidebarMachineEntry(
                machine: $0,
                connections: connections[$0] ?? [],
                isConnecting: connecting.contains($0)
            )
        }
    }

    /// The order the sidebar shows projects in. ⌘1-⌘9, the Window menu and
    /// project cycling follow it so the shortcut matches the row it labels.
    var sidebarOrderedProjects: [Project] {
        projects
    }

    /// Clicking a machine: focus the last-used terminal there, in the
    /// selected project when it has one on that machine.
    func focusMachine(_ machine: SidebarMachine) {
        let hasTerminal: (Project) -> Bool = { project in
            project.sessions.contains { project.sidebarMachine(of: $0) == machine }
        }
        guard let project = selectedProject.flatMap({ hasTerminal($0) ? $0 : nil })
            ?? projects.first(where: hasTerminal)
        else { return }
        selectedProjectID = project.id
        project.focusSession(on: machine)
    }

    /// Machines a new project can open on: this Mac, then every connected
    /// remote, then each `~/.ssh/config` host not already listed.
    var sidebarNewProjectMachines: [SidebarMachine] {
        let connected = sidebarMachines.filter { entry in
            entry.machine.isLocal || entry.connections.contains { $0.state == .connected }
        }.map(\.machine)
        let configured = SSHConfigAliases.shared.configuredMachines().filter { host in
            !connected.contains { $0 == host || $0.label == host.label }
        }
        let listed = connected + configured
        let handAdded = HostStore.shared.hosts.map(SidebarMachine.init(host:)).filter { host in
            host.sshArguments != nil && !listed.contains { $0 == host || $0.label == host.label }
        }
        return listed + handAdded
    }

    /// Opens a project and, for a remote, types `ssh <target>` into its first
    /// terminal once the shell is ready - the same path as the user typing it,
    /// so Kero's ssh helper attaches the remote panels as usual.
    func newProject(on machine: SidebarMachine) {
        let project = newProject()
        guard let arguments = machine.sshArguments,
              let session = project.selectedSession
        else { return }
        project.pendingSidebarMachine = machine
        let folder = HostStore.shared.defaultFolder(for: machine.label)
        let command = (["ssh"] + arguments)
            .map(RemoteConnection.shellQuoted)
            .joined(separator: " ")
        Self.sendWhenShellReady(
            session, command: command + "\r", attemptsLeft: 50
        ) { [weak project, weak session] sent in
            guard let project else { return }
            guard sent, let session else {
                project.pendingSidebarMachine = nil
                return
            }
            Self.clearPendingMachine(
                of: project, session: session, sawSSH: false, checksLeft: Self.pendingMachineChecks
            )
            if let folder {
                Task { await Self.changeToDefaultFolder(folder, in: session) }
            }
        }
    }

    /// Opens a tab connected to `machine` and types `command` into its remote
    /// login shell, as the user would after typing `ssh`, so Kero's ssh helper
    /// follows the connection. The tab goes in the selected project when it
    /// already works on `machine`, then any project that does, then a new one.
    /// Returns the tab's id; nil when `machine` has no ssh arguments. Finding
    /// the remote shell reads /proc, so on a macOS host the tab connects but
    /// `command` is never typed.
    func newTab(on machine: SidebarMachine, named name: String, typing command: String) -> UUID? {
        guard let arguments = machine.sshArguments else { return nil }
        let onMachine: (Project) -> Bool = { project in
            project.sessions.contains { session in
                session.location.remoteConnection.map { SidebarMachine(connection: $0) == machine } ?? false
            }
        }
        let project: Project
        let session: TerminalSession
        if let existing = selectedProject.flatMap({ onMachine($0) ? $0 : nil }) ?? projects.first(where: onMachine) {
            project = existing
            session = existing.newSession()
        } else {
            project = newProject()
            guard let first = project.selectedSession else { return nil }
            session = first
            project.pendingSidebarMachine = machine
        }
        selectedProjectID = project.id
        guard let tab = project.selectedTab else { return nil }
        tab.customName = name
        let ssh = (["ssh"] + arguments).map(RemoteConnection.shellQuoted).joined(separator: " ")
        Self.sendWhenShellReady(session, command: ssh + "\r", attemptsLeft: 50) { [weak project, weak session] sent in
            guard let project else { return }
            guard sent, let session else {
                project.pendingSidebarMachine = nil
                return
            }
            if project.pendingSidebarMachine != nil {
                Self.clearPendingMachine(
                    of: project, session: session, sawSSH: false, checksLeft: Self.pendingMachineChecks
                )
            }
            Task { await Self.typeIntoRemoteShell(command, in: session) }
        }
        return tab.id
    }

    /// Types `cd <folder>` once, into a project just opened from the + menu,
    /// and only when the remote login shell is in front. Never on a reconnect,
    /// and never as an ssh remote command, which would stop Kero's ssh helper
    /// following the connection. The shell probe reads /proc, so this works
    /// on Linux hosts only; elsewhere no shell is found and nothing is typed.
    @MainActor
    static func changeToDefaultFolder(_ folder: String, in session: TerminalSession) async {
        await typeIntoRemoteShell("cd \(remoteFolderArgument(folder))", in: session)
    }

    /// Types `text` and Return once the session's remote login shell is in
    /// front; gives up after ~30 s, or when something else is in front.
    @MainActor
    static func typeIntoRemoteShell(_ text: String, in session: TerminalSession) async {
        // Up to ~30 s for the connection to land and the shell to be found.
        var connection: RemoteConnection?
        var shell: pid_t?
        for _ in 0..<60 {
            if session.hasExited { return }
            if let remote = session.location.remoteConnection, remote.state == .connected,
               let pid = remote.shellProcessID {
                connection = remote
                shell = pid
                break
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let connection, let shell else { return }
        guard await shellIsInFront(shell, on: connection),
              session.location.remoteConnection === connection,
              connection.shellProcessID == shell
        else { return }
        session.sendCommand(text)
        session.pressReturn()
    }

    /// The shell owns the terminal when its process group is the terminal's
    /// foreground group: nothing it started (tmux, claude, vim) is in front.
    private static func shellIsInFront(_ pid: pid_t, on connection: RemoteConnection) async -> Bool {
        guard let result = try? await connection.run(["ps -o tpgid=,pgid= -p \(pid)"], timeout: 5),
              result.status == 0
        else { return false }
        let fields = RemoteConnection.text(result.stdout).split(whereSeparator: \.isWhitespace)
        return fields.count == 2 && fields[0] == fields[1]
    }

    /// `~` and `~/x` are left for the remote shell to expand; the rest is quoted.
    static func remoteFolderArgument(_ folder: String) -> String {
        if folder == "~" { return "~" }
        if folder.hasPrefix("~/") { return "~/" + RemoteConnection.shellQuoted(String(folder.dropFirst(2))) }
        return RemoteConnection.shellQuoted(folder)
    }

    /// Half-second checks: about 60 s before giving up on a connection.
    private static let pendingMachineChecks = 120

    /// The surface drops text sent before it exists, so wait for the shell to
    /// own the foreground. Gives up after ~5 s rather than typing into
    /// whatever ran first.
    static func sendWhenShellReady(
        _ session: TerminalSession,
        command: String,
        attemptsLeft: Int,
        completion: @escaping (Bool) -> Void
    ) {
        if session.isShellAvailableForAutomation {
            session.sendCommand(command)
            completion(true)
            return
        }
        guard attemptsLeft > 0, !session.hasExited else {
            completion(false)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak session] in
            guard let session else { return completion(false) }
            sendWhenShellReady(
                session, command: command, attemptsLeft: attemptsLeft - 1, completion: completion
            )
        }
    }

    /// Keeps the project under its target machine until the connection lands.
    /// The shell getting the foreground back after `ssh` ran means it failed
    /// or exited. An ssh that fails faster than one check (unknown host,
    /// connection refused) is never seen running, so the shell still holding
    /// the foreground after ~1.5 s with no connection counts as failure too.
    /// ~60 s without a connection is treated the same, so a stalled password
    /// prompt never leaves the row filed under a machine it isn't on.
    private static func clearPendingMachine(
        of project: Project, session: TerminalSession, sawSSH: Bool, checksLeft: Int
    ) {
        guard project.pendingSidebarMachine != nil else { return }
        let shellIsBack = session.isShellAvailableForAutomation
        let checksDone = pendingMachineChecks - checksLeft
        if session.location.remoteConnection != nil
            || session.hasExited
            || (shellIsBack && (sawSSH || checksDone >= 3))
            || checksLeft <= 0 {
            project.pendingSidebarMachine = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak project, weak session] in
            guard let project, let session else { return }
            clearPendingMachine(
                of: project,
                session: session,
                sawSSH: sawSSH || !shellIsBack,
                checksLeft: checksLeft - 1
            )
        }
    }
}

extension PaneTab {
    /// The remote machines this tab's terminals run on ("pi", "pi · dc-ben"),
    /// or nil for a tab entirely on this Mac. Shown in the tab strip so a
    /// remote tab reads as remote without opening it.
    @MainActor
    var remoteMachineLabel: String? {
        var labels: [String] = []
        for session in sessions {
            guard let connection = session.location.remoteConnection else { continue }
            let label = SidebarMachine(connection: connection).label
            if !labels.contains(label) { labels.append(label) }
        }
        return labels.isEmpty ? nil : labels.joined(separator: " · ")
    }
}

/// A small rounded label naming a remote machine, as in the tab strip.
final class MachineChipView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        label.font = .systemFont(ofSize: 9, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(label text: String) {
        guard label.stringValue != text else { return }
        label.stringValue = text
        toolTip = String(
            localized: "Running on \(text)",
            comment: "Tooltip on the machine label in a tab. The placeholder is a machine name."
        )
        setAccessibilityLabel(toolTip)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: size.width + 10, height: size.height + 2)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }

    override var wantsUpdateLayer: Bool { true }
}
