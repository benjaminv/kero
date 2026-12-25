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
private final class LysWelcomeWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private enum Step: Int, CaseIterable { case sidebar, skill, host }

    /// Every step shares one size, so the footer never moves. The content
    /// runs under the hidden title bar, so this is the whole window.
    private static let contentSize = NSSize(width: 600, height: 408)
    private static let inset: CGFloat = 28

    private var step: Step = .sidebar
    private let content = NSView()
    private let dots = NSStackView()
    private let backButton = NSButton()
    private let secondaryButton = NSButton()
    private let primaryButton = NSButton()

    private var skillCard: WelcomeCard?
    private var skillMessage = NSTextField(wrappingLabelWithString: "")
    private var hostAddressField = NSTextField()
    private var hostNameField = NSTextField()
    private var hostMessage = NSTextField(wrappingLabelWithString: "")
    private var hostResultIcon = NSImageView()
    private var hostAdded = false
    private var hostTested = false
    private var hasConfiguredHosts = false
    private var hostTestFailed = false
    private var nameEdited = false
    private var hostTestButton = NSButton()
    private var isWorking = false

    init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        // Kept for the Window menu and accessibility; the page says it instead.
        window.title = String(localized: "Welcome to Lys")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        window.delegate = self
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isTerminating = true }
        }
        build()
        show(.sidebar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) {
        // AppKit closes every window on quit; quitting halfway is not finishing,
        // so the pending flag stays and the window comes back next launch.
        guard !isTerminating else { return }
        terminateObserver.map(NotificationCenter.default.removeObserver)
        LysWelcome.finished()
    }

    private var isTerminating = false
    private var terminateObserver: NSObjectProtocol?

    private func build() {
        guard let root = window?.contentView else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        dots.orientation = .horizontal
        dots.spacing = 6
        for _ in Step.allCases {
            let dot = WelcomeDot()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 6).isActive = true
            dots.addArrangedSubview(dot)
        }

        configure(backButton, title: String(localized: "Back"), action: #selector(back))
        configure(secondaryButton, title: "", action: #selector(secondary))
        configure(primaryButton, title: "", action: #selector(primary))

        // Back on the leading edge, the dots centred, the choices trailing.
        for button in [backButton, secondaryButton, primaryButton] {
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        }
        let choices = NSStackView(views: [secondaryButton, primaryButton])
        choices.orientation = .horizontal
        choices.spacing = 12
        for view in [backButton, dots, choices] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }

        // Push buttons draw 6 pt inside their frame; offset so the bezels
        // line up with the content edges.
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.inset),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -56),
            backButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset - 6),
            backButton.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -30),
            dots.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            choices.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.inset + 6),
            choices.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
        ])
    }

    private func configure(_ button: NSButton, title: String, action: Selector) {
        button.title = title
        button.bezelStyle = .push
        button.controlSize = .regular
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
        var constraints = [
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ]
        // Every step starts at the same top edge.
        constraints.append(page.topAnchor.constraint(equalTo: content.topAnchor))
        NSLayoutConstraint.activate(constraints)
        updateFooter()
        if step == .host, !hostAdded { window?.makeFirstResponder(hostAddressField) }
    }

    private func updateFooter() {
        for (index, dot) in dots.arrangedSubviews.enumerated() {
            (dot as? WelcomeDot)?.isCurrent = index == step.rawValue
        }
        backButton.isHidden = step == .sidebar
        secondaryButton.keyEquivalent = ""
        primaryButton.keyEquivalent = "\r"
        switch step {
        case .sidebar:
            secondaryButton.isHidden = true
            primaryButton.title = String(localized: "Continue")
        case .skill:
            let installed = AppSettings.shared.aiEnabled
            secondaryButton.isHidden = installed
            secondaryButton.title = String(localized: "Not Now")
            primaryButton.title = installed ? String(localized: "Continue") : String(localized: "Install")
        case .host:
            // Not Now only while Lys has no host at all; with any, the step is done.
            secondaryButton.isHidden = true
            primaryButton.title = hostAdded || hasConfiguredHosts ? String(localized: "Done") : String(localized: "Not Now")
            let hasAddress = !trimmedAddress.isEmpty
            hostTestButton.title = !hostTested ? String(localized: "Test")
                : hostTestFailed ? String(localized: "Add Anyway") : String(localized: "Add")
            hostTestButton.isEnabled = hasAddress && !isWorking && !hostAdded
            // Return tests or adds while there is an address, never closes.
            if hasAddress && !hostAdded {
                primaryButton.keyEquivalent = ""
                hostTestButton.keyEquivalent = "\r"
            } else {
                hostTestButton.keyEquivalent = ""
            }
        }
        primaryButton.isEnabled = !isWorking
    }

    func controlTextDidChange(_ obj: Notification) {
        guard step == .host else { return }
        if obj.object as? NSTextField === hostNameField {
            // Once the user types a name, the address never replaces it.
            nameEdited = !hostNameField.stringValue.isEmpty
        } else {
            // A changed address has not been tested; its old result goes too.
            hostTested = false
            if !isWorking { showHostMessage("", kind: .progress) }
            if !nameEdited { hostNameField.stringValue = Self.suggestedName(for: trimmedAddress) ?? "" }
        }
        updateFooter()
    }

    /// One plain sentence per outcome, never ssh's own wording.
    private static func testResult(_ outcome: (succeeded: Bool, message: String), address: String) -> String {
        let host = address.split(separator: "@", maxSplits: 1).last.map(String.init) ?? address
        if outcome.succeeded { return String(localized: "Connected to \(host).") }
        let text = outcome.message
        if text.contains("Could not resolve hostname") {
            return String(localized: "Lys can't find \(host). Check the address.")
        }
        if text.contains("timed out") || text.contains("Connection refused") || text.contains("No route to host") {
            return String(localized: "\(host) didn't answer. It may be offline.")
        }
        if text.contains("doesn't know this host's key") {
            return String(localized: "\(host) is new to ssh. Connect once in Terminal to accept its key.")
        }
        if text.contains("key has changed") {
            return String(localized: "\(host)'s key has changed. Check it in Terminal first.")
        }
        if text.contains("couldn't log in with your keys") {
            return String(localized: "\(host) didn't accept your ssh keys.")
        }
        return String(localized: "Lys couldn't connect to \(host).")
    }

    private var trimmedAddress: String {
        hostAddressField.stringValue.trimmingCharacters(in: .whitespaces)
    }

    /// devbox from me@devbox.example.com; an IP address is kept whole.
    /// Nil without a user.
    static func suggestedName(for address: String) -> String? {
        let parts = address.split(separator: "@", maxSplits: 1)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        let host = String(parts[1])
        let isAddress = host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        return isAddress ? host : host.split(separator: ".").first.map(String.init) ?? host
    }

    // MARK: Pages

    private func sidebarPage() -> NSView {
        let mock = WelcomeAppMock()
        let title = heading(String(localized: "Welcome to Lys"))
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let intro = NSTextField(wrappingLabelWithString: String(
            localized: "A terminal workspace for your Mac, your servers and the coding agents on them."))
        intro.font = .systemFont(ofSize: 13)
        intro.textColor = .secondaryLabelColor
        intro.isSelectable = false
        intro.preferredMaxLayoutWidth = 220
        let points: [(String, String, String)] = [
            ("server.rack", String(localized: "All your machines"),
             String(localized: "This Mac and the SSH hosts you connect to.")),
            ("terminal", String(localized: "Agents at a glance"),
             String(localized: "Each Claude Code agent shows what it is doing.")),
            ("arrow.clockwise", String(localized: "Sessions keep running"),
             String(localized: "They carry on when you quit Lys.")),
        ]
        var views: [NSView] = [title, intro]
        for (symbol, line, detail) in points {
            let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            icon.symbolConfiguration = .init(pointSize: 16, weight: .regular)
            icon.contentTintColor = .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
            let main = NSTextField(wrappingLabelWithString: line)
            main.font = .systemFont(ofSize: 13, weight: .medium)
            main.isSelectable = false
            main.preferredMaxLayoutWidth = 186
            let sub = NSTextField(wrappingLabelWithString: detail)
            sub.font = .systemFont(ofSize: 11)
            sub.textColor = .secondaryLabelColor
            sub.preferredMaxLayoutWidth = 186
            let text = NSStackView(views: [main, sub])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 2
            let row = NSStackView(views: [icon, text])
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 10
            views.append(row)
        }
        let text = NSStackView(views: views)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 12
        text.setCustomSpacing(4, after: title)
        text.setCustomSpacing(16, after: intro)
        text.widthAnchor.constraint(equalToConstant: 220).isActive = true
        // The key to the dots, under the drawing that shows them.
        let key = NSStackView(views: [
            (TmuxAgent.State.working, String(localized: "Working")),
            (.waiting, String(localized: "Waiting for you")),
            (.error, String(localized: "Error")),
            (.idle, String(localized: "Idle")),
        ].map { state, name in
            let dot = WelcomeStateDot(state: state)
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            let item = NSStackView(views: [dot, label])
            item.spacing = 5
            item.alignment = .centerY
            return item
        })
        key.spacing = 14
        let drawing = NSStackView(views: [mock, key])
        drawing.orientation = .vertical
        drawing.alignment = .centerX
        drawing.spacing = 12
        let row = NSStackView(views: [drawing, text])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 24
        return row
    }

    private func skillPage() -> NSView {
        let card = WelcomeCard()
        skillCard = card
        refreshSkillRows()
        skillMessage = note(String(
            localized: "Nothing else changes. Turn it off any time with the AI setting in Settings."))
        return page(
            heading: String(localized: "Let your agents use Lys"),
            body: String(localized: "The Lys skill teaches coding agents such as Claude Code and Codex to open panes, start other agents, wait for them and read their results."),
            group: String(localized: "What gets installed"),
            card: card,
            note: skillMessage)
    }

    private func refreshSkillRows() {
        guard let card = skillCard else { return }
        var rows: [(String, String, String)] = []
        let names: [KeroAutomationSkill.Destination: String] = [
            .claude: "Claude Code",
            .universal: String(localized: "Codex, Gemini and other agents"),
        ]
        if let status = try? KeroAutomationSkill.status(destinations: [.claude, .universal]) {
            for item in status {
                rows.append((names[item.destination] ?? "", abbreviate(item.url.path), label(for: item.state)))
            }
        }
        for integration in KeroAgentIntegrations.availableDestinations() {
            rows.append((
                String(localized: "\(Self.brandName(integration.kind)) status updates"),
                abbreviate(integration.url.path),
                integration.installed ? String(localized: "Installed") : ""))
        }
        card.setRows(rows)
    }

    private static func brandName(_ kind: KeroAgentIntegrations.Kind) -> String {
        switch kind {
        case .pi: "Pi"
        case .opencode: "OpenCode"
        case .grok: "Grok"
        }
    }

    private func label(for state: KeroAutomationSkill.InstallationState) -> String {
        switch state {
        // Nothing before installing: the page is the offer.
        case .missing: ""
        case .current: String(localized: "Installed")
        case .updateAvailable: String(localized: "Update available")
        case .unmanaged: String(localized: "Added by hand")
        case .modified: String(localized: "Changed, left as it is")
        }
    }

    private func hostPage() -> NSView {
        hostAddressField = field(placeholder: "user@host", width: nil)
        hostNameField = field(placeholder: String(localized: "Optional"), width: 145)
        hostAddressField.delegate = self
        hostNameField.delegate = self
        hostAddressField.isEnabled = !hostAdded
        hostNameField.isEnabled = !hostAdded
        hostTestButton = NSButton(title: "", target: self, action: #selector(testOrAdd))
        hostTestButton.bezelStyle = .push
        hostTestButton.controlSize = .regular
        hostTestButton.setContentHuggingPriority(.required, for: .horizontal)
        // The Add Host sheet's "Name:" style, both fields and the button on one
        // row; the address takes what the others leave.
        let row = NSStackView(views: [
            fieldLabel(String(localized: "Address:")), hostAddressField,
            fieldLabel(String(localized: "Name:")), hostNameField, hostTestButton,
        ])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 8
        row.setCustomSpacing(16, after: hostAddressField)
        row.setCustomSpacing(12, after: hostNameField)
        let card = WelcomeCard()
        card.setContent(row, fill: true)

        // The result has its own line, so the hint below never changes.
        hostResultIcon = NSImageView()
        hostResultIcon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        hostResultIcon.setContentHuggingPriority(.required, for: .horizontal)
        hostMessage = NSTextField(labelWithString: "")
        hostMessage.font = .systemFont(ofSize: 12)
        hostMessage.lineBreakMode = .byTruncatingTail
        hostMessage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let result = NSStackView(views: [hostResultIcon, hostMessage])
        result.spacing = 6
        result.heightAnchor.constraint(equalToConstant: 18).isActive = true
        showHostMessage("", kind: .progress)

        let hintText = note(String(localized: "Set a port, jump host or default folder in"))
        let settingsLink = NSButton(title: String(localized: "Settings > Hosts"), target: self, action: #selector(openSettings))
        settingsLink.isBordered = false
        settingsLink.font = .systemFont(ofSize: 11)
        settingsLink.contentTintColor = .linkColor
        settingsLink.attributedTitle = NSAttributedString(string: settingsLink.title, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.linkColor,
        ])
        let hint = NSStackView(views: [hintText, settingsLink])
        hint.spacing = 0
        hint.alignment = .firstBaseline
        let notes = NSStackView(views: [result, hint])
        notes.orientation = .vertical
        notes.alignment = .leading
        notes.spacing = 4

        var body = String(localized: "Add a machine you reach over SSH. Lys uses your SSH keys and never asks for a password.")
        var configured = SSHConfigAliases.shared.configuredHosts().map(\.alias)
        #if DEBUG
        // Screenshots of a long ssh config, without touching the real one.
        if let test = UserDefaults.standard.stringArray(forKey: "LysWelcomeTestHosts") { configured = test }
        #endif
        var list: NSView?
        hasConfiguredHosts = !configured.isEmpty
        if !configured.isEmpty {
            body += " " + String(localized: "Hosts in your SSH config are added automatically.")
            list = WelcomeHostList(names: configured)
        }
        return page(heading: String(localized: "Add a host"), body: body,
                    group: list == nil ? nil : String(localized: "From your SSH config"),
                    above: list, card: card, note: notes)
    }

    /// Settings is a SwiftUI scene that ignores showSettingsWindow:, so this
    /// runs the app menu's Settings item, as Command-comma does.
    @objc private func openSettings() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
        else { return }
        menu.performActionForItem(at: index)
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
            close()
        }
    }

    /// Test first; after any result, the same button adds the host, since a
    /// host can be offline now or need its key accepted on first connect.
    @objc private func testOrAdd() {
        guard !isWorking, !trimmedAddress.isEmpty else { return }
        if hostTested { return addHost() }
        let address = trimmedAddress
        guard let arguments = SidebarMachine.temporary(destination: address, port: 22).sshArguments else { return }
        isWorking = true
        updateFooter()
        showHostMessage(String(localized: "Testing \(address)…"), kind: .progress)
        Task { @MainActor [weak self] in
            let outcome = await HostConnectionTest.run(arguments: arguments, label: "")
            guard let self else { return }
            self.isWorking = false
            // The address changed while testing: that result is not for it.
            guard self.trimmedAddress == address else { return self.updateFooter() }
            self.hostTested = true
            self.hostTestFailed = !outcome.succeeded
            self.showHostMessage(Self.testResult(outcome, address: address), kind: outcome.succeeded ? .success : .problem)
            self.updateFooter()
        }
    }

    @objc private func secondary() {
        switch step {
        case .sidebar: break
        case .skill: show(.host)
        case .host: break
        }
    }

    @objc private func back() {
        if let previous = Step(rawValue: step.rawValue - 1) { show(previous) }
    }

    private func addHost() {
        guard !isWorking else { return }
        let destination = hostAddressField.stringValue.trimmingCharacters(in: .whitespaces)
        guard !destination.isEmpty else { return }
        var name = hostNameField.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = Self.suggestedName(for: destination) ?? destination }
        let host = HostDefinition(name: name, destination: destination)
        isWorking = true
        updateFooter()
        showHostMessage(String(localized: "Adding \(destination)…"), kind: .progress)
        Task { @MainActor [weak self] in
            let problem = await HostStore.shared.validateAndSave(host, replacing: nil, folder: nil)
            guard let self else { return }
            self.isWorking = false
            if let problem {
                self.showHostMessage(problem, kind: .problem)
            } else {
                self.hostAdded = true
                self.hostAddressField.isEnabled = false
                self.hostNameField.isEnabled = false
                self.showHostMessage(
                    String(localized: "Added \(name). It shows in the sidebar once Lys connects."),
                    kind: .success)
            }
            self.updateFooter()
        }
    }

    private enum ResultKind { case progress, success, problem }

    /// A problem gets a warning sign and plain text, never red alone.
    private func showHostMessage(_ text: String, kind: ResultKind) {
        hostMessage.stringValue = text
        // One line; the whole text on hover when it is cut off.
        hostMessage.toolTip = text.isEmpty ? nil : text
        hostMessage.textColor = kind == .progress ? .secondaryLabelColor : .labelColor
        let symbol: (String, NSColor)? = switch kind {
        case .progress: nil
        case .success: ("checkmark.circle.fill", .systemGreen)
        case .problem: ("exclamationmark.triangle.fill", .systemYellow)
        }
        hostResultIcon.image = symbol.flatMap { NSImage(systemSymbolName: $0.0, accessibilityDescription: nil) }
        hostResultIcon.contentTintColor = symbol?.1
        hostResultIcon.isHidden = symbol == nil
    }

    // MARK: Building blocks

    /// Heading, body, an optional group header, a card and a note below it.
    private func page(heading text: String, body: String, group: String?, above: NSView? = nil,
                      card: WelcomeCard, note: NSView) -> NSView {
        let title = heading(text)
        let bodyLabel = NSTextField(wrappingLabelWithString: body)
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.preferredMaxLayoutWidth = Self.contentSize.width - 2 * Self.inset
        var views: [NSView] = [title, bodyLabel]
        var groupLabel: NSTextField?
        if let group {
            let label = NSTextField(labelWithString: group)
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            groupLabel = label
            views.append(label)
        }
        if let above { views.append(above) }
        views += [card, note]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(6, after: title)
        stack.setCustomSpacing(16, after: bodyLabel)
        if let groupLabel { stack.setCustomSpacing(6, after: groupLabel) }
        if let above { stack.setCustomSpacing(12, after: above) }
        for view in [bodyLabel, card, note] + [above].compactMap({ $0 }) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func heading(_ text: String) -> NSTextField {
        let title = NSTextField(wrappingLabelWithString: text)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.isSelectable = false
        return title
    }

    private func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        return label
    }

    /// A fixed width, or nil to take the row's spare room.
    private func field(placeholder: String, width: CGFloat?) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = placeholder
        field.translatesAutoresizingMaskIntoConstraints = false
        if let width {
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
        } else {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }
        return field
    }

    private func fieldLabel(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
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
        layer?.cornerRadius = 3
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateLayer() {
        layer?.backgroundColor = (isCurrent ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).cgColor
    }
}

/// A drawn window button: round and grey.
private final class WelcomeGreyDot: NSView {
    override var wantsUpdateLayer: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 5
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateLayer() { layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor }
}

/// A sidebar agent dot, in the sidebar's colour for `state`.
private final class WelcomeStateDot: NSView {
    private let state: TmuxAgent.State
    override var wantsUpdateLayer: Bool { true }

    init(state: TmuxAgent.State) {
        self.state = state
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 3.5
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 7).isActive = true
        heightAnchor.constraint(equalToConstant: 7).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateLayer() {
        layer?.backgroundColor = SidebarAgentRowView.dotColor(state).cgColor
    }
}

// MARK: - Card

/// A rounded group like the cards in Settings: rows with inset hairlines,
/// or one row of controls.
@MainActor
private final class WelcomeCard: NSView {
    private let rowsStack = NSStackView()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        rowsStack.orientation = .vertical
        rowsStack.alignment = .leading
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            rowsStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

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
            layer?.backgroundColor = (dark
                ? NSColor.white.withAlphaComponent(0.05)
                : NSColor.black.withAlphaComponent(0.04)).cgColor
            for divider in rowsStack.arrangedSubviews where divider.identifier?.rawValue == "divider" {
                divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
            }
        }
    }

    private func addRow(_ view: NSView, height: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSView()
        cell.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(view)
        NSLayoutConstraint.activate([
            cell.heightAnchor.constraint(equalToConstant: height),
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            view.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            view.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
        ])
        rowsStack.addArrangedSubview(cell)
        cell.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
    }

    func setContent(_ view: NSView, fill: Bool = false) {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        addRow(view, height: 48)
        if fill, let cell = view.superview {
            view.trailingAnchor.constraint(equalTo: cell.trailingAnchor).isActive = true
        }
    }

    /// Each row: what it is for, its path below, and its state on the right.
    func setRows(_ rows: [(title: String, path: String, state: String)]) {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let divider = NSView()
                divider.identifier = NSUserInterfaceItemIdentifier("divider")
                divider.wantsLayer = true
                divider.translatesAutoresizingMaskIntoConstraints = false
                divider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                rowsStack.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
            }
            let title = NSTextField(labelWithString: row.title)
            title.font = .systemFont(ofSize: 13)
            let path = NSTextField(labelWithString: row.path)
            path.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            path.textColor = .secondaryLabelColor
            path.lineBreakMode = .byTruncatingMiddle
            path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let left = NSStackView(views: [title, path])
            left.orientation = .vertical
            left.alignment = .leading
            left.spacing = 1
            let stateLabel = NSTextField(labelWithString: row.state)
            stateLabel.font = .systemFont(ofSize: 11)
            stateLabel.textColor = .secondaryLabelColor
            let state = NSStackView(views: [stateLabel])
            state.spacing = 4
            if row.state == String(localized: "Installed") {
                let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
                check.symbolConfiguration = .init(pointSize: 13, weight: .regular)
                check.contentTintColor = .systemGreen
                state.insertArrangedSubview(check, at: 0)
            }
            state.setContentHuggingPriority(.required, for: .horizontal)
            let line = NSStackView(views: [left, NSView(), state])
            line.orientation = .horizontal
            line.alignment = .centerY
            addRow(line, height: 44)
            line.trailingAnchor.constraint(equalTo: line.superview!.trailingAnchor).isActive = true
        }
        updateColours()
    }
}

// MARK: - Host list

/// The hosts found in ~/.ssh/config, in a short scrolling card so a long
/// config never pushes the form out of the fixed-size window.
@MainActor
private final class WelcomeHostList: NSView {
    private static let rowHeight: CGFloat = 22

    init(names: [String]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        let rows = NSStackView(views: names.map { name in
            let icon = NSImageView(image: NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil) ?? NSImage())
            icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
            icon.contentTintColor = .secondaryLabelColor
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
            let row = NSStackView(views: [icon, label])
            row.spacing = 6
            row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
            return row
        })
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
        rows.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(rows)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        // Past four, half a fifth row shows, so the list reads as scrollable.
        let height = names.count > 4 ? 4.5 * Self.rowHeight + 4 : CGFloat(names.count) * Self.rowHeight + 8
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            rows.topAnchor.constraint(equalTo: document.topAnchor),
            rows.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
    }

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
        layer?.backgroundColor = (dark
            ? NSColor.white.withAlphaComponent(0.05)
            : NSColor.black.withAlphaComponent(0.04)).cgColor
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

// MARK: - App drawing

/// A small Lys window at real scale: the real sidebar row views with made-up
/// hosts, sessions and agents, beside a tab and a terminal pane in the
/// user's terminal theme. Built from live views so it always matches the
/// app. It takes no clicks.
@MainActor
private final class WelcomeAppMock: NSView {
    private let sidebar = NSView()
    private let main = NSView()
    private let tabStrip = NSView()
    private let tabHairline = NSView()
    private let selectedTab = NSView()
    private let divider = NSView()
    private var lineColours: [(NSTextField, Int?)] = []

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        for view in [sidebar, main, divider, tabStrip, tabHairline] {
            view.wantsLayer = true
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        // Window buttons in grey, so none looks like a real one to press.
        let lights = NSStackView(views: (0 ..< 3).map { _ in
            let dot = WelcomeGreyDot()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 10).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 10).isActive = true
            return dot
        })
        lights.spacing = 8
        lights.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(lights)

        let rows = sidebarRows()
        sidebar.addSubview(rows)

        let tab = tabContent()
        selectedTab.wantsLayer = true
        selectedTab.layer?.cornerRadius = 6
        selectedTab.translatesAutoresizingMaskIntoConstraints = false
        selectedTab.addSubview(tab)
        tabStrip.addSubview(selectedTab)

        let lines = terminalLines()
        main.addSubview(lines)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 300),
            heightAnchor.constraint(equalToConstant: 270),
            sidebar.topAnchor.constraint(equalTo: topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 162),
            divider.topAnchor.constraint(equalTo: topAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            lights.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            lights.centerYAnchor.constraint(equalTo: sidebar.topAnchor, constant: 16),
            rows.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 30),
            rows.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 6),
            rows.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -6),

            tabStrip.topAnchor.constraint(equalTo: topAnchor),
            tabStrip.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            tabStrip.trailingAnchor.constraint(equalTo: trailingAnchor),
            tabStrip.heightAnchor.constraint(equalToConstant: 32),
            tabHairline.topAnchor.constraint(equalTo: tabStrip.bottomAnchor),
            tabHairline.leadingAnchor.constraint(equalTo: tabStrip.leadingAnchor),
            tabHairline.trailingAnchor.constraint(equalTo: tabStrip.trailingAnchor),
            tabHairline.heightAnchor.constraint(equalToConstant: 1),
            selectedTab.leadingAnchor.constraint(equalTo: tabStrip.leadingAnchor, constant: 8),
            selectedTab.centerYAnchor.constraint(equalTo: tabStrip.centerYAnchor),
            selectedTab.heightAnchor.constraint(equalToConstant: 22),
            tab.leadingAnchor.constraint(equalTo: selectedTab.leadingAnchor, constant: 8),
            tab.trailingAnchor.constraint(equalTo: selectedTab.trailingAnchor, constant: -10),
            tab.centerYAnchor.constraint(equalTo: selectedTab.centerYAnchor),

            main.topAnchor.constraint(equalTo: tabHairline.bottomAnchor),
            main.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            main.trailingAnchor.constraint(equalTo: trailingAnchor),
            main.bottomAnchor.constraint(equalTo: bottomAnchor),
            lines.topAnchor.constraint(equalTo: main.topAnchor, constant: 10),
            lines.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 10),
            lines.trailingAnchor.constraint(lessThanOrEqualTo: main.trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func sidebarRows() -> NSStackView {
        let fontSize = 13.0
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        func add(_ view: NSView) {
            rows.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        func machine(_ machine: SidebarMachine, agents: Int, collapsed: Bool = false) {
            let view = SidebarMachineHeaderView()
            view.configure(machine: machine, state: .connected, isFocused: false,
                           agentCount: agents, isCollapsed: collapsed, fontSize: fontSize)
            view.hideControlsForIllustration()
            add(view)
        }
        func session(_ name: String) {
            let view = SidebarTmuxSessionHeadingView()
            view.configure(name: name, fontSize: fontSize)
            add(view)
        }
        func agent(_ session: String, _ index: Int, _ name: String, _ state: TmuxAgent.State, shown: Bool = false) {
            let view = SidebarAgentRowView()
            view.configure(
                agent: TmuxAgent(sessionName: session, windowIndex: index, paneID: "%\(index)",
                                 name: name, isTitled: true, state: state),
                isShown: shown, isFocused: false, fontSize: fontSize)
            add(view)
        }
        let heading = SidebarSectionHeadingView(title: String(localized: "Machines"))
        heading.configure(fontSize: fontSize)
        add(heading)
        machine(.local, agents: 2)
        session("main")
        agent("main", 1, String(localized: "fix login tests"), .working, shown: true)
        agent("main", 2, String(localized: "deploy"), .waiting)
        machine(.illustration(label: "devbox"), agents: 2)
        session("api")
        agent("api", 1, String(localized: "review PR"), .idle)
        agent("api", 2, String(localized: "update docs"), .error)
        return rows
    }

    private func tabContent() -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let title = NSTextField(labelWithString: String(localized: "fix login"))
        title.font = .systemFont(ofSize: 12)
        let stack = NSStackView(views: [icon, title])
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func terminalLines() -> NSStackView {
        let mono = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        // Text colour of the user's terminal theme, plus its green ANSI slot.
        let lines: [(String, Int?)] = [
            ("> fix login tests", nil),
            (" ", nil),
            ("⏺ Read session.ts", nil),
            ("⏺ Ran npm test", nil),
            ("  42 passed", 2),
            ("⏺ Fixing token", nil),
        ]
        let stack = NSStackView(views: lines.map { text, slot in
            let label = NSTextField(labelWithString: text)
            label.font = mono
            lineColours.append((label, slot))
            return label
        })
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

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
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let theme = Theme.terminal(dark: dark)
            layer?.backgroundColor = Theme.background.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            sidebar.layer?.backgroundColor = Theme.sidebar.cgColor
            divider.layer?.backgroundColor = Theme.divider.cgColor
            tabStrip.layer?.backgroundColor = Theme.background.cgColor
            tabHairline.layer?.backgroundColor = Theme.divider.cgColor
            selectedTab.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            main.layer?.backgroundColor = theme.backgroundNSColor.cgColor
            for (label, slot) in lineColours {
                label.textColor = slot.flatMap(theme.paletteNSColor) ?? theme.foregroundNSColor
            }
        }
    }
}
