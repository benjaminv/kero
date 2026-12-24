//
//  TunnelSettingsView.swift
//  kero
//

import AppKit
import Combine
import SwiftUI

/// The Port Forwarding section of Settings: saved forwards with a switch,
/// the name over its route (listener → target) and a live status in words.
///
/// Three columns and two-line rows: the Settings pane is 600 pt wide and
/// not resizable, and a column per fact truncated every cell at that width.
///
/// AppKit-owned, mounted into the legacy SwiftUI Settings form through
/// ``TunnelSettingsRow`` like the terminal cursor rows.
@MainActor
final class TunnelSettingsView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private enum Column {
        static let enabled = NSUserInterfaceItemIdentifier("enabled")
        static let route = NSUserInterfaceItemIdentifier("route")
        static let status = NSUserInterfaceItemIdentifier("status")
    }

    private let manager = TunnelManager.shared
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let addRemoveControl = NSSegmentedControl()
    private var note: NSTextField?
    private var tableHeight: NSLayoutConstraint?
    private let emptyLabel = NSTextField(
        labelWithString: String(localized: "No saved forwards. Click + to add one.")
    )
    private var subscriptions: Set<AnyCancellable> = []
    /// Ticks once a second while any row counts down to a retry, so
    /// "retrying in 12 s" stays true without redrawing an idle table.
    private var countdownTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        buildTable()
        buildControls()

        manager.$tunnels
            .combineLatest(manager.$states)
            .receive(on: RunLoop.main)
            .sink { [weak self] _, _ in self?.reload() }
            .store(in: &subscriptions)
        reload()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The table shows at least `minimumRows` and grows to `maximumRows`
    /// before it scrolls, so a few forwards never sit in a two-row slot.
    static let minimumRows = 3
    static let maximumRows = 6
    private static let rowHeight: CGFloat = 40

    static func visibleRows(for count: Int) -> Int {
        min(max(count, minimumRows), maximumRows)
    }

    private var scrollHeight: CGFloat {
        let rows = CGFloat(Self.visibleRows(for: manager.tunnels.count))
        let header = tableView.headerView?.frame.height ?? 28
        // The inset style pads above and below the rows; the bezel adds 2.
        return header + rows * (Self.rowHeight + tableView.intercellSpacing.height) + 12
    }

    /// Height for a given width: the note wraps, so it depends on it.
    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let noteHeight = note.map { field in
            field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0
        } ?? 0
        return scrollHeight + 6 + addRemoveControl.intrinsicContentSize.height + 6 + ceil(noteHeight)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight(forWidth: max(bounds.width, 400)))
    }

    // MARK: - Layout

    private func buildTable() {
        // The route column takes the width the pane leaves. Forward and
        // Status can be dragged wider or narrower; their minimums plus
        // Status's maximum stay well under what the 600 pt pane offers, so
        // a dragged width can never push Status out of the clip view.
        let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, CGFloat)] = [
            (Column.enabled, "", 24, 24, 24),
            (Column.route, String(localized: "Forward"), 200, 120, 10_000),
            (Column.status, String(localized: "Status"), 96, 70, 180),
        ]
        for (identifier, title, width, minimum, maximum) in columns {
            let column = NSTableColumn(identifier: identifier)
            column.title = title
            column.width = width
            column.minWidth = minimum
            column.maxWidth = maximum
            column.resizingMask = switch identifier {
            case Column.route: [.autoresizingMask, .userResizingMask]
            case Column.status: .userResizingMask
            default: []
            }
            tableView.addTableColumn(column)
        }
        // Bump the version when the columns change, so an old saved width
        // never lands on a different column.
        tableView.autosaveName = "KeroTunnelColumns.v1"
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
        tableView.setAccessibilityLabel(String(localized: "Saved port forwards"))

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)
    }

    private func buildControls() {
        addRemoveControl.segmentCount = 2
        addRemoveControl.trackingMode = .momentary
        addRemoveControl.segmentStyle = .smallSquare
        addRemoveControl.setImage(
            NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "Add forward")),
            forSegment: 0)
        addRemoveControl.setImage(
            NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Remove forward")),
            forSegment: 1)
        addRemoveControl.setToolTip(String(localized: "Add forward"), forSegment: 0)
        addRemoveControl.setToolTip(String(localized: "Remove selected forward"), forSegment: 1)
        addRemoveControl.target = self
        addRemoveControl.action = #selector(addRemoveClicked)
        addRemoveControl.translatesAutoresizingMaskIntoConstraints = false
        addSubview(addRemoveControl)

        let note = NSTextField(
            wrappingLabelWithString: String(
                localized: "Forwards stay open while Kero is running, even with no terminal connected. They use your ssh keys and ~/.ssh/config; Kero never asks for a password."
            ))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        addSubview(note)
        self.note = note
        let tableHeight = scrollView.heightAnchor.constraint(equalToConstant: scrollHeight)
        self.tableHeight = tableHeight

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableHeight,

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),

            addRemoveControl.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 6),
            addRemoveControl.leadingAnchor.constraint(equalTo: leadingAnchor),

            note.topAnchor.constraint(equalTo: addRemoveControl.bottomAnchor, constant: 6),
            note.leadingAnchor.constraint(equalTo: leadingAnchor),
            note.trailingAnchor.constraint(equalTo: trailingAnchor),
            note.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
    }

    /// A dragged column never makes the table wider than its clip view,
    /// which would cut Status off or scroll the table sideways.
    func tableViewColumnDidResize(_ notification: Notification) {
        guard tableView.frame.width > scrollView.contentView.bounds.width + 0.5 else { return }
        tableView.sizeToFit()
    }

    // MARK: - Data

    private func reload() {
        let selectedID = selectedTunnel?.id
        tableView.reloadData()
        if let selectedID, let row = manager.tunnels.firstIndex(where: { $0.id == selectedID }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        emptyLabel.isHidden = !manager.tunnels.isEmpty
        if tableHeight?.constant != scrollHeight {
            tableHeight?.constant = scrollHeight
            invalidateIntrinsicContentSize()
        }
        addRemoveControl.setEnabled(selectedTunnel != nil, forSegment: 1)
        updateCountdownTimer()
    }

    private var selectedTunnel: TunnelDefinition? {
        tunnel(at: tableView.selectedRow)
    }

    private func tunnel(at row: Int) -> TunnelDefinition? {
        manager.tunnels.indices.contains(row) ? manager.tunnels[row] : nil
    }

    private func updateCountdownTimer() {
        let counting = manager.states.values.contains {
            if case .failed(_, let retryAt?) = $0 { return retryAt > Date() }
            return false
        }
        if counting, countdownTimer == nil {
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshStatusColumn() }
            }
        } else if !counting {
            countdownTimer?.invalidate()
            countdownTimer = nil
        }
    }

    private func refreshStatusColumn() {
        let column = tableView.column(withIdentifier: Column.status)
        guard column >= 0, tableView.numberOfRows > 0 else { return }
        tableView.reloadData(
            forRowIndexes: IndexSet(integersIn: 0..<tableView.numberOfRows),
            columnIndexes: IndexSet(integer: column))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            countdownTimer?.invalidate()
            countdownTimer = nil
        } else {
            updateCountdownTimer()
        }
    }

    /// The status in words, never by color alone: one word on the first
    /// line, the retry countdown under it, and ssh's reason as the tooltip
    /// and accessibility value, since a 96 pt column can't hold it.
    private func statusText(for tunnel: TunnelDefinition) -> (text: String, detail: String?, reason: String?) {
        guard tunnel.isEnabled else { return (String(localized: "Off"), nil, nil) }
        switch manager.state(for: tunnel.id) {
        case .stopped:
            return (String(localized: "Stopped"), nil, nil)
        case .connecting:
            return (String(localized: "Connecting…"), nil, nil)
        case .up:
            return (String(localized: "Connected"), nil, nil)
        case .failed(let message, let retryAt):
            guard let retryAt else { return (String(localized: "Failed"), nil, message) }
            let seconds = max(0, Int(retryAt.timeIntervalSinceNow.rounded(.up)))
            return (String(localized: "Failed"), String(localized: "retrying in \(String(seconds)) s"), message)
        }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        manager.tunnels.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let tunnel = tunnel(at: row) else { return nil }

        if tableColumn.identifier == Column.enabled {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(enabledToggled(_:)))
            checkbox.state = tunnel.isEnabled ? .on : .off
            checkbox.tag = row
            checkbox.setAccessibilityLabel(String(localized: "Keep \(tunnel.name) open"))
            return checkbox
        }

        let identifier = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? TwoLineCellView)
            ?? TwoLineCellView(identifier: identifier)
        switch identifier {
        case Column.route:
            let route = tunnel.routeDescription
            cell.title.stringValue = tunnel.name
            cell.subtitle.stringValue = route
            // The full text for a route too long for the column.
            cell.toolTip = "\(tunnel.name)\n\(route)"
            cell.title.setAccessibilityValue("\(tunnel.name), \(route)")
        default:
            let status = statusText(for: tunnel)
            cell.title.stringValue = status.text
            cell.subtitle.stringValue = status.detail ?? ""
            cell.toolTip = status.reason
            cell.title.setAccessibilityValue(
                [status.text, status.detail, status.reason].compactMap { $0 }.joined(separator: ", "))
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        addRemoveControl.setEnabled(selectedTunnel != nil, forSegment: 1)
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let tunnel = tunnel(at: tableView.clickedRow) else { return }
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = tunnel.id
            return item
        }
        // The address is loopback on whichever machine listens: pasted into
        // a local app for a local forward, into a remote shell for a remote one.
        let copyTitle =
            switch tunnel.direction {
            case .local: String(localized: "Copy Local Address")
            case .remote: String(localized: "Copy Remote Address")
            }
        menu.addItem(item(copyTitle, #selector(copyListenAddress(_:))))
        if tunnel.isEnabled {
            menu.addItem(item(String(localized: "Reconnect"), #selector(restartTunnel(_:))))
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Edit…"), #selector(editTunnel(_:))))
        menu.addItem(item(String(localized: "Delete"), #selector(deleteTunnel(_:))))
    }

    // MARK: - Actions

    @objc private func enabledToggled(_ sender: NSButton) {
        guard let tunnel = tunnel(at: sender.tag) else { return }
        let enable = sender.state == .on
        if enable, let other = manager.conflict(with: tunnel) {
            sender.state = .off
            showAlert(
                TunnelSettingsView.conflictMessage(for: tunnel, with: other),
                detail: String(localized: "Turn that forward off or give this one a different port."))
            return
        }
        manager.setEnabled(enable, id: tunnel.id)
    }

    @objc private func addRemoveClicked() {
        if addRemoveControl.selectedSegment == 0 {
            presentEditor(for: nil)
        } else if let tunnel = selectedTunnel {
            manager.remove(id: tunnel.id)
        }
    }

    @objc private func editClickedRow() {
        guard let tunnel = tunnel(at: tableView.clickedRow) else { return }
        presentEditor(for: tunnel)
    }

    @objc private func copyListenAddress(_ sender: NSMenuItem) {
        guard let tunnel = tunnel(withID: sender.representedObject) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(tunnel.listenAddress, forType: .string)
    }

    @objc private func restartTunnel(_ sender: NSMenuItem) {
        guard let tunnel = tunnel(withID: sender.representedObject) else { return }
        manager.restart(id: tunnel.id)
    }

    @objc private func editTunnel(_ sender: NSMenuItem) {
        guard let tunnel = tunnel(withID: sender.representedObject) else { return }
        presentEditor(for: tunnel)
    }

    @objc private func deleteTunnel(_ sender: NSMenuItem) {
        guard let tunnel = tunnel(withID: sender.representedObject) else { return }
        manager.remove(id: tunnel.id)
    }

    private func tunnel(withID object: Any?) -> TunnelDefinition? {
        guard let id = object as? UUID else { return nil }
        return manager.tunnels.first { $0.id == id }
    }

    private func presentEditor(for existing: TunnelDefinition?) {
        guard let window else { return }
        let editor = TunnelEditorController(existing: existing)
        editor.onSave = { [weak self] tunnel in
            guard let self else { return }
            if existing == nil {
                self.manager.add(tunnel)
            } else {
                self.manager.update(tunnel)
            }
        }
        editor.present(on: window)
    }

    /// Why `tunnel` can't be switched on beside `other`, naming the machine
    /// that would have to listen twice.
    static func conflictMessage(for tunnel: TunnelDefinition, with other: TunnelDefinition) -> String {
        switch tunnel.direction {
        case .local:
            String(localized: "Local port \(String(tunnel.localPort)) is already used by “\(other.name)”.")
        case .remote:
            String(
                localized: "Port \(String(tunnel.remotePort)) on \(tunnel.host) is already used by “\(other.name)”.")
        }
    }

    private func showAlert(_ message: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

// MARK: - Two-line cell

/// A name over a secondary line, for a row that carries two facts in one
/// column. `title` doubles as the cell's `textField` so the table treats it
/// as the row's text.
@MainActor
private final class TwoLineCellView: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        subtitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        subtitle.textColor = .secondaryLabelColor
        for field in [title, subtitle] {
            field.lineBreakMode = .byTruncatingMiddle
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
        }
        textField = title
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Editor sheet

/// The add/edit sheet: name, direction, host, the port to listen on, what
/// it reaches, and whether to open it now. The direction picker relabels
/// the port rows and swaps which host row is shown, so the sheet always
/// reads as one listener and one target. Validation runs on Save and keeps
/// the sheet open with the reason shown under the fields.
@MainActor
private final class TunnelEditorController: NSObject, NSTextFieldDelegate {
    var onSave: ((TunnelDefinition) -> Void)?

    private let existing: TunnelDefinition?
    private let sheet: NSWindow
    private let nameField = NSTextField()
    private let directionPopUp = NSPopUpButton()
    private let hostField = NSTextField()
    private let remoteHostField = NSTextField()
    private let remotePortField = NSTextField()
    private let localHostField = NSTextField()
    private let localPortField = NSTextField()
    private let remoteHostLabel = NSTextField(labelWithString: "")
    private let remotePortLabel = NSTextField(labelWithString: "")
    private let localHostLabel = NSTextField(labelWithString: "")
    private let localPortLabel = NSTextField(labelWithString: "")
    private var remoteHostRow: NSGridRow?
    private var localHostRow: NSGridRow?
    private let enabledCheckbox = NSButton(
        checkboxWithTitle: String(localized: "Keep this forward open"), target: nil, action: nil)
    /// Only a remote forward exposes something on this Mac, so only that
    /// direction says what it is exposing and to whom.
    private let exposureNote = NSTextField(
        wrappingLabelWithString: String(
            localized:
                "Anything that can reach that port on the remote machine reaches this Mac through it. To reach this Mac's own ssh, turn on Remote Login in System Settings → General → Sharing."
        ))
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    /// Until the user types a local port, it follows the remote one, since
    /// the same number is what pages that hardcode their own port need.
    private var localPortEdited = false
    /// Keeps the controller alive while its sheet is up.
    private var retainedSelf: TunnelEditorController?

    private var direction: TunnelDirection {
        TunnelDirection.allCases[max(0, directionPopUp.indexOfSelectedItem)]
    }

    init(existing: TunnelDefinition?) {
        self.existing = existing
        sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 10),
            styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
    }

    func present(on window: NSWindow) {
        retainedSelf = self
        window.beginSheet(sheet) { [weak self] _ in
            self?.retainedSelf = nil
        }
        sheet.makeFirstResponder(existing == nil ? hostField : nameField)
    }

    private func build() {
        let tunnel = existing
        nameField.stringValue = tunnel?.name ?? ""
        nameField.placeholderString = String(localized: "A1 desktop")
        // In the order of TunnelDirection.allCases, which `direction` relies on.
        directionPopUp.addItems(withTitles: [
            String(localized: "Reach a remote port from this Mac"),
            String(localized: "Let the remote machine reach this Mac"),
        ])
        directionPopUp.selectItem(
            at: TunnelDirection.allCases.firstIndex(of: tunnel?.direction ?? .local) ?? 0)
        directionPopUp.target = self
        directionPopUp.action = #selector(directionChanged)
        hostField.stringValue = tunnel?.host ?? ""
        hostField.placeholderString = String(localized: "oracle or user@host")
        remoteHostField.stringValue = tunnel?.remoteHost ?? "127.0.0.1"
        remotePortField.stringValue = tunnel.map { String($0.remotePort) } ?? ""
        localHostField.stringValue = tunnel?.localHost ?? "127.0.0.1"
        localPortField.stringValue = tunnel.map { String($0.localPort) } ?? ""
        enabledCheckbox.state = (tunnel?.isEnabled ?? true) ? .on : .off
        localPortEdited = tunnel != nil
        remotePortField.delegate = self
        localPortField.delegate = self

        for field in [nameField, hostField, remoteHostField, remotePortField, localHostField, localPortField] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 240).isActive = true
        }
        directionPopUp.translatesAutoresizingMaskIntoConstraints = false
        directionPopUp.widthAnchor.constraint(equalToConstant: 240).isActive = true

        func label(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.alignment = .right
            return label
        }
        for portLabel in [remoteHostLabel, remotePortLabel, localHostLabel, localPortLabel] {
            portLabel.alignment = .right
        }
        let grid = NSGridView(views: [
            [label(String(localized: "Name:")), nameField],
            [label(String(localized: "Direction:")), directionPopUp],
            [label(String(localized: "SSH host:")), hostField],
            [remoteHostLabel, remoteHostField],
            [remotePortLabel, remotePortField],
            [localHostLabel, localHostField],
            [localPortLabel, localPortField],
            [NSGridCell.emptyContentView, enabledCheckbox],
        ])
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        remoteHostRow = grid.row(at: 3)
        localHostRow = grid.row(at: 5)

        exposureNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        exposureNote.textColor = .secondaryLabelColor
        exposureNote.translatesAutoresizingMaskIntoConstraints = false

        problemLabel.textColor = .systemRed
        problemLabel.isHidden = true
        problemLabel.translatesAutoresizingMaskIntoConstraints = false

        let cancelButton = NSButton(
            title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = NSButton(
            title: String(localized: "Save"), target: self, action: #selector(saveClicked))
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.addView(cancelButton, in: .trailing)
        buttons.addView(saveButton, in: .trailing)

        // A stack rather than a constraint chain: the exposure note and the
        // problem label come and go, and a stack drops a hidden view from the
        // layout along with its spacing.
        let stack = NSStackView(views: [grid, exposureNote, problemLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(12, after: problemLabel)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: 440),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            exposureNote.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
            problemLabel.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
        ])
        sheet.contentView = content
        applyDirection()
    }

    /// Relabels the port rows, shows the host row for the target side only,
    /// and resizes the sheet to fit.
    private func applyDirection() {
        switch direction {
        case .local:
            remoteHostLabel.stringValue = String(localized: "Remote host:")
            remotePortLabel.stringValue = String(localized: "Remote port:")
            localPortLabel.stringValue = String(localized: "Local port:")
            remotePortField.placeholderString = "3389"
            localPortField.placeholderString = String(localized: "Same as remote")
        case .remote:
            remotePortLabel.stringValue = String(localized: "Remote port:")
            localHostLabel.stringValue = String(localized: "Local host:")
            localPortLabel.stringValue = String(localized: "Local port:")
            remotePortField.placeholderString = "2222"
            localPortField.placeholderString = "22"
        }
        remoteHostRow?.isHidden = direction != .local
        localHostRow?.isHidden = direction != .remote
        exposureNote.isHidden = direction != .remote
        sheet.setContentSize(sheet.contentView?.fittingSize ?? sheet.frame.size)
    }

    @objc private func directionChanged() {
        applyDirection()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === localPortField {
            localPortEdited = !localPortField.stringValue.isEmpty
        } else if field === remotePortField, !localPortEdited, direction == .local,
            let remote = Int(remotePortField.stringValue),
            TunnelDefinition.localPortRange.contains(remote)
        {
            localPortField.stringValue = String(remote)
        }
    }

    @objc private func cancelClicked() {
        sheet.sheetParent?.endSheet(sheet, returnCode: .cancel)
    }

    @objc private func saveClicked() {
        func trimmed(_ field: NSTextField) -> String {
            field.stringValue.trimmingCharacters(in: .whitespaces)
        }
        guard let remotePort = Int(trimmed(remotePortField)) else {
            return show(String(localized: "Enter the remote port as a number."))
        }
        let localText = trimmed(localPortField)
        guard let localPort = localText.isEmpty ? remotePort : Int(localText) else {
            return show(String(localized: "Enter the local port as a number."))
        }
        let host = trimmed(hostField)
        let name = trimmed(nameField)
        var tunnel = existing ?? TunnelDefinition(name: "", host: "", localPort: 0, remotePort: 0)
        tunnel.name = name.isEmpty ? "\(host):\(remotePort)" : name
        tunnel.direction = direction
        tunnel.host = host
        tunnel.remoteHost = trimmed(remoteHostField)
        tunnel.remotePort = remotePort
        tunnel.localHost = trimmed(localHostField)
        tunnel.localPort = localPort
        tunnel.isEnabled = enabledCheckbox.state == .on

        if let problem = tunnel.validationProblem {
            return show(problem)
        }
        if tunnel.isEnabled, let other = TunnelManager.shared.conflict(with: tunnel) {
            return show(TunnelSettingsView.conflictMessage(for: tunnel, with: other))
        }
        onSave?(tunnel)
        sheet.sheetParent?.endSheet(sheet, returnCode: .OK)
    }

    private func show(_ problem: String) {
        problemLabel.stringValue = problem
        problemLabel.isHidden = false
        sheet.setContentSize(sheet.contentView?.fittingSize ?? sheet.frame.size)
        NSAccessibility.post(
            element: problemLabel, notification: .announcementRequested,
            userInfo: [.announcement: problem, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - SwiftUI mount point

struct TunnelSettingsRow: NSViewRepresentable {
    func makeNSView(context: Context) -> TunnelSettingsView {
        TunnelSettingsView(frame: .zero)
    }

    func updateNSView(_ view: TunnelSettingsView, context: Context) {}

    /// The table grows with its rows and the note wraps with the width.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TunnelSettingsView, context: Context) -> CGSize? {
        let width = proposal.width ?? 520
        return CGSize(width: width, height: nsView.preferredHeight(forWidth: width))
    }
}

#if DEBUG
extension TunnelSettingsView {
    /// Layout facts for the Debug test channel.
    func debugLayout() -> [String: Any] {
        [
            "view_height": frame.height, "preferred": preferredHeight(forWidth: frame.width),
            "scroll_height": scrollView.frame.height, "rows": manager.tunnels.count,
            "controls_bottom": addRemoveControl.frame.minY, "note_bottom": note?.frame.minY ?? -1,
            "columns": tableView.tableColumns.map { "\($0.identifier.rawValue)=\(Int($0.width))" },
            "table_width": tableView.frame.width, "clip_width": scrollView.contentView.bounds.width,
            "clip_height": scrollView.contentView.bounds.height,
            "header_height": tableView.headerView?.frame.height ?? 0,
            "rows_bottom": manager.tunnels.isEmpty ? 0 : tableView.rect(ofRow: min(manager.tunnels.count, Self.maximumRows) - 1).maxY,
        ]
    }

    func debugSetStatusWidth(_ width: CGFloat) {
        guard let column = tableView.tableColumn(withIdentifier: Column.status) else { return }
        column.width = width
        tableView.sizeToFit()
    }

    /// Sets the width the way a header drag does, without refitting first.
    func debugSetRouteWidth(_ width: CGFloat) {
        guard let column = tableView.tableColumn(withIdentifier: Column.route) else { return }
        column.width = width
        NotificationCenter.default.post(
            name: NSTableView.columnDidResizeNotification, object: tableView,
            userInfo: ["NSTableColumn": column, "NSOldWidth": width]
        )
    }

    static func debugFind(in view: NSView?) -> TunnelSettingsView? {
        guard let view else { return nil }
        if let match = view as? TunnelSettingsView { return match }
        for child in view.subviews {
            if let match = debugFind(in: child) { return match }
        }
        return nil
    }
}
#endif
