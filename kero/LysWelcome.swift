import AppKit

/// The welcome window: how the sidebar shows hosts and tmux sessions, the
/// agent skill, and adding a host. It opens by itself only on a fresh install
/// and from Help > Welcome to Lys… at any time. Nothing is written to disk
/// unless a button that says so is pressed.
@MainActor
enum LysWelcome {
    private static let completedKey = "LysWelcomeCompleted"
    /// Set while the window is open, so quitting halfway brings it back.
    private static let pendingKey = "LysWelcomePending"
    private static var controller: LysWelcomeWindowController?

    static func showIfNeeded() {
        let defaults = UserDefaults.standard
        // Debug: launch with -LysShowWelcome YES to see it on any setup.
        let forced = defaults.bool(forKey: "LysShowWelcome")
        guard forced || (!defaults.bool(forKey: completedKey)
            && (LysMigration.isFreshInstall || defaults.bool(forKey: pendingKey)))
        else { return }
        if !forced { defaults.set(true, forKey: pendingKey) }
        show()
    }

    static func show() {
        let controller = controller ?? LysWelcomeWindowController()
        self.controller = controller
        controller.showWindow(nil)
        controller.window?.center()
        NSApp.activate()
    }

    fileprivate static func finished() {
        UserDefaults.standard.set(true, forKey: completedKey)
        UserDefaults.standard.removeObject(forKey: pendingKey)
        controller = nil
    }
}

// MARK: - Window

@MainActor
private final class LysWelcomeWindowController: NSWindowController, NSWindowDelegate {
    private enum Step: Int, CaseIterable { case sidebar, skill, host }

    private var step: Step = .sidebar
    private let content = NSView()
    private let dots = NSStackView()
    private let backButton = NSButton()
    private let secondaryButton = NSButton()
    private let primaryButton = NSButton()
    private let skipButton = NSButton()

    private var skillPanel: WelcomePanel?
    private var skillMessage = NSTextField(wrappingLabelWithString: "")
    private var hostAddressField = NSTextField()
    private var hostNameField = NSTextField()
    private var hostMessage = NSTextField(wrappingLabelWithString: "")
    private var hostAdded = false
    private var isWorking = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = String(localized: "Welcome to Lys")
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        window.delegate = self
        build()
        show(.sidebar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        LysWelcome.finished()
    }

    private func build() {
        guard let root = window?.contentView else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        dots.orientation = .horizontal
        dots.spacing = 6
        for _ in Step.allCases {
            let dot = WelcomeDot()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
            dots.addArrangedSubview(dot)
        }

        configure(skipButton, title: String(localized: "Skip setup"), action: #selector(skip))
        skipButton.isBordered = false
        skipButton.contentTintColor = .secondaryLabelColor
        configure(backButton, title: String(localized: "Back"), action: #selector(back))
        configure(secondaryButton, title: "", action: #selector(secondary))
        configure(primaryButton, title: "", action: #selector(primary))
        primaryButton.keyEquivalent = "\r"

        let footer = NSStackView(views: [dots, skipButton, NSView(), backButton, secondaryButton, primaryButton])
        footer.orientation = .horizontal
        footer.spacing = 10
        footer.alignment = .centerY
        footer.setCustomSpacing(18, after: dots)
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 44),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 40),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -40),
            content.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -20),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
        ])
    }

    private func configure(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.target = self
        button.action = action
    }

    // MARK: Steps

    private func show(_ step: Step) {
        self.step = step
        content.subviews.forEach { $0.removeFromSuperview() }
        let page: NSView
        switch step {
        case .sidebar: page = sidebarPage()
        case .skill: page = skillPage()
        case .host: page = hostPage()
        }
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: content.topAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
        ])
        // Rows laid out before the page joined the window miss their padding.
        if step == .skill { refreshSkillRows() }
        updateFooter()
    }

    private func updateFooter() {
        for (index, dot) in dots.arrangedSubviews.enumerated() {
            (dot as? WelcomeDot)?.isCurrent = index == step.rawValue
        }
        backButton.isHidden = step == .sidebar
        skipButton.isHidden = step == .host && hostAdded
        switch step {
        case .sidebar:
            secondaryButton.isHidden = true
            primaryButton.title = String(localized: "Continue")
        case .skill:
            let installed = AppSettings.shared.aiEnabled
            secondaryButton.isHidden = installed
            secondaryButton.title = String(localized: "Not now")
            primaryButton.title = installed ? String(localized: "Continue") : String(localized: "Install")
        case .host:
            secondaryButton.isHidden = hostAdded
            secondaryButton.title = String(localized: "Skip for now")
            primaryButton.title = hostAdded
                ? String(localized: "Start using Lys") : String(localized: "Add host")
        }
        primaryButton.isEnabled = !isWorking
    }

    private func sidebarPage() -> NSView {
        // Drawing on the left, text on the right.
        let illustration = WelcomeSidebarIllustration()
        illustration.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let text = page(
            heading: String(localized: "Every host in one sidebar"),
            body: [
                String(localized: "Lys lists this Mac and each host you reach over ssh. Under each host are its tmux sessions, and the Claude agents running in them. A blue dot means an agent is working."),
                String(localized: "Sessions keep running when you close Lys, and come back after a restart. Right-click a host, session or agent for New Claude Agent, Move to Session, Close Window and more."),
            ],
            textWidth: 282)
        // The column must be as wide as the labels wrap to, or lines are cut.
        text.widthAnchor.constraint(equalToConstant: 282).isActive = true
        let row = NSStackView(views: [illustration, text])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 28
        row.edgeInsets = NSEdgeInsets(top: 36, left: 0, bottom: 0, right: 0)
        return row
    }

    private func skillPage() -> NSView {
        let panel = WelcomePanel(title: String(localized: "Lys adds"))
        skillPanel = panel
        refreshSkillRows()
        skillMessage = NSTextField(wrappingLabelWithString: String(
            localized: "Nothing else changes. Turn it off any time with the AI setting in Settings."))
        skillMessage.font = .systemFont(ofSize: 12)
        skillMessage.textColor = .secondaryLabelColor
        return page(
            heading: String(localized: "Let your agents use Lys"),
            body: [String(localized: "The Lys skill teaches coding agents such as Claude Code and Codex to open panes, start other agents, wait for them and read their results.")],
            bottom: [panel, skillMessage])
    }

    private func refreshSkillRows() {
        guard let panel = skillPanel else { return }
        var rows: [(String, String, String)] = []
        let names: [KeroAutomationSkill.Destination: String] = [
            .claude: "Claude Code",
            .universal: String(localized: "Codex, Gemini and other agents"),
        ]
        if let status = try? KeroAutomationSkill.status(destinations: [.claude, .universal]) {
            for item in status {
                rows.append((abbreviate(item.url.path), names[item.destination] ?? "", label(for: item.state)))
            }
        }
        for integration in KeroAgentIntegrations.availableDestinations() {
            rows.append((
                abbreviate(integration.url.path),
                String(localized: "\(integration.kind.rawValue) status updates"),
                integration.installed ? String(localized: "Installed") : String(localized: "Not installed")))
        }
        panel.setRows(rows)
    }

    private func label(for state: KeroAutomationSkill.InstallationState) -> String {
        switch state {
        case .missing: String(localized: "Not installed")
        case .current: String(localized: "Installed")
        case .updateAvailable: String(localized: "Update available")
        case .unmanaged: String(localized: "Added by hand")
        case .modified: String(localized: "Changed, left as it is")
        }
    }

    private func hostPage() -> NSView {
        hostAddressField = field(placeholder: "me@devbox")
        hostNameField = field(placeholder: String(localized: "devbox"))
        hostAddressField.target = self
        hostAddressField.action = #selector(primary)
        // Both fields on one row, each with its label above.
        func column(_ title: String, _ field: NSTextField, width: CGFloat) -> NSStackView {
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            let stack = NSStackView(views: [label(title), field])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 5
            return stack
        }
        let grid = NSStackView(views: [
            column(String(localized: "Address"), hostAddressField, width: 240),
            column(String(localized: "Name (optional)"), hostNameField, width: 160),
        ])
        grid.orientation = .horizontal
        grid.alignment = .top
        grid.spacing = 12

        hostMessage = NSTextField(wrappingLabelWithString: "")
        hostMessage.font = .systemFont(ofSize: 12)
        hostMessage.textColor = .secondaryLabelColor
        hostMessage.isHidden = true

        var body = [String(localized: "Add a machine you reach over ssh. Lys uses your ssh keys and ~/.ssh/config, and never asks for a password.")]
        if !SSHConfigAliases.shared.configuredHosts().isEmpty {
            body.append(String(localized: "Hosts in your ~/.ssh/config are in the sidebar already, so you only need this for others."))
        }
        return page(
            heading: String(localized: "Add a host"),
            body: body,
            bottom: [grid, hostMessage])
    }

    // MARK: Actions

    @objc private func primary() {
        guard !isWorking else { return }
        switch step {
        case .sidebar:
            show(.skill)
        case .skill:
            if AppSettings.shared.aiEnabled { return show(.host) }
            do {
                try AppSettings.shared.setAIEnabled(true)
                refreshSkillRows()
                skillMessage.stringValue = String(localized: "Installed. Agents started from now on can use it.")
                updateFooter()
            } catch {
                skillMessage.stringValue = error.localizedDescription
                skillMessage.textColor = .systemRed
            }
        case .host:
            if hostAdded { return close() }
            addHost()
        }
    }

    @objc private func secondary() {
        switch step {
        case .sidebar: break
        case .skill: show(.host)
        case .host: close()
        }
    }

    @objc private func back() {
        if let previous = Step(rawValue: step.rawValue - 1) { show(previous) }
    }

    @objc private func skip() { close() }

    private func addHost() {
        let destination = hostAddressField.stringValue.trimmingCharacters(in: .whitespaces)
        if destination.isEmpty {
            return showHostMessage(String(localized: "Enter the address, such as user@host."), isProblem: true)
        }
        var name = hostNameField.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            // devbox from me@devbox.example.com
            let host = destination.split(separator: "@").last.map(String.init) ?? destination
            name = host.split(separator: ".").first.map(String.init) ?? host
        }
        let host = HostDefinition(name: name, destination: destination)
        isWorking = true
        updateFooter()
        showHostMessage(String(localized: "Checking \(destination)…"), isProblem: false)
        Task { @MainActor [weak self] in
            let problem = await HostStore.shared.validateAndSave(host, replacing: nil, folder: nil)
            guard let self else { return }
            self.isWorking = false
            if let problem {
                self.showHostMessage(problem, isProblem: true)
            } else {
                self.hostAdded = true
                self.hostAddressField.isEnabled = false
                self.hostNameField.isEnabled = false
                self.showHostMessage(
                    String(localized: "Added \(name). It shows in the sidebar, with its tmux sessions once Lys connects."),
                    isProblem: false)
            }
            self.updateFooter()
        }
    }

    private func showHostMessage(_ text: String, isProblem: Bool) {
        hostMessage.stringValue = text
        hostMessage.textColor = isProblem ? .systemRed : .secondaryLabelColor
        hostMessage.isHidden = false
    }

    // MARK: Building blocks

    private func page(heading: String, body: [String], top: NSView? = nil, bottom: [NSView] = [],
                      textWidth: CGFloat = 560) -> NSView {
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 22, weight: .semibold)
        var views: [NSView] = []
        if let top {
            // Centred across the page.
            let holder = NSView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(top)
            NSLayoutConstraint.activate([
                top.topAnchor.constraint(equalTo: holder.topAnchor),
                top.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                top.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            ])
            views.append(holder)
        }
        views.append(title)
        for paragraph in body {
            let text = NSTextField(wrappingLabelWithString: paragraph)
            text.font = .systemFont(ofSize: 13)
            text.textColor = .secondaryLabelColor
            text.preferredMaxLayoutWidth = textWidth
            views.append(text)
        }
        views.append(contentsOf: bottom)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        if top != nil, let holder = views.first {
            stack.setCustomSpacing(22, after: holder)
            holder.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let last = views.dropLast(bottom.count).last, !bottom.isEmpty {
            stack.setCustomSpacing(18, after: last)
        }
        for view in views where view is NSTextField || view is WelcomePanel {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func field(placeholder: String) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.controlSize = .large
        field.font = .systemFont(ofSize: 13)
        return field
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13)
        return label
    }

    private func abbreviate(_ path: String) -> String {
        let home = LysHome.url.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Step dots

@MainActor
private final class WelcomeDot: NSView {
    var isCurrent = false { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 3.5
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateLayer() {
        layer?.backgroundColor = (isCurrent ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).cgColor
    }
}

// MARK: - Panel

/// A titled group of rows with dividers, as Kero 2's Settings draws them.
@MainActor
private final class WelcomePanel: NSView {
    private let rowsStack = NSStackView()

    init(title: String) {
        super.init(frame: .zero)
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 12, weight: .semibold)
        heading.textColor = .secondaryLabelColor
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 12
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(rowsStack)
        box.translatesAutoresizingMaskIntoConstraints = false
        let outer = NSStackView(views: [heading, box])
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 6
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor),
            box.widthAnchor.constraint(equalTo: outer.widthAnchor),
            rowsStack.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            rowsStack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
            rowsStack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16),
            rowsStack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16),
        ])
        self.box = box
    }

    private weak var box: NSView?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColours()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColours()
    }

    private func updateColours() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            box?.layer?.backgroundColor = (dark
                ? NSColor.white.withAlphaComponent(0.07)
                : NSColor.black.withAlphaComponent(0.045)).cgColor
            for divider in rowsStack.arrangedSubviews where divider.identifier?.rawValue == "divider" {
                divider.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
            }
        }
    }

    /// Each row: path, what it is for, and its state on the right.
    func setRows(_ rows: [(path: String, detail: String, state: String)]) {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let divider = NSView()
                divider.identifier = NSUserInterfaceItemIdentifier("divider")
                divider.wantsLayer = true
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
                rowsStack.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
            let path = NSTextField(labelWithString: row.path)
            path.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            path.lineBreakMode = .byTruncatingMiddle
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let detail = NSTextField(labelWithString: row.detail)
            detail.font = .systemFont(ofSize: 12)
            detail.textColor = .secondaryLabelColor
            let left = NSStackView(views: [path, detail])
            left.orientation = .vertical
            left.alignment = .leading
            left.spacing = 2
            let state = NSTextField(labelWithString: row.state)
            state.font = .systemFont(ofSize: 12, weight: .medium)
            state.textColor = row.state == String(localized: "Installed") ? .systemGreen : .secondaryLabelColor
            state.setContentHuggingPriority(.required, for: .horizontal)
            let line = NSStackView(views: [left, NSView(), state])
            line.orientation = .horizontal
            line.alignment = .centerY
            line.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSView()
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(line)
            NSLayoutConstraint.activate([
                line.topAnchor.constraint(equalTo: cell.topAnchor, constant: 9),
                line.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -9),
                line.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            ])
            rowsStack.addArrangedSubview(cell)
            cell.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
        updateColours()
    }
}

// MARK: - Sidebar drawing

/// The real sidebar row views with made-up hosts, sessions and agents, so the
/// drawing always matches the app. It takes no clicks and shows no hover.
@MainActor
private final class WelcomeSidebarIllustration: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        let fontSize = 13.0
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 1
        rows.translatesAutoresizingMaskIntoConstraints = false

        func machine(_ machine: SidebarMachine, _ state: SidebarMachineHeaderView.State,
                     agents: Int, collapsed: Bool = false) {
            let view = SidebarMachineHeaderView()
            view.configure(machine: machine, state: state, isFocused: false,
                           agentCount: agents, isCollapsed: collapsed, fontSize: fontSize)
            add(view)
        }
        func session(_ name: String) {
            let view = SidebarTmuxSessionHeadingView()
            view.configure(name: name, fontSize: fontSize)
            add(view)
        }
        func agent(_ session: String, _ index: Int, _ name: String, working: Bool, shown: Bool = false) {
            let view = SidebarAgentRowView()
            view.configure(
                agent: TmuxAgent(sessionName: session, windowIndex: index, paneID: "%\(index)",
                                 name: name, isTitled: true, isWorking: working),
                isShown: shown, isFocused: false, fontSize: fontSize)
            add(view)
        }
        func add(_ view: NSView) {
            rows.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }

        machine(.local, .connected, agents: 1)
        session("main")
        agent("main", 1, String(localized: "fix login tests"), working: true, shown: true)
        machine(.illustration(label: "devbox"), .connected, agents: 2)
        session("api")
        agent("api", 1, String(localized: "review pull request"), working: false)
        agent("api", 2, String(localized: "update docs"), working: true)
        machine(.illustration(label: "buildbox"), .connected, agents: 3, collapsed: true)

        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        removeTracking(in: self)
    }

    private func removeTracking(in view: NSView) {
        for area in view.trackingAreas { view.removeTrackingArea(area) }
        view.subviews.forEach(removeTracking)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColours()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateColours()
    }

    private func updateColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.sidebar.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
