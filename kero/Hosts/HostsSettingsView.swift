//
//  HostsSettingsView.swift
//  kero
//

import AppKit
import Combine
import SwiftUI

/// The Hosts section of Settings: This Mac, every `~/.ssh/config` host, the
/// hosts added by hand, and any connected host that is saved nowhere.
///
/// AppKit-owned, mounted into the legacy SwiftUI Settings form through
/// ``HostsSettingsRow`` like Port Forwarding. Opening Settings never starts
/// an ssh connection: "Connected" comes only from connections Kero holds.
@MainActor
final class HostsSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    enum Row: Equatable {
        case local
        case config(alias: String, key: String)
        case manual(HostDefinition)
        /// Connected from a terminal or "Connect Once", saved nowhere yet.
        case unsaved(label: String, key: String, destination: String, port: Int)

        var label: String {
            switch self {
            case .local: String(localized: "This Mac")
            case .config(let alias, _): alias
            case .manual(let host): host.name
            case .unsaved(let label, _, _, _): label
            }
        }

        var key: String? {
            switch self {
            case .local: nil
            case .config(_, let key): key
            case .manual(let host): host.machineKey
            case .unsaved(_, let key, _, _): key
            }
        }
    }

    private enum Column {
        static let host = NSUserInterfaceItemIdentifier("host")
        static let status = NSUserInterfaceItemIdentifier("status")
    }

    static let minimumRows = 3
    static let maximumRows = 6
    private static let rowHeight: CGFloat = 40

    private let store = HostStore.shared
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let addRemoveControl = NSSegmentedControl()
    private let connectOnceButton = NSButton()
    private let testButton = NSButton()
    private let tmuxButton = NSButton()
    private let resultLabel = NSTextField(wrappingLabelWithString: "")
    private var note: NSTextField?
    private var tableHeight: NSLayoutConstraint?
    private var subscriptions: Set<AnyCancellable> = []
    private var refreshTimer: Timer?
    private(set) var rows: [Row] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildTable()
        buildControls()
        store.$contents
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reload() }
            .store(in: &subscriptions)
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard window != nil else { return }
        // Connections come and go in other windows; ~/.ssh/config can change
        // too. A slow tick is enough for a list nobody watches closely.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    // MARK: - Sizing

    static func visibleRows(for count: Int) -> Int {
        min(max(count, minimumRows), maximumRows)
    }

    private var scrollHeight: CGFloat {
        let rows = CGFloat(Self.visibleRows(for: rows.count))
        let header = tableView.headerView?.frame.height ?? 28
        return header + rows * (Self.rowHeight + tableView.intercellSpacing.height) + 12
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let measure = { (field: NSTextField?) -> CGFloat in
            guard let field, !field.isHidden, !field.stringValue.isEmpty else { return 0 }
            return ceil(field.cell?.cellSize(
                forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
        }
        let result = measure(resultLabel)
        return scrollHeight + 6 + addRemoveControl.intrinsicContentSize.height
            + (result > 0 ? 6 + result : 0) + 6 + measure(note)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight(forWidth: max(bounds.width, 400)))
    }

    // MARK: - Layout

    private func buildTable() {
        let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, CGFloat)] = [
            (Column.host, String(localized: "Host"), 300, 140, 10_000),
            (Column.status, String(localized: "Status"), 160, 90, 240),
        ]
        for (identifier, title, width, minimum, maximum) in columns {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            column.minWidth = minimum
            column.maxWidth = maximum
            column.resizingMask = identifier == Column.host
                ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            tableView.addTableColumn(column)
        }
        tableView.autosaveName = "KeroHostColumns.v1"
        tableView.autosaveTableColumns = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.rowHeight = Self.rowHeight
        tableView.style = .inset
        tableView.target = self
        tableView.doubleAction = #selector(editClickedRow)
        tableView.setAccessibilityLabel(String(localized: "Hosts"))
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
    }

    private func buildControls() {
        addRemoveControl.segmentCount = 2
        addRemoveControl.trackingMode = .momentary
        addRemoveControl.segmentStyle = .smallSquare
        addRemoveControl.setImage(
            NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add host")), forSegment: 0)
        addRemoveControl.setImage(
            NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Remove host")),
            forSegment: 1)
        addRemoveControl.setToolTip(String(localized: "Add a host by hand"), forSegment: 0)
        addRemoveControl.setToolTip(String(localized: "Remove the selected host"), forSegment: 1)
        addRemoveControl.target = self
        addRemoveControl.action = #selector(addRemoveClicked)

        connectOnceButton.title = String(localized: "Connect Once…")
        connectOnceButton.bezelStyle = .push
        connectOnceButton.controlSize = .small
        connectOnceButton.target = self
        connectOnceButton.action = #selector(connectOnceClicked)
        connectOnceButton.toolTip = String(localized: "Open a project on a host without saving it")

        testButton.title = String(localized: "Test Connection")
        testButton.bezelStyle = .push
        testButton.controlSize = .small
        testButton.target = self
        testButton.action = #selector(testClicked)

        tmuxButton.title = String(localized: "Set Up tmux…")
        tmuxButton.bezelStyle = .push
        tmuxButton.controlSize = .small
        tmuxButton.target = self
        tmuxButton.action = #selector(tmuxClicked)
        tmuxButton.toolTip = String(localized: "Bring tmux sessions back after a restart on the selected host")

        let buttons = NSStackView(views: [addRemoveControl, NSView(), tmuxButton, connectOnceButton, testButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        resultLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        resultLabel.isHidden = true
        resultLabel.translatesAutoresizingMaskIntoConstraints = false

        let note = NSTextField(
            wrappingLabelWithString: String(
                localized: "Hosts from ~/.ssh/config are listed as they are; Kero never edits that file. Hosts you add here use your ssh keys and agent; Kero never asks for or stores a password."
            ))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        self.note = note

        // A stack drops the result line, with its spacing, while it is hidden.
        let below = NSStackView(views: [buttons, resultLabel, note])
        below.orientation = .vertical
        below.alignment = .leading
        below.spacing = 6
        below.detachesHiddenViews = true
        below.translatesAutoresizingMaskIntoConstraints = false
        addSubview(below)

        let tableHeight = scrollView.heightAnchor.constraint(equalToConstant: scrollHeight)
        self.tableHeight = tableHeight
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableHeight,
            below.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 6),
            below.leadingAnchor.constraint(equalTo: leadingAnchor),
            below.trailingAnchor.constraint(equalTo: trailingAnchor),
            below.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: below.widthAnchor),
            resultLabel.widthAnchor.constraint(equalTo: below.widthAnchor),
            note.widthAnchor.constraint(equalTo: below.widthAnchor),
        ])
    }

    // MARK: - Data

    /// Connections Kero holds right now, keyed `user@host:port`.
    private var connectedKeys: Set<String> {
        var keys = Set<String>()
        for manager in TerminalManager.allWindows {
            for entry in manager.sidebarMachines where entry.connections.contains(where: { $0.state == .connected }) {
                if let key = entry.machine.key { keys.insert(key.lowercased()) }
            }
        }
        return keys
    }

    static func buildRows(
        config: [(alias: String, key: String)], manual: [HostDefinition],
        connected: [(label: String, key: String)]
    ) -> [Row] {
        var rows: [Row] = [.local]
        rows += config.map { Row.config(alias: $0.alias, key: $0.key) }
        rows += manual.filter { host in
            // Equal to a config host: that one is listed already.
            !config.contains { $0.key.caseInsensitiveCompare(host.machineKey) == .orderedSame }
        }.map(Row.manual)
        for machine in connected {
            let known = rows.contains { $0.key?.caseInsensitiveCompare(machine.key) == .orderedSame }
            guard !known else { continue }
            let parts = machine.key.split(separator: ":")
            let port = parts.last.flatMap { Int($0) } ?? 22
            let destination = parts.dropLast().joined(separator: ":")
            rows.append(.unsaved(label: machine.label, key: machine.key, destination: destination, port: port))
        }
        return rows
    }

    func reload() {
        var connected: [(label: String, key: String)] = []
        for manager in TerminalManager.allWindows {
            for entry in manager.sidebarMachines where !entry.machine.isLocal
                && entry.connections.contains(where: { $0.state == .connected }) {
                if let key = entry.machine.key, !connected.contains(where: { $0.key == key }) {
                    connected.append((entry.machine.label, key))
                }
            }
        }
        let newRows = Self.buildRows(
            config: SSHConfigAliases.shared.configuredHosts(), manual: store.hosts, connected: connected)
        let selectedKey = selectedRow.map { $0.label }
        if newRows != rows {
            rows = newRows
            tableView.reloadData()
            if let selectedKey, let index = rows.firstIndex(where: { $0.label == selectedKey }) {
                tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        } else {
            // Status words only.
            tableView.reloadData(
                forRowIndexes: IndexSet(integersIn: 0..<rows.count),
                columnIndexes: IndexSet(integer: 1))
        }
        updateButtons()
        if tableHeight?.constant != scrollHeight {
            tableHeight?.constant = scrollHeight
            invalidateIntrinsicContentSize()
        }
    }

    private var selectedRow: Row? { row(at: tableView.selectedRow) }

    private func row(at index: Int) -> Row? {
        rows.indices.contains(index) ? rows[index] : nil
    }

    private func updateButtons() {
        let row = selectedRow
        if case .manual = row {
            addRemoveControl.setEnabled(true, forSegment: 1)
        } else {
            addRemoveControl.setEnabled(false, forSegment: 1)
        }
        testButton.isEnabled = row != nil && row != .local
        tmuxButton.isEnabled = row != nil
    }

    private func subtitle(for row: Row) -> String {
        switch row {
        case .local: return NSUserName() + "@" + (Host.current().localizedName ?? "localhost")
        case .config: return String(localized: "from ~/.ssh/config")
        case .manual(let host):
            var text = host.port == 22 ? host.destination : "\(host.destination):\(host.port)"
            if let jump = host.jumpHost { text += String(localized: " via \(jump)") }
            return text
        case .unsaved(_, _, let destination, let port):
            return String(localized: "\(port == 22 ? destination : "\(destination):\(port)") (not saved)")
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard let tableColumn, let row = row(at: index) else { return nil }
        let identifier = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? TwoLineCellView)
            ?? TwoLineCellView(identifier: identifier)
        switch identifier {
        case Column.host:
            cell.title.stringValue = row.label
            cell.subtitle.stringValue = subtitle(for: row)
            cell.toolTip = "\(row.label)\n\(subtitle(for: row))"
        default:
            let connected = row.key.map { connectedKeys.contains($0.lowercased()) } ?? true
            cell.title.stringValue = row == .local ? "" : (connected ? String(localized: "Connected") : "")
            let folder = store.defaultFolder(for: row.label)
            cell.subtitle.stringValue = folder.map { String(localized: "Opens in \($0)") } ?? ""
            cell.toolTip = cell.subtitle.stringValue.isEmpty ? nil : cell.subtitle.stringValue
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtons()
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard tableView.frame.width > scrollView.contentView.bounds.width + 0.5 else { return }
        tableView.sizeToFit()
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let index = tableView.clickedRow
        guard let row = row(at: index) else { return }
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.tag = index
            return item
        }
        menu.addItem(item(String(localized: "Set Up tmux…"), #selector(tmuxClickedRow)))
        if row == .local { return }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "New Project"), #selector(newProjectFromMenu(_:))))
        menu.addItem(item(String(localized: "Test Connection"), #selector(testFromMenu(_:))))
        menu.addItem(.separator())
        if case .unsaved = row {
            menu.addItem(item(String(localized: "Save…"), #selector(editFromMenu(_:))))
        } else {
            menu.addItem(item(String(localized: "Edit…"), #selector(editFromMenu(_:))))
        }
        if case .manual = row {
            menu.addItem(item(String(localized: "Remove"), #selector(removeFromMenu(_:))))
        }
    }

    @objc private func newProjectFromMenu(_ sender: NSMenuItem) {
        guard let row = row(at: sender.tag), let machine = machine(for: row) else { return }
        TerminalManager.frontmost?.newProject(on: machine)
    }

    @objc private func testFromMenu(_ sender: NSMenuItem) {
        guard let row = row(at: sender.tag) else { return }
        test(row)
    }

    @objc private func editFromMenu(_ sender: NSMenuItem) {
        guard let row = row(at: sender.tag) else { return }
        edit(row)
    }

    @objc private func removeFromMenu(_ sender: NSMenuItem) {
        guard case .manual(let host) = row(at: sender.tag) else { return }
        store.remove(id: host.id)
    }

    // MARK: - Actions

    @objc private func addRemoveClicked() {
        if addRemoveControl.selectedSegment == 0 {
            presentEditor(.newHost)
        } else if case .manual(let host) = selectedRow {
            store.remove(id: host.id)
        }
    }

    @objc private func editClickedRow() {
        guard let row = row(at: tableView.clickedRow) else { return }
        edit(row)
    }

    @objc private func testClicked() {
        guard let row = selectedRow else { return }
        test(row)
    }

    @objc private func tmuxClicked() {
        guard let row = selectedRow else { return }
        presentTmux(row)
    }

    @objc private func tmuxClickedRow(_ sender: NSMenuItem) {
        guard let row = row(at: sender.tag) else { return }
        presentTmux(row)
    }

    func presentTmux(_ row: Row) {
        guard let window, let target = tmuxTarget(for: row) else { return }
        TmuxSetupSheetController(target: target).present(on: window)
    }

    func tmuxTarget(for row: Row) -> TmuxSetup.Target? {
        if row == .local { return .local }
        guard let machine = machine(for: row) else { return nil }
        guard let arguments = machine.sshArguments else {
            showResult(
                String(localized: "\(row.label): its jump hosts go round in a loop or go deeper than three. Edit the host to fix them."),
                isProblem: true)
            return nil
        }
        return TmuxSetup.Target(label: row.label, machineKey: machine.key, sshArguments: arguments)
    }

    @objc private func connectOnceClicked() {
        presentEditor(.connectOnce)
    }

    private func edit(_ row: Row) {
        switch row {
        case .local: presentTmux(.local)
        case .config(let alias, _): presentEditor(.config(alias: alias))
        case .manual(let host): presentEditor(.existing(host))
        case .unsaved(_, _, let destination, let port): presentEditor(.save(destination: destination, port: port))
        }
    }

    private func presentEditor(_ mode: HostEditorController.Mode) {
        guard let window else { return }
        let editor = HostEditorController(mode: mode)
        editor.onConnectOnce = { machine in
            TerminalManager.frontmost?.newProject(on: machine)
        }
        editor.present(on: window)
    }

    func machine(for row: Row) -> SidebarMachine? {
        switch row {
        case .local: return .local
        case .config(let alias, _):
            return SSHConfigAliases.shared.configuredMachines().first { $0.label == alias }
        case .manual(let host): return SidebarMachine(host: host)
        case .unsaved(_, _, let destination, let port): return .temporary(destination: destination, port: port)
        }
    }

    private func test(_ row: Row) {
        guard let machine = machine(for: row) else { return }
        guard let arguments = machine.sshArguments else {
            return showResult(
                String(localized: "\(row.label): its jump hosts go round in a loop or go deeper than three. Edit the host to fix them."),
                isProblem: true)
        }
        showResult(String(localized: "Testing \(row.label)…"), isProblem: false)
        Task { [weak self] in
            let outcome = await HostConnectionTest.run(arguments: arguments, label: row.label)
            self?.showResult(outcome.message, isProblem: !outcome.succeeded)
        }
    }

    private func showResult(_ text: String, isProblem: Bool) {
        resultLabel.stringValue = text
        resultLabel.textColor = isProblem ? .systemRed : .secondaryLabelColor
        resultLabel.isHidden = text.isEmpty
        invalidateIntrinsicContentSize()
        NSAccessibility.post(element: resultLabel, notification: .valueChanged)
    }
}

// MARK: - ssh checks

/// One-off ssh runs for the Hosts page. Never through a shared control
/// socket, so a test proves the host can be reached on its own.
enum HostConnectionTest {
    static let baseOptions = [
        "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
        "-o", "ControlMaster=no", "-o", "ControlPath=none",
    ]

    /// `-- <destination>` keeps a host that starts with "-" from being read
    /// as an option, as port forwards do.
    static func command(_ arguments: [String], remote: String) -> [String] {
        guard let destination = arguments.last else { return [] }
        return baseOptions + arguments.dropLast() + ["--", destination, remote]
    }

    static func run(arguments: [String], label: String) async -> (succeeded: Bool, message: String) {
        let result = await RemoteConnection.runSSH(
            arguments: command(arguments, remote: "true"), stdin: nil, timeout: 10)
        let stderr = RemoteConnection.text(result.stderr)
        return (result.status == 0, message(status: result.status, stderr: stderr, label: label))
    }

    static func message(status: Int32, stderr: String, label: String) -> String {
        if status == 0 { return String(localized: "\(label): connected.") }
        if stderr.contains("Host key verification failed") || stderr.contains("No ED25519 host key is known")
            || stderr.contains("host key is known") {
            return String(localized: "\(label): ssh doesn't know this host's key yet. Connect once in a terminal (ssh) to check and accept it.")
        }
        if stderr.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return String(localized: "\(label): the host's key has changed since you last connected. Check it in a terminal before connecting.")
        }
        if stderr.contains("Permission denied") {
            return String(localized: "\(label): ssh couldn't log in with your keys. Kero never asks for a password.")
        }
        let last = stderr.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detail = last.isEmpty ? String(localized: "couldn't connect (ssh exited with \(status)).") : last
        return label.isEmpty ? detail : "\(label): \(detail)"
    }

    enum Linger: Equatable {
        case on, off(user: String), notApplicable, unknown(String)
    }

    /// Whether tmux keeps running after logout: systemd's linger on Linux;
    /// macOS has no such setting. Uses a connection Kero already holds when
    /// there is one.
    @MainActor
    static func linger(arguments: [String], key: String?) async -> Linger {
        let remote = "uname -s; id -un; loginctl show-user \"$(id -un)\" -p Linger 2>/dev/null"
        let output: String
        if let key, let connection = connection(for: key),
           let result = try? await connection.run([remote], timeout: 8) {
            output = RemoteConnection.text(result.stdout)
        } else {
            let result = await RemoteConnection.runSSH(
                arguments: command(arguments, remote: remote), stdin: nil, timeout: 10)
            guard result.status == 0 || !result.stdout.isEmpty else {
                return .unknown(message(status: result.status, stderr: RemoteConnection.text(result.stderr), label: ""))
            }
            output = RemoteConnection.text(result.stdout)
        }
        return parseLinger(output)
    }

    static func parseLinger(_ output: String) -> Linger {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let system = lines.first else { return .unknown(String(localized: "No answer.")) }
        if system == "Darwin" { return .notApplicable }
        let user = lines.count > 1 ? lines[1] : "$USER"
        if lines.contains("Linger=yes") { return .on }
        if lines.contains("Linger=no") { return .off(user: user) }
        return .unknown(String(localized: "This host has no systemd login manager."))
    }

    @MainActor
    private static func connection(for key: String) -> RemoteConnection? {
        for manager in TerminalManager.allWindows {
            for entry in manager.sidebarMachines where entry.machine.key?.caseInsensitiveCompare(key) == .orderedSame {
                if let live = entry.connections.first(where: { $0.state == .connected }) { return live }
            }
        }
        return nil
    }
}

// MARK: - Editor sheet

@MainActor
private final class HostEditorController: NSObject {
    enum Mode {
        case newHost
        case existing(HostDefinition)
        /// A connected host saved nowhere: saving makes it a hand-added host.
        case save(destination: String, port: Int)
        /// A `~/.ssh/config` host: only its default folder is Kero's.
        case config(alias: String)
        case connectOnce
    }

    var onConnectOnce: ((SidebarMachine) -> Void)?

    private let mode: Mode
    private let sheet: NSWindow
    private let nameField = NSTextField()
    private let destinationField = NSTextField()
    private let portField = NSTextField()
    private let jumpField = NSTextField()
    private let folderField = NSTextField()
    private let lingerLabel = NSTextField(wrappingLabelWithString: "")
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private var saveButton: NSButton?
    private var retainedSelf: HostEditorController?

    init(mode: Mode) {
        self.mode = mode
        sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 10),
            styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
    }

    func present(on window: NSWindow) {
        retainedSelf = self
        window.beginSheet(sheet) { [weak self] _ in self?.retainedSelf = nil }
        switch mode {
        case .config: sheet.makeFirstResponder(folderField)
        case .existing: sheet.makeFirstResponder(nameField)
        default: sheet.makeFirstResponder(destinationField)
        }
        checkLinger()
    }

    private var isConfig: Bool { if case .config = mode { true } else { false } }
    private var isConnectOnce: Bool { if case .connectOnce = mode { true } else { false } }

    private func build() {
        var host: HostDefinition?
        switch mode {
        case .existing(let existing): host = existing
        case .save(let destination, let port): host = HostDefinition(name: "", destination: destination, port: port)
        default: break
        }
        nameField.stringValue = host?.name ?? ""
        nameField.placeholderString = String(localized: "air")
        destinationField.stringValue = host?.destination ?? ""
        destinationField.placeholderString = String(localized: "user@host")
        portField.stringValue = String(host?.port ?? 22)
        jumpField.stringValue = host?.jumpHost ?? ""
        jumpField.placeholderString = String(localized: "Optional: oracle or user@host")
        folderField.placeholderString = String(localized: "Optional: ~/projects")

        if case .config(let alias) = mode {
            nameField.stringValue = alias
            destinationField.stringValue = String(localized: "from ~/.ssh/config")
            // Read-only here: shown as plain text, not as fields to edit.
            for field in [nameField, destinationField] {
                field.isEditable = false
                field.isBordered = false
                field.drawsBackground = false
            }
            destinationField.textColor = .secondaryLabelColor
            folderField.stringValue = HostStore.shared.defaultFolder(for: alias) ?? ""
        } else if let host {
            folderField.stringValue = HostStore.shared.defaultFolder(for: host.name) ?? ""
        }

        for field in [nameField, destinationField, portField, jumpField, folderField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: field === portField ? 70 : 260).isActive = true
        }
        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        let folderNote = NSTextField(wrappingLabelWithString: String(
            localized: "A new project opened from + on a Linux host runs cd into this folder once the shell is ready. Not yet on macOS hosts."))
        folderNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        folderNote.textColor = .secondaryLabelColor
        folderNote.translatesAutoresizingMaskIntoConstraints = false
        folderNote.widthAnchor.constraint(equalToConstant: 260).isActive = true

        var gridRows: [[NSView]] = []
        if !isConnectOnce { gridRows.append([label(String(localized: "Name:")), nameField]) }
        gridRows.append([label(String(localized: "Address:")), destinationField])
        if !isConfig {
            gridRows.append([label(String(localized: "Port:")), portField])
            if !isConnectOnce { gridRows.append([label(String(localized: "Jump host:")), jumpField]) }
        }
        if !isConnectOnce {
            gridRows.append([label(String(localized: "Default folder:")), folderField])
            gridRows.append([NSGridCell.emptyContentView, folderNote])
        }
        let hasLinger: Bool
        switch mode {
        case .existing, .config, .save: hasLinger = true
        default: hasLinger = false
        }
        if hasLinger {
            lingerLabel.stringValue = String(localized: "Checking…")
            lingerLabel.translatesAutoresizingMaskIntoConstraints = false
            lingerLabel.widthAnchor.constraint(equalToConstant: 260).isActive = true
            lingerLabel.isSelectable = true
            gridRows.append([label(String(localized: "Stays after logout:")), lingerLabel])
        }
        let grid = NSGridView(views: gridRows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline

        problemLabel.textColor = .systemRed
        problemLabel.isHidden = true
        problemLabel.translatesAutoresizingMaskIntoConstraints = false

        let title: String
        switch mode {
        case .newHost: title = String(localized: "Add Host")
        case .existing: title = String(localized: "Edit Host")
        case .save: title = String(localized: "Save Host")
        case .config: title = String(localized: "Host from ~/.ssh/config")
        case .connectOnce: title = String(localized: "Connect Once")
        }
        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(
            title: isConnectOnce ? String(localized: "Connect") : String(localized: "Save"),
            target: self, action: #selector(saveClicked))
        saveButton.keyEquivalent = "\r"
        self.saveButton = saveButton
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.addView(cancelButton, in: .trailing)
        buttons.addView(saveButton, in: .trailing)

        let stack = NSStackView(views: [heading, grid, problemLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 460),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            problemLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
        ])
        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
    }

    /// Checked only when this sheet opens, never in the background.
    private func checkLinger() {
        let machine: SidebarMachine?
        switch mode {
        case .existing(let host): machine = SidebarMachine(host: host)
        case .config(let alias): machine = SSHConfigAliases.shared.configuredMachines().first { $0.label == alias }
        case .save(let destination, let port): machine = .temporary(destination: destination, port: port)
        default: machine = nil
        }
        guard let machine, let arguments = machine.sshArguments else { return }
        Task { [weak self] in
            let linger = await HostConnectionTest.linger(arguments: arguments, key: machine.key)
            guard let self else { return }
            switch linger {
            case .on:
                self.lingerLabel.stringValue = String(localized: "Yes: tmux keeps running after you log out.")
            case .off(let user):
                self.lingerLabel.stringValue = String(
                    localized: "No: tmux stops when you log out. To keep it, run in a terminal on that host:\nsudo loginctl enable-linger \(user)")
            case .notApplicable:
                self.lingerLabel.stringValue = String(localized: "Not applicable on macOS.")
            case .unknown(let reason):
                self.lingerLabel.stringValue = String(localized: "Couldn't check. \(reason)")
            }
            self.sheet.setContentSize(self.sheet.contentView?.fittingSize ?? self.sheet.frame.size)
        }
    }

    @objc private func cancelClicked() {
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    @objc private func saveClicked() {
        func trimmed(_ field: NSTextField) -> String {
            field.stringValue.trimmingCharacters(in: .whitespaces)
        }
        let folder = trimmed(folderField)
        if case .config(let alias) = mode {
            HostStore.shared.setDefaultFolder(folder, for: alias)
            return sheet.sheetParent?.endSheet(sheet, returnCode: .OK) ?? ()
        }
        guard let port = Int(trimmed(portField)), HostDefinition.portRange.contains(port) else {
            return show(String(localized: "Enter a port from 1 to 65535."))
        }
        let destination = trimmed(destinationField)
        if isConnectOnce {
            if destination.isEmpty { return show(String(localized: "Enter the address, such as user@host.")) }
            if destination.hasPrefix("-") { return show(String(localized: "The address can't start with \"-\".")) }
            if destination.contains(where: \.isWhitespace) {
                return show(String(localized: "The address can't contain spaces."))
            }
            onConnectOnce?(.temporary(destination: destination, port: port))
            return sheet.sheetParent?.endSheet(sheet, returnCode: .OK) ?? ()
        }
        var host: HostDefinition
        if case .existing(let existing) = mode { host = existing } else {
            host = HostDefinition(name: "", destination: "")
        }
        let destinationChanged = host.destination != destination || host.port != port
        host.name = trimmed(nameField)
        host.destination = destination
        host.port = port
        let jump = trimmed(jumpField)
        host.jumpHost = jump.isEmpty ? nil : jump
        if destinationChanged { host.identity = nil }
        let replacing: UUID? = if case .existing(let existing) = mode { existing.id } else { nil }
        if let problem = HostStore.shared.validationProblem(host, replacing: replacing) {
            return show(problem)
        }
        let finalHost = host
        // `ssh -G` can take a few seconds; a second Save meanwhile would add the host twice.
        saveButton?.isEnabled = false
        Task { @MainActor [weak self] in
            var saved = finalHost
            if saved.identity == nil {
                saved.identity = await HostStore.resolveIdentity(destination: saved.destination, port: saved.port)
            }
            guard let self else { return }
            // Again with the identity ssh resolved: two typed addresses can be one machine.
            if let problem = HostStore.shared.validationProblem(saved, replacing: replacing) {
                return self.show(problem)
            }
            if let alias = HostStore.shared.configAlias(sameAs: saved) {
                return self.show(String(
                    localized: "This is the same host as \"\(alias)\" in ~/.ssh/config. Use that host, or set its default folder there."))
            }
            HostStore.shared.save(saved, folder: folder)
            self.sheet.sheetParent?.endSheet(self.sheet, returnCode: .OK)
        }
    }

    private func show(_ problem: String) {
        saveButton?.isEnabled = true
        problemLabel.stringValue = problem
        problemLabel.isHidden = false
        sheet.setContentSize(sheet.contentView?.fittingSize ?? sheet.frame.size)
        NSAccessibility.post(element: problemLabel, notification: .announcementRequested)
    }
}

struct HostsSettingsRow: NSViewRepresentable {
    func makeNSView(context: Context) -> HostsSettingsView {
        HostsSettingsView(frame: .zero)
    }

    func updateNSView(_ view: HostsSettingsView, context: Context) {}

    /// The table grows with its rows and the note wraps with the width.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HostsSettingsView, context: Context) -> CGSize? {
        let width = proposal.width ?? 520
        return CGSize(width: width, height: nsView.preferredHeight(forWidth: width))
    }
}

#if DEBUG
extension HostsSettingsView {
    /// Opens an editor sheet the way + or a double-click does.
    func debugPresent(_ mode: String) {
        switch mode {
        case "connect": presentEditor(.connectOnce)
        case "config": presentEditor(.config(alias: rows.compactMap { if case .config(let a, _) = $0 { a } else { nil } }.first ?? ""))
        case "edit": if let host = store.hosts.first { presentEditor(.existing(host)) }
        default: presentEditor(.newHost)
        }
    }

    func debugLayout() -> [String: Any] {
        [
            "rows": rows.map { "\($0.label)|\($0.key ?? "-")" },
            "view_height": frame.height, "preferred": preferredHeight(forWidth: frame.width),
            "scroll_height": scrollView.frame.height,
            "table_width": tableView.frame.width, "clip_width": scrollView.contentView.bounds.width,
        ]
    }

    static func debugFind(in view: NSView?) -> HostsSettingsView? {
        guard let view else { return nil }
        if let match = view as? HostsSettingsView { return match }
        for child in view.subviews {
            if let match = debugFind(in: child) { return match }
        }
        return nil
    }
}
#endif
