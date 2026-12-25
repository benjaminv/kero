//
//  DebugTestHooks.swift
//  kero
//

#if DEBUG
import AppKit

/// Debug-only test channel for driving the sidebar from outside the app,
/// without macOS accessibility or screen-recording permissions. A request is
/// a distributed notification named `sh.kero.dev.test` whose object is a JSON
/// string `{"id", "method", ...}`; the reply is written as JSON to
/// `$TMPDIR/kero-test/<id>.json`. Not compiled into Release builds.
///
/// Any local process can post a distributed notification, and this channel
/// types into terminals, so it starts only when launched with
/// `-KeroTestHooks YES`, and each request must carry the token written to
/// `$TMPDIR/kero-test/token` (readable by this user only) at start.
@MainActor
enum DebugTestHooks {
    private static var observer: NSObjectProtocol?
    private static var token = ""

    static func start() {
        guard observer == nil, UserDefaults.standard.bool(forKey: "KeroTestHooks") else { return }
        token = UUID().uuidString
        try? FileManager.default.createDirectory(
            at: replyDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: replyDirectory.path)
        let tokenURL = replyDirectory.appendingPathComponent("token")
        try? FileManager.default.removeItem(at: tokenURL)
        guard FileManager.default.createFile(
            atPath: tokenURL.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]
        ) else { return }
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("sh.kero.dev.test"), object: nil, queue: .main
        ) { notification in
            let text = notification.object as? String ?? ""
            MainActor.assumeIsolated { handle(text) }
        }
    }

    private static var replyDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kero-test", isDirectory: true)
    }

    private static func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              request["token"] as? String == token,
              let id = request["id"] as? String,
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return }
        Task { @MainActor in
            var reply: [String: Any]
            do {
                reply = ["ok": true, "result": try await run(request)]
            } catch {
                reply = ["ok": false, "error": "\(error)"]
            }
            try? FileManager.default.createDirectory(at: replyDirectory, withIntermediateDirectories: true)
            let out = (try? JSONSerialization.data(withJSONObject: reply, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            try? out.write(to: replyDirectory.appendingPathComponent("\(id).json"), options: .atomic)
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private static var list: SidebarProjectListView? { SidebarProjectListView.debugCurrent }

    private static func manager() throws -> TerminalManager {
        guard let manager = list?.debugManager else { throw Failure(description: "no sidebar") }
        return manager
    }

    private static func run(_ request: [String: Any]) async throws -> Any {
        let method = request["method"] as? String ?? ""
        switch method {
        case "settings.open":
            let appMenu = NSApp.mainMenu?.items.first?.submenu
            guard let item = appMenu?.items.first(where: { $0.keyEquivalent == "," }),
                  let menu = item.menu, let index = menu.items.firstIndex(of: item)
            else { throw Failure(description: "no Settings item") }
            menu.performActionForItem(at: index)
            return "ok"

        case "forwards.set":
            // Replaces every saved forward: only ever in the Debug config folder.
            guard AppSettings.configURL.path.contains("/kero-dev/") else {
                throw Failure(description: "not the Debug config folder")
            }
            let manager = TunnelManager.shared
            for tunnel in manager.tunnels { manager.remove(id: tunnel.id) }
            let names = request["names"] as? [String] ?? []
            for (index, name) in names.enumerated() {
                manager.add(TunnelDefinition(name: name, host: "test-host-\(index)", localPort: 40_000 + index, remotePort: 40_000 + index))
            }
            return manager.tunnels.count

        case "hosts.set":
            // Replaces every hand-added host: only ever in the Debug config folder.
            guard HostFile.fileURL.path.contains("/kero-dev/") else {
                throw Failure(description: "not the Debug config folder")
            }
            let store = HostStore.shared
            for host in store.hosts { store.remove(id: host.id) }
            for entry in request["hosts"] as? [[String: Any]] ?? [] {
                let host = HostDefinition(
                    name: entry["name"] as? String ?? "",
                    destination: entry["destination"] as? String ?? "",
                    port: entry["port"] as? Int ?? 22,
                    jumpHost: entry["jump"] as? String)
                if let problem = store.validationProblem(host, replacing: nil) { return problem }
                var saved = host
                saved.identity = await HostStore.resolveIdentity(destination: host.destination, port: host.port)
                if let problem = store.validationProblem(saved, replacing: nil) { return problem }
                if let alias = store.configAlias(sameAs: saved) { return "same as \(alias)" }
                store.save(saved, folder: entry["folder"] as? String)
            }
            if let folders = request["folders"] as? [String: String] {
                for (label, path) in folders { store.setDefaultFolder(path, for: label) }
            }
            return store.hosts.map { ["name": $0.name, "key": $0.machineKey, "args": store.sshArguments(for: $0)] }

        case "hosts.validate":
            let host = HostDefinition(
                name: request["name"] as? String ?? "", destination: request["destination"] as? String ?? "",
                port: request["port"] as? Int ?? 22, jumpHost: request["jump"] as? String)
            return HostStore.shared.validationProblem(host, replacing: nil) ?? "ok"

        case "hosts.layout":
            try await Task.sleep(for: .milliseconds(400))
            for window in NSApp.windows {
                if let view = HostsSettingsView.debugFind(in: window.contentView) {
                    view.reload()
                    return view.debugLayout()
                }
            }
            throw Failure(description: "no hosts table on screen")

        case "hosts.capture":
            guard let path = request["path"] as? String else { throw Failure(description: "path required") }
            for window in NSApp.windows {
                guard let view = HostsSettingsView.debugFind(in: window.contentView),
                      let content = window.contentView else { continue }
                view.scrollToVisible(view.bounds)
                try await Task.sleep(for: .milliseconds(300))
                content.layoutSubtreeIfNeeded()
                guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { break }
                content.cacheDisplay(in: content.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                return path
            }
            throw Failure(description: "no hosts table on screen")

        case "hosts.sheet":
            guard let path = request["path"] as? String else { throw Failure(description: "path required") }
            for window in NSApp.windows {
                guard let view = HostsSettingsView.debugFind(in: window.contentView) else { continue }
                view.debugPresent(request["mode"] as? String ?? "new")
                try await Task.sleep(for: .milliseconds(request["wait"] as? Int ?? 800))
                guard let sheet = window.attachedSheet, let content = sheet.contentView,
                      let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)
                else { throw Failure(description: "no sheet") }
                content.cacheDisplay(in: content.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                window.endSheet(sheet, returnCode: .cancel)
                return path
            }
            throw Failure(description: "no hosts table on screen")

        case "tmux.run":
            // Runs the setup script through the same Swift path as the sheet's button,
            // pausing the scan for a remote host as the sheet does.
            guard let args = request["args"] as? [String] else { throw Failure(description: "args required") }
            var target = TmuxSetup.Target.local
            if let host = request["host"] as? String {
                guard let view = NSApp.windows.lazy.compactMap({ HostsSettingsView.debugFind(in: $0.contentView) }).first,
                      let row = view.rows.first(where: { $0.label == host }),
                      let found = view.tmuxTarget(for: row) else { throw Failure(description: "no host \(host)") }
                target = found
            }
            if !target.isLocal { TmuxAgentScanner.pause(target.machineKey) }
            defer { if !target.isLocal { TmuxAgentScanner.resume(target.machineKey) } }
            let items = await TmuxSetup.run(args, on: target)
            return items.map { "\($0.key)\t\($0.state)\t\($0.detail)" }.joined(separator: "\n")

        case "tmux.sheet":
            // Opens the sheet (a read-only status run) and captures it; never clicks Set Up.
            guard let path = request["path"] as? String else { throw Failure(description: "path required") }
            for window in NSApp.windows {
                guard let view = HostsSettingsView.debugFind(in: window.contentView) else { continue }
                var target = TmuxSetup.Target.local
                if let host = request["host"] as? String {
                    guard let row = view.rows.first(where: { $0.label == host }),
                          let found = view.tmuxTarget(for: row) else { throw Failure(description: "no host \(host)") }
                    target = found
                }
                TmuxSetupSheetController(target: target).present(on: window)
                try await Task.sleep(for: .milliseconds(request["wait"] as? Int ?? 4000))
                guard let sheet = window.attachedSheet, let content = sheet.contentView,
                      let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds)
                else { throw Failure(description: "no sheet") }
                content.cacheDisplay(in: content.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                window.endSheet(sheet, returnCode: .cancel)
                return path
            }
            throw Failure(description: "no hosts table on screen")

        case "hosts.test":
            let label = request["label"] as? String ?? ""
            guard let machine = try manager().sidebarNewProjectMachines.first(where: { $0.label == label }),
                  let arguments = machine.sshArguments
            else { throw Failure(description: "no such host") }
            let outcome = await HostConnectionTest.run(arguments: arguments, label: label)
            let linger = await HostConnectionTest.linger(arguments: arguments, key: machine.key)
            return ["ok": outcome.succeeded, "message": outcome.message, "linger": "\(linger)"]

        case "forwards.layout":
            try await Task.sleep(for: .milliseconds(400))
            for window in NSApp.windows {
                if let view = TunnelSettingsView.debugFind(in: window.contentView) {
                    if let width = request["route_width"] as? Double {
                        view.debugSetRouteWidth(width)
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    if let width = request["status_width"] as? Double {
                        view.debugSetStatusWidth(width)
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    return view.debugLayout()
                }
            }
            throw Failure(description: "no forwards table on screen")

        case "sidebar.width":
            guard let list else { throw Failure(description: "no sidebar") }
            UserDefaults.standard.set(request["width"] as? Double ?? 220, forKey: "leftSidebarWidth")
            try await Task.sleep(for: .milliseconds(300))
            list.window?.layoutIfNeeded()
            return list.debugLayout()

        case "sidebar.layout":
            guard let list else { throw Failure(description: "no sidebar") }
            return list.debugLayout()

        case "sidebar.snapshot":
            guard let list else { throw Failure(description: "no sidebar") }
            return list.debugSnapshot()

        case "sidebar.press":
            guard let list, let title = request["title"] as? String else {
                throw Failure(description: "title required")
            }
            let kind = request["kind"] as? String
            let index = request["index"] as? Int ?? 0
            guard list.debugPress(kind: kind, title: title, index: index, action: request["action"] as? String)
            else { throw Failure(description: "no row \(kind ?? "*") \(title)") }
            return "pressed"

        case "sidebar.drag":
            guard let list, let title = request["title"] as? String, let target = request["target"] as? String,
                  list.debugDrag(kind: request["kind"] as? String ?? "agent", title: title, target: target,
                                 fraction: request["fraction"] as? Double ?? 0.5, drop: request["drop"] as? Bool ?? false)
            else { throw Failure(description: "no such rows") }
            return "dragged"

        case "sidebar.tmux":
            guard let list, list.debugTmux(request) else { throw Failure(description: "bad sidebar.tmux request") }
            return "started"

        case "window.capture":
            guard let path = request["path"] as? String,
                  // The sidebar's column; terminals draw with Metal and capture blank.
                  let list, let view = list.superview?.superview ?? list.superview
            else { throw Failure(description: "path and window required") }
            let previous = NSApp.appearance
            if let name = request["appearance"] as? String {
                NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(400))
            }
            defer { NSApp.appearance = previous }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure(description: "no bitmap")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                throw Failure(description: "no png")
            }
            try png.write(to: URL(fileURLWithPath: path))
            return path

        case "welcome.capture", "welcome.press", "welcome.type":
            LysWelcome.show()
            // The frame view, so the capture includes the window background.
            guard let window = NSApp.windows.first(where: { $0.title == String(localized: "Welcome to Lys") }),
                  let view = window.contentView?.superview ?? window.contentView
            else { throw Failure(description: "no welcome window") }
            func buttons(in view: NSView) -> [NSButton] {
                (view as? NSButton).map { [$0] } ?? [] + view.subviews.flatMap(buttons)
            }
            if method == "welcome.type" {
                // Sets a field found by its placeholder, as typing would.
                func fields(in view: NSView) -> [NSTextField] {
                    (view as? NSTextField).map { [$0] } ?? [] + view.subviews.flatMap(fields)
                }
                guard let placeholder = request["placeholder"] as? String,
                      let field = fields(in: view).first(where: { $0.placeholderString == placeholder })
                else { throw Failure(description: "no field with that placeholder") }
                field.stringValue = request["text"] as? String ?? ""
                field.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: field))
                return field.stringValue
            }
            if method == "welcome.press" {
                guard let title = request["title"] as? String,
                      let button = buttons(in: view).first(where: { $0.title == title && !$0.isHidden })
                else { throw Failure(description: "no visible button with that title") }
                button.performClick(nil)
                try await Task.sleep(for: .milliseconds(300))
                return title
            }
            guard let path = request["path"] as? String else { throw Failure(description: "path required") }
            let previous = NSApp.appearance
            if let name = request["appearance"] as? String {
                NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(400))
            }
            defer { NSApp.appearance = previous }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure(description: "no bitmap")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return path

        case "settings.capture":
            // Opens Settings on a page, optionally searching, and saves a picture.
            let controller = LysSettingsWindowController.shared
            controller.show(request["page"].flatMap { ($0 as? String).flatMap(LysSettingsWindowController.Page.init(rawValue:)) })
            if let query = request["search"] as? String { controller.debugSearch(query) }
            try await Task.sleep(for: .milliseconds(300))
            guard let path = request["path"] as? String,
                  let view = controller.window?.contentView?.superview ?? controller.window?.contentView
            else { throw Failure(description: "path required") }
            let previous = NSApp.appearance
            if let name = request["appearance"] as? String {
                NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
                try await Task.sleep(for: .milliseconds(400))
            }
            defer { NSApp.appearance = previous }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw Failure(description: "no bitmap")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            return path

        case "state":
            let manager = try manager()
            return manager.projects.enumerated().map { index, project in
                [
                    "index": index,
                    "name": project.name,
                    "selected": project.id == manager.selectedProjectID,
                    "selected_tab": project.tabs.firstIndex { $0.id == project.selectedTabID } ?? -1,
                    "tabs": project.tabs.map { tab in
                        [
                            "title": tab.displayTitle ?? "",
                            "custom_name": tab.customName ?? "",
                            "machine_label": tab.remoteMachineLabel ?? "",
                            "panes": tab.allPanes.count,
                            "focused_pane": tab.allPanes.firstIndex { $0.id == tab.focusedPaneID } ?? -1,
                        ] as [String: Any]
                    },
                ] as [String: Any]
            }

        case "project.machines":
            return try manager().sidebarNewProjectMachines.map(\.label)

        case "project.new":
            let manager = try manager()
            if let machine = request["machine"] as? String {
                guard let target = manager.sidebarNewProjectMachines.first(where: { $0.label == machine })
                else { throw Failure(description: "no machine \(machine)") }
                manager.newProject(on: target)
            } else {
                manager.newProject()
            }
            return manager.projects.count - 1

        case "project.select":
            try manager().selectProject(index: request["index"] as? Int ?? 0)
            return "ok"

        case "project.rename":
            let manager = try manager()
            guard let project = manager.selectedProject else { throw Failure(description: "no project") }
            project.customName = request["name"] as? String
            return project.name

        case "project.move":
            let manager = try manager()
            let from = request["from"] as? Int ?? 0
            let to = request["to"] as? Int ?? 0
            manager.moveProject(manager.projects[from].id, to: manager.projects[to].id)
            return manager.projects.map(\.name)

        case "project.close":
            let manager = try manager()
            guard let project = manager.selectedProject else { throw Failure(description: "no project") }
            manager.close(project)
            return "ok"

        case "tab.new":
            guard let project = try manager().selectedProject else { throw Failure(description: "no project") }
            project.newSession()
            return project.tabs.count - 1

        case "tab.select":
            guard let project = try manager().selectedProject else { throw Failure(description: "no project") }
            let index = request["index"] as? Int ?? 0
            project.selectedTabID = project.tabs[index].id
            return "ok"

        case "tab.rename":
            guard let tab = try manager().selectedProject?.selectedTab else { throw Failure(description: "no tab") }
            tab.customName = request["name"] as? String
            return "ok"

        case "tab.close":
            guard let project = try manager().selectedProject,
                  let tab = project.selectedTab else { throw Failure(description: "no tab") }
            project.close(tab)
            return "ok"

        case "pane.split":
            try manager().split(toward: .right)
            return "ok"

        case "pane.focus":
            guard let tab = try manager().selectedProject?.selectedTab else { throw Failure(description: "no tab") }
            let index = request["index"] as? Int ?? 0
            tab.focusedPaneID = tab.allPanes[index].id
            return "ok"

        case "pane.type":
            guard let session = try manager().selectedProject?.selectedSession,
                  let text = request["text"] as? String
            else { throw Failure(description: "no terminal") }
            // Return goes as its own key: inside one send it is pasted text.
            // "raw" types into whatever runs, such as a remote shell over ssh.
            if request["raw"] as? Bool == true {
                session.sendCommand(text)
            } else {
                let ready = await withCheckedContinuation { done in
                    TerminalManager.sendWhenShellReady(session, command: text, attemptsLeft: 100) {
                        done.resume(returning: $0)
                    }
                }
                guard ready else { throw Failure(description: "shell not ready") }
            }
            // Sent text is pasted, so a Return in it never submits; press the key.
            if request["enter"] as? Bool ?? true {
                guard let view = session.surface as? NSView, let window = view.window,
                      let down = NSEvent.keyEvent(
                          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                          windowNumber: window.windowNumber, context: nil, characters: "\r",
                          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
                else { throw Failure(description: "terminal not on screen") }
                view.keyDown(with: down)
            }
            return "ok"

        case "pane.read":
            guard let session = try manager().selectedProject?.selectedSession else {
                throw Failure(description: "no terminal")
            }
            return [
                "title": session.title,
                "remote": session.location.remoteConnection?.destination ?? "",
                "foreground_pid": Int(session.surface.foregroundPid ?? 0),
                "text": (try? await session.automationReadText(
                    maxLines: request["lines"] as? Int ?? 15, maxColumns: 200,
                    requireIdleAgentForHistory: false
                )) ?? "",
            ] as [String: Any]

        default:
            throw Failure(description: "unknown method \(method)")
        }
    }
}
#endif
