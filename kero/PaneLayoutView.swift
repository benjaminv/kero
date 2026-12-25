//
//  PaneLayoutView.swift
//  kero
//

import AppKit
import SwiftUI

/// Tiles a tab's recursive split tree. Every divider belongs to the pane
/// rectangle that was split, so nested horizontal and vertical layouts can be
/// combined freely. Only the selected tab's layout is ever mounted.
struct PaneLayoutView: View {
    @ObservedObject var tab: PaneTab
    @ObservedObject var tabSplitDrag: TabSplitDragCoordinator
    @ObservedObject private var themeChanges = Theme.changes
    /// Splits the focused pane on the given edge — from a pane's context menu.
    var onSplit: (PaneDropEdge) -> Void = { _ in }
    /// Browser creation actions exposed by terminal and file-editor menus.
    var onNewBrowserTab: (String?) -> Void = { _ in }
    var onNewBrowserPane: (String?) -> Void = { _ in }
    /// File creation actions exposed only for Command-right-clicked paths in
    /// terminal menus.
    var onNewFileTab: (String) -> Void = { _ in }
    var onNewFilePane: (String) -> Void = { _ in }
    /// Closes the focused pane, as Command-W does.
    var onClosePane: () -> Void = {}

    /// Gap between tiles, which doubles as the divider hit area. The same
    /// value insets the whole grid from the parent, so the spacing around the
    /// panes matches the spacing between them.
    private let gap: CGFloat = 8
    /// Smallest share any single tile may be shrunk to.
    private let minFraction: CGFloat = 0.1
    /// Bounding box the drag thumbnail is scaled to fit within, preserving the
    /// pane's aspect ratio so a tall pane yields a tall thumbnail (rather than
    /// cropping to its empty middle).
    private let thumbnailMaxSize = CGSize(width: 220, height: 160)

    @State private var drag: DragState?
    /// While a divider drag is in flight the new split fraction lives here —
    /// local @State that re-renders only this grid — instead of in `tab.layout`,
    /// whose @Published change would re-render the whole window every frame.
    /// Committed back to the model once, on release.
    @State private var dragLayout: PaneNode?

    /// Global-space frame of every pane, so a pane-move drag can tell which
    /// pane the cursor is over.
    @State private var paneFrames: [UUID: CGRect] = [:]
    /// In-flight pane-move drag: which pane is being carried, where the pointer
    /// is, and which pane it is hovering over (the drop target).
    @State private var paneDrag: PaneMove?
    /// A snapshot of the carried pane, shown as a thumbnail under the cursor.
    @State private var dragThumbnail: NSImage?

    private struct DragState {
        var splitID: UUID
        var fraction: CGFloat
    }

    private struct PaneMove {
        let sourceID: UUID
        var location: CGPoint
        var targetID: UUID?
        var edge: PaneDropEdge?
    }

    var body: some View {
        Group {
            if tab.isZoomed, tab.hasMultiplePanes, let pane = tab.focusedPane {
                // Zoom: the focused pane alone, filling the tab. The grid — and
                // with it the dividers and the other panes — unmounts, exactly
                // like an unselected tab's layout; the focus ring stays as the
                // hint that a split layout is hiding underneath.
                PaneView(
                    tab: tab,
                    pane: pane,
                    showFocusRing: true,
                    allowsMove: false,
                    isMoveSource: false,
                    dropEdge: nil,
                    onMove: { _ in },
                    onMoveEnded: {},
                    onSplit: onSplit,
                    onNewBrowserTab: onNewBrowserTab,
                    onNewBrowserPane: onNewBrowserPane,
                    onNewFileTab: onNewFileTab,
                    onNewFilePane: onNewFilePane,
                    onClosePane: onClosePane
                )
            } else {
                grid
            }
        }
        // Inset the whole grid by the same gap used between tiles, so every
        // pane, a lone one too, is a card with even room on every side.
        .padding(tab.hasMultiplePanes || tab.allPanes.first?.content.isDiff != true ? gap : 0)
        .onPreferenceChange(PaneFramePreferenceKey.self) { frames in
            paneFrames = frames
            tabSplitDrag.updatePaneFrames(frames, for: tab.id)
        }
        .onDisappear {
            tabSplitDrag.clearPaneFrames(for: tab.id)
        }
        // A divider or pane-move drag can't deliver its ending callback once
        // toggling zoom unmounts its view — drop any in-flight drag state so a
        // stale snapshot never sticks around.
        .onChange(of: tab.isZoomed) {
            drag = nil
            dragLayout = nil
            paneDrag = nil
            dragThumbnail = nil
        }
    }

    private var grid: some View {
        GeometryReader { geo in
            let layout = dragLayout ?? tab.layout
            let geometry = layout.geometry(
                in: CGRect(origin: .zero, size: geo.size), gap: gap
            )

            ZStack(alignment: .topLeading) {
                ForEach(geometry.panes) { placement in
                    PaneView(
                        tab: tab,
                        pane: placement.pane,
                        // A lone diff draws behind the layout, full-bleed.
                        showFocusRing: tab.hasMultiplePanes || !placement.pane.content.isDiff,
                        allowsMove: true,
                        isMoveSource: paneDrag?.sourceID == placement.pane.id,
                        dropEdge: dropEdge(for: placement.pane.id),
                        onMove: {
                            updateDropTarget(
                                source: placement.pane.id, location: $0
                            )
                        },
                        onMoveEnded: { commitPaneMove() },
                        onSplit: onSplit,
                        onNewBrowserTab: onNewBrowserTab,
                        onNewBrowserPane: onNewBrowserPane,
                        onNewFileTab: onNewFileTab,
                        onNewFilePane: onNewFilePane,
                        onClosePane: onClosePane
                    )
                    .frame(
                        width: placement.frame.width,
                        height: placement.frame.height
                    )
                    .offset(x: placement.frame.minX, y: placement.frame.minY)
                }

                ForEach(geometry.dividers) { divider in
                    ResizableDivider(axis: divider.axis) { translation in
                        resizeSplit(
                            divider.id,
                            translation: translation,
                            available: divider.availableLength
                        )
                    } onEnded: {
                        commitDrag()
                    }
                    .frame(
                        width: divider.frame.width,
                        height: divider.frame.height
                    )
                    .offset(x: divider.frame.minX, y: divider.frame.minY)
                }

                // The carried pane's thumbnail, trailing the cursor. Positioned
                // in this grid's local space by subtracting its global origin
                // from the (global) pointer location.
                if let paneDrag {
                    let origin = geo.frame(in: .global).origin
                    let size = thumbnailFrame(for: paneDrag.sourceID)
                    dragThumbnailView(for: paneDrag.sourceID, size: size)
                        // Centered on the pointer, both axes.
                        .offset(
                            x: paneDrag.location.x - origin.x - size.width / 2,
                            y: paneDrag.location.y - origin.y - size.height / 2
                        )
                        .allowsHitTesting(false)
                }

                // Tab-strip drags use the same directional preview as pane
                // moves. The compact label follows the pointer only while it
                // is over a valid destination pane.
                if let tabDrag = tabSplitDrag.drag,
                   tabDrag.targetTabID == tab.id,
                   tabDrag.targetPaneID != nil {
                    let origin = geo.frame(in: .global).origin
                    draggedTabLabel(tabDrag)
                        .offset(
                            x: tabDrag.location.x - origin.x - 110,
                            y: tabDrag.location.y - origin.y - 22
                        )
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - Resizing

    private func resizeSplit(
        _ splitID: UUID, translation: CGFloat, available: CGFloat
    ) {
        guard available > 0 else { return }
        let baseline: CGFloat
        if let drag, drag.splitID == splitID {
            baseline = drag.fraction
        } else {
            guard let fraction = tab.layout.fraction(of: splitID) else { return }
            baseline = fraction
            drag = DragState(splitID: splitID, fraction: fraction)
        }
        let fraction = min(
            max(baseline + translation / available, minFraction),
            1 - minFraction
        )
        dragLayout = tab.layout.settingFraction(of: splitID, to: fraction)
    }

    /// Writes the in-flight split tree back to the model once the drag ends —
    /// a single @Published update instead of one per frame.
    private func commitDrag() {
        if let dragLayout {
            tab.layout = dragLayout
        }
        dragLayout = nil
        drag = nil
    }

    // MARK: - Moving panes

    /// Pane moves and tab-to-pane moves share the same drop highlight. A pane
    /// move wins if both states ever overlap during gesture teardown.
    private func dropEdge(for paneID: UUID) -> PaneDropEdge? {
        if paneDrag?.targetID == paneID {
            return paneDrag?.edge
        }
        guard tabSplitDrag.drag?.targetTabID == tab.id,
              tabSplitDrag.drag?.targetPaneID == paneID else { return nil }
        return tabSplitDrag.drag?.edge
    }

    /// Tracks a pane-move drag: `location` is the pointer in global space. The
    /// drop target is whichever *other* pane's frame contains it (none over a
    /// gap), and the edge is which quadrant of that pane the pointer is in.
    /// Local @State, so only this grid re-renders per frame.
    private func updateDropTarget(source: UUID, location: CGPoint) {
        // First frame of the drag: grab the thumbnail once.
        if paneDrag == nil {
            dragThumbnail = thumbnail(for: source)
        }
        if let (targetID, frame) = paneFrames.first(where: { $0.key != source && $0.value.contains(location) }) {
            paneDrag = PaneMove(sourceID: source, location: location, targetID: targetID, edge: dropEdge(at: location, in: frame))
            NSCursor.closedHand.set()
        } else {
            paneDrag = PaneMove(sourceID: source, location: location, targetID: nil, edge: nil)
            NSCursor.operationNotAllowed.set()
        }
    }

    /// Commits a pane-move on release: splits the target on the chosen edge and
    /// drops the carried pane there.
    private func commitPaneMove() {
        if let paneDrag, let target = paneDrag.targetID, let edge = paneDrag.edge {
            tab.movePane(paneDrag.sourceID, edge, of: target)
        }
        paneDrag = nil
        dragThumbnail = nil
        // Clear the drag cursor; the next hover/move asserts the right one.
        NSCursor.arrow.set()
    }

    /// A snapshot of the carried pane's terminal (falls back to a labeled card
    /// for files), shown centered under the cursor while dragging. `size` is
    /// aspect-matched to the pane, so the whole pane scales down instead of
    /// being cropped.
    @ViewBuilder
    private func dragThumbnailView(for sourceID: UUID, size: CGSize) -> some View {
        let content = tab.allPanes.first { $0.id == sourceID }?.content
        Group {
            if let dragThumbnail {
                Image(nsImage: dragThumbnail)
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if let content {
                HStack(spacing: 6) {
                    if let path = content.fileIconPath {
                        MaterialFileIconView(path: path, size: 14)
                    } else {
                        Image(systemName: content.systemImage)
                    }
                    Text(content.title).lineLimit(1)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .frame(width: size.width, height: size.height, alignment: .center)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: Theme.background)))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: Theme.accent), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .opacity(0.9)
    }

    /// The thumbnail's on-screen size: the source pane's aspect ratio scaled to
    /// fit within `thumbnailMaxSize`.
    private func thumbnailFrame(for sourceID: UUID) -> CGSize {
        guard let frame = paneFrames[sourceID], frame.width > 0, frame.height > 0 else {
            return thumbnailMaxSize
        }
        let scale = min(thumbnailMaxSize.width / frame.width, thumbnailMaxSize.height / frame.height)
        return CGSize(width: frame.width * scale, height: frame.height * scale)
    }

    private func thumbnail(for sourceID: UUID) -> NSImage? {
        switch tab.allPanes.first(where: { $0.id == sourceID })?.content {
        case .session(let session):
            return session.surface.paneSnapshot()
        case .file(let file): return file.editorView?.paneSnapshot()
        case .browser(let browser): return browser.webView.paneSnapshot()
        default: return nil
        }
    }

    /// Which edge of `frame` the pointer is nearest — the target is cut into
    /// four triangular quadrants by its diagonals, the standard drop-zone
    /// scheme (VS Code, Ghostty).
    private func dropEdge(at location: CGPoint, in frame: CGRect) -> PaneDropEdge {
        let dx = (location.x - frame.midX) / max(frame.width, 1)
        let dy = (location.y - frame.midY) / max(frame.height, 1)
        if abs(dx) > abs(dy) {
            return dx < 0 ? .left : .right
        } else {
            return dy < 0 ? .top : .bottom
        }
    }

    private func draggedTabLabel(_ drag: TabSplitDragCoordinator.Drag) -> some View {
        HStack(spacing: 7) {
            if let fileIconPath = drag.fileIconPath {
                MaterialFileIconView(path: fileIconPath, size: 14)
            } else {
                Image(systemName: drag.systemImage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(nsColor: Theme.accent))
            }
            Text(drag.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            if drag.paneCount > 1 {
                Text("\(drag.paneCount)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.1)))
            }
        }
        .padding(.horizontal, 12)
        .frame(width: 220, height: 44, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(nsColor: Theme.background))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color(nsColor: Theme.accent), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .opacity(0.92)
    }

}

/// Invisible drag strip in the gap between two tiles. Dragging shifts weight
/// between the neighbors; the cursor hints at the resize direction.
private struct ResizableDivider: View {
    let axis: PaneSplitAxis
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .contentShape(Rectangle())
            // System pointer resolution rather than pushing onto the cursor
            // stack by hand — see SidebarResizeHandle for why the manual push
            // never showed up next to a file editor.
            .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
            // Global coordinate space is essential: the divider itself shifts
            // as the panes resize, so a local-space translation would be
            // measured against a moving reference frame and oscillate (the
            // divider fights the cursor). Global translation tracks the actual
            // pointer movement regardless. Matches SidebarResizeHandle.
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        onChanged(
                            axis == .horizontal
                                ? value.translation.width
                                : value.translation.height
                        )
                    }
                    .onEnded { _ in onEnded() }
            )
    }
}

/// One tile: hosts its content and, when the tab holds more than one pane,
/// draws an accent focus ring, its own title/actions header you can grab to
/// move the pane onto another, and a highlight while it's the drop target.
private struct PaneView: View {
    @ObservedObject var tab: PaneTab
    @ObservedObject private var themeChanges = Theme.changes
    let pane: Pane
    let showFocusRing: Bool
    /// Whether the header can be grabbed — false while zoomed, where there is
    /// no other pane on screen to drop onto.
    let allowsMove: Bool
    /// The pane currently being carried by a move drag (dimmed).
    let isMoveSource: Bool
    /// When this pane is the drop target, the edge the carried pane will land
    /// on — drives the half-pane preview. Nil when it isn't the target.
    let dropEdge: PaneDropEdge?
    /// Reports the pointer (global space) as the header title is dragged.
    let onMove: (CGPoint) -> Void
    let onMoveEnded: () -> Void
    /// Splits the focused pane on the given edge (from the content's context
    /// menu).
    let onSplit: (PaneDropEdge) -> Void
    let onNewBrowserTab: (String?) -> Void
    let onNewBrowserPane: (String?) -> Void
    let onNewFileTab: (String) -> Void
    let onNewFilePane: (String) -> Void
    let onClosePane: () -> Void

    @State private var isHovered = false

    private var isFocused: Bool { tab.focusedPaneID == pane.id }

    /// Marks this pane focused — invoked when its content takes first-responder
    /// status (a click). Idempotent when already focused.
    private func focus() {
        if tab.focusedPaneID != pane.id {
            tab.focusedPaneID = pane.id
        }
    }

    var body: some View {
        // A split pane gets focus-aware chrome and its own header. Single-pane
        // tabs render their content without pane chrome.
        Group {
            if showFocusRing {
                VStack(spacing: 0) {
                    PaneHeaderView(
                        content: pane.content,
                        state: LysPaneHeaderState(
                            isFocused: isFocused,
                            multiplePanes: tab.hasMultiplePanes,
                            isZoomed: tab.isZoomed,
                            allowsMove: allowsMove,
                            paneHovered: isHovered
                        ),
                        actions: LysPaneHeaderActions(
                            focus: focus,
                            split: splitFromMenu,
                            toggleZoom: { tab.toggleZoom() },
                            closePane: { focus(); onClosePane() },
                            onMove: onMove,
                            onMoveEnded: onMoveEnded
                        )
                    )
                    // The tooltip hangs into the terminal below. Keep the header
                    // above that AppKit-backed sibling so its material and text
                    // aren't covered while only the shadow remains visible.
                    .zIndex(1)
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .overlay { unfocusedVeil }
                // Deliberately no clip: masking an AppKit view forces an
                // offscreen recomposite that flickers on live resize. The
                // focus ring paints the corners in the gap colour instead.
                .overlay { focusRing }
                .onHover { isHovered = $0 }
            } else {
                content
            }
        }
        .overlay { dropHighlight }
        .opacity(isMoveSource ? 0.55 : 1)
        // Single-pane tabs report their full-bleed frame too, making their
        // content a valid target for a tab dragged down from the strip.
        .background(frameReporter)
    }

    /// Focuses this pane, then splits it — the context menu acts on the pane it
    /// was opened over, not whatever held focus before.
    private func splitFromMenu(_ edge: PaneDropEdge) {
        focus()
        onSplit(edge)
    }

    private func newBrowserTabFromMenu(initialURL: String?) {
        focus()
        onNewBrowserTab(initialURL)
    }

    private func newBrowserPaneFromMenu(initialURL: String?) {
        focus()
        onNewBrowserPane(initialURL)
    }

    private func newFileTabFromMenu(path: String) {
        focus()
        onNewFileTab(path)
    }

    private func newFilePaneFromMenu(path: String) {
        focus()
        onNewFilePane(path)
    }

    @ViewBuilder
    private var content: some View {
        switch pane.content {
        case .session(let session):
            TerminalHostView(
                session: session,
                isFocused: isFocused,
                onFocused: focus,
                onSplit: splitFromMenu,
                onNewBrowserTab: newBrowserTabFromMenu,
                onNewBrowserPane: newBrowserPaneFromMenu,
                onNewFileTab: newFileTabFromMenu,
                onNewFilePane: newFilePaneFromMenu
            )
                .background(Color(nsColor: Theme.background))
                .overlay(alignment: .topTrailing) {
                    TerminalFindOverlay(find: session.find)
                }
        case .file(let file):
            FileViewerView(
                file: file,
                isFocused: isFocused,
                onFocused: focus,
                onSplit: splitFromMenu
            )
                .background(Color(nsColor: Theme.background))
        case .browser(let browser):
            BrowserView(
                browser: browser,
                isFocused: isFocused,
                onFocused: focus,
                onNewBrowserTab: newBrowserTabFromMenu,
                onNewBrowserPane: newBrowserPaneFromMenu
            )
                .background(Color(nsColor: Theme.background))
        case .diff:
            // Rendered by the always-mounted diff stack behind the layout; stay
            // transparent and non-interactive so clicks and scrolls reach it.
            Color.clear.allowsHitTesting(false)
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Kero v2's pane edge in place of an accent ring: a hairline in light,
    /// a lit 1px edge in dark. Unfocused panes dim instead (below).
    private var focusRing: some View {
        ZStack {
            // Full-width colour on the content's edge rows, such as tmux's
            // status bar, would show square corners past the round stroke.
            // Paint what lies outside the curve instead of clipping (above).
            PaneCornerMask(radius: Self.radius)
                .fill(Color(nsColor: Theme.sidebar), style: FillStyle(eoFill: true))
            if colorScheme == .dark {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.primary.opacity(0.18), Color.primary.opacity(0.06)],
                            startPoint: .top, endPoint: .bottom),
                        lineWidth: 1)
            } else {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.106), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    static let radius: CGFloat = 14

    /// With several panes, the ones you are not in fade back, as in Kero v2.
    /// Browser panes keep full colour: a page is read, not typed into.
    @ViewBuilder
    private var unfocusedVeil: some View {
        if tab.hasMultiplePanes, !isFocused, !tab.isZoomed, !pane.content.isBrowser {
            Rectangle()
                .fill(colorScheme == .dark
                    ? Color(.sRGB, red: 14 / 255, green: 13 / 255, blue: 18 / 255, opacity: 0.42)
                    : Color(.sRGB, red: 250 / 255, green: 248 / 255, blue: 252 / 255, opacity: 0.28))
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var dropHighlight: some View {
        if let dropEdge {
            GeometryReader { geo in
                let rect = highlightRect(for: dropEdge, in: geo.size)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: Theme.accent).opacity(0.18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color(nsColor: Theme.accent), lineWidth: 2)
                    )
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
            .allowsHitTesting(false)
        }
    }

    /// The half of the pane that previews where the dragged pane will land.
    private func highlightRect(for edge: PaneDropEdge, in size: CGSize) -> CGRect {
        switch edge {
        case .left:   return CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        case .right:  return CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
        case .top:    return CGRect(x: 0, y: 0, width: size.width, height: size.height / 2)
        case .bottom: return CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        }
    }

    private var frameReporter: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: PaneFramePreferenceKey.self,
                value: [pane.id: proxy.frame(in: .global)]
            )
        }
    }
}

struct LysPaneHeaderState: Equatable {
    var isFocused: Bool
    var multiplePanes: Bool
    var isZoomed: Bool
    var allowsMove: Bool
    var paneHovered: Bool
}

struct LysPaneHeaderActions {
    var focus: () -> Void
    var split: (PaneDropEdge) -> Void
    var toggleZoom: () -> Void
    var closePane: () -> Void
    var onMove: (CGPoint) -> Void
    var onMoveEnded: () -> Void
}

/// Picks the per-kind wrapper that observes the content, so live titles,
/// paths and dirty state update without rebuilding the pane layout. The
/// header itself is AppKit (`LysPaneHeaderView`).
private struct PaneHeaderView: View {
    let content: PaneContent
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    var body: some View {
        switch content {
        case .session(let session):
            SessionPaneHeader(session: session, state: state, actions: actions)
        case .file(let file):
            FilePaneHeader(file: file, state: state, actions: actions)
        case .browser(let browser):
            BrowserPaneHeader(browser: browser, state: state, actions: actions)
        case .diff(let diff):
            LysPaneHeaderHost(
                model: LysPaneHeaderModel(systemImage: "plus.forwardslash.minus", title: diff.title),
                session: nil, state: state, actions: actions)
        }
    }
}

private struct SessionPaneHeader: View {
    @ObservedObject var session: TerminalSession
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    var body: some View {
        if let connection = session.location.remoteConnection {
            RemoteSessionPaneHeader(
                session: session, connection: connection, state: state, actions: actions)
        } else {
            LysPaneHeaderHost(
                model: LysPaneHeaderModel(
                    systemImage: "terminal",
                    title: session.title,
                    path: session.workingDirectory.map(abbreviatingHome),
                    rollup: session.agentRollup),
                session: session, state: state, actions: actions)
        }
    }
}

private struct RemoteSessionPaneHeader: View {
    @ObservedObject var session: TerminalSession
    @ObservedObject var connection: RemoteConnection
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    var body: some View {
        LysPaneHeaderHost(
            model: LysPaneHeaderModel(
                systemImage: "terminal",
                title: session.title,
                // The sidebar's name for the machine: its ssh config alias.
                host: SidebarMachine(connection: connection).label,
                path: connection.workingDirectory.map { remoteHome($0, user: connection.user) } ?? "",
                rollup: session.agentRollup,
                tooltip: connection.destination),
            session: session, state: state, actions: actions)
    }
}

private struct FilePaneHeader: View {
    @ObservedObject var file: FileTab
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    var body: some View {
        LysPaneHeaderHost(
            model: LysPaneHeaderModel(
                systemImage: "doc.text", title: file.name,
                isDirty: file.isDirty, tooltip: file.path),
            session: nil, state: state, actions: actions)
    }
}

private struct BrowserPaneHeader: View {
    @ObservedObject var browser: BrowserTab
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    var body: some View {
        LysPaneHeaderHost(
            model: LysPaneHeaderModel(
                systemImage: "globe", title: browser.title, tooltip: browser.urlString),
            session: nil, state: state, actions: actions)
    }
}

/// Mounts the AppKit header in the SwiftUI pane grid.
private struct LysPaneHeaderHost: NSViewRepresentable {
    let model: LysPaneHeaderModel
    let session: TerminalSession?
    let state: LysPaneHeaderState
    let actions: LysPaneHeaderActions

    func makeNSView(context: Context) -> LysPaneHeaderView {
        let view = LysPaneHeaderView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: LysPaneHeaderView, context: Context) {
        view.focus = actions.focus
        view.split = actions.split
        view.toggleZoom = actions.toggleZoom
        view.closePane = actions.closePane
        view.onMove = actions.onMove
        view.onMoveEnded = actions.onMoveEnded
        view.apply(
            model: model, session: session, isFocused: state.isFocused,
            multiplePanes: state.multiplePanes, isZoomed: state.isZoomed,
            allowsMove: state.allowsMove, paneHovered: state.paneHovered)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LysPaneHeaderView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: LysPaneHeaderView.height)
    }
}

/// The usual home folders on Linux and macOS hosts, shown as ~.
private func remoteHome(_ path: String, user: String) -> String {
    guard !user.isEmpty else { return path }
    for home in ["/home/\(user)", "/Users/\(user)"] + (user == "root" ? ["/root"] : []) {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    }
    return path
}

private func abbreviatingHome(_ path: String) -> String {
    // The shell reports its directory as a file URL (OSC 7).
    var path = path
    if path.hasPrefix("file://"), let url = URL(string: path) { path = url.path }
    let home = NSHomeDirectory()
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

/// Mounts a session's find bar only while it is open, so a closed bar never
/// sits over the terminal swallowing clicks. Separate from `PaneView` so that
/// opening and closing it re-renders nothing but the overlay.
private struct TerminalFindOverlay: View {
    @ObservedObject var find: TerminalFind

    var body: some View {
        if find.isPresented {
            TerminalFindBar(find: find)
        }
    }
}

/// Collects each pane's global-space frame so a move drag can hit-test the
/// cursor against them.
private struct PaneFramePreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private extension NSView {
    /// A bitmap of the view's current rendering, used as the drag thumbnail.
    func paneSnapshot() -> NSImage? {
        guard bounds.width > 0, bounds.height > 0,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

/// The pane's rectangle less its rounded rectangle: the four corner slivers.
private struct PaneCornerMask: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        return path
    }
}
