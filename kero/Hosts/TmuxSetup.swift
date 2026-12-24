//
//  TmuxSetup.swift
//  kero
//

import AppKit

/// Runs the bundled `kero-tmux-setup` script on This Mac or a remote host
/// and reads its report. The script does the work; Kero only shows it and
/// passes the values the user confirmed.
nonisolated enum TmuxSetup {
    struct Item: Equatable {
        let key: String
        let state: String
        let detail: String
    }

    /// Where the script runs.
    struct Target: Equatable {
        let label: String
        /// `SidebarMachine.key`: nil for This Mac.
        let machineKey: String?
        /// What ssh is given to reach the host; nil for This Mac.
        let sshArguments: [String]?

        static let local = Target(label: SidebarMachine.local.label, machineKey: nil, sshArguments: nil)
        var isLocal: Bool { sshArguments == nil }
    }

    static var scriptURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("tmux/kero-tmux-setup")
    }

    static func parse(_ output: String) -> [Item] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2 else { return nil }
            return Item(key: fields[0], state: fields[1], detail: fields.count > 2 ? fields[2] : "")
        }
    }

    static func run(_ arguments: [String], on target: Target) async -> [Item] {
        guard let ssh = target.sshArguments else { return await run(arguments) }
        guard let bundle = scriptURL?.deletingLastPathComponent(), let archive = archive(bundle) else {
            return [Item(key: "result", state: "error", detail: String(localized: "The setup script is missing from Kero."))]
        }
        // The files go up on stdin into a private temporary folder, which is
        // removed whatever the script's outcome. bash, not the login shell,
        // reads this, so a fish or csh login shell does not matter.
        let quoted = arguments.map(shellQuoted).joined(separator: " ")
        let remote = "bash -c " + shellQuoted(
            #"d=$(mktemp -d) || exit 1; tar -xzf - -C "$d" 2>/dev/null && bash "$d/tmux/kero-tmux-setup" "$@"; s=$?; rm -rf "$d"; exit $s"#
        ) + " kero " + quoted
        let options = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ControlMaster=no"]
        guard let destination = ssh.last else { return [] }
        // Cloning the plugins from GitHub on a slow host takes a while.
        let result = await RemoteConnection.runSSH(
            arguments: options + ssh.dropLast() + ["--", destination, remote], stdin: archive, timeout: 300)
        let items = parse(String(data: result.stdout, encoding: .utf8) ?? "")
        if items.isEmpty || (result.status != 0 && !items.contains { $0.key == "result" }) {
            let stderr = (String(data: result.stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = result.status == 255
                ? HostConnectionTest.message(status: result.status, stderr: stderr, label: target.label)
                : String(localized: "The setup script did not finish (exit \(result.status)). \(stderr)")
            return items + [Item(key: "result", state: "error", detail: detail)]
        }
        return items
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The tmux folder as a gzipped tar, without macOS metadata files.
    private static func archive(_ folder: URL) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["--no-xattrs", "--no-mac-metadata", "-czf", "-", "-C",
                             folder.deletingLastPathComponent().path, folder.lastPathComponent]
        var environment = ProcessInfo.processInfo.environment
        environment["COPYFILE_DISABLE"] = "1"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }

    static func run(_ arguments: [String]) async -> [Item] {
        guard let script = scriptURL else {
            return [Item(key: "result", state: "error", detail: String(localized: "The setup script is missing from Kero."))]
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/bash")
                process.arguments = [script.path] + arguments
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: [Item(key: "result", state: "error", detail: error.localizedDescription)])
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: parse(String(data: data, encoding: .utf8) ?? ""))
            }
        }
    }

    /// The settings the file holds, or what an existing setup implies.
    struct Settings: Equatable {
        var labelPrefix: String
        var lang: String
        var remoteControl: Bool
        /// False when nothing is saved yet and these were detected.
        var saved: Bool
    }

    static func settings(from items: [Item]) -> Settings? {
        guard let item = items.first(where: { $0.key == "settings" }) else { return nil }
        var values: [String: String] = [:]
        for pair in item.detail.split(separator: " ") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        guard let prefix = values["label_prefix"], let lang = values["lang"] else { return nil }
        return Settings(labelPrefix: prefix, lang: lang, remoteControl: values["remote_control"] == "on",
                        saved: item.state == "ok")
    }

    static func title(for key: String) -> String {
        switch key {
        case "tools": String(localized: "Tools (tmux, git, jq)")
        case "settings": String(localized: "Kero tmux settings")
        case "plugin:tmux-resurrect": "tmux-resurrect"
        case "plugin:tmux-continuum": "tmux-continuum"
        case "patch": String(localized: "tmux-resurrect fix")
        case "hook": String(localized: "Claude session hook")
        case "kero-conf": "~/.config/kero/tmux.conf"
        case "tmux-conf": "~/.tmux.conf"
        case "agent:save": String(localized: "Save every 15 minutes")
        case "agent:server": String(localized: "Start tmux at login")
        case "agents": String(localized: "Login agents")
        case "tpm": "tpm"
        case "linger": String(localized: "Keeps running after logout")
        case "os": String(localized: "System")
        case "server": String(localized: "tmux server")
        case "reload": String(localized: "Reload")
        case "backup": String(localized: "Backup")
        case "result": String(localized: "Result")
        default:
            key.hasPrefix("script:") ? String(key.dropFirst("script:".count)) : key
        }
    }

    static func stateText(_ state: String) -> String {
        switch state {
        case "ok": String(localized: "OK")
        case "missing": String(localized: "Missing")
        case "differs": String(localized: "Differs from Kero's copy")
        case "needed": String(localized: "Will be set up")
        case "pending": String(localized: "Waiting")
        case "other": String(localized: "Left as it is")
        case "unloaded": String(localized: "Installed, not loaded")
        case "disabled": String(localized: "Installed, not enabled")
        case "broken", "fails", "unknown", "error": String(localized: "Problem")
        case "running": String(localized: "Running")
        case "stopped": String(localized: "Not running")
        case "note": String(localized: "Note")
        case "skipped": String(localized: "Skipped")
        case "warning": String(localized: "Warning")
        case "done": String(localized: "Done")
        case "stopped_setup": String(localized: "Stopped")
        default: state.prefix(1).uppercased() + state.dropFirst()
        }
    }

    static func isProblem(_ state: String) -> Bool {
        ["broken", "fails", "unknown", "error", "warning"].contains(state)
    }
}

/// The "Set Up tmux" sheet for This Mac: what is in place, the three
/// settings, and one button. Nothing changes until the button is clicked.
@MainActor
final class TmuxSetupSheetController: NSObject {
    private let sheet: NSWindow
    private let statusGrid = NSGridView()
    private let prefixField = NSTextField()
    private let langField = NSTextField()
    private let remoteControlBox = NSButton(
        checkboxWithTitle: String(localized: "Reopen Claude with --remote-control after a restore"), target: nil, action: nil)
    private let startServerBox = NSButton(
        checkboxWithTitle: String(localized: "Start tmux now (restores the last save)"), target: nil, action: nil)
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let applyButton = NSButton()
    private var items: [TmuxSetup.Item] = []
    private var loaded: TmuxSetup.Settings?
    private var retainedSelf: TmuxSetupSheetController?
    private let target: TmuxSetup.Target
    private var settingsGrid: NSGridView?
    /// The label prefix and language only reach launchd agents (macOS).
    private var usesLaunchd = true

    init(target: TmuxSetup.Target = .local) {
        self.target = target
        sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 10), styleMask: [.titled],
                         backing: .buffered, defer: true)
        super.init()
        build()
    }

    func present(on window: NSWindow) {
        retainedSelf = self
        window.beginSheet(sheet) { [weak self] _ in self?.retainedSelf = nil }
        refresh()
    }

    private func build() {
        let heading = NSTextField(labelWithString: String(localized: "tmux on \(target.label)"))
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let intro = NSTextField(wrappingLabelWithString: String(
            localized: "Kero sets up tmux-resurrect and tmux-continuum so tmux sessions, and the Claude sessions in them, come back after a restart. It checks everything before changing anything, backs up each file it changes, and never restarts tmux."))
        intro.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        intro.textColor = .secondaryLabelColor

        statusGrid.rowSpacing = 4
        statusGrid.columnSpacing = 12

        for field in [prefixField, langField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 200).isActive = true
        }
        prefixField.placeholderString = "sh.kero"
        langField.placeholderString = "en_US.UTF-8"
        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        let settingsGrid = NSGridView(views: [
            [label(String(localized: "Agent name prefix:")), prefixField],
            [label(String(localized: "Language for tmux:")), langField],
            [NSGridCell.emptyContentView, remoteControlBox],
        ])
        settingsGrid.rowSpacing = 8
        settingsGrid.columnSpacing = 8
        settingsGrid.column(at: 0).xPlacement = .trailing
        self.settingsGrid = settingsGrid
        // Hidden until the check says which rows apply, so nothing flashes.
        settingsGrid.isHidden = true
        startServerBox.isHidden = true

        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.isHidden = true

        let closeButton = NSButton(title: String(localized: "Close"), target: self, action: #selector(closeClicked))
        closeButton.keyEquivalent = "\u{1b}"
        applyButton.title = String(localized: "Set Up")
        applyButton.bezelStyle = .push
        applyButton.target = self
        applyButton.action = #selector(applyClicked)
        applyButton.keyEquivalent = "\r"
        applyButton.isEnabled = false
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.addView(closeButton, in: .trailing)
        buttons.addView(applyButton, in: .trailing)

        let stack = NSStackView(views: [heading, intro, statusGrid, settingsGrid, startServerBox, summaryLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 520),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            intro.widthAnchor.constraint(equalToConstant: 480),
            summaryLabel.widthAnchor.constraint(equalToConstant: 480),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
        ])
        sheet.contentView = content
        showStatus([TmuxSetup.Item(key: "result", state: "pending", detail: String(localized: "Checking…"))])
    }

    private func refresh() {
        Task { [weak self] in
            guard let self else { return }
            let items = await TmuxSetup.run(["status"], on: self.target)
            self.loaded(items)
        }
    }

    private func loaded(_ items: [TmuxSetup.Item]) {
        self.items = items
        if let os = items.first(where: { $0.key == "os" })?.state { usesLaunchd = os == "Darwin" }
        settingsGrid?.row(at: 0).isHidden = !usesLaunchd
        settingsGrid?.row(at: 1).isHidden = !usesLaunchd
        showStatus(items)
        if let settings = TmuxSetup.settings(from: items) {
            loaded = settings
            prefixField.stringValue = settings.labelPrefix
            langField.stringValue = settings.lang
            remoteControlBox.state = settings.remoteControl ? .on : .off
        }
        let serverStopped = items.contains { $0.key == "server" && $0.state == "stopped" }
        // On Linux Kero only enables the units, so it never starts tmux.
        startServerBox.isHidden = !serverStopped || !usesLaunchd
        let unreachable = items.contains { $0.key == "result" && $0.state == "error" }
        settingsGrid?.isHidden = unreachable
        let needsWork = items.contains { ["missing", "differs", "needed", "unloaded", "disabled"].contains($0.state) }
        let blocked = items.contains { $0.key != "patch" && ["broken", "unknown"].contains($0.state) }
            || items.contains { $0.key == "tools" && $0.state == "missing" }
        applyButton.title = needsWork ? String(localized: "Set Up") : String(localized: "Apply Settings")
        applyButton.isEnabled = !blocked && !unreachable
        resize()
    }

    private func showStatus(_ items: [TmuxSetup.Item]) {
        // removeRow leaves its views behind, so drop them too.
        while statusGrid.numberOfRows > 0 {
            let row = statusGrid.row(at: 0)
            for index in 0..<row.numberOfCells { row.cell(at: index).contentView?.removeFromSuperview() }
            statusGrid.removeRow(at: 0)
        }
        for item in items where item.key != "backup" && item.key != "os" {
            let title = NSTextField(labelWithString: TmuxSetup.title(for: item.key))
            title.textColor = .secondaryLabelColor
            var text = item.key == "result" && item.state == "stopped"
                ? String(localized: "Stopped") : TmuxSetup.stateText(item.state)
            if item.key == "settings" {
                let found = TmuxSetup.settings(from: [item])
                let rc = found?.remoteControl == true ? "on" : "off"
                text = item.state == "ok"
                    ? String(localized: "Saved")
                    : usesLaunchd
                    ? String(localized: "Not saved yet. Found in your current setup: prefix \(found?.labelPrefix ?? "?"), language \(found?.lang ?? "?"), remote control \(rc). Set Up saves the values below.")
                    : String(localized: "Not saved yet. Found in your current setup: remote control \(rc). Set Up saves the value below.")
            } else if !item.detail.isEmpty {
                text += ": " + item.detail
            }
            let value = NSTextField(wrappingLabelWithString: text)
            value.isSelectable = true
            value.textColor = TmuxSetup.isProblem(item.state) ? .systemRed : .labelColor
            value.translatesAutoresizingMaskIntoConstraints = false
            value.widthAnchor.constraint(equalToConstant: 300).isActive = true
            statusGrid.addRow(with: [title, value])
        }
        statusGrid.column(at: 0).xPlacement = .trailing
        statusGrid.rowAlignment = .firstBaseline
    }

    private func resize() {
        sheet.setContentSize(sheet.contentView?.fittingSize ?? sheet.frame.size)
    }

    @objc private func closeClicked() {
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    @objc private func applyClicked() {
        let prefix = prefixField.stringValue.trimmingCharacters(in: .whitespaces)
        let lang = langField.stringValue.trimmingCharacters(in: .whitespaces)
        var arguments = ["apply", "--remote-control", remoteControlBox.state == .on ? "on" : "off"]
        if usesLaunchd { arguments += ["--label-prefix", prefix, "--lang", lang] }
        if loaded?.saved == true { arguments.append("--update-settings") }
        if !startServerBox.isHidden, startServerBox.state == .on { arguments.append("--allow-start-server") }
        applyButton.isEnabled = false
        summaryLabel.stringValue = String(localized: "Setting up…")
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.isHidden = false
        resize()
        // Kero's own tmux scan of this host would count as a second tmux
        // server to tmux-continuum during the reload and drop its save.
        let target = self.target
        if !target.isLocal { TmuxAgentScanner.pause(target.machineKey) }
        Task { [weak self] in
            let result = await TmuxSetup.run(arguments, on: target)
            // Ends the pause whether or not the sheet is still around.
            if !target.isLocal { TmuxAgentScanner.resume(target.machineKey) }
            guard let self else { return }
            let outcome = result.first { $0.key == "result" }
            let stopped = outcome?.state == "stopped" || outcome?.state == "error"
            let problems = result.filter { TmuxSetup.isProblem($0.state) && $0.key != "result" }
            let backups = result.filter { $0.key == "backup" }.map(\.detail)
            var lines: [String] = []
            if stopped {
                lines.append(outcome?.detail.isEmpty == false ? outcome!.detail : String(localized: "Stopped."))
            } else {
                lines.append(String(localized: "Done."))
            }
            lines += problems.map { "\(TmuxSetup.title(for: $0.key)): \($0.detail)" }
            if !backups.isEmpty {
                lines.append(String(localized: "Backups: \(backups.joined(separator: ", "))"))
            }
            self.summaryLabel.stringValue = lines.joined(separator: "\n")
            self.summaryLabel.textColor = stopped || !problems.isEmpty ? .systemRed : .secondaryLabelColor
            let refreshed = await TmuxSetup.run(["status"], on: self.target)
            self.loaded(refreshed)
        }
    }
}
