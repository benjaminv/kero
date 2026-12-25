//
//  HostStore.swift
//  kero
//

import Combine
import Foundation

/// A machine the user added on the Hosts page, for hosts with no
/// `~/.ssh/config` entry. Kero never stores a password or picks a key: ssh
/// uses its own agent, config and default keys.
nonisolated struct HostDefinition: Identifiable, Equatable {
    var id = UUID()
    /// The label shown everywhere. Never handed to ssh: it means nothing there.
    var name: String
    /// `user@host` or `host`, exactly as typed.
    var destination: String
    var port: Int = 22
    /// Another hand-added host's name, a `~/.ssh/config` alias, or `user@host[:port]`.
    var jumpHost: String?
    /// What ssh resolved (`user@hostname:port`) when the host was saved, so
    /// it matches the identity Kero's ssh helper reports for a connection.
    var identity: String?

    static let portRange = 1...65535

    /// The identity to match connections against: the resolved one, else a
    /// best guess from the typed destination.
    var machineKey: String {
        if let identity, !identity.isEmpty { return identity }
        let parts = destination.split(separator: "@", maxSplits: 1).map(String.init)
        let user = parts.count == 2 ? parts[0] : NSUserName()
        let host = parts.count == 2 ? parts[1] : destination
        return "\(user)@\(host):\(port)"
    }
}

/// hosts.toml: hand-added hosts and the default folder of any host,
/// `~/.ssh/config` aliases included (that file is never edited). It sits
/// beside config.toml, so a Debug build keeps its own copy like tunnels.toml.
///
/// ```toml
/// [[host]]
/// name = "air"
/// destination = "ben@air.local"
/// port = 22
/// jump = "oracle"
/// identity = "ben@air.local:22"
///
/// [[folder]]
/// host = "pi"
/// path = "~/projects"
/// ```
nonisolated enum HostFile {
    struct Contents: Equatable {
        var hosts: [HostDefinition] = []
        /// Keyed by host name or `~/.ssh/config` alias.
        var folders: [String: String] = [:]
    }

    static var fileURL: URL {
        AppSettings.configURL.deletingLastPathComponent()
            .appendingPathComponent("hosts.toml")
    }

    static func load() -> Contents {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return Contents() }
        return parse(text)
    }

    static func save(_ contents: Contents) {
        let url = fileURL
        do {
            if contents.hosts.isEmpty, contents.folders.isEmpty {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                return
            }
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try serialize(contents).write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSLog("kero: failed to write \(url.path): \(error)")
        }
    }

    /// Unknown tables and keys are ignored, so a hand edit can't cost the
    /// user every saved host.
    static func parse(_ text: String) -> Contents {
        var tables: [(String, [String: TOML.Value])] = []
        var current: (String, [String: TOML.Value])?
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                if let current { tables.append(current) }
                switch line {
                case "[[host]]": current = ("host", [:])
                case "[[folder]]": current = ("folder", [:])
                default: current = nil
                }
                continue
            }
            guard current != nil, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let raw = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if let value = TOML.parseValue(raw) { current?.1[key] = value }
        }
        if let current { tables.append(current) }

        var contents = Contents()
        for (kind, table) in tables {
            switch kind {
            case "host":
                guard let name = table["name"]?.string, let destination = table["destination"]?.string
                else { continue }
                contents.hosts.append(HostDefinition(
                    name: name,
                    destination: destination,
                    port: table["port"]?.double.flatMap { Int(exactly: $0) }
                        .flatMap { HostDefinition.portRange.contains($0) ? $0 : nil } ?? 22,
                    jumpHost: table["jump"]?.string.flatMap { $0.isEmpty ? nil : $0 },
                    identity: table["identity"]?.string
                ))
                // A folder written inside a host table still counts.
                if let path = table["folder"]?.string, !path.isEmpty {
                    contents.folders[name] = path
                }
            case "folder":
                guard let host = table["host"]?.string, let path = table["path"]?.string, !path.isEmpty
                else { continue }
                contents.folders[host] = path
            default:
                break
            }
        }
        return contents
    }

    static func serialize(_ contents: Contents) -> String {
        var blocks = contents.hosts.map { host in
            var lines = [
                "[[host]]",
                "name = \(TOML.quote(host.name))",
                "destination = \(TOML.quote(host.destination))",
                "port = \(host.port)",
            ]
            if let jump = host.jumpHost { lines.append("jump = \(TOML.quote(jump))") }
            if let identity = host.identity { lines.append("identity = \(TOML.quote(identity))") }
            return lines.joined(separator: "\n")
        }
        blocks += contents.folders.keys.sorted().map { host in
            "[[folder]]\nhost = \(TOML.quote(host))\npath = \(TOML.quote(contents.folders[host] ?? ""))"
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

@MainActor
final class HostStore: ObservableObject {
    static let shared = HostStore()

    @Published private(set) var contents: HostFile.Contents

    var hosts: [HostDefinition] { contents.hosts }

    private init() {
        contents = HostFile.load()
    }

    // MARK: - Lookups

    func host(named name: String) -> HostDefinition? {
        hosts.first { $0.name == name }
    }

    /// The hand-added host a connection belongs to, matched on the identity
    /// ssh resolved (case of the host name ignored, as ssh does).
    func host(matchingKey key: String) -> HostDefinition? {
        hosts.first { $0.machineKey.caseInsensitiveCompare(key) == .orderedSame }
    }

    func defaultFolder(for label: String) -> String? {
        contents.folders[label]
    }

    /// What `ssh` is given to reach a hand-added host: its stored
    /// destination with the port and the jump chain, never its name.
    /// nil when the jump chain is broken (a loop or too deep, from a hand
    /// edit): connecting without the jump would reach a different machine.
    func sshArguments(for host: HostDefinition) -> [String]? {
        var arguments: [String] = []
        if host.port != 22 { arguments += ["-p", String(host.port)] }
        if let jump = host.jumpHost {
            guard let chain = try? Self.jumpChain(for: jump, hosts: hosts) else { return nil }
            arguments += ["-J", chain]
        }
        return arguments + [host.destination]
    }

    enum JumpProblem: Error { case loop, tooDeep }

    /// ssh's `-J` takes `a,b,c`, nearest first. A hand-added jump host is
    /// expanded to `user@host:port` (ssh can't resolve its name); a config
    /// alias or a typed address is passed as written.
    nonisolated static func jumpChain(
        for jump: String, hosts: [HostDefinition], depth: Int = 0, seen: Set<String> = []
    ) throws -> String {
        guard depth < 3 else { throw JumpProblem.tooDeep }
        guard !seen.contains(jump) else { throw JumpProblem.loop }
        guard let host = hosts.first(where: { $0.name == jump }) else { return jump }
        let here = host.port == 22 ? host.destination : "\(host.destination):\(host.port)"
        guard let next = host.jumpHost else { return here }
        let before = try jumpChain(for: next, hosts: hosts, depth: depth + 1, seen: seen.union([jump]))
        return "\(before),\(here)"
    }

    // MARK: - Validation

    /// Why a host can't be saved as it stands, or nil. `replacing` is the
    /// host being edited, which may keep its own name.
    func validationProblem(_ host: HostDefinition, replacing: UUID?) -> String? {
        let name = host.name, destination = host.destination
        if name.isEmpty { return String(localized: "Enter a name for this host.") }
        if destination.isEmpty { return String(localized: "Enter the address, such as user@host.") }
        for (value, field) in [(name, String(localized: "name")), (destination, String(localized: "address")),
                               (host.jumpHost ?? "", String(localized: "jump host"))] {
            if value.hasPrefix("-") {
                return String(localized: "The \(field) can't start with \"-\".")
            }
            if value.contains(where: \.isWhitespace) {
                return String(localized: "The \(field) can't contain spaces.")
            }
        }
        if !HostDefinition.portRange.contains(host.port) {
            return String(localized: "Enter a port from 1 to 65535.")
        }
        if SSHConfigAliases.shared.isAlias(name) {
            return String(localized: "\"\(name)\" is already a host in ~/.ssh/config. Choose another name.")
        }
        if hosts.contains(where: { $0.name == name && $0.id != replacing }) {
            return String(localized: "Another host is already named \"\(name)\".")
        }
        if hosts.contains(where: {
            $0.id != replacing && $0.machineKey.caseInsensitiveCompare(host.machineKey) == .orderedSame
        }) {
            return String(localized: "Another saved host already reaches \(host.machineKey).")
        }
        if let jump = host.jumpHost {
            if jump == name { return String(localized: "A host can't be its own jump host.") }
            var probe = hosts
            probe.removeAll { $0.id == replacing }
            probe.append(host)
            do { _ = try Self.jumpChain(for: jump, hosts: probe, seen: [name]) } catch JumpProblem.loop {
                return String(localized: "These jump hosts go round in a loop.")
            } catch {
                return String(localized: "Lys follows at most three jump hosts.")
            }
        }
        return nil
    }

    /// The `~/.ssh/config` alias that already reaches this host, once its
    /// identity is resolved: saving it again would hide it behind that alias.
    func configAlias(sameAs host: HostDefinition) -> String? {
        SSHConfigAliases.shared.configuredHosts().first {
            $0.key.caseInsensitiveCompare(host.machineKey) == .orderedSame
        }?.alias
    }

    // MARK: - Changes

    /// Validates, resolves the ssh identity and saves: the one path for the
    /// Hosts settings editor and the welcome window. Returns the problem to
    /// show, or nil once saved.
    func validateAndSave(_ host: HostDefinition, replacing: UUID?, folder: String?) async -> String? {
        if let problem = validationProblem(host, replacing: replacing) { return problem }
        var saved = host
        if saved.identity == nil {
            saved.identity = await HostStore.resolveIdentity(destination: saved.destination, port: saved.port)
        }
        // Again with the identity ssh resolved: two typed addresses can be one machine.
        if let problem = validationProblem(saved, replacing: replacing) { return problem }
        if let alias = configAlias(sameAs: saved) {
            return String(
                localized: "This is the same host as \"\(alias)\" in ~/.ssh/config. Use that host, or set its default folder there.")
        }
        save(saved, folder: folder)
        return nil
    }

    func save(_ host: HostDefinition, folder: String?) {
        var updated = contents
        if let index = updated.hosts.firstIndex(where: { $0.id == host.id }) {
            let oldName = updated.hosts[index].name
            updated.hosts[index] = host
            if oldName != host.name { updated.folders[oldName] = nil }
        } else {
            updated.hosts.append(host)
        }
        updated.folders[host.name] = folder.flatMap { $0.isEmpty ? nil : $0 }
        commit(updated)
    }

    /// Port forwards never refer to hosts here, so removing one touches nothing else.
    func remove(id: UUID) {
        var updated = contents
        guard let host = updated.hosts.first(where: { $0.id == id }) else { return }
        updated.hosts.removeAll { $0.id == id }
        updated.folders[host.name] = nil
        commit(updated)
    }

    /// For a `~/.ssh/config` alias, which has no other entry here.
    func setDefaultFolder(_ folder: String?, for label: String) {
        var updated = contents
        updated.folders[label] = folder.flatMap { $0.isEmpty ? nil : $0 }
        commit(updated)
    }

    private func commit(_ updated: HostFile.Contents) {
        contents = updated
        HostFile.save(updated)
    }

    // MARK: - ssh

    /// Resolves the identity ssh will use (`ssh -G` reads the config and
    /// makes no connection), so a saved host matches the connection Kero's
    /// helper reports for it.
    nonisolated static func resolveIdentity(destination: String, port: Int) async -> String? {
        let result = await RemoteConnection.runSSH(
            arguments: ["-G", "-p", String(port), "--", destination], stdin: nil, timeout: 5)
        guard result.status == 0 else { return nil }
        var user: String?, hostName: String?, resolvedPort: String?
        for line in (String(data: result.stdout, encoding: .utf8) ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "user": user = parts[1]
            case "hostname": hostName = parts[1]
            case "port": resolvedPort = parts[1]
            default: break
            }
        }
        guard let user, let hostName, let resolvedPort else { return nil }
        return "\(user)@\(hostName):\(resolvedPort)"
    }
}

#if DEBUG
extension HostFile {
    /// Logic checks for hosts.toml, jump chains, the Hosts rows and the ssh
    /// argument order, run at launch in Debug builds.
    @MainActor
    static func runSelfCheck() {
        let text = """
            [[host]]
            name = "air"
            destination = "ben@air.local"
            port = 2222
            jump = "oracle"
            identity = "ben@air.local:2222"

            [[folder]]
            host = "pi"
            path = "~/projects"

            [[tunnel]]
            name = "ignored"
            """
        let parsed = parse(text)
        precondition(parsed.hosts.count == 1, "one host")
        precondition(parsed.hosts[0].port == 2222 && parsed.hosts[0].jumpHost == "oracle", "host fields")
        precondition(parsed.folders == ["pi": "~/projects"], "folder table")
        var roundTrip = parse(serialize(parsed))
        roundTrip.hosts[0].id = parsed.hosts[0].id
        precondition(roundTrip == parsed, "round trip")
        precondition(
            HostDefinition(name: "x", destination: "pi.local", port: 22).machineKey == "\(NSUserName())@pi.local:22",
            "key without user")

        let store = HostStore.shared
        let rows = HostsSettingsView.buildRows(
            config: [("pi", "ben@pi.local:22")],
            manual: [HostDefinition(name: "dup", destination: "ben@pi.local"),
                     HostDefinition(name: "air", destination: "ben@air.local")],
            connected: [("1.2.3.4", "ubuntu@1.2.3.4:22"), ("pi", "ben@pi.local:22")])
        precondition(rows.map(\.label) == ["This Mac", "pi", "air", "1.2.3.4"], "rows: \(rows.map(\.label))")
        if case .unsaved(_, _, let destination, let port) = rows[3] {
            precondition(destination == "ubuntu@1.2.3.4" && port == 22, "unsaved row")
        } else { preconditionFailure("unsaved row kind") }

        precondition(
            HostConnectionTest.command(["-p", "2222", "-J", "oracle", "ben@air"], remote: "true").suffix(6)
                == ["-p", "2222", "-J", "oracle", "--", "ben@air", "true"].suffix(6), "ssh argument order")
        precondition(HostConnectionTest.parseLinger("Linux\nubuntu\nLinger=no\n") == .off(user: "ubuntu"), "linger no")
        precondition(HostConnectionTest.parseLinger("Linux\nubuntu\nLinger=yes\n") == .on, "linger yes")
        precondition(HostConnectionTest.parseLinger("Darwin\nben\n") == .notApplicable, "linger mac")
        precondition(TerminalManager.remoteFolderArgument("~/my dir") == "~/'my dir'", "tilde folder")
        precondition(TerminalManager.remoteFolderArgument("/srv/a'b") == "'/srv/a'\\''b'", "quoted folder")
        precondition(
            HostConnectionTest.message(status: 255, stderr: "Host key verification failed.\n", label: "air")
                .contains("key"), "host key message")
        let chainHosts = [
            HostDefinition(name: "a", destination: "u@a", port: 2200, jumpHost: "b"),
            HostDefinition(name: "b", destination: "u@b", jumpHost: "oracle"),
            HostDefinition(name: "c", destination: "u@c", jumpHost: "d"),
            HostDefinition(name: "d", destination: "u@d", jumpHost: "c"),
        ]
        precondition((try? HostStore.jumpChain(for: "a", hosts: chainHosts)) == "oracle,u@b,u@a:2200", "jump chain")
        precondition((try? HostStore.jumpChain(for: "c", hosts: chainHosts)) == nil, "jump loop")
        precondition((try? HostStore.jumpChain(for: "user@x", hosts: chainHosts)) == "user@x", "typed jump")
        precondition(parse("[[host]]\nname = \"x\"\ndestination = \"y\"\nport = 1e30\n").hosts.first?.port == 22, "huge port")
        _ = store
        NSLog("kero self-check: hosts ok")
    }
}
#endif
