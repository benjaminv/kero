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

    /// Takes the column's width whatever the rows' natural widths: SwiftUI
    /// otherwise widens the list to its fitting size and clips it at the left.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarProjectListView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

/// The left sidebar: the user's projects in their own order, then a
/// Machines section listing this Mac and every connected remote, each with
/// the Claude Code agents tmux runs there, grouped by tmux session.
///
/// Projects are the workspace (a project holds tabs, a tab holds panes);
/// machines are where those terminals run. Keeping the two apart means a
/// project is listed once, under a name that never changes with focus.
///
/// Rows and headings are reused by identity across reloads and moved in
/// place, never pulled out of the window: a row being dragged or renamed
/// keeps its mouse tracking and first responder while others change, and
/// the steady stream of terminal title updates costs a few compared label
/// assignments.
final class SidebarProjectListView: NSScrollView {
    private let manager: TerminalManager
    fileprivate let stack = NSStackView()
    private let projectsHeading = SidebarSectionHeadingView(
        title: String(localized: "Projects", comment: "Sidebar section heading over the user's projects.")
    )
    private let machinesHeading = SidebarSectionHeadingView(
        title: String(localized: "Machines", comment: "Sidebar section heading over this Mac and connected remote machines.")
    )
    private var rows: [UUID: SidebarProjectRowView] = [:]
    private var headers: [SidebarMachine: SidebarMachineHeaderView] = [:]
    private var tmuxSessionHeadings: [String: SidebarTmuxSessionHeadingView] = [:]
    private var agentRows: [String: SidebarAgentRowView] = [:]
    private let agentScanner: TmuxAgentScanner
    /// Machines whose agent list the user folded away, by machine key ("" for
    /// this Mac).
    private var collapsedAgentMachines = Set(
        UserDefaults.standard.stringArray(forKey: "SidebarCollapsedAgentMachines") ?? []
    )
    private var cancellables: Set<AnyCancellable> = []
    private var projectObservations: [UUID: AnyCancellable] = [:]
    private var connectionObservations: [ObjectIdentifier: AnyCancellable] = [:]
    private var isReloadScheduled = false
    private var draggedProjectID: UUID?
    /// tmux has no order for sessions, so Kero keeps one per machine key
    /// ("" for this Mac). Sessions not in it follow, in tmux's order.
    private var tmuxSessionOrder = UserDefaults.standard.dictionary(forKey: "SidebarTmuxSessionOrder")
        as? [String: [String]] ?? [:]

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

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        #if DEBUG
        if window != nil { Self.debugCurrent = self }
        #endif
        if window == nil {
            agentScanner.stop()
        } else {
            agentScanner.start()
        }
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
        let fontSize = AppSettings.shared.sidebarFontSize
        let selected = manager.selectedProject
        let focusedMachine = selected?.sidebarMachine
        var ordered: [NSView] = []
        var liveProjects = Set<UUID>()

        projectsHeading.configure(fontSize: fontSize)
        ordered.append(projectsHeading)
        for (index, project) in manager.projects.enumerated() {
            liveProjects.insert(project.id)
            let row = rows[project.id] ?? makeRow(for: project)
            rows[project.id] = row
            row.configure(
                index: index,
                isSelected: project.id == selected?.id,
                focusedMachine: project.id == selected?.id ? focusedMachine : nil,
                isDragging: project.id == draggedProjectID,
                fontSize: fontSize
            )
            ordered.append(row)
        }

        machinesHeading.configure(fontSize: fontSize)
        ordered.append(machinesHeading)
        var liveMachines = Set<SidebarMachine>()
        var liveSessionHeadings = Set<String>()
        var liveAgentRows = Set<String>()
        var liveConnections: [ObjectIdentifier: RemoteConnection] = [:]
        for entry in manager.sidebarMachines {
            let machine = entry.machine
            let machineKey = machine.key ?? ""
            liveMachines.insert(machine)
            for connection in entry.connections {
                liveConnections[ObjectIdentifier(connection)] = connection
            }
            let agents = agentScanner.scans[machine.key]?.agents ?? []
            let isCollapsed = collapsedAgentMachines.contains(machineKey)
            let header = headers[machine] ?? makeHeader()
            headers[machine] = header
            header.configure(
                machine: machine,
                state: Self.state(of: entry),
                isFocused: machine == focusedMachine,
                agentCount: agents.count,
                isCollapsed: isCollapsed,
                fontSize: fontSize
            )
            ordered.append(header)
            guard !isCollapsed, !agents.isEmpty else { continue }

            let shownPanes = agentScanner.shownPanes[machine.key] ?? [:]
            var lastSession: String?
            for agent in orderedAgents(agents, machineKey: machineKey) {
                let sessionName = TmuxAgent.userSessionName(agent.sessionName)
                if sessionName != lastSession {
                    lastSession = sessionName
                    let key = machineKey + "|" + sessionName
                    liveSessionHeadings.insert(key)
                    let heading = tmuxSessionHeadings[key] ?? makeSessionHeading()
                    tmuxSessionHeadings[key] = heading
                    heading.machine = machine
                    heading.configure(name: sessionName, fontSize: fontSize)
                    ordered.append(heading)
                }
                let key = machineKey + "|" + agent.paneID
                liveAgentRows.insert(key)
                let row = agentRows[key] ?? makeAgentRow(machine: machine)
                agentRows[key] = row
                row.machineKey = machineKey
                let shownIn = shownPanes[agent.paneID]
                row.configure(
                    agent: agent,
                    isShown: shownIn != nil,
                    isFocused: shownIn != nil && shownIn == manager.selectedSession?.id,
                    fontSize: fontSize
                )
                ordered.append(row)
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

        for id in rows.keys where !liveProjects.contains(id) {
            rows[id] = nil
            projectObservations[id] = nil
        }
        for machine in headers.keys where !liveMachines.contains(machine) {
            headers[machine] = nil
        }
        for key in tmuxSessionHeadings.keys where !liveSessionHeadings.contains(key) {
            tmuxSessionHeadings[key] = nil
        }
        for key in agentRows.keys where !liveAgentRows.contains(key) {
            agentRows[key] = nil
        }
        for id in connectionObservations.keys where liveConnections[id] == nil {
            connectionObservations[id] = nil
        }
        for (id, connection) in liveConnections where connectionObservations[id] == nil {
            connectionObservations[id] = connection.objectWillChange
                .sink { [weak self] _ in self?.scheduleReload() }
        }
    }

    private static func state(of entry: SidebarMachineEntry) -> SidebarMachineHeaderView.State {
        if entry.machine.isLocal { return .connected }
        if entry.connections.contains(where: { $0.state == .connected }) { return .connected }
        if entry.isConnecting || entry.connections.contains(where: { $0.state == .connecting }) {
            return .connecting
        }
        return .disconnected
    }

    private func makeRow(for project: Project) -> SidebarProjectRowView {
        let row = SidebarProjectRowView(project: project)
        row.onSelect = { [weak self] in self?.manager.selectedProjectID = project.id }
        row.onClose = { [weak self] in self?.manager.close(project) }
        row.onDrag = { [weak self] location in self?.drag(project, to: location) }
        row.onDragEnded = { [weak self] in self?.endDrag() }
        // Each project re-publishes its sessions, tabs and agent states.
        projectObservations[project.id] = project.objectWillChange
            .sink { [weak self] _ in self?.scheduleReload() }
        return row
    }

    private func makeHeader() -> SidebarMachineHeaderView {
        let header = SidebarMachineHeaderView()
        header.onNewProject = { [weak self] machine in
            self?.manager.newProject(on: machine)
        }
        header.onSelect = { [weak self] machine in
            self?.manager.focusMachine(machine)
        }
        header.onToggleAgents = { [weak self] machine in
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
        return header
    }

    private func makeAgentRow(machine: SidebarMachine) -> SidebarAgentRowView {
        let row = SidebarAgentRowView()
        row.onSelect = { [weak self] agent in
            self?.agentScanner.activate(agent, on: machine)
        }
        row.onRename = { [weak self] agent in self?.askAgentName(agent, on: machine) }
        row.onDrop = { [weak self] agent, location in self?.dropAgent(agent, on: machine, at: location) }
        return row
    }

    private func makeSessionHeading() -> SidebarTmuxSessionHeadingView {
        let heading = SidebarTmuxSessionHeadingView()
        heading.onRename = { [weak self, weak heading] in
            guard let heading else { return }
            self?.askSessionName(heading.label.stringValue, on: heading.machine)
        }
        heading.onDrop = { [weak self, weak heading] location in
            guard let heading else { return }
            self?.dropSession(heading.label.stringValue, on: heading.machine, at: location)
        }
        return heading
    }

    // MARK: tmux editing

    /// Agents grouped by session, sessions in Kero's stored order, windows
    /// and panes in tmux's.
    private func orderedAgents(_ agents: [TmuxAgent], machineKey: String) -> [TmuxAgent] {
        var groups: [String: [TmuxAgent]] = [:]
        var names: [String] = []
        for agent in agents {
            let name = TmuxAgent.userSessionName(agent.sessionName)
            if groups[name] == nil { names.append(name) }
            groups[name, default: []].append(agent)
        }
        return sessionNames(names, machineKey: machineKey).flatMap { groups[$0] ?? [] }
    }

    private func sessionNames(_ names: [String], machineKey: String) -> [String] {
        let stored = tmuxSessionOrder[machineKey] ?? []
        let rank = Dictionary(stored.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return names.enumerated().sorted { a, b in
            (rank[a.element] ?? stored.count + a.offset) < (rank[b.element] ?? stored.count + b.offset)
        }.map(\.element)
    }

    private func storeSessionOrder(_ names: [String], machineKey: String) {
        tmuxSessionOrder[machineKey] = names
        UserDefaults.standard.set(tmuxSessionOrder, forKey: "SidebarTmuxSessionOrder")
        scheduleReload()
    }

    private func shownSessionNames(on machine: SidebarMachine) -> [String] {
        var names: [String] = []
        for agent in agentScanner.scans[machine.key]?.agents ?? [] {
            let name = TmuxAgent.userSessionName(agent.sessionName)
            if !names.contains(name) { names.append(name) }
        }
        return sessionNames(names, machineKey: machine.key ?? "")
    }

    private func askSessionName(_ name: String, on machine: SidebarMachine) {
        askName(
            title: String(localized: "Rename tmux Session"),
            message: String(localized: "Kero renames \(name) on \(machine.label) and copies the records that reopen its Claude sessions after a restart."),
            initial: name
        ) { [weak self] text in
            guard let self else { return }
            let new = text.trimmingCharacters(in: .whitespaces)
            guard new != name else { return }
            let others = self.shownSessionNames(on: machine).filter { $0 != name }
            if let problem = TmuxEdit.sessionNameProblem(new, existing: others) {
                self.showProblem(problem)
                return
            }
            self.renameSession(name, to: new, on: machine)
        }
    }

    func renameSession(_ name: String, to new: String, on machine: SidebarMachine) {
        Task { [weak self] in
            guard let self else { return }
            let (succeeded, problem) = await self.agentScanner.runEdit(
                TmuxEdit.renameSessionScript, [name, new], on: machine)
            if succeeded {
                let key = machine.key ?? ""
                var names = self.tmuxSessionOrder[key] ?? self.shownSessionNames(on: machine)
                if let index = names.firstIndex(of: name) { names[index] = new } else { names.append(new) }
                self.storeSessionOrder(names, machineKey: key)
            }
            if let problem { self.showProblem(problem) }
        }
    }

    private func askAgentName(_ agent: TmuxAgent, on machine: SidebarMachine) {
        askName(
            title: String(localized: "Rename Claude Session"),
            message: String(localized: "Kero types /rename and the new name into this Claude session. It only does this while the prompt is empty."),
            initial: agent.name
        ) { [weak self] text in
            let name = TmuxEdit.agentName(text)
            guard !name.isEmpty, name != agent.name else { return }
            self?.renameAgent(agent, to: name, on: machine)
        }
    }

    func renameAgent(_ agent: TmuxAgent, to name: String, on machine: SidebarMachine) {
        Task { [weak self] in
            guard let self else { return }
            if let problem = await self.agentScanner.runEdit(
                TmuxEdit.renameAgentScript, [agent.paneID, TmuxEdit.sendable(name)], on: machine
            ).message {
                self.showProblem(problem)
            }
        }
    }

    /// Dropping an agent on another in its session moves its tmux window to
    /// that place; windows without an agent keep theirs.
    private func dropAgent(_ agent: TmuxAgent, on machine: SidebarMachine, at windowLocation: NSPoint) {
        let machineKey = machine.key ?? ""
        let session = TmuxAgent.userSessionName(agent.sessionName)
        let target = agentRows.values.first { row in
            row.machineKey == machineKey && row.convert(row.bounds, to: nil).contains(windowLocation)
        }?.agent
        guard let target, TmuxAgent.userSessionName(target.sessionName) == session else {
            if target != nil { NSSound.beep() }
            return
        }
        moveAgent(agent, to: target, on: machine)
    }

    func moveAgent(_ agent: TmuxAgent, to target: TmuxAgent, on machine: SidebarMachine) {
        let session = TmuxAgent.userSessionName(agent.sessionName)
        var windows: [Int] = []
        for other in agentScanner.scans[machine.key]?.agents ?? []
        where TmuxAgent.userSessionName(other.sessionName) == session && !windows.contains(other.windowIndex) {
            windows.append(other.windowIndex)
        }
        guard let move = TmuxEdit.move(agent.windowIndex, to: target.windowIndex, among: windows.sorted()) else { return }
        Task { [weak self] in
            guard let self else { return }
            if let problem = await self.agentScanner.runEdit(
                TmuxEdit.moveWindowsScript,
                [agent.sessionName, TmuxEdit.pairs(move.swaps), TmuxEdit.pairs(move.moves)],
                on: machine
            ).message {
                self.showProblem(problem)
            }
        }
    }

    private func dropSession(_ name: String, on machine: SidebarMachine, at windowLocation: NSPoint) {
        let target = tmuxSessionHeadings.values.first { heading in
            heading.machine == machine && heading.convert(heading.bounds, to: nil).contains(windowLocation)
        }?.label.stringValue
        guard let target else { return }
        moveSession(name, to: target, on: machine)
    }

    func moveSession(_ name: String, to target: String, on machine: SidebarMachine) {
        var names = shownSessionNames(on: machine)
        guard name != target, let from = names.firstIndex(of: name), let to = names.firstIndex(of: target) else { return }
        names.remove(at: from)
        names.insert(name, at: to)
        storeSessionOrder(names, machineKey: machine.key ?? "")
    }

    private func askName(title: String, message: String, initial: String, completion: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Rename"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { completion(field.stringValue) }
        }
    }

    private func showProblem(_ problem: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = problem
        alert.beginSheetModal(for: window)
    }

    private func drag(_ project: Project, to windowLocation: NSPoint) {
        if draggedProjectID != project.id {
            draggedProjectID = project.id
            scheduleReload()
        }
        NSCursor.closedHand.set()
        let target = rows.first { id, row in
            id != project.id && row.convert(row.bounds, to: nil).contains(windowLocation)
        }
        guard let targetID = target?.key else { return }
        manager.moveProject(project.id, to: targetID)
    }

    private func endDrag() {
        draggedProjectID = nil
        NSCursor.arrow.set()
        scheduleReload()
    }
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

// MARK: - Section headings

/// "PROJECTS" / "MACHINES": a quiet label over each sidebar section.
final class SidebarSectionHeadingView: NSView {
    fileprivate let label = NSTextField(labelWithString: "")
    private var fontSize: Double = 0

    init(title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title.uppercased()
        label.textColor = .tertiaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SidebarRowMetrics.horizontalPadding),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(fontSize: Double) {
        guard fontSize != self.fontSize else { return }
        self.fontSize = fontSize
        label.font = .systemFont(ofSize: 9.5 * SidebarRowMetrics.scale(fontSize), weight: .semibold)
    }
}

// MARK: - Machine row

/// "› pi  3  + ●": a machine in the Machines section. The chevron folds its
/// agent list (shown with their count), + opens a new project there, and the
/// dot is its ssh connection. Clicking the row focuses the last-used terminal
/// on it; it is highlighted while the focused pane runs there.
final class SidebarMachineHeaderView: NSView {
    enum State {
        case connected
        case connecting
        case disconnected
    }

    var onNewProject: ((SidebarMachine) -> Void)?
    var onSelect: ((SidebarMachine) -> Void)?
    var onToggleAgents: ((SidebarMachine) -> Void)?

    private let chevron = NSButton()
    private let iconView = NSImageView()
    fileprivate let label = NSTextField(labelWithString: "")
    fileprivate let countLabel = NSTextField(labelWithString: "")
    private let addButton = NSButton()
    private let dot = NSView()
    fileprivate var machine: SidebarMachine = .local
    fileprivate var state: State = .connected
    fileprivate var isFocused = false
    private var isHovering = false
    private var agentCount = -1
    fileprivate var isCollapsed: Bool?
    private var fontSize: Double = 0
    private var trackingArea: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = SidebarRowMetrics.cornerRadius

        chevron.isBordered = false
        chevron.bezelStyle = .regularSquare
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.target = self
        chevron.action = #selector(toggleAgents)
        chevron.translatesAutoresizingMaskIntoConstraints = false

        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.textColor = .tertiaryLabelColor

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

        let row = NSStackView(views: [chevron, iconView, label, countLabel, NSView(), addButton, dot])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.setCustomSpacing(2, after: chevron)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
            iconView.widthAnchor.constraint(equalToConstant: 14),
            addButton.widthAnchor.constraint(equalToConstant: 16),
            addButton.heightAnchor.constraint(equalToConstant: 16),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        machine: SidebarMachine,
        state: State,
        isFocused: Bool,
        agentCount: Int,
        isCollapsed: Bool,
        fontSize: Double
    ) {
        let lookChanged = self.machine.label != machine.label
            || self.machine.isLocal != machine.isLocal
            || self.state != state
            || self.isFocused != isFocused
            || self.agentCount != agentCount
            || self.isCollapsed != isCollapsed
            || self.fontSize != fontSize
        self.machine = machine
        guard lookChanged else { return }
        self.state = state
        self.isFocused = isFocused
        self.agentCount = agentCount
        self.isCollapsed = isCollapsed
        self.fontSize = fontSize

        let scale = SidebarRowMetrics.scale(fontSize)
        let symbol = machine.isLocal ? "desktopcomputer" : "server.rack"
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10.5 * scale, weight: .medium))
        iconView.contentTintColor = isFocused ? Theme.accent : .secondaryLabelColor
        label.stringValue = machine.label
        label.font = .systemFont(ofSize: 11.5 * scale, weight: isFocused ? .medium : .regular)
        label.textColor = isFocused ? .labelColor : .secondaryLabelColor
        countLabel.font = .monospacedDigitSystemFont(ofSize: 10 * scale, weight: .regular)
        countLabel.stringValue = agentCount > 0 ? String(agentCount) : ""
        countLabel.toolTip = String(
            localized: "\(agentCount) Claude Code agents in tmux",
            comment: "Tooltip on the agent count beside a sidebar machine. The placeholder is a number."
        )
        chevron.isHidden = agentCount == 0
        chevron.image = NSImage(
            systemSymbolName: isCollapsed ? "chevron.right" : "chevron.down",
            accessibilityDescription: isCollapsed
                ? String(localized: "Show Agents", comment: "Accessibility label of the chevron that unfolds a machine's agent list.")
                : String(localized: "Hide Agents", comment: "Accessibility label of the chevron that folds a machine's agent list.")
        )?.withSymbolConfiguration(.init(pointSize: 8 * scale, weight: .semibold))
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
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let color: NSColor
        switch state {
        case .connected: color = .systemGreen
        case .connecting: color = .systemOrange
        case .disconnected: color = .tertiaryLabelColor
        }
        let alpha: CGFloat = isFocused ? 0.07 : (isHovering ? 0.04 : 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = color.cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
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
        onSelect?(machine)
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?(machine)
        return true
    }

    @objc private func addProject() {
        onNewProject?(machine)
    }

    @objc private func toggleAgents() {
        onToggleAgents?(machine)
    }
}

// MARK: - Project row

/// One project: folder icon, name, where its terminals run ("This Mac 3 ·
/// pi 1", the focused pane's machine emphasised), the agent badge, and a
/// trailing slot shared by the close button (on hover) and the ⌘-number
/// hint, so hover never reflows the row under the pointer.
final class SidebarProjectRowView: NSView, NSTextFieldDelegate {
    let project: Project

    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onDrag: ((NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private let iconView = NSImageView()
    fileprivate let titleLabel = NSTextField(labelWithString: "")
    private let renameField = NSTextField()
    fileprivate let subtitleLabel = NSTextField(labelWithString: "")
    fileprivate let badge = AgentStatusBadgeView(frame: .zero)
    private let closeButton = NSButton()
    fileprivate let hintLabel = NSTextField(labelWithString: "")
    private var iconWidth: NSLayoutConstraint?

    private var index = 0
    fileprivate var isSelected = false
    private var focusedMachine: SidebarMachine?
    private var subtitleKey = ""
    private var isDragging = false
    private var isHovering = false
    private var isRenaming = false
    private var fontSize = AppSettings.defaultSidebarFontSize
    private var hasConfigured = false
    private var mouseDownLocation: NSPoint?
    private var didDrag = false
    private var trackingArea: NSTrackingArea?

    init(project: Project) {
        self.project = project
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
        index: Int,
        isSelected: Bool,
        focusedMachine: SidebarMachine?,
        isDragging: Bool,
        fontSize: Double
    ) {
        let fontChanged = fontSize != self.fontSize || !hasConfigured
        let selectionChanged = isSelected != self.isSelected || !hasConfigured
        hasConfigured = true
        self.index = index
        self.isSelected = isSelected
        self.focusedMachine = focusedMachine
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
            iconView.contentTintColor = isSelected ? Theme.accent : .secondaryLabelColor
            titleLabel.textColor = isSelected ? .labelColor : .secondaryLabelColor
        }

        if !isRenaming, titleLabel.stringValue != project.name {
            titleLabel.stringValue = project.name
        }
        updateSubtitle(fontChanged: fontChanged)

        if let rollup = project.agentRollup, !isRenaming {
            badge.apply(phase: rollup.phase, count: rollup.count)
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }

        let hint = index < 9 ? "⌘\(index + 1)" : ""
        if hintLabel.stringValue != hint { hintLabel.stringValue = hint }
        alphaValue = isDragging ? 0.65 : 1
        setAccessibilityLabel(project.name)
        updateTrailingSlot()
        updateBackground()
    }

    /// "This Mac 3 · pi 1": each machine the project's terminals run on, with
    /// how many. The focused pane's machine is drawn in the label colour, so
    /// the row says where the keyboard is.
    private func updateSubtitle(fontChanged: Bool) {
        let groups = project.sessionsByMachine.filter { !$0.sessions.isEmpty }
        let key = groups.map { "\($0.machine.label)\u{1}\($0.sessions.count)" }
            .joined(separator: "\u{2}") + "\u{3}" + (focusedMachine?.label ?? "")
        guard key != subtitleKey || fontChanged else { return }
        subtitleKey = key
        let font = NSFont.systemFont(ofSize: 10 * SidebarRowMetrics.scale(fontSize))
        let text = NSMutableAttributedString()
        for (offset, group) in groups.enumerated() {
            if offset > 0 {
                text.append(NSAttributedString(
                    string: " · ",
                    attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
                ))
            }
            let isFocused = group.machine == focusedMachine
            text.append(NSAttributedString(
                string: "\(group.machine.label) \(group.sessions.count)",
                attributes: [
                    .font: isFocused ? NSFont.systemFont(ofSize: font.pointSize, weight: .medium) : font,
                    .foregroundColor: isFocused ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor,
                ]
            ))
        }
        subtitleLabel.attributedStringValue = text
        subtitleLabel.isHidden = groups.isEmpty
        subtitleLabel.toolTip = String(
            localized: "Where this project's terminals run",
            comment: "Tooltip on the machine list under a sidebar project name."
        )
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        let alpha: CGFloat = isSelected ? 0.09 : (isHovering ? 0.04 : 0)
        let isFocused = isSelected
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

    @objc fileprivate func beginRename() {
        isRenaming = true
        renameField.stringValue = project.name
        titleLabel.isHidden = true
        renameField.isHidden = false
        badge.isHidden = true
        updateTrailingSlot()
        window?.makeFirstResponder(renameField)
        renameField.currentEditor()?.selectAll(nil)
    }

    fileprivate func endRename(commit: Bool) {
        guard isRenaming else { return }
        isRenaming = false
        // Leaving the field without typing keeps the automatic name live
        // instead of freezing today's folder name as a custom one.
        if commit, renameField.stringValue != project.name {
            project.customName = Project.normalizedCustomName(renameField.stringValue)
        }
        renameField.isHidden = true
        titleLabel.isHidden = false
        titleLabel.stringValue = project.name
        updateTrailingSlot()
        if let rollup = project.agentRollup {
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

/// The name of a tmux session, over the agents in it.
final class SidebarTmuxSessionHeadingView: NSView {
    var onRename: (() -> Void)?
    var onDrop: ((NSPoint) -> Void)?
    var machine: SidebarMachine = .local
    fileprivate let label = NSTextField(labelWithString: "")
    private var fontSize: Double = 0
    private var mouseDownLocation: NSPoint?
    private var didDrag = false

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.textColor = .tertiaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(
                equalTo: leadingAnchor,
                constant: SidebarRowMetrics.horizontalPadding + SidebarRowMetrics.rowIndent + 4
            ),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -SidebarRowMetrics.horizontalPadding),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(name: String, fontSize: Double) {
        if label.stringValue != name {
            label.stringValue = name
            setAccessibilityLabel(String(
                localized: "tmux session \(name)",
                comment: "Accessibility label of a tmux session heading in the sidebar. The placeholder is the session name."
            ))
        }
        guard fontSize != self.fontSize else { return }
        self.fontSize = fontSize
        label.font = .systemFont(ofSize: 9.5 * SidebarRowMetrics.scale(fontSize), weight: .semibold)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: String(localized: "Rename Session…"), action: #selector(rename), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @objc private func rename() { onRename?() }

    // Dragged onto another heading, the session takes its place on drop.
    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let location = event.locationInWindow
        if !didDrag, hypot(location.x - start.x, location.y - start.y) < 4 { return }
        didDrag = true
        alphaValue = 0.5
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil }
        guard didDrag else { return }
        alphaValue = 1
        NSCursor.arrow.set()
        onDrop?(event.locationInWindow)
    }
}

/// One Claude Code pane in tmux: a dot (accent while working) and its
/// session name. Highlighted while a Kero terminal is showing it. Clicking
/// shows it in the Kero terminal attached to that tmux server.
final class SidebarAgentRowView: NSView {
    var onSelect: ((TmuxAgent) -> Void)?
    var onRename: ((TmuxAgent) -> Void)?
    /// Dropped where the pointer was released, in window coordinates.
    var onDrop: ((TmuxAgent, NSPoint) -> Void)?
    var machineKey = ""
    private var mouseDownLocation: NSPoint?
    private var didDrag = false

    private let dot = NSView()
    fileprivate let nameLabel = NSTextField(labelWithString: "")
    fileprivate var agent: TmuxAgent?
    fileprivate var isShown = false
    fileprivate var isFocused = false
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
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [dot, nameLabel, NSView()])
        row.orientation = .horizontal
        row.spacing = 7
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

    func configure(agent: TmuxAgent, isShown: Bool, isFocused: Bool, fontSize: Double) {
        let changed = agent != self.agent || isShown != self.isShown
            || isFocused != self.isFocused || fontSize != self.fontSize
        self.agent = agent
        self.isShown = isShown
        self.isFocused = isFocused
        guard changed else { return }
        if fontSize != self.fontSize {
            self.fontSize = fontSize
            nameLabel.font = .systemFont(ofSize: 11 * SidebarRowMetrics.scale(fontSize))
        }
        nameLabel.stringValue = agent.name
        nameLabel.textColor = isShown ? .labelColor : .secondaryLabelColor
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
        let alpha: CGFloat = isFocused ? 0.09 : isShown ? 0.05 : (isHovering ? 0.04 : 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = (working ? Theme.accent : NSColor.tertiaryLabelColor).cgColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            // The focused pane's ring, as on the selected project row.
            layer?.borderColor = isFocused ? Theme.accent.withAlphaComponent(0.85).cgColor : nil
        }
        layer?.borderWidth = isFocused ? 1.5 : 0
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

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = event.locationInWindow
        didDrag = false
    }

    // The window moves once, on drop: each move runs tmux and a save.
    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let location = event.locationInWindow
        if !didDrag, hypot(location.x - start.x, location.y - start.y) < 4 { return }
        didDrag = true
        alphaValue = 0.5
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownLocation = nil }
        guard let agent else { return }
        if didDrag {
            alphaValue = 1
            NSCursor.arrow.set()
            onDrop?(agent, event.locationInWindow)
        } else {
            onSelect?(agent)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let agent else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: String(localized: "Rename…"), action: #selector(rename), keyEquivalent: "")
        item.target = self
        // Kero types into Claude's prompt, which only an idle agent shows.
        item.isEnabled = !agent.isWorking
        menu.autoenablesItems = false
        menu.addItem(item)
        return menu
    }

    @objc private func rename() {
        if let agent { onRename?(agent) }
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

#if DEBUG
/// Read and press the sidebar for DebugTestHooks. Each row is one line:
/// its kind, title, state flags and detail.
extension SidebarProjectListView {
    static weak var debugCurrent: SidebarProjectListView?

    var debugManager: TerminalManager { manager }

    func debugLayout() -> [String: Any] {
        let widest = stack.arrangedSubviews.max { $0.fittingSize.width < $1.fittingSize.width }
        return [
            "scroll_width": frame.width, "clip_x": contentView.bounds.origin.x,
            "clip_width": contentView.bounds.width,
            "document_width": documentView?.frame.width ?? 0, "stack_width": stack.frame.width,
            "stack_fitting": stack.fittingSize.width,
            "widest": "\(widest.map { type(of: $0) }.map(String.init(describing:)) ?? "")",
            "widest_fitting": widest?.fittingSize.width ?? 0,
        ]
    }

    func debugSnapshot() -> [[String: Any]] {
        stack.arrangedSubviews.compactMap { view -> [String: Any]? in
            switch view {
            case let heading as SidebarSectionHeadingView:
                return ["kind": "section", "title": heading.label.stringValue]
            case let row as SidebarProjectRowView:
                return [
                    "kind": "project", "title": row.titleLabel.stringValue,
                    "detail": row.subtitleLabel.stringValue, "hint": row.hintLabel.stringValue,
                    "selected": row.isSelected, "ring": (row.layer?.borderWidth ?? 0) > 0,
                    "badge_hidden": row.badge.isHidden,
                ]
            case let header as SidebarMachineHeaderView:
                return [
                    "kind": "machine", "title": header.label.stringValue,
                    "count": header.countLabel.isHidden ? "" : header.countLabel.stringValue,
                    "focused": header.isFocused, "collapsed": header.isCollapsed ?? false,
                    "state": "\(header.state)",
                ]
            case let heading as SidebarTmuxSessionHeadingView:
                return ["kind": "tmux-session", "title": heading.label.stringValue]
            case let row as SidebarAgentRowView:
                return [
                    "kind": "agent", "title": row.nameLabel.stringValue,
                    "pane": row.agent?.paneID ?? "", "working": row.agent?.isWorking ?? false,
                    "shown": row.isShown, "ring": row.isFocused,
                ]
            default:
                return ["kind": "\(type(of: view))"]
            }
        }
    }

    /// Runs a sidebar tmux edit without its dialog: "rename-session" (name,
    /// new), "rename-agent" (pane, name), "move" (pane onto target pane) or
    /// "order" (session name onto target session). `host` names the machine.
    func debugTmux(_ request: [String: Any]) -> Bool {
        let label = request["host"] as? String
        guard let machine = label == nil ? SidebarMachine.local
            : manager.sidebarMachines.first(where: { $0.machine.label == label })?.machine else { return false }
        let agents = agentScanner.scans[machine.key]?.agents ?? []
        let agent = agents.first { $0.paneID == request["pane"] as? String }
        switch request["op"] as? String {
        case "rename-session":
            guard let name = request["name"] as? String, let new = request["new"] as? String else { return false }
            renameSession(name, to: new, on: machine)
        case "rename-agent":
            guard let agent, let name = request["name"] as? String else { return false }
            renameAgent(agent, to: name, on: machine)
        case "move":
            guard let agent, let target = agents.first(where: { $0.paneID == request["target"] as? String })
            else { return false }
            moveAgent(agent, to: target, on: machine)
        case "order":
            guard let name = request["name"] as? String, let target = request["target"] as? String else { return false }
            moveSession(name, to: target, on: machine)
        default:
            return false
        }
        return true
    }

    /// Runs what a click on the `index`th row of `kind` titled `title` runs.
    /// `action` picks a header's chevron ("toggle") or + ("new").
    func debugPress(kind: String?, title: String, index: Int, action: String?) -> Bool {
        var matches: [NSView] = []
        for view in stack.arrangedSubviews {
            switch view {
            case let row as SidebarProjectRowView where kind == nil || kind == "project":
                if row.titleLabel.stringValue == title { matches.append(row) }
            case let header as SidebarMachineHeaderView where kind == nil || kind == "machine":
                if header.label.stringValue == title { matches.append(header) }
            case let row as SidebarAgentRowView where kind == nil || kind == "agent":
                if row.nameLabel.stringValue == title { matches.append(row) }
            default:
                continue
            }
        }
        guard matches.indices.contains(index) else { return false }
        switch matches[index] {
        case let row as SidebarProjectRowView where action == "rename-unchanged":
            // Double-click to rename, then click away without typing.
            row.beginRename()
            row.endRename(commit: true)
        case let row as SidebarProjectRowView:
            row.onSelect?()
        case let header as SidebarMachineHeaderView:
            switch action {
            case "toggle": header.onToggleAgents?(header.machine)
            case "new": header.onNewProject?(header.machine)
            default: header.onSelect?(header.machine)
            }
        case let row as SidebarAgentRowView:
            guard let agent = row.agent else { return false }
            row.onSelect?(agent)
        default:
            return false
        }
        return true
    }
}
#endif
