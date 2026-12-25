//
//  LysSettings.swift
//  kero
//

import AppKit
import Combine
import GhosttyTheme

/// The Settings window (Command-comma), laid out as Kero v2's: pages listed
/// with a search field on the left, the page in a rounded card on the right,
/// settings in rounded groups with a control at the end of each row.
@MainActor
final class LysSettingsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = LysSettingsWindowController()

    enum Page: String, CaseIterable {
        case general, appearance, terminal, agents, hosts, forwards, advanced

        var title: String {
            switch self {
            case .general: String(localized: "General", comment: "Settings page.")
            case .appearance: String(localized: "Appearance", comment: "Settings page.")
            case .terminal: String(localized: "Terminal", comment: "Settings page.")
            case .agents: String(localized: "Agents", comment: "Settings page.")
            case .hosts: String(localized: "Hosts", comment: "Settings page.")
            case .forwards: String(localized: "Port Forwarding", comment: "Settings page.")
            case .advanced: String(localized: "Advanced", comment: "Settings page.")
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintbrush"
            case .terminal: "apple.terminal"
            case .agents: "sparkles"
            case .hosts: "server.rack"
            case .forwards: "arrow.left.arrow.right"
            case .advanced: "slider.horizontal.3"
            }
        }
    }

    private static let pageKey = "LysSettingsPage"

    private let search = NSSearchField()
    private let nav = NSTableView()
    private let card = LysFilledView(fill: LysSettingsColors.card, radius: 14, edge: true)
    private let pageTitle = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var pages: [Page: LysSettingsPageView] = [:]
    private var visiblePages = Page.allCases
    private var current: Page = .general
    private var observers: Set<AnyCancellable> = []

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.title = String(localized: "Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.contentMinSize = NSSize(width: 700, height: 480)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        build()
        window.center()
        window.setFrameAutosaveName("LysSettings")

        let refresh = { [weak self] in
            // objectWillChange fires before the new value is stored.
            DispatchQueue.main.async { self?.refreshAll() }
        }
        AppSettings.shared.objectWillChange.sink { _ in refresh() }.store(in: &observers)
        Updater.shared.objectWillChange.sink { _ in refresh() }.store(in: &observers)

        let saved = UserDefaults.standard.string(forKey: Self.pageKey).flatMap(Page.init(rawValue:))
        select(saved ?? .general)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ page: Page? = nil) {
        if let page {
            if !search.stringValue.isEmpty { search.stringValue = ""; applySearch() }
            select(page)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Layout

    private func build() {
        guard let content = window?.contentView else { return }
        let backdrop = LysFilledView(fill: Theme.sidebar, radius: 0, edge: false)
        backdrop.fillProvider = { Theme.sidebar }
        content.addSubview(backdrop)
        pin(backdrop, to: content)

        search.placeholderString = String(localized: "Search")
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("page"))
        nav.addTableColumn(column)
        nav.headerView = nil
        nav.backgroundColor = .clear
        nav.rowHeight = 32
        nav.intercellSpacing = NSSize(width: 0, height: 2)
        nav.selectionHighlightStyle = .none
        nav.style = .plain
        nav.dataSource = self
        nav.delegate = self
        nav.focusRingType = .none
        nav.setAccessibilityLabel(String(localized: "Settings pages"))
        let navScroll = NSScrollView()
        navScroll.documentView = nav
        navScroll.drawsBackground = false
        navScroll.hasVerticalScroller = false
        navScroll.translatesAutoresizingMaskIntoConstraints = false

        let config = NSButton(title: String(localized: "Open config file"), target: self, action: #selector(openConfig))
        config.isBordered = false
        config.image = NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)
        config.imagePosition = .imageLeading
        config.contentTintColor = .secondaryLabelColor
        config.font = .systemFont(ofSize: 12.5)
        config.translatesAutoresizingMaskIntoConstraints = false

        for view in [search, navScroll, config, card] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }

        pageTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        pageTitle.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(pageTitle)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scroll)

        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 52),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            search.widthAnchor.constraint(equalToConstant: 188),
            navScroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 12),
            navScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            navScroll.widthAnchor.constraint(equalToConstant: 192),
            navScroll.bottomAnchor.constraint(equalTo: config.topAnchor, constant: -8),
            config.centerXAnchor.constraint(equalTo: navScroll.centerXAnchor),
            config.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),

            card.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 212),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -8),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            pageTitle.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            pageTitle.centerYAnchor.constraint(equalTo: card.topAnchor, constant: 26),
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -1),
        ])

        for page in Page.allCases { pages[page] = LysSettingsPageView(page: page, owner: self) }
    }

    private func pin(_ view: NSView, to parent: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            view.topAnchor.constraint(equalTo: parent.topAnchor),
            view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    private func select(_ page: Page) {
        current = page
        UserDefaults.standard.set(page.rawValue, forKey: Self.pageKey)
        pageTitle.stringValue = page.title
        guard let view = pages[page] else { return }
        let document = LysFlippedView()
        document.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let wide = view.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -48)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: document.topAnchor, constant: 8),
            view.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28),
            view.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 24),
            view.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            wide,
        ])
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])
        view.refresh()
        if let row = visiblePages.firstIndex(of: page) {
            nav.selectRowIndexes([row], byExtendingSelection: false)
        }
        nav.reloadData()
    }

    private func refreshAll() {
        pages.values.forEach { $0.refresh() }
    }

    // MARK: - Search

    @objc private func searchChanged() { applySearch() }

    private func applySearch() {
        let words = search.stringValue.lowercased().split(separator: " ").map(String.init)
        for view in pages.values { view.highlight(words) }
        visiblePages = words.isEmpty
            ? Page.allCases
            : Page.allCases.filter { pages[$0]?.matches(words) == true }
        nav.reloadData()
        if !visiblePages.contains(current), let first = visiblePages.first {
            select(first)
        } else if let row = visiblePages.firstIndex(of: current) {
            nav.selectRowIndexes([row], byExtendingSelection: false)
            nav.reloadData()
        }
        if !words.isEmpty, let hit = pages[current]?.firstHit {
            DispatchQueue.main.async { hit.scrollToVisible(hit.bounds.insetBy(dx: 0, dy: -24)) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "f" {
            window?.makeFirstResponder(search)
        } else {
            super.keyDown(with: event)
        }
    }

    #if DEBUG
    func debugSearch(_ query: String) {
        search.stringValue = query
        applySearch()
    }
    #endif

    @objc private func openConfig() {
        let url = AppSettings.configURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()])
        }
    }

    // MARK: - Nav table

    func numberOfRows(in tableView: NSTableView) -> Int { visiblePages.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let page = visiblePages[row]
        let cell = LysNavRow(page: page)
        cell.isSelected = page == current
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = nav.selectedRow
        guard row >= 0, row < visiblePages.count, visiblePages[row] != current else { return }
        select(visiblePages[row])
    }

    // MARK: - Relaunch

    fileprivate func relaunch() {
        TerminalManager.saveForRelaunch()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Couldn’t Relaunch Lys")
                    alert.informativeText = error.localizedDescription
                    alert.runModal()
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

// MARK: - Colours

/// Kero v2's settings colours, resolved per appearance.
enum LysSettingsColors {
    static let card = dynamic(light: .white, dark: NSColor(srgbRed: 0x23 / 255, green: 0x23 / 255, blue: 0x28 / 255, alpha: 1))
    static let panel = dynamic(light: NSColor.black.withAlphaComponent(0.045), dark: NSColor.white.withAlphaComponent(0.07))
    static let selectedRow = dynamic(light: .white, dark: NSColor.white.withAlphaComponent(0.10))
    static let divider = NSColor.labelColor.withAlphaComponent(0.07)

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
}

/// A layer-backed rounded fill, with Kero v2's card edge when asked.
@MainActor
final class LysFilledView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var fillProvider: (() -> NSColor)?
    private let radius: CGFloat
    private let edge: Bool

    init(fill: NSColor, radius: CGFloat, edge: Bool) {
        self.fill = fill
        self.radius = radius
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        layer.backgroundColor = (fillProvider?() ?? fill).cgColor
        guard edge else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.borderWidth = dark ? 1 : 0.5
        layer.borderColor = (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.106)).cgColor
    }
}

private final class LysFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A page row in the left column: icon and title, the selected one on a card.
@MainActor
private final class LysNavRow: NSTableCellView {
    var isSelected = false { didSet { apply() } }
    private let background = LysFilledView(fill: .clear, radius: 8, edge: false)
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovered = false { didSet { apply() } }

    init(page: LysSettingsWindowController.Page) {
        super.init(frame: .zero)
        icon.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        label.stringValue = page.title
        label.font = .systemFont(ofSize: 13.5)
        for view in [background, icon, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private func apply() {
        background.fill = isSelected
            ? LysSettingsColors.selectedRow
            : hovered ? NSColor.labelColor.withAlphaComponent(0.04) : .clear
        background.layer?.shadowOpacity = isSelected ? 0.08 : 0
        background.layer?.shadowRadius = 1.5
        background.layer?.shadowOffset = CGSize(width: 0, height: -0.5)
        icon.contentTintColor = isSelected ? .controlAccentColor : .secondaryLabelColor
        label.textColor = .labelColor
    }
}

// MARK: - Pages

/// One page: groups of rows built from the settings, refreshed on change.
@MainActor
private final class LysSettingsPageView: NSStackView {
    private let settings = AppSettings.shared
    private unowned let owner: LysSettingsWindowController
    private var refreshers: [() -> Void] = []
    private var rows: [LysSettingsRow] = []
    private var pageWords: String
    private var targets: [LysActionTarget] = []

    var firstHit: NSView? { rows.first { $0.isHighlighted } }

    init(page: LysSettingsWindowController.Page, owner: LysSettingsWindowController) {
        self.owner = owner
        pageWords = page.title.lowercased()
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 22
        detachesHiddenViews = true
        switch page {
        case .general: buildGeneral()
        case .appearance: buildAppearance()
        case .terminal: buildTerminal()
        case .agents: buildAgents()
        case .hosts: buildEmbedded(HostsSettingsView(frame: .zero), keywords: "ssh host server machine jump port folder tmux")
        case .forwards: buildEmbedded(TunnelSettingsView(frame: .zero), keywords: "port forward tunnel local remote")
        case .advanced: buildAdvanced()
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() { refreshers.forEach { $0() } }

    func matches(_ words: [String]) -> Bool {
        let haystack = pageWords + " " + rows.map(\.words).joined(separator: " ")
        return words.allSatisfy { haystack.contains($0) }
    }

    func highlight(_ words: [String]) {
        for row in rows {
            row.isHighlighted = !words.isEmpty && words.allSatisfy { row.words.contains($0) }
        }
    }

    // MARK: Building blocks

    private func group(_ title: String?, footnote: String? = nil, _ items: [NSView]) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            stack.addArrangedSubview(indented(label))
        }
        let panel = LysFilledView(fill: LysSettingsColors.panel, radius: 12, edge: false)
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 0
        column.detachesHiddenViews = true
        for (index, item) in items.enumerated() {
            // The divider belongs to the row below it, so it hides with it.
            (item as? LysSettingsRow)?.showsTopDivider = index > 0
            column.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        panel.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -16),
            column.topAnchor.constraint(equalTo: panel.topAnchor, constant: 4),
            column.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -4),
        ])
        stack.addArrangedSubview(panel)
        panel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let footnote {
            let note = NSTextField(wrappingLabelWithString: footnote)
            note.font = .systemFont(ofSize: 12)
            note.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(indented(note))
        }
        addArrangedSubview(stack)
        stack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    private func indented(_ view: NSView) -> NSView {
        let box = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            view.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -6),
            view.topAnchor.constraint(equalTo: box.topAnchor),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    private func row(_ title: String, detail: String? = nil, keywords: String = "", control: NSView?) -> LysSettingsRow {
        let row = LysSettingsRow(title: title, detail: detail, control: control)
        row.words = [title, detail ?? "", keywords].joined(separator: " ").lowercased()
        rows.append(row)
        return row
    }

    /// A row that is already a complete AppKit settings view.
    private func whole(_ view: NSView, words: String) -> LysSettingsRow {
        let row = LysSettingsRow(content: view)
        row.words = words.lowercased()
        rows.append(row)
        return row
    }

    private func target(_ action: @escaping (Any?) -> Void) -> LysActionTarget {
        let target = LysActionTarget(action)
        targets.append(target)
        return target
    }

    private func toggle(_ get: @escaping () -> Bool, _ set: @escaping (Bool) -> Void) -> NSSwitch {
        let control = NSSwitch()
        let t = target { sender in set((sender as? NSSwitch)?.state == .on) }
        control.target = t
        control.action = #selector(LysActionTarget.fire(_:))
        refreshers.append { control.state = get() ? .on : .off }
        return control
    }

    private func popup<T: Equatable>(_ items: [(String, T)], separatorAfter: Int? = nil, missingTitle: ((T) -> String?)? = nil, _ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> NSPopUpButton {
        let control = NSPopUpButton(frame: .zero, pullsDown: false)
        for (index, item) in items.enumerated() {
            control.addItem(withTitle: item.0)
            control.lastItem?.tag = index
            if index == separatorAfter { control.menu?.addItem(.separator()) }
        }
        let t = target { sender in
            guard let tag = (sender as? NSPopUpButton)?.selectedItem?.tag, items.indices.contains(tag) else { return }
            set(items[tag].1)
        }
        control.target = t
        control.action = #selector(LysActionTarget.fire(_:))
        refreshers.append {
            if let index = items.firstIndex(where: { $0.1 == get() }) {
                control.selectItem(withTag: index)
                control.itemArray.filter { $0.tag == -1 }.forEach(control.menu!.removeItem)
            } else if let missing = missingTitle?(get()) {
                // A value set in config.toml that the list doesn't offer stays
                // shown and selected, so choosing nothing never overwrites it.
                control.itemArray.filter { $0.tag == -1 }.forEach(control.menu!.removeItem)
                control.addItem(withTitle: missing)
                control.lastItem?.tag = -1
                control.select(control.lastItem)
            }
        }
        return control
    }

    private func segmented<T: Equatable>(_ items: [(String, T)], _ get: @escaping () -> T, _ set: @escaping (T) -> Void) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: items.map(\.0), trackingMode: .selectOne, target: nil, action: nil)
        let t = target { sender in
            guard let index = (sender as? NSSegmentedControl)?.selectedSegment, items.indices.contains(index) else { return }
            set(items[index].1)
        }
        control.target = t
        control.action = #selector(LysActionTarget.fire(_:))
        refreshers.append { control.selectedSegment = items.firstIndex { $0.1 == get() } ?? -1 }
        return control
    }

    private func sizeControl(_ range: ClosedRange<Double>, accessibility: String, _ get: @escaping () -> Double, _ set: @escaping (Double) -> Void) -> NSView {
        let slider = NSSlider(value: get(), minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        slider.isContinuous = true
        slider.setAccessibilityLabel(accessibility)
        slider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        value.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let stepper = NSStepper()
        stepper.minValue = range.lowerBound
        stepper.maxValue = range.upperBound
        stepper.increment = 1
        stepper.setAccessibilityLabel(accessibility)
        let t = target { sender in
            let raw = (sender as? NSSlider)?.doubleValue ?? (sender as? NSStepper)?.doubleValue ?? get()
            set(raw.rounded())
        }
        for control in [slider, stepper] as [NSControl] {
            control.target = t
            control.action = #selector(LysActionTarget.fire(_:))
        }
        refreshers.append {
            slider.doubleValue = get()
            stepper.doubleValue = get()
            value.stringValue = "\(Int(get())) pt"
        }
        let stack = NSStackView(views: [slider, value, stepper])
        stack.spacing = 6
        return stack
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> NSButton {
        let t = target { _ in action() }
        let control = NSButton(title: title, target: t, action: #selector(LysActionTarget.fire(_:)))
        control.bezelStyle = .rounded
        return control
    }

    // MARK: Pages

    private func buildGeneral() {
        let s = settings
        let language = row(
            String(localized: "Language"), keywords: "locale english chinese japanese",
            control: popup(AppLanguage.allCases.map { ($0.title, $0) }, { s.language }, { s.language = $0 }))
        let relaunchNote = row(
            String(localized: "Relaunch Lys to apply the language change."),
            control: button(String(localized: "Relaunch Lys")) { [weak owner] in owner?.relaunch() })
        refreshers.append { relaunchNote.isHidden = !s.languageRequiresRelaunch }
        group(String(localized: "Language"), [language, relaunchNote])

        let toolbar = row(
            String(localized: "Toolbar"), detail: "",
            keywords: "git branch bottom bar repositories every project hidden auto always",
            control: segmented([
                (String(localized: "Auto"), ToolbarVisibility.auto),
                (String(localized: "Always Show"), .always),
                (String(localized: "Hide"), .hide),
            ], { s.toolbarVisibility }, { s.toolbarVisibility = $0 }))
        refreshers.append {
            toolbar.detail = switch s.toolbarVisibility {
            case .auto: String(localized: "Shows the toolbar only in Git repositories")
            case .always: String(localized: "Shows the toolbar in every project")
            case .hide: String(localized: "Keeps the toolbar hidden")
            }
        }
        group(String(localized: "Window"), [toolbar])

        group(String(localized: "Text Editing"), [
            row(String(localized: "Wrap lines to editor width"), keywords: "editor soft wrap",
                control: toggle({ s.wrapLines }, { s.wrapLines = $0 })),
        ])
    }

    private func buildAppearance() {
        let s = settings
        let picker = LysThemePicker { s.theme = $0 }
        refreshers.append { picker.selection = s.theme }
        let darkNames = Theme.commonDarkThemes.map(\.name)
        let lightNames = Theme.commonLightThemes.map(\.name)
        group(String(localized: "Theme"), [
            row(String(localized: "Appearance"), keywords: "theme light dark system mode", control: picker),
            row(String(localized: "Dark theme"), keywords: "colours colors palette",
                control: popup(darkNames.map { ($0, $0) }, missingTitle: { $0 }, { s.themeDark }, { s.themeDark = $0 })),
            row(String(localized: "Light theme"), keywords: "colours colors palette",
                control: popup(lightNames.map { ($0, $0) }, missingTitle: { $0 }, { s.themeLight }, { s.themeLight = $0 })),
        ])

        let families = TerminalFont.selectableFamilies()
        let familyItems = [("\(TerminalFont.bundledFamily) (Bundled)", "")] + families.dropFirst().map { ($0, $0) }
        let preview = LysFontPreview()
        refreshers.append {
            preview.previewFont = TerminalFont.resolve(family: s.fontFamily, size: CGFloat(s.fontSize))
            preview.thicken = s.fontThicken
        }
        group(String(localized: "Font"), [
            row(String(localized: "Family"), keywords: "font typeface monospace",
                control: popup(familyItems, separatorAfter: 0, missingTitle: { $0.isEmpty ? nil : $0 }, { s.fontFamily }, { s.fontFamily = $0 })),
            row(String(localized: "Size"), keywords: "font size points",
                control: sizeControl(AppSettings.fontSizeRange, accessibility: String(localized: "Font size"), { s.fontSize }, { s.fontSize = $0 })),
            row(String(localized: "Sidebar font size"), keywords: "sidebar text size",
                control: sizeControl(AppSettings.sidebarFontSizeRange, accessibility: String(localized: "Sidebar font size"), { s.sidebarFontSize }, { s.sidebarFontSize = $0 })),
            whole(preview, words: "preview font sample"),
        ])
    }

    private func buildTerminal() {
        let s = settings
        var items: [NSView] = []
        if TerminalBackend.selectable.count > 1 {
            let picker = LysBackendPicker { s.terminalBackend = $0 }
            refreshers.append { picker.selection = s.terminalBackend }
            items.append(row(
                String(localized: "Backend"), detail: String(localized: "Changes apply to new terminals"),
                keywords: "renderer ghostty alacritty engine", control: picker))
        }
        let shape = TerminalCursorShapeSettingsView(frame: .zero)
        shape.changeHandler = { s.cursorShape = $0 }
        refreshers.append { shape.apply(shape: s.cursorShape) }
        let blink = TerminalCursorBlinkingSettingsView(frame: .zero)
        blink.changeHandler = { s.cursorBlinking = $0 }
        refreshers.append { blink.apply(isBlinking: s.cursorBlinking) }
        items += [
            whole(shape, words: "cursor shape block bar underline"),
            whole(blink, words: "cursor blinking blink"),
            row(String(localized: "Thicken font strokes"),
                detail: String(localized: "Renders terminal text with slightly heavier strokes, like classic macOS font smoothing"),
                keywords: "font smoothing bold", control: toggle({ s.fontThicken }, { s.fontThicken = $0 })),
            row(String(localized: "Use Option as Alt/Meta"),
                detail: String(localized: "Sends Option-key combinations to terminal programs as Meta shortcuts instead of macOS text input"),
                keywords: "keyboard option alt meta", control: toggle({ s.macosOptionAsAlt }, { s.macosOptionAsAlt = $0 })),
            row(String(localized: "Restore session history on relaunch"),
                detail: String(localized: "Reopened terminals show their previous scrollback above a fresh shell"),
                keywords: "scrollback history restore", control: toggle({ s.restoreTerminalHistory }, { s.restoreTerminalHistory = $0 })),
        ]
        group(String(localized: "Terminal"), items)
    }

    private func buildAgents() {
        let s = settings
        let ai = AgentCLISupportSettingsView(frame: .zero)
        ai.changeHandler = { try s.setAIEnabled($0) }
        refreshers.append { ai.apply(isEnabled: s.aiEnabled) }
        group(String(localized: "Automation"), [whole(ai, words: "ai agents skill claude codex automation")])
    }

    private func buildEmbedded(_ view: NSView, keywords: String) {
        group(nil, [whole(view, words: keywords)])
    }

    private func buildAdvanced() {
        let s = settings
        let updater = Updater.shared
        if updater.isAvailable {
            let check = button(String(localized: "Check for Updates…")) { updater.checkForUpdates() }
            refreshers.append { check.isEnabled = updater.canCheckForUpdates }
            group(String(localized: "Updates"), [
                row(String(localized: "Automatically check for updates"), keywords: "sparkle update",
                    control: toggle({ updater.automaticallyChecksForUpdates }, { updater.automaticallyChecksForUpdates = $0 })),
                row(String(localized: "Check now"), keywords: "update version", control: check),
            ])
        }
        let reset = button(String(localized: "Reset to Defaults")) { s.resetToDefaults() }
        refreshers.append {
            reset.isEnabled = !(s.fontFamily.isEmpty
                && s.fontSize == AppSettings.defaultFontSize
                && s.sidebarFontSize == AppSettings.defaultSidebarFontSize
                && !s.fontThicken && s.cursorShape == .block && s.cursorBlinking
                && !s.macosOptionAsAlt && s.language == .system && s.theme == .system
                && s.themeDark == Theme.defaultDarkThemeName && s.themeLight == Theme.defaultLightThemeName
                && s.toolbarVisibility == AppSettings.defaultToolbarVisibility
                && !s.wrapLines && !s.restoreTerminalHistory && !s.aiEnabled
                && s.terminalBackend == .fallback)
        }
        group(String(localized: "Reset"), [
            row(String(localized: "Reset to defaults"),
                detail: String(localized: "Puts language, appearance, font, terminal and editing settings back to their defaults, and turns off agent support, which removes the Lys skill. Hosts and port forwards stay."),
                keywords: "reset defaults", control: reset),
        ])
    }
}

/// A settings row: title and detail on the left, the control on the right.
@MainActor
private final class LysSettingsRow: NSView {
    var words = ""
    /// A 1px line at 7% of the text colour above the row.
    var showsTopDivider = false {
        didSet { needsDisplay = true }
    }
    var isHighlighted = false {
        didSet { needsDisplay = true }
    }
    var detail: String? {
        get { detailLabel.stringValue }
        set {
            detailLabel.stringValue = newValue ?? ""
            detailLabel.isHidden = (newValue ?? "").isEmpty
        }
    }
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")

    init(title: String, detail: String?, control: NSView?) {
        super.init(frame: .zero)
        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13.5)
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        self.detail = detail
        let text = NSStackView(views: [titleLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.detachesHiddenViews = true
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // As short as its text and control allow, text centred on the row.
        let hug = heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        var constraints = [
            text.leadingAnchor.constraint(equalTo: leadingAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 11),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            hug,
        ]
        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(control)
            constraints += [
                control.trailingAnchor.constraint(equalTo: trailingAnchor),
                control.centerYAnchor.constraint(equalTo: centerYAnchor),
                control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
                control.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -8),
                text.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -16),
            ]
        } else {
            constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    /// Wraps a view that already lays out its own title and control.
    init(content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 11),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -11),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // Views sized by their width (the hosts table's note) re-measure.
        subviews.forEach { $0.invalidateIntrinsicContentSize() }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if showsTopDivider {
            LysSettingsColors.divider.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        }
        guard isHighlighted else { return }
        let rect = bounds.insetBy(dx: -8, dy: 2)
        let path = NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8)
        NSColor.controlAccentColor.withAlphaComponent(0.13).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.28).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Holds a closure as a target-action target.
private final class LysActionTarget: NSObject {
    private let action: (Any?) -> Void
    init(_ action: @escaping (Any?) -> Void) { self.action = action }
    @objc func fire(_ sender: Any?) { action(sender) }
}

// MARK: - Theme picker

/// One preview per appearance, as System Settings does.
@MainActor
private final class LysThemePicker: NSStackView {
    var selection: AppTheme = .system {
        didSet { options.forEach { $0.isSelected = $0.theme == selection } }
    }
    private var options: [LysThemeOption] = []

    init(select: @escaping (AppTheme) -> Void) {
        super.init(frame: .zero)
        spacing = 4
        for theme in AppTheme.allCases {
            let option = LysThemeOption(theme: theme) { select(theme) }
            options.append(option)
            addArrangedSubview(option)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
private final class LysThemeOption: NSView {
    let theme: AppTheme
    var isSelected = false {
        didSet {
            needsDisplay = true
            label.font = .systemFont(ofSize: 12, weight: isSelected ? .semibold : .regular)
            label.textColor = isSelected ? .labelColor : .secondaryLabelColor
            setAccessibilitySelected(isSelected)
        }
    }
    private let select: () -> Void
    private let preview: LysMiniWindow
    private let label = NSTextField(labelWithString: "")

    init(theme: AppTheme, select: @escaping () -> Void) {
        self.theme = theme
        self.select = select
        preview = LysMiniWindow(theme: theme)
        super.init(frame: .zero)
        label.stringValue = theme.title
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        for view in [preview, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            preview.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            preview.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            preview.widthAnchor.constraint(equalToConstant: 76),
            preview.heightAnchor.constraint(equalToConstant: 50),
            label.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 4),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(theme.title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { select() }
    }
    override func accessibilityPerformPress() -> Bool { select(); return true }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

/// A miniature Lys window in one appearance's real colours; System splits
/// light and dark down the middle.
@MainActor
private final class LysMiniWindow: NSView {
    private let theme: AppTheme

    init(theme: AppTheme) {
        self.theme = theme
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        switch theme {
        case .light: paint(dark: false, in: bounds)
        case .dark: paint(dark: true, in: bounds)
        case .system:
            paint(dark: false, in: bounds)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)).addClip()
            paint(dark: true, in: bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.labelColor.withAlphaComponent(0.15).setStroke()
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 7, yRadius: 7)
        edge.lineWidth = 0.5
        edge.stroke()
    }

    private func paint(dark: Bool, in rect: NSRect) {
        let colours = Theme.terminal(dark: dark)
        let text = colours.foregroundNSColor
        let cursor = colours.cursorNSColor
        colours.backgroundNSColor.setFill()
        rect.fill()
        Theme.sidebarFill(dark: dark).setFill()
        NSRect(x: 0, y: 0, width: 22, height: rect.height).fill()
        for (index, hex) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 5 + CGFloat(index) * 6, y: 5, width: 3.5, height: 3.5)).fill()
        }
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ colour: NSColor) {
            colour.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: 2.5), xRadius: 1, yRadius: 1).fill()
        }
        bar(5, 15, 11, text.withAlphaComponent(0.35))
        bar(5, 20.5, 8, text.withAlphaComponent(0.35))
        bar(5, 26, 11, text.withAlphaComponent(0.35))
        text.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: NSRect(x: 27, y: 5, width: 14, height: 5), xRadius: 1.5, yRadius: 1.5).fill()
        bar(27, 15, 3, cursor)
        bar(32, 15, 22, text.withAlphaComponent(0.8))
        bar(27, 21, 30, text.withAlphaComponent(0.45))
        bar(27, 27, 16, text.withAlphaComponent(0.45))
        bar(27, 33, 3, cursor)
        bar(32, 33, 7, text.withAlphaComponent(0.8))
    }
}

// MARK: - Backend picker

/// Each terminal engine as a card listing its strengths and limits.
@MainActor
private final class LysBackendPicker: NSStackView {
    var selection: TerminalBackend = .fallback {
        didSet { cards.forEach { $0.isSelected = $0.backend == selection } }
    }
    private var cards: [LysBackendCard] = []

    init(select: @escaping (TerminalBackend) -> Void) {
        super.init(frame: .zero)
        spacing = 6
        alignment = .top
        for backend in TerminalBackend.selectable {
            let card = LysBackendCard(backend: backend) { select(backend) }
            cards.append(card)
            addArrangedSubview(card)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
private final class LysBackendCard: NSView {
    let backend: TerminalBackend
    var isSelected = false {
        didSet { needsDisplay = true; setAccessibilitySelected(isSelected) }
    }
    private let select: () -> Void

    init(backend: TerminalBackend, select: @escaping () -> Void) {
        self.backend = backend
        self.select = select
        super.init(frame: .zero)
        let icon = NSImageView(image: NSImage(named: backend.settingsIconName) ?? NSImage())
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let name = NSTextField(labelWithString: backend.displayName)
        name.font = .systemFont(ofSize: 12.5)
        let header = NSStackView(views: [icon, name])
        header.spacing = 6
        let stack = NSStackView(views: [header])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        for highlight in backend.settingsHighlights {
            let mark = NSImageView(image: NSImage(
                systemSymbolName: highlight.isPositive ? "checkmark.circle.fill" : "exclamationmark.circle.fill",
                accessibilityDescription: nil) ?? NSImage())
            mark.contentTintColor = highlight.isPositive ? .systemGreen : .systemOrange
            mark.symbolConfiguration = .init(pointSize: 10, weight: .regular)
            let text = NSTextField(labelWithString: highlight.title)
            text.font = .systemFont(ofSize: 11)
            mark.setContentCompressionResistancePriority(.required, for: .horizontal)
            let line = NSStackView(views: [mark, text])
            line.spacing = 4
            stack.addArrangedSubview(line)
        }
        stack.setCustomSpacing(6, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 150),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(backend.displayName)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { select() }
    }
    override func accessibilityPerformPress() -> Bool { select(); return true }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.labelColor.withAlphaComponent(0.12).setStroke()
            path.lineWidth = 0.5
        }
        path.stroke()
    }
}

// MARK: - Font preview

/// Font preview that honours font-thicken: Ghostty thickens by turning on
/// CoreText font smoothing, so this draws the same way.
@MainActor
final class LysFontPreview: NSView {
    var previewFont: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular) {
        didSet { needsDisplay = true; invalidateIntrinsicContentSize() }
    }
    var thicken = false {
        didSet { needsDisplay = true }
    }

    private let lines: [(text: String, bold: Bool)] = [
        ("lys ❯ echo \"the quick brown fox\" 0O 1lI", false),
        ("\u{E0A0} main \u{E0B0} ~/dev/lys \u{E711} \u{F024B} \u{F0A7D}", false),
        ("bold — permission denied (os error 13)", true),
    ]
    private let lineSpacing: CGFloat = 6

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(lines.map(\.text).joined(separator: "\n"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let lineHeight = ceil(previewFont.boundingRectForFont.height)
        return NSSize(width: NSView.noIntrinsicMetric,
                      height: CGFloat(lines.count) * lineHeight + CGFloat(lines.count - 1) * lineSpacing)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Ghostty's CoreText glyph path: font-thicken == shouldSmoothFonts.
        ctx.setAllowsFontSmoothing(true)
        ctx.setShouldSmoothFonts(thicken)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        let lineHeight = ceil(previewFont.boundingRectForFont.height)
        var y: CGFloat = 0
        for (text, bold) in lines {
            let font = bold ? NSFontManager.shared.convert(previewFont, toHaveTrait: .boldFontMask) : previewFont
            (text as NSString).draw(at: NSPoint(x: 0, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
            y += lineHeight + lineSpacing
        }
    }
}
