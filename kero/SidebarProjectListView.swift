//
//  SidebarProjectListView.swift
//  kero
//

import AppKit
import Combine
import SwiftUI

/// Hosts the AppKit project list inside the (legacy SwiftUI) sidebar shell.
/// The list observes the manager and projects itself, so SwiftUI only has to
/// place it once.
struct SidebarProjectList: NSViewRepresentable {
    let manager: TerminalManager

    func makeNSView(context: Context) -> SidebarProjectListView {
        SidebarProjectListView(manager: manager)
    }

    func updateNSView(_ view: SidebarProjectListView, context: Context) {
        view.scheduleReload()
    }
}

/// The left sidebar's project rows, grouped under machine headings: this Mac
/// always, then each remote a project is connected to. A project with
/// terminals on two machines has a row under each.
///
/// Rows (one per project and machine) and headings are reused by identity
/// across reloads and moved in place, never pulled out of the window: a row
/// being dragged or renamed keeps its mouse tracking and first responder
/// while others regroup, and the steady stream of terminal title updates
/// costs a few compared label assignments. A row is replaced only when its
/// project's last terminal leaves that machine.
final class SidebarProjectListView: NSScrollView {
    private let manager: TerminalManager
    private let stack = NSStackView()
    private var rows: [SidebarRowKey: SidebarProjectRowView] = [:]
    private var headers: [SidebarMachine: SidebarMachineHeaderView] = [:]
    private var agentSections: [SidebarMachine: SidebarAgentSectionView] = [:]
    private var agentRows: [String: SidebarAgentRowView] = [:]
    private let agentScanner: TmuxAgentScanner
    /// Machines whose tmux agent list the user folded away, by machine key
    /// ("" for this Mac).
    private var collapsedAgentMachines = Set(
        UserDefaults.standard.stringArray(forKey: "SidebarCollapsedAgentMachines") ?? []
    )
    private var cancellables: Set<AnyCancellable> = []
    private var projectObservations: [UUID: AnyCancellable] = [:]
    private var connectionObservations: [ObjectIdentifier: AnyCancellable] = [:]
    private var isReloadScheduled = false
    private var draggedRow: SidebarRowKey?

    init(manager: TerminalManager) {
        self.manager = manager
        agentScanner = TmuxAgentScanner(manager: manager)
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .none

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        documentView = document
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])

        // objectWillChange fires before the value lands; reloading on the
        // next turn of the run loop reads the new state and folds a burst of
        // changes into one pass.
        manager.objectWillChange
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        AppSettings.shared.objectWillChange
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        Theme.changes.objectWillChange
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        agentScanner.objectWillChange
            .sink { [weak self] _ in self?.scheduleReload() }
            .store(in: &cancellables)
        reload()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            agentScanner.stop()
        } else {
            agentScanner.start()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func scheduleReload() {
        guard !isReloadScheduled else { return }
        isReloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isReloadScheduled = false
            self.reload()
        }
    }

    private func reload() {
        let groups = manager.sidebarGroups
        let fontSize = AppSettings.shared.sidebarFontSize
        var ordered: [NSView] = []
        var index = 0
        var numbered = Set<UUID>()
        var liveRows = Set<SidebarRowKey>()
        var liveProjects = Set<UUID>()
        var liveAgentRows = Set<String>()
        var liveAgentSections = Set<SidebarMachine>()
        var liveConnections: [ObjectIdentifier: RemoteConnection] = [:]

        let selected = manager.projects.first { $0.id == manager.selectedProjectID }
        let focusedMachine = selected?.sidebarMachine

        for group in groups {
            let connections = group.entries.flatMap(\.sessions)
                .compactMap(\.location.remoteConnection)
            for connection in connections {
                liveConnections[ObjectIdentifier(connection)] = connection
            }
            let header = headers[group.machine] ?? makeHeader()
            headers[group.machine] = header
            header.configure(
                machine: group.machine,
                state: Self.state(
                    of: group.machine,
                    connections: connections,
                    isConnecting: group.entries.contains { $0.project.pendingSidebarMachine != nil }
                ),
                fontSize: fontSize
            )
            ordered.append(header)
            for entry in group.entries {
                let project = entry.project
                let key = SidebarRowKey(projectID: project.id, machine: group.machine)
                liveRows.insert(key)
                liveProjects.insert(project.id)
                let row = rows[key] ?? makeRow(for: project, machine: group.machine)
                rows[key] = row
                // The shortcut numbers projects, so only a project's first
                // row carries it.
                let rowIndex: Int?
                if numbered.insert(project.id).inserted {
                    rowIndex = index
                    index += 1
                } else {
                    rowIndex = nil
                }
                let selection: SidebarProjectRowView.Selection
                if project.id != selected?.id {
                    selection = .none
                } else if group.machine == focusedMachine {
                    selection = .focused
                } else {
                    selection = .sameProject
                }
                row.configure(
                    index: rowIndex,
                    sessions: entry.sessions,
                    selection: selection,
                    isDragging: key == draggedRow,
                    fontSize: fontSize
                )
                ordered.append(row)
            }

            let agents = agentScanner.agents[group.machine.key] ?? []
            if !agents.isEmpty {
                let machine = group.machine
                let machineKey = machine.key ?? ""
                let isCollapsed = collapsedAgentMachines.contains(machineKey)
                let section = agentSections[machine] ?? makeAgentSection(for: machine)
                agentSections[machine] = section
                liveAgentSections.insert(machine)
                section.configure(count: agents.count, isCollapsed: isCollapsed, fontSize: fontSize)
                ordered.append(section)
                if !isCollapsed {
                    for agent in agents {
                        let key = machineKey + "|" + agent.paneID
                        liveAgentRows.insert(key)
                        let row = agentRows[key] ?? makeAgentRow(machine: machine)
                        agentRows[key] = row
                        row.configure(agent: agent, fontSize: fontSize)
                        ordered.append(row)
                    }
                }
            }
        }

        if stack.arrangedSubviews != ordered {
            let keep = Set(ordered.map(ObjectIdentifier.init))
            for view in stack.arrangedSubviews where !keep.contains(ObjectIdentifier(view)) {
                stack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            // insertArrangedSubview moves a view that is already arranged, so
            // existing rows change place without leaving the hierarchy.
            for (position, view) in ordered.enumerated()
            where stack.arrangedSubviews.firstIndex(of: view) != position {
                let isNew = view.superview !== stack
                stack.insertArrangedSubview(view, at: position)
                if isNew {
                    view.widthAnchor.constraint(
                        equalTo: stack.widthAnchor, constant: -16
                    ).isActive = true
                }
            }
            // A row that moved out from under a still pointer gets no
            // mouseExited, which would leave its close button showing.
            stack.layoutSubtreeIfNeeded()
            for row in rows.values { row.refreshHover() }
        }

        for key in rows.keys where !liveRows.contains(key) {
            rows[key] = nil
        }
        for key in agentRows.keys where !liveAgentRows.contains(key) {
            agentRows[key] = nil
        }
        for machine in agentSections.keys where !liveAgentSections.contains(machine) {
            agentSections[machine] = nil
        }
        // The dragged row's view is gone, so its mouse-up never arrives.
        if let draggedRow, !liveRows.contains(draggedRow) {
            self.draggedRow = nil
            NSCursor.arrow.set()
        }
        for id in projectObservations.keys where !liveProjects.contains(id) {
            projectObservations[id] = nil
        }
        let liveMachines = Set(groups.map(\.machine))
        for machine in headers.keys where !liveMachines.contains(machine) {
            headers[machine] = nil
        }
        for id in connectionObservations.keys where liveConnections[id] == nil {
            connectionObservations[id] = nil
        }
        for (id, connection) in liveConnections where connectionObservations[id] == nil {
            connectionObservations[id] = connection.objectWillChange
                .sink { [weak self] _ in self?.scheduleReload() }
        }
    }

    private static func state(
        of machine: SidebarMachine, connections: [RemoteConnection], isConnecting: Bool
    ) -> SidebarMachineHeaderView.State {
        if machine.isLocal { return .connected }
        if connections.contains(where: { $0.state == .connected }) { return .connected }
        if isConnecting || connections.contains(where: { $0.state == .connecting }) {
            return .connecting
        }
        return .disconnected
    }

    private func makeRow(for project: Project, machine: SidebarMachine) -> SidebarProjectRowView {
        let row = SidebarProjectRowView(project: project, machine: machine)
        row.onSelect = { [weak self, weak project] in
            guard let self, let project else { return }
            self.manager.selectedProjectID = project.id
            project.focusSession(on: machine)
        }
        row.onClose = { [weak self] in self?.manager.close(project) }
        row.onDrag = { [weak self] location in self?.drag(project, under: machine, to: location) }
        row.onDragEnded = { [weak self] in self?.endDrag() }
        // Each project re-publishes its sessions, tabs and agent states.
        if projectObservations[project.id] == nil {
            projectObservations[project.id] = project.objectWillChange
                .sink { [weak self] _ in self?.scheduleReload() }
        }
        return row
    }

    private func makeAgentSection(for machine: SidebarMachine) -> SidebarAgentSectionView {
        let section = SidebarAgentSectionView()
        section.onToggle = { [weak self] in
            guard let self else { return }
            let key = machine.key ?? ""
            if !self.collapsedAgentMachines.insert(key).inserted {
                self.collapsedAgentMachines.remove(key)
            }
            UserDefaults.standard.set(
                self.collapsedAgentMachines.sorted(), forKey: "SidebarCollapsedAgentMachines"
            )
            self.scheduleReload()
        }
        return section
    }

    private func makeAgentRow(machine: SidebarMachine) -> SidebarAgentRowView {
        let row = SidebarAgentRowView()
        row.onSelect = { [weak self] agent in
            self?.agentScanner.activate(agent, on: machine)
        }
        return row
    }

    private func makeHeader() -> SidebarMachineHeaderView {
        let header = SidebarMachineHeaderView()
        header.onNewProject = { [weak self] machine in
            self?.manager.newProject(on: machine)
        }
        return header
    }

    /// Reorders within the dragged row's own group only: a project's group
    /// comes from where its terminal is, so dropping it among another
    /// machine's projects could never keep it there.
    private func drag(_ project: Project, under machine: SidebarMachine, to windowLocation: NSPoint) {
        let key = SidebarRowKey(projectID: project.id, machine: machine)
        if draggedRow != key {
            draggedRow = key
            scheduleReload()
        }
        NSCursor.closedHand.set()
        let target = rows.first { key, row in
            key.projectID != project.id
                && key.machine == machine
                && row.convert(row.bounds, to: nil).contains(windowLocation)
        }
        guard let targetID = target?.key.projectID else { return }
        manager.moveProject(project.id, to: targetID)
    }

    private func endDrag() {
        draggedRow = nil
        NSCursor.arrow.set()
        scheduleReload()
    }
}

/// A project's row under one machine heading.
private struct SidebarRowKey: Hashable {
    let projectID: UUID
    let machine: SidebarMachine
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private enum SidebarRowMetrics {
    static let cornerRadius: CGFloat = 6
    static let horizontalPadding: CGFloat = 8
    static let verticalPadding: CGFloat = 6
    /// Rows sit inside their machine heading, so the list reads as
    /// computer > projects. The highlight still spans the full width.
    static let rowIndent: CGFloat = 12

    static func scale(_ fontSize: Double) -> Double {
        fontSize / AppSettings.defaultSidebarFontSize
    }
}

// MARK: - Machine heading

/// "oracle  + ●": the machine name, a button that opens a new project there
/// and a dot for whether its ssh connection is up.
final class SidebarMachineHeaderView: NSView {
    enum State {
        case connected
        case connecting
        case disconnected
    }

    var onNewProject: ((SidebarMachine) -> Void)?

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let addButton = NSButton()
    private let dot = NSView()
    private var machine: SidebarMachine = .local
    private var state: State = .connected
    private var fontSize: Double = 0

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        addButton.isBordered = false
        addButton.bezelStyle = .regularSquare
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.contentTintColor = .secondaryLabelColor
        addButton.target = self
        addButton.action = #selector(addProject)
        addButton.translatesAutoresizingMaskIntoConstraints = false

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [iconView, label, NSView(), addButton, dot])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SidebarRowMetrics.horizontalPadding),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            addButton.widthAnchor.constraint(equalToConstant: 16),
            addButton.heightAnchor.constraint(equalToConstant: 16),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(machine: SidebarMachine, state: State, fontSize: Double) {
        let isSameLook = self.machine.isLocal == machine.isLocal
            && self.machine.label == machine.label
            && self.fontSize == fontSize
            && self.state == state
            && iconView.image != nil
        self.machine = machine
        guard !isSameLook else { return }
        self.state = state
        self.fontSize = fontSize
        let scale = SidebarRowMetrics.scale(fontSize)
        let symbol = machine.isLocal ? "desktopcomputer" : "server.rack"
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10 * scale, weight: .medium))
        label.stringValue = machine.label
        label.font = .systemFont(ofSize: 10.5 * scale, weight: .medium)
        addButton.toolTip = String(
            localized: "New Project on \(machine.label)",
            comment: "Tooltip for the + button on a sidebar machine heading. The placeholder is a machine name."
        )
        let stateText: String
        switch state {
        case .connected:
            stateText = String(localized: "Connected", comment: "Sidebar machine connection state.")
        case .connecting:
            stateText = String(localized: "Connecting", comment: "Sidebar machine connection state.")
        case .disconnected:
            stateText = String(localized: "Disconnected", comment: "Sidebar machine connection state.")
        }
        dot.toolTip = stateText
        setAccessibilityLabel("\(machine.label), \(stateText)")
        needsDisplay = true
        updateDotColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateDotColor()
    }

    private func updateDotColor() {
        let color: NSColor
        switch state {
        case .connected: color = .systemGreen
        case .connecting: color = .systemOrange
        case .disconnected: color = .tertiaryLabelColor
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = color.cgColor
        }
    }

    @objc private func addProject() {
        onNewProject?(machine)
    }
}

// MARK: - Project row

/// One project: folder icon, name, directory or session count, the agent
/// badge, and a trailing slot shared by the close button (on hover) and the
/// ⌘-number hint, so hover never reflows the row under the pointer.
final class SidebarProjectRowView: NSView, NSTextFieldDelegate {
    enum Selection {
        case none
        /// The selected project's row for the machine its focused pane is on.
        case focused
        /// Another row of the selected project, on a machine without focus.
        case sameProject
    }

    let project: Project
    let machine: SidebarMachine

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let renameField = NSTextField()
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badge = AgentStatusBadgeView(frame: .zero)
    private let closeButton = NSButton()
    private let hintLabel = NSTextField(labelWithString: "")
    private var iconWidth: NSLayoutConstraint?

    private var index: Int?
    private var sessions: [TerminalSession] = []
    private var selection: Selection = .none
    private var isDragging = false
    private var isHovering = false
    private var isRenaming = false
    private var fontSize = AppSettings.defaultSidebarFontSize
    private var hasConfigured = false
    private var mouseDownLocation: NSPoint?
    private var didDrag = false
    private var trackingArea: NSTrackingArea?

    init(project: Project, machine: SidebarMachine) {
        self.project = project
        self.machine = machine
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = SidebarRowMetrics.cornerRadius

        iconView.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        for label in [titleLabel, subtitleLabel, hintLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.textColor = .tertiaryLabelColor
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .right

        renameField.isBordered = false
        renameField.drawsBackground = false
        renameField.focusRingType = .none
        renameField.delegate = self
        renameField.isHidden = true
        renameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeProject)
        closeButton.isHidden = true
        closeButton.setAccessibilityLabel(String(localized: "Close Project"))

        let text = NSStackView(views: [titleLabel, renameField, subtitleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setHuggingPriority(.defaultLow, for: .horizontal)

        let trailing = NSView()
        trailing.translatesAutoresizingMaskIntoConstraints = false
        for view in [closeButton, hintLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            trailing.addSubview(view)
            NSLayoutConstraint.activate([
                view.trailingAnchor.constraint(equalTo: trailing.trailingAnchor),
                view.centerYAnchor.constraint(equalTo: trailing.centerYAnchor),
            ])
        }

        let row = NSStackView(views: [iconView, text, NSView(), badge, trailing])
        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let iconWidth = iconView.widthAnchor.constraint(equalToConstant: 14)
        self.iconWidth = iconWidth
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: SidebarRowMetrics.horizontalPadding + SidebarRowMetrics.rowIndent
            ),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: SidebarRowMetrics.verticalPadding),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -SidebarRowMetrics.verticalPadding),
            iconWidth,
            trailing.widthAnchor.constraint(equalToConstant: 24),
            trailing.heightAnchor.constraint(equalToConstant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 16),
            closeButton.heightAnchor.constraint(equalToConstant: 16),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        index: Int?,
        sessions: [TerminalSession],
        selection: Selection,
        isDragging: Bool,
        fontSize: Double
    ) {
        let fontChanged = fontSize != self.fontSize || !hasConfigured
        let selectionChanged = selection != self.selection || !hasConfigured
        hasConfigured = true
        self.index = index
        self.sessions = sessions
        self.selection = selection
        self.isDragging = isDragging
        self.fontSize = fontSize
        let scale = SidebarRowMetrics.scale(fontSize)
        let supporting = 10 * scale
        let title = 11.5 * scale

        // Fonts and symbol configurations invalidate layout even when equal,
        // and this runs on every terminal title tick: only set what changed.
        if fontChanged {
            iconView.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            iconWidth?.constant = max(14, fontSize)
            titleLabel.font = .systemFont(ofSize: title)
            renameField.font = .systemFont(ofSize: title, weight: .medium)
            subtitleLabel.font = .systemFont(ofSize: supporting)
            hintLabel.font = .systemFont(ofSize: supporting)
        }
        if selectionChanged {
            switch selection {
            case .focused:
                iconView.contentTintColor = Theme.accent
                titleLabel.textColor = .labelColor
            case .sameProject:
                iconView.contentTintColor = Theme.accent.withAlphaComponent(0.55)
                titleLabel.textColor = .secondaryLabelColor
            case .none:
                iconView.contentTintColor = .secondaryLabelColor
                titleLabel.textColor = .secondaryLabelColor
            }
        }

        if !isRenaming, titleLabel.stringValue != project.name {
            titleLabel.stringValue = project.name
        }

        let subtitle: String?
        if sessions.count > 1 {
            subtitle = String(localized: "\(sessions.count) sessions")
        } else {
            subtitle = sessions.first?.directoryLabel
        }
        if subtitleLabel.stringValue != subtitle ?? "" {
            subtitleLabel.stringValue = subtitle ?? ""
        }
        subtitleLabel.isHidden = subtitle == nil

        if let rollup = agentRollup, !isRenaming {
            badge.apply(phase: rollup.phase, count: rollup.count)
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }

        let hint = index.map { $0 < 9 ? "⌘\($0 + 1)" : "" } ?? ""
        if hintLabel.stringValue != hint { hintLabel.stringValue = hint }
        alphaValue = isDragging ? 0.65 : 1
        setAccessibilityLabel("\(project.name), \(machine.label)")
        updateTrailingSlot()
        updateBackground()
    }

    /// Agents in this row's terminals only, so each machine's row shows its
    /// own agents.
    private var agentRollup: KeroAgentRollup? {
        PaneTab.rollup(sessions.compactMap(\.agentStatus))
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        let alpha: CGFloat
        switch selection {
        case .focused: alpha = 0.09
        case .sameProject: alpha = isHovering ? 0.06 : 0.035
        case .none: alpha = isHovering ? 0.04 : 0
        }
        let isFocused = selection == .focused
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            // Same ring as the focused pane, so the row and its pane read as one.
            layer?.borderColor = isFocused
                ? Theme.accent.withAlphaComponent(0.85).cgColor
                : nil
        }
        layer?.borderWidth = isFocused ? 1.5 : 0
    }

    private func updateTrailingSlot() {
        let showsClose = isHovering && !isRenaming
        closeButton.isHidden = !showsClose
        hintLabel.isHidden = showsClose || isRenaming
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func refreshHover() {
        guard let window else { return }
        let pointer = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let hovering = bounds.contains(pointer)
        guard hovering != isHovering else { return }
        isHovering = hovering
        updateTrailingSlot()
        updateBackground()
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateTrailingSlot()
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateTrailingSlot()
        updateBackground()
    }

    // MARK: Click and drag

    override func mouseDown(with event: NSEvent) {
        guard !isRenaming else { return super.mouseDown(with: event) }
        mouseDownLocation = event.locationInWindow
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let location = event.locationInWindow
        if !didDrag, hypot(location.x - start.x, location.y - start.y) < 4 { return }
        didDrag = true
        onDrag?(location)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil }
        guard mouseDownLocation != nil else { return }
        if didDrag {
            onDragEnded?()
        } else {
            onSelect?()
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }

    @objc private func closeProject() {
        onClose?()
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(item(String(localized: "Rename…"), #selector(beginRename)))
        if project.customName != nil {
            menu.addItem(item(String(localized: "Use Automatic Title"), #selector(useAutomaticTitle)))
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Set Project Directory…"), #selector(pickProjectDirectory)))
        if project.customDirectory != nil {
            menu.addItem(item(String(localized: "Use Automatic Directory"), #selector(useAutomaticDirectory)))
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Close Project"), #selector(closeProject)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func useAutomaticTitle() {
        project.customName = nil
    }

    @objc private func useAutomaticDirectory() {
        project.customDirectory = nil
    }

    /// Lets the user pin the project's directory - the root the file tree
    /// and git panels anchor to instead of the automatic closest-git-repo.
    @objc private func pickProjectDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose", comment: "Button in the project directory picker.")
        panel.message = String(
            localized: "Choose the directory for “\(project.name)”.",
            comment: "Message in the project directory picker. The placeholder is a project name."
        )
        if let current = project.customDirectory
            ?? project.selectedSession?.currentDirectoryPath {
            panel.directoryURL = URL(fileURLWithPath: current, isDirectory: true)
        }
        let project = project
        let apply: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            project.customDirectory = url.path
        }
        if let window = window ?? NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: apply)
        } else {
            apply(panel.runModal())
        }
    }

    // MARK: Rename

    @objc private func beginRename() {
        isRenaming = true
        renameField.stringValue = project.name
        titleLabel.isHidden = true
        renameField.isHidden = false
        badge.isHidden = true
        updateTrailingSlot()
        window?.makeFirstResponder(renameField)
        renameField.currentEditor()?.selectAll(nil)
    }

    private func endRename(commit: Bool) {
        guard isRenaming else { return }
        isRenaming = false
        if commit {
            project.customName = Project.normalizedCustomName(renameField.stringValue)
        }
        renameField.isHidden = true
        titleLabel.isHidden = false
        titleLabel.stringValue = project.name
        updateTrailingSlot()
        if let rollup = agentRollup {
            badge.apply(phase: rollup.phase, count: rollup.count)
            badge.isHidden = false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endRename(commit: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            endRename(commit: false)
            window?.makeFirstResponder(nil)
            return true
        }
        return false
    }
}

// MARK: - tmux agents

/// "› Agents 14": folds a machine's tmux agent list.
final class SidebarAgentSectionView: NSView {
    var onToggle: (() -> Void)?

    private let chevron = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private var fontSize: Double = 0
    private var isCollapsed: Bool?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        chevron.contentTintColor = .tertiaryLabelColor
        label.textColor = .tertiaryLabelColor
        label.stringValue = String(
            localized: "tmux Agents",
            comment: "Sidebar heading over the Claude Code panes found in tmux on a machine."
        )
        countLabel.textColor = .tertiaryLabelColor
        let row = NSStackView(views: [chevron, label, countLabel, NSView()])
        row.orientation = .horizontal
        row.spacing = 4
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: SidebarRowMetrics.horizontalPadding + SidebarRowMetrics.rowIndent
            ),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            chevron.widthAnchor.constraint(equalToConstant: 10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.disclosureTriangle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(count: Int, isCollapsed: Bool, fontSize: Double) {
        let countText = String(count)
        if countLabel.stringValue != countText { countLabel.stringValue = countText }
        guard isCollapsed != self.isCollapsed || fontSize != self.fontSize else { return }
        self.isCollapsed = isCollapsed
        self.fontSize = fontSize
        let scale = SidebarRowMetrics.scale(fontSize)
        chevron.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 8 * scale, weight: .semibold))
        label.font = .systemFont(ofSize: 10 * scale, weight: .medium)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10 * scale, weight: .regular)
        setAccessibilityLabel(label.stringValue)
        setAccessibilityValue(isCollapsed ? 0 : 1)
    }

    override func mouseUp(with event: NSEvent) {
        onToggle?()
    }

    override func accessibilityPerformPress() -> Bool {
        onToggle?()
        return true
    }
}

/// One Claude Code pane in tmux: a dot (accent while working), its session
/// name, and the tmux window it lives in. Clicking shows it in the Kero pane
/// attached to that tmux server.
final class SidebarAgentRowView: NSView {
    var onSelect: ((TmuxAgent) -> Void)?

    private let dot = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let placeLabel = NSTextField(labelWithString: "")
    private var agent: TmuxAgent?
    private var fontSize: Double = 0
    private var isHovering = false
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = SidebarRowMetrics.cornerRadius
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        for label in [nameLabel, placeLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
        }
        nameLabel.textColor = .secondaryLabelColor
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeLabel.textColor = .tertiaryLabelColor
        placeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let row = NSStackView(views: [dot, nameLabel, NSView(), placeLabel])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: SidebarRowMetrics.horizontalPadding + SidebarRowMetrics.rowIndent + 4
            ),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(agent: TmuxAgent, fontSize: Double) {
        let changed = agent != self.agent
        self.agent = agent
        if fontSize != self.fontSize {
            self.fontSize = fontSize
            let scale = SidebarRowMetrics.scale(fontSize)
            nameLabel.font = .systemFont(ofSize: 11 * scale)
            placeLabel.font = .systemFont(ofSize: 10 * scale)
        }
        guard changed else { return }
        nameLabel.stringValue = agent.name
        placeLabel.stringValue = "\(agent.sessionName):\(agent.windowIndex)"
        toolTip = agent.isWorking
            ? String(localized: "\(agent.name) is working", comment: "Tooltip on a sidebar tmux agent row.")
            : agent.name
        setAccessibilityLabel(agent.name)
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let working = agent?.isWorking ?? false
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = (working ? Theme.accent : NSColor.tertiaryLabelColor).cgColor
            layer?.backgroundColor = NSColor.labelColor
                .withAlphaComponent(isHovering ? 0.04 : 0).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateColors()
    }

    override func mouseUp(with event: NSEvent) {
        if let agent { onSelect?(agent) }
    }

    override func accessibilityPerformPress() -> Bool {
        if let agent { onSelect?(agent) }
        return true
    }
}

// MARK: - Footer new-project button

/// Hosts the footer's + button. AppKit so it can drop a native menu.
struct SidebarNewProjectButton: NSViewRepresentable {
    let manager: TerminalManager

    func makeNSView(context: Context) -> SidebarNewProjectButtonView {
        SidebarNewProjectButtonView(manager: manager)
    }

    func updateNSView(_ view: SidebarNewProjectButtonView, context: Context) {}
}

/// The footer +: opens a project on this Mac, or, once a remote is connected,
/// asks where with This Mac first. ⌘N stays a plain local project.
final class SidebarNewProjectButtonView: NSView {
    private let manager: TerminalManager
    private let button = NSButton()
    private var trackingArea: NSTrackingArea?
    private var isHovering = false

    init(manager: TerminalManager) {
        self.manager = manager
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = #selector(pressed)
        button.toolTip = String(localized: "New Project (⌘N)")
        button.setAccessibilityLabel(String(localized: "New Project"))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

    @objc private func pressed() {
        let machines = manager.sidebarNewProjectMachines
        guard machines.count > 1 else {
            manager.newProject()
            return
        }
        let menu = NSMenu()
        let heading = NSMenuItem(
            title: String(localized: "New Project On", comment: "Heading of the sidebar's new-project machine menu."),
            action: nil, keyEquivalent: ""
        )
        heading.isEnabled = false
        menu.addItem(heading)
        for machine in machines {
            let item = NSMenuItem(
                title: machine.label, action: #selector(choose(_:)), keyEquivalent: ""
            )
            item.target = self
            item.representedObject = machine.key ?? ""
            item.image = NSImage(
                systemSymbolName: machine.isLocal ? "desktopcomputer" : "server.rack",
                accessibilityDescription: nil
            )
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 4), in: self)
    }

    @objc private func choose(_ item: NSMenuItem) {
        let key = item.representedObject as? String
        guard let machine = manager.sidebarNewProjectMachines.first(where: {
            ($0.key ?? "") == key
        }) else { return }
        manager.newProject(on: machine)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateHover()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHover()
    }

    private func updateHover() {
        button.contentTintColor = isHovering ? .labelColor : .secondaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor
                .withAlphaComponent(isHovering ? 0.08 : 0).cgColor
        }
    }
}
