//
//  SidebarMachine.swift
//  kero
//

import Foundation

/// The machine a project row is grouped under in the left sidebar.
///
/// A project has no machine of its own: a pane becomes remote only when the
/// user types `ssh` in it. The sidebar lists a project under every machine
/// one of its terminals is on, and highlights the row for the focused pane.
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
        } else {
            label = connection.destination
            sshArguments = connection.port == 22
                ? [connection.destination]
                : ["-p", String(connection.port), connection.destination]
        }
    }

    private init(key: String?, label: String, sshArguments: [String]?) {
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
    private static func parse(_ text: String) -> [Entry] {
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

    private static func unquoted(_ value: String) -> String {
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

/// One sidebar row: a project's terminals on one machine. A project with
/// panes on two machines has a row under each.
struct SidebarEntry {
    let project: Project
    let machine: SidebarMachine
    let sessions: [TerminalSession]
}

extension TerminalManager {
    /// Projects grouped by machine, this Mac first, then remotes in the order
    /// they first appear in the user's project order. The order depends only
    /// on where terminals are, never on which pane has focus, so clicking a
    /// pane never moves rows. This Mac is always listed, even empty, so a
    /// local project is one click away when every open project is remote.
    var sidebarGroups: [(machine: SidebarMachine, entries: [SidebarEntry])] {
        var order: [SidebarMachine] = [.local]
        var members: [SidebarMachine: [SidebarEntry]] = [:]
        for project in projects {
            for (machine, sessions) in project.sessionsByMachine {
                if members[machine] == nil, !machine.isLocal {
                    order.append(machine)
                }
                members[machine, default: []].append(
                    SidebarEntry(project: project, machine: machine, sessions: sessions)
                )
            }
        }
        return order.map { machine in (machine, members[machine] ?? []) }
    }

    /// The order the sidebar shows projects in, each once at its first row.
    /// ⌘1-⌘9, the Window menu and project cycling follow it so the shortcut
    /// matches the row it labels. With every project on this Mac it is
    /// exactly `projects`.
    var sidebarOrderedProjects: [Project] {
        var seen = Set<UUID>()
        return sidebarGroups.flatMap(\.entries).map(\.project).filter {
            seen.insert($0.id).inserted
        }
    }

    /// Machines a new project can open on: this Mac, then every remote that
    /// already has a connected project.
    var sidebarNewProjectMachines: [SidebarMachine] {
        sidebarGroups.filter { group in
            group.machine.isLocal || group.entries.contains { entry in
                entry.sessions.contains { $0.location.remoteConnection?.state == .connected }
            }
        }.map(\.machine)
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
        }
    }

    /// Half-second checks: about 60 s before giving up on a connection.
    private static let pendingMachineChecks = 120

    /// The surface drops text sent before it exists, so wait for the shell to
    /// own the foreground. Gives up after ~5 s rather than typing into
    /// whatever ran first.
    private static func sendWhenShellReady(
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
