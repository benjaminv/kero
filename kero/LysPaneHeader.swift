//
//  LysPaneHeader.swift
//  kero
//

import AppKit
import Darwin

/// What a pane header shows, gathered by the SwiftUI pane that observes the
/// content, so the AppKit header only redraws when one of these changes.
struct LysPaneHeaderModel: Equatable {
    var systemImage: String
    var title: String
    /// The ssh host of a remote pane, drawn in the host's colour before the path.
    var host: String?
    var path: String?
    var rollup: KeroAgentRollup?
    var isDirty = false
    var tooltip: String?
}

/// The v2-style pane header: title, host and path, agent state, the
/// foreground program, and Split, Zoom and Close buttons.
@MainActor
final class LysPaneHeaderView: NSView {
    static let height: CGFloat = 44

    var focus: () -> Void = {}
    var split: (PaneDropEdge) -> Void = { _ in }
    var toggleZoom: () -> Void = {}
    var closePane: () -> Void = {}
    /// Pointer position in SwiftUI's global space while the title is dragged.
    var onMove: (CGPoint) -> Void = { _ in }
    var onMoveEnded: () -> Void = {}

    private let handle = LysPaneDragHandle()
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hostLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let dirtyDot = NSView()
    private let badge = AgentStatusBadgeView(frame: .zero)
    private let programChip = LysChip()
    private let buttons = NSStackView()
    private let zoomButton = LysHeaderButton(symbol: "arrow.up.left.and.arrow.down.right")
    private let closeButton = LysHeaderButton(symbol: "xmark")

    private var model = LysPaneHeaderModel(systemImage: "terminal", title: "")
    private var isFocused = true
    private var multiplePanes = false
    private var isZoomed = false
    private var paneHovered = false
    private var session: TerminalSession?
    private var programTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    override var wantsUpdateLayer: Bool { true }
    /// The header is part of the card, so it takes the terminal's background.
    override func updateLayer() {
        layer?.backgroundColor = Theme.background.cgColor
    }

    private func build() {
        wantsLayer = true
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostLabel.font = .systemFont(ofSize: 13, weight: .medium)
        hostLabel.setContentCompressionResistancePriority(.defaultLow + 2, for: .horizontal)
        pathLabel.font = .systemFont(ofSize: 13)
        pathLabel.textColor = .tertiaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)

        dirtyDot.wantsLayer = true
        dirtyDot.layer?.cornerRadius = 2.5
        dirtyDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dirtyDot.widthAnchor.constraint(equalToConstant: 5),
            dirtyDot.heightAnchor.constraint(equalToConstant: 5),
        ])

        let location = NSStackView(views: [hostLabel, pathLabel])
        location.spacing = 0
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        icon.contentTintColor = .tertiaryLabelColor
        let titleRow = NSStackView(views: [icon, titleLabel, dirtyDot, location])
        titleRow.spacing = 8
        titleRow.alignment = .centerY
        titleRow.setCustomSpacing(6, after: icon)
        handle.addSubview(titleRow)
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleRow.leadingAnchor.constraint(equalTo: handle.leadingAnchor, constant: 8),
            titleRow.trailingAnchor.constraint(equalTo: handle.trailingAnchor, constant: -8),
            titleRow.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
            handle.heightAnchor.constraint(equalToConstant: 28),
        ])
        handle.onClick = { [weak self] in self?.focus() }
        handle.onMove = { [weak self] in self?.onMove($0) }
        handle.onMoveEnded = { [weak self] in self?.onMoveEnded() }

        let splitRight = LysHeaderButton(symbol: "rectangle.split.2x1")
        splitRight.toolTip = String(localized: "Split Right (⌘D)")
        splitRight.setAccessibilityLabel(String(localized: "Split Right"))
        splitRight.action = { [weak self] in self?.focus(); self?.split(.right) }
        let splitDown = LysHeaderButton(symbol: "rectangle.split.1x2")
        splitDown.toolTip = String(localized: "Split Down (⇧⌘D)")
        splitDown.setAccessibilityLabel(String(localized: "Split Down"))
        splitDown.action = { [weak self] in self?.focus(); self?.split(.bottom) }
        zoomButton.action = { [weak self] in self?.focus(); self?.toggleZoom() }
        closeButton.toolTip = String(localized: "Close Pane (⌘W)")
        closeButton.setAccessibilityLabel(String(localized: "Close Pane"))
        closeButton.action = { [weak self] in self?.focus(); self?.closePane() }
        for button in [splitRight, splitDown, zoomButton, closeButton] { buttons.addArrangedSubview(button) }
        buttons.spacing = 2

        programChip.toolTip = String(localized: "Running in the foreground")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [handle, badge, programChip, spacer, buttons])
        row.spacing = 8
        row.alignment = .centerY
        row.setCustomSpacing(4, after: handle)
        // Keep the buttons' room while they fade, so a long title doesn't
        // re-truncate on every hover.
        row.detachesHiddenViews = false
        handle.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        handle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        applyAll()
    }

    func apply(
        model: LysPaneHeaderModel, session: TerminalSession?, isFocused: Bool,
        multiplePanes: Bool, isZoomed: Bool, allowsMove: Bool, paneHovered: Bool
    ) {
        let changed = model != self.model || isFocused != self.isFocused
            || multiplePanes != self.multiplePanes || isZoomed != self.isZoomed
            || paneHovered != self.paneHovered || session !== self.session
        self.model = model
        self.isFocused = isFocused
        self.multiplePanes = multiplePanes
        self.isZoomed = isZoomed
        self.paneHovered = paneHovered
        handle.allowsMove = allowsMove && multiplePanes
        if session !== self.session {
            self.session = session
            refreshProgram()
        }
        if changed { applyAll() }
        // A theme change re-renders the pane; pick up its background.
        needsDisplay = true
    }

    private func applyAll() {
        titleLabel.stringValue = model.title
        // With several panes each header leads with what kind of pane it is.
        icon.image = NSImage(systemSymbolName: model.systemImage, accessibilityDescription: nil)
        icon.isHidden = !multiplePanes
        titleLabel.font = .systemFont(ofSize: multiplePanes ? 13.5 : 14, weight: .semibold)
        titleLabel.textColor = isFocused || !multiplePanes ? .labelColor : .secondaryLabelColor
        handle.toolTip = model.tooltip

        if let host = model.host {
            hostLabel.stringValue = host + ":"
            hostLabel.textColor = LysHostColor.color(for: host)
            hostLabel.isHidden = false
        } else {
            hostLabel.isHidden = true
        }
        let path = model.path ?? ""
        pathLabel.stringValue = path
        pathLabel.isHidden = path.isEmpty || (model.host == nil && path == model.title)

        dirtyDot.isHidden = !model.isDirty
        dirtyDot.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
        if let rollup = model.rollup {
            badge.apply(phase: rollup.phase, count: rollup.count)
            badge.isHidden = false
        } else {
            badge.isHidden = true
        }

        zoomButton.isHidden = !multiplePanes
        closeButton.isHidden = !multiplePanes
        zoomButton.symbol = isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        let zoomTitle = isZoomed ? String(localized: "Show All Panes") : String(localized: "Zoom Pane")
        zoomButton.toolTip = zoomTitle + " (⇧⌘↩)"
        zoomButton.setAccessibilityLabel(zoomTitle)
        // A single pane shows its buttons on hover; split panes keep them on
        // the focused pane too, as Kero v2 does.
        let show = paneHovered || (multiplePanes && isFocused)
        if show { buttons.isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.12
            buttons.animator().alphaValue = show ? 1 : 0
        }, completionHandler: { [weak self] in
            // Hidden once faded, so an invisible button never takes a click.
            MainActor.assumeIsolated {
                guard let self, self.buttons.alphaValue == 0 else { return }
                self.buttons.isHidden = true
            }
        })
    }

    // MARK: - Foreground program

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        programTimer?.invalidate()
        programTimer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshProgram() }
        }
        RunLoop.main.add(timer, forMode: .common)
        programTimer = timer
        refreshProgram()
    }

    private func refreshProgram() {
        guard let session, window?.isVisible == true || window == nil else {
            programChip.isHidden = true
            return
        }
        let program = LysForegroundProgram.describe(session)
        programChip.title = program?.name ?? ""
        programChip.toolTip = program?.tooltip
        programChip.isHidden = program == nil
    }
}

/// The title area: a click focuses the pane, a drag carries it to another.
@MainActor
private final class LysPaneDragHandle: NSView {
    var allowsMove = false
    var onClick: () -> Void = {}
    var onMove: (CGPoint) -> Void = { _ in }
    var onMoveEnded: () -> Void = {}
    private var downPoint: NSPoint?
    private var dragging = false
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
            owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = allowsMove }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func cursorUpdate(with event: NSEvent) {
        allowsMove ? NSCursor.openHand.set() : NSCursor.arrow.set()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered || dragging else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard allowsMove, let downPoint else { return }
        let point = event.locationInWindow
        if !dragging, hypot(point.x - downPoint.x, point.y - downPoint.y) < 4 { return }
        if !dragging { NSCursor.closedHand.set() }
        dragging = true
        onMove(globalPoint(point))
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        if dragging {
            dragging = false
            needsDisplay = true
            onMoveEnded()
        } else {
            onClick()
        }
    }

    /// SwiftUI's global space is the outermost hosting view's, top-left
    /// origin, which need not be the window's content view.
    private func globalPoint(_ point: NSPoint) -> CGPoint {
        var root: NSView?
        var view = superview
        while let current = view {
            if String(describing: type(of: current)).contains("NSHostingView") { root = current }
            view = current.superview
        }
        guard let root else {
            let height = window?.contentView?.bounds.height ?? 0
            return CGPoint(x: point.x, y: height - point.y)
        }
        let local = root.convert(point, from: nil)
        return CGPoint(x: local.x, y: root.isFlipped ? local.y : root.bounds.height - local.y)
    }
}

/// A 28 by 26 icon button that tints on hover.
@MainActor
final class LysHeaderButton: NSView {
    var action: () -> Void = {}
    var symbol: String {
        didSet { image.image = Self.image(symbol) }
    }
    private let image = NSImageView()
    private var hovered = false {
        didSet {
            needsDisplay = true
            image.contentTintColor = hovered ? .labelColor : .secondaryLabelColor
        }
    }

    init(symbol: String) {
        self.symbol = symbol
        super.init(frame: .zero)
        image.image = Self.image(symbol)
        image.contentTintColor = .secondaryLabelColor
        addSubview(image)
        image.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 26),
            image.centerXAnchor.constraint(equalTo: centerXAnchor),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func image(_ symbol: String) -> NSImage? {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// A 22-high rounded label on the chip fill.
@MainActor
final class LysChip: NSView {
    var title = "" {
        didSet {
            guard title != oldValue else { return }
            label.stringValue = title
            invalidateIntrinsicContentSize()
        }
    }
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 22),
            widthAnchor.constraint(lessThanOrEqualToConstant: 200),
        ])
        setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = 11
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }
}

/// Kero v2's host colours: a fixed eight, picked by a hash of the host name so
/// a host keeps its colour everywhere and on every Mac.
enum LysHostColor {
    private static let palette: [(light: UInt32, dark: UInt32)] = [
        (0xD9453B, 0xFF7A70), (0xDC6A1F, 0xFF9D5C), (0xB8860B, 0xF2C14E), (0x3A8F47, 0x6FD27C),
        (0x13897B, 0x4FD1C0), (0x3B6CF6, 0x7B9FFF), (0x8257E6, 0xB493FF), (0xCF4C7C, 0xF58FB5),
    ]

    static func color(for host: String) -> NSColor {
        // FNV-32a, as v2 uses, so the same host gets the same colour in both apps.
        var hash: UInt32 = 0x811C_9DC5
        for byte in host.lowercased().utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        let pair = palette[Int(hash % UInt32(palette.count))]
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return rgb(dark ? pair.dark : pair.light)
        }
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// Names what runs in a pane's foreground, for the header's chip.
@MainActor
enum LysForegroundProgram {
    struct Description: Equatable {
        let name: String
        let tooltip: String
    }

    static func describe(_ session: TerminalSession) -> Description? {
        // A tmux client, on this Mac or over ssh, as the sidebar's scan found it.
        if let tmuxSession = LysTmuxClients.shared.sessionName(for: session.id) {
            return Description(
                name: "tmux: client",
                tooltip: String(localized: "Attached to the tmux session \(tmuxSession)"))
        }
        // Over ssh the local foreground is ssh itself, which says nothing.
        guard session.location.remoteConnection == nil,
              let pid = session.surface.foregroundPid, pid > 0, pid != session.shellPid,
              var name = processName(pid), !name.isEmpty
        else { return nil }
        // Claude Code names its process after its version number.
        if name.allSatisfy({ $0.isNumber || $0 == "." }) { name = "claude" }
        // tmux renames its client "tmux: client" on Linux; macOS keeps "tmux".
        // A terminal's foreground tmux is always a client, never the server.
        if name == "tmux" { name = "tmux: client" }
        return Description(name: name, tooltip: String(localized: "Running in the foreground"))
    }

    /// The kernel's short command name, as `ps -o comm` shows it.
    private static func processName(_ pid: pid_t) -> String? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return withUnsafeBytes(of: &info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// Which Lys terminals are tmux clients, kept by the sidebar's tmux scanner.
@MainActor
final class LysTmuxClients {
    static let shared = LysTmuxClients()
    private var byMachine: [String?: (sessions: [UUID: String], at: Date)] = [:]

    func update(machine: String?, sessions: [UUID: String]) {
        byMachine[machine] = (sessions, Date())
    }

    /// Scans run every few seconds; one this old means the machine stopped
    /// being scanned (disconnected, sidebar hidden), so its answer has lapsed.
    func sessionName(for terminal: UUID) -> String? {
        let fresh = Date().addingTimeInterval(-30)
        for entry in byMachine.values where entry.at > fresh {
            if let name = entry.sessions[terminal] { return name }
        }
        return nil
    }
}
