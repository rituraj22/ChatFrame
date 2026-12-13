import SwiftUI
import AppKit
import ChatterCore

/// Recursive draggable split-pane tree supporting:
/// - Unlimited horizontal & vertical splits with resizable dividers (double-click divider to reset 50/50)
/// - Direct 120fps workspace-coordinate header drag-and-drop (no cross-app `NSDraggingSession` / `.onDrop` races):
///   Swap (center), Stack Above/Below (top/bottom edges), Move Here (unified column seams), Move to Left/Right (outer edges).
public struct SplitContainerView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    public let node: SplitNode
    public let tabID: UUID
    public let totalLeaves: Int
    public let isTabVisible: Bool
    public let onRequestAddPane: (UUID, PaneAddAction) -> Void
    public let onRequestChangeChannel: (UUID) -> Void
    public let onRequestHistoryBrowser: (String) -> Void
    public let onOpenSettings: (SettingsView.Section) -> Void

    @StateObject private var dragCoordinator = SplitPaneDragCoordinator()

    private var palette: ThemePalette { settingsStore.activePalette }
    private var workspaceCoordSpaceName: String { "chatterSplitWorkspace:\(tabID.uuidString)" }

    public init(
        engine: ChatEngine,
        settingsStore: SettingsStore,
        node: SplitNode,
        tabID: UUID,
        totalLeaves: Int,
        isTabVisible: Bool = true,
        onRequestAddPane: @escaping (UUID, PaneAddAction) -> Void,
        onRequestChangeChannel: @escaping (UUID) -> Void,
        onRequestHistoryBrowser: @escaping (String) -> Void,
        onOpenSettings: @escaping (SettingsView.Section) -> Void
    ) {
        self.engine = engine
        self.settingsStore = settingsStore
        self.node = node
        self.tabID = tabID
        self.totalLeaves = totalLeaves
        self.isTabVisible = isTabVisible
        self.onRequestAddPane = onRequestAddPane
        self.onRequestChangeChannel = onRequestChangeChannel
        self.onRequestHistoryBrowser = onRequestHistoryBrowser
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        GeometryReader { geo in
            let _ = dragCoordinator.syncContext(
                node: node,
                containerSize: geo.size,
                tabID: tabID,
                totalLeaves: totalLeaves,
                engine: engine
            )

            ZStack {
                SplitNodeRecursiveView(
                    engine: engine,
                    settingsStore: settingsStore,
                    node: node,
                    tabID: tabID,
                    totalLeaves: totalLeaves,
                    isTabVisible: isTabVisible,
                    workspaceCoordSpaceName: workspaceCoordSpaceName,
                    dragCoordinator: dragCoordinator,
                    onRequestAddPane: onRequestAddPane,
                    onRequestChangeChannel: onRequestChangeChannel,
                    onRequestHistoryBrowser: onRequestHistoryBrowser,
                    onOpenSettings: onOpenSettings
                )

                // Live workspace drop target overlay + floating cursor pill (rendered strictly while dragging)
                if let srcID = dragCoordinator.draggedLeafID, totalLeaves > 1 {
                    let showLeftHint = !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: nil, placement: .rootLeftPane)
                    let showRightHint = !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: nil, placement: .rootRightPane)

                    WorkspaceDropPreviewOverlay(
                        target: dragCoordinator.activeDropTarget,
                        containerSize: geo.size,
                        palette: palette,
                        showLeftEdgeHint: showLeftHint,
                        showRightEdgeHint: showRightHint
                    )
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.12), value: dragCoordinator.activeDropTarget)

                    FloatingPaneDragPill(
                        title: dragCoordinator.draggedTitle,
                        isLive: dragCoordinator.draggedIsLive,
                        palette: palette
                    )
                    .position(
                        x: min(max(64, dragCoordinator.pointerLocation.x), max(64, geo.size.width - 64)),
                        y: min(max(20, dragCoordinator.pointerLocation.y - 16), max(20, geo.size.height - 20))
                    )
                    .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: workspaceCoordSpaceName)
        }
        .onDisappear {
            dragCoordinator.cancelDrag()
        }
        .onChange(of: isTabVisible) { _, visible in
            if !visible {
                dragCoordinator.cancelDrag()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            dragCoordinator.cancelDrag()
        }
    }
}

/// Manages direct 120fps workspace-coordinate drag rearrangement for split pane headers.
/// Completely bypasses macOS `NSDraggingSession` / `.onDrop` so drags work identically on every
/// macOS version with zero drop-registration races, zero pasteboard pollution, and instant Esc cancel.
@MainActor
final class SplitPaneDragCoordinator: ObservableObject {
    @Published var draggedLeafID: UUID? = nil
    @Published var draggedTitle: String = ""
    @Published var draggedIsLive: Bool = false
    @Published var pointerLocation: CGPoint = .zero
    @Published var activeDropTarget: WorkspaceSplitDropTarget? = nil

    // Non-@Published live context synced from SplitContainerView.body
    private var node: SplitNode = .leaf(SplitLeaf(channel: ""))
    private var containerSize: CGSize = .zero
    private var tabID: UUID = UUID()
    private var totalLeaves: Int = 1
    private weak var engine: ChatEngine?

    private var cachedLayout: SplitWorkspaceLayoutGeometry?
    private var dragCancelled = false
    private var lastDragEndedAt: Date = .distantPast
    private var escMonitor: Any?

    var didRecentlyFinishDrag: Bool {
        draggedLeafID != nil || Date().timeIntervalSince(lastDragEndedAt) < 0.22
    }

    func syncContext(
        node: SplitNode,
        containerSize: CGSize,
        tabID: UUID,
        totalLeaves: Int,
        engine: ChatEngine
    ) {
        self.node = node
        self.containerSize = containerSize
        self.tabID = tabID
        self.totalLeaves = totalLeaves
        self.engine = engine
    }

    func updateDrag(leafID: UUID, title: String, isLive: Bool, location: CGPoint) {
        guard totalLeaves > 1 else { return }

        if dragCancelled {
            return
        }

        if draggedLeafID != leafID {
            draggedLeafID = leafID
            draggedTitle = title
            draggedIsLive = isLive
            cachedLayout = SplitWorkspaceLayoutGeometry.collect(node: node, in: containerSize)
            PointerCursorCoordinator.shared.isPaneDragging = true
            PointerCursorCoordinator.shared.applyCurrentCursor()
            installEscMonitor()
        }

        pointerLocation = location

        let layout = cachedLayout ?? SplitWorkspaceLayoutGeometry.collect(node: node, in: containerSize)
        let nextTarget = Self.computeTarget(
            at: location,
            sourceLeafID: leafID,
            node: node,
            layout: layout,
            containerSize: containerSize
        )
        if activeDropTarget != nextTarget {
            activeDropTarget = nextTarget
        }
    }

    func endDrag(leafID: UUID, location: CGPoint) {
        removeEscMonitor()

        if dragCancelled {
            dragCancelled = false
            lastDragEndedAt = Date()
            PointerCursorCoordinator.shared.isPaneDragging = false
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }

        guard draggedLeafID == leafID else {
            PointerCursorCoordinator.shared.isPaneDragging = false
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }

        let layout = cachedLayout ?? SplitWorkspaceLayoutGeometry.collect(node: node, in: containerSize)
        let target = activeDropTarget ?? Self.computeTarget(
            at: location,
            sourceLeafID: leafID,
            node: node,
            layout: layout,
            containerSize: containerSize
        )

        draggedLeafID = nil
        activeDropTarget = nil
        cachedLayout = nil
        lastDragEndedAt = Date()
        PointerCursorCoordinator.shared.isPaneDragging = false
        PointerCursorCoordinator.shared.applyCurrentCursor()

        guard let target, let engine else { return }
        let currentTabID = tabID

        withAnimation(.easeOut(duration: 0.16)) {
            switch target {
            case .rootLeft:
                engine.moveSplitToRootEdge(inTab: currentTabID, sourceLeafID: leafID, placement: .rootLeftPane)
            case .rootRight:
                engine.moveSplitToRootEdge(inTab: currentTabID, sourceLeafID: leafID, placement: .rootRightPane)
            case .seam(_, _, _, let beforeLeafID, let depth):
                engine.moveSplitToHorizontalSeam(inTab: currentTabID, sourceLeafID: leafID, beforeLeafID: beforeLeafID, horizontalDepth: depth)
            case .swap(let targetLeafID, _, _):
                engine.rearrangeSplit(inTab: currentTabID, sourceLeafID: leafID, targetLeafID: targetLeafID, placement: .swap)
            case .stackAbove(let targetLeafID, _, _):
                engine.rearrangeSplit(inTab: currentTabID, sourceLeafID: leafID, targetLeafID: targetLeafID, placement: .top)
            case .stackBelow(let targetLeafID, _, _):
                engine.rearrangeSplit(inTab: currentTabID, sourceLeafID: leafID, targetLeafID: targetLeafID, placement: .bottom)
            }
        }
    }

    func cancelDrag() {
        removeEscMonitor()
        PointerCursorCoordinator.shared.isPaneDragging = false
        if draggedLeafID != nil {
            dragCancelled = true
            draggedLeafID = nil
            activeDropTarget = nil
            cachedLayout = nil
            lastDragEndedAt = Date()
            PointerCursorCoordinator.shared.applyCurrentCursor()
        }
    }

    func resetCancelFlagIfNeeded() {
        if draggedLeafID == nil {
            dragCancelled = false
        }
    }

    private func installEscMonitor() {
        removeEscMonitor()
        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.draggedLeafID != nil else { return event }
            if event.keyCode == 53 { // Escape cancels drag immediately
                self.cancelDrag()
                return nil
            }
            return event
        }
    }

    private func removeEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
            self.escMonitor = nil
        }
    }

    deinit {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
        }
    }

    static func computeTarget(
        at point: CGPoint,
        sourceLeafID srcID: UUID,
        node: SplitNode,
        layout: SplitWorkspaceLayoutGeometry,
        containerSize: CGSize
    ) -> WorkspaceSplitDropTarget? {
        guard containerSize.width > 20, containerSize.height > 20 else { return nil }
        // Ignore drops released far outside the workspace bounds
        let workspaceBounds = CGRect(origin: .zero, size: containerSize).insetBy(dx: -24, dy: -24)
        guard workspaceBounds.contains(point) else { return nil }

        let clampedPoint = CGPoint(
            x: min(max(0, point.x), containerSize.width),
            y: min(max(0, point.y), containerSize.height)
        )

        let resultingRootCols: Int = {
            guard let withoutSrc = node.removing(leafID: srcID) else { return max(2, layout.leaves.count) }
            return withoutSrc.linearChain(along: .horizontal).count + 1
        }()

        // 1. Far-left / far-right outer workspace edges (automatically hidden if no-op)
        let outerEdgeBand: CGFloat = 44
        if clampedPoint.x <= outerEdgeBand,
           !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: nil, placement: .rootLeftPane) {
            return .rootLeft(columnCount: resultingRootCols)
        }
        if clampedPoint.x >= containerSize.width - outerEdgeBand,
           !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: nil, placement: .rootRightPane) {
            return .rootRight(columnCount: resultingRootCols)
        }

        // 2. Unified vertical seams between columns (single target straddling both sides of divider; no-ops suppressed)
        let seamHalfBand: CGFloat = 28
        var bestSeam: (seam: SplitWorkspaceLayoutGeometry.HorizontalSeam, beforeLeafID: UUID, dist: CGFloat)? = nil
        for seam in layout.seams {
            guard clampedPoint.y >= seam.minY && clampedPoint.y <= seam.maxY else { continue }
            let dist = abs(clampedPoint.x - seam.x)
            guard dist <= seamHalfBand else { continue }
            guard let anchorID = seam.rightSubtreeLeaves.first(where: { $0 != srcID }) else { continue }
            guard !node.wouldSeamMoveBeNoOp(sourceLeafID: srcID, beforeLeafID: anchorID, horizontalDepth: seam.horizontalDepth) else {
                continue
            }
            if bestSeam == nil || dist < bestSeam!.dist {
                bestSeam = (seam, anchorID, dist)
            }
        }
        if let chosen = bestSeam {
            return .seam(
                x: chosen.seam.x,
                minY: chosen.seam.minY,
                maxY: chosen.seam.maxY,
                beforeLeafID: chosen.beforeLeafID,
                horizontalDepth: chosen.seam.horizontalDepth
            )
        }

        // 3. Pane targets (Center = Swap, Top/Bottom edge = Stack Above/Below; hovering source pane returns nil).
        //    Includes a 4pt divider-gap fallback so crossing 5pt horizontal dividers never flickers.
        let hit = layout.leaves.first(where: { $0.rect.contains(clampedPoint) })
            ?? layout.leaves.first(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(clampedPoint) })
        guard let hit, hit.leaf.id != srcID else {
            return nil
        }

        let title = hit.leaf.displayTitle
        let ny = (clampedPoint.y - hit.rect.minY) / max(1, hit.rect.height)
        let verticalBand = min(0.24, 90 / max(1, hit.rect.height))

        if ny < verticalBand,
           !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: hit.leaf.id, placement: .top) {
            return .stackAbove(leafID: hit.leaf.id, title: title, rect: hit.rect)
        }
        if ny > (1 - verticalBand),
           !node.wouldBeNoOp(sourceLeafID: srcID, targetLeafID: hit.leaf.id, placement: .bottom) {
            return .stackBelow(leafID: hit.leaf.id, title: title, rect: hit.rect)
        }
        return .swap(leafID: hit.leaf.id, title: title, rect: hit.rect)
    }
}

private struct FloatingPaneDragPill: View {
    let title: String
    let isLive: Bool
    let palette: ThemePalette

    var body: some View {
        HStack(spacing: 6) {
            if isLive {
                Circle()
                    .fill(Color.red)
                    .frame(width: 6, height: 6)
            } else {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.accent))
            }
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(rgb: palette.primaryText))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(rgb: palette.elevatedSurface).opacity(0.96), in: Capsule())
        .overlay(Capsule().stroke(Color(rgb: palette.accent), lineWidth: 1.25))
        .shadow(color: Color.black.opacity(0.38), radius: 12, y: 4)
    }
}

private struct SplitNodeRecursiveView: View {
    @ObservedObject var engine: ChatEngine
    @ObservedObject var settingsStore: SettingsStore
    let node: SplitNode
    let tabID: UUID
    let totalLeaves: Int
    let isTabVisible: Bool
    let workspaceCoordSpaceName: String
    @ObservedObject var dragCoordinator: SplitPaneDragCoordinator
    let onRequestAddPane: (UUID, PaneAddAction) -> Void
    let onRequestChangeChannel: (UUID) -> Void
    let onRequestHistoryBrowser: (String) -> Void
    let onOpenSettings: (SettingsView.Section) -> Void

    var body: some View {
        switch node {
        case .leaf(let leaf):
            if let channel = engine.channels[leaf.channel] {
                DroppableSplitLeafWrapper(
                    leaf: leaf,
                    tabID: tabID,
                    totalLeaves: totalLeaves,
                    isTabVisible: isTabVisible,
                    workspaceCoordSpaceName: workspaceCoordSpaceName,
                    engine: engine,
                    settingsStore: settingsStore,
                    channel: channel,
                    dragCoordinator: dragCoordinator,
                    onRequestAddPane: { action in onRequestAddPane(leaf.id, action) },
                    onRequestChangeChannel: { onRequestChangeChannel(leaf.id) },
                    onRequestHistoryBrowser: onRequestHistoryBrowser,
                    onOpenSettings: onOpenSettings
                )
                .id(leaf.id)
            } else {
                Color(rgb: settingsStore.activePalette.chatBackground)
                    .onAppear {
                        _ = engine.ensureChannel(name: leaf.channel, kind: leaf.kind)
                    }
                    .id(leaf.id)
            }

        case .branch(let branchID, let axis, let ratio, let first, let second):
            SplitBranchView(
                branchID: branchID,
                axis: axis,
                storedRatio: ratio,
                first: first,
                second: second,
                engine: engine,
                settingsStore: settingsStore,
                tabID: tabID,
                totalLeaves: totalLeaves,
                isTabVisible: isTabVisible,
                workspaceCoordSpaceName: workspaceCoordSpaceName,
                dragCoordinator: dragCoordinator,
                onRequestAddPane: onRequestAddPane,
                onRequestChangeChannel: onRequestChangeChannel,
                onRequestHistoryBrowser: onRequestHistoryBrowser,
                onOpenSettings: onOpenSettings
            )
        }
    }
}

/// Renders a single split branch with 120fps local-state divider dragging (no SettingsStore churn per pixel!)
/// and global-coordinate translation so the handle stays 1:1 locked to the mouse cursor.
private struct SplitBranchView: View {
    let branchID: UUID
    let axis: SplitAxis
    let storedRatio: CGFloat
    let first: SplitNode
    let second: SplitNode
    @ObservedObject var engine: ChatEngine
    @ObservedObject var settingsStore: SettingsStore
    let tabID: UUID
    let totalLeaves: Int
    let isTabVisible: Bool
    let workspaceCoordSpaceName: String
    @ObservedObject var dragCoordinator: SplitPaneDragCoordinator
    let onRequestAddPane: (UUID, PaneAddAction) -> Void
    let onRequestChangeChannel: (UUID) -> Void
    let onRequestHistoryBrowser: (String) -> Void
    let onOpenSettings: (SettingsView.Section) -> Void

    @State private var liveRatio: CGFloat? = nil
    @State private var dragStartRatio: CGFloat? = nil

    private var palette: ThemePalette { settingsStore.activePalette }
    private var activeRatio: CGFloat { liveRatio ?? storedRatio }

    private static let dividerThickness: CGFloat = 5

    static func splitSizes(total: CGFloat, ratio: CGFloat) -> (available: CGFloat, first: CGFloat, second: CGFloat) {
        let available = max(0, total - dividerThickness)
        let minPane = min(60, available * 0.5)
        let clampedFirst = min(max(minPane, round(available * ratio)), max(minPane, available - minPane))
        let second = max(0, available - clampedFirst)
        return (available, clampedFirst, second)
    }

    var body: some View {
        GeometryReader { geo in
            let totalExtent = axis == .horizontal ? geo.size.width : geo.size.height
            let dims = Self.splitSizes(total: totalExtent, ratio: activeRatio)
            let dragDenom = max(120, dims.available)

            if axis == .horizontal {
                HStack(spacing: 0) {
                    childView(first).frame(width: dims.first)
                    dragHandle(dragDenom: dragDenom)
                    childView(second).frame(width: dims.second)
                }
            } else {
                VStack(spacing: 0) {
                    childView(first).frame(height: dims.first)
                    dragHandle(dragDenom: dragDenom)
                    childView(second).frame(height: dims.second)
                }
            }
        }
        .onDisappear {
            liveRatio = nil
            dragStartRatio = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if liveRatio != nil || dragStartRatio != nil {
                liveRatio = nil
                dragStartRatio = nil
            }
        }
    }

    private func childView(_ child: SplitNode) -> some View {
        SplitNodeRecursiveView(
            engine: engine,
            settingsStore: settingsStore,
            node: child,
            tabID: tabID,
            totalLeaves: totalLeaves,
            isTabVisible: isTabVisible,
            workspaceCoordSpaceName: workspaceCoordSpaceName,
            dragCoordinator: dragCoordinator,
            onRequestAddPane: onRequestAddPane,
            onRequestChangeChannel: onRequestChangeChannel,
            onRequestHistoryBrowser: onRequestHistoryBrowser,
            onOpenSettings: onOpenSettings
        )
    }

    private func dragHandle(dragDenom: CGFloat) -> some View {
        SplitDragHandle(
            axis: axis,
            palette: palette,
            onReset: {
                liveRatio = nil
                dragStartRatio = nil
                engine.updateSplitRatio(tabID: tabID, branchID: branchID, ratio: 0.5)
            },
            onDragChanged: { translation in
                let start = dragStartRatio ?? storedRatio
                if dragStartRatio == nil { dragStartRatio = start }
                liveRatio = min(0.85, max(0.15, start + translation / dragDenom))
            },
            onDragEnded: { translation in
                let start = dragStartRatio ?? storedRatio
                let finalRatio = min(0.85, max(0.15, start + translation / dragDenom))
                dragStartRatio = nil
                liveRatio = nil
                engine.updateSplitRatio(tabID: tabID, branchID: branchID, ratio: finalRatio)
            }
        )
        .frame(
            width: axis == .horizontal ? Self.dividerThickness : nil,
            height: axis == .vertical ? Self.dividerThickness : nil
        )
    }
}

/// Lightweight leaf wrapper that dims the currently-dragged pane cleanly while
/// `SplitContainerView` renders live drop targets and cursor feedback at workspace level.
private struct DroppableSplitLeafWrapper: View {
    let leaf: SplitLeaf
    let tabID: UUID
    let totalLeaves: Int
    let isTabVisible: Bool
    let workspaceCoordSpaceName: String
    @ObservedObject var engine: ChatEngine
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var channel: ChannelModel
    @ObservedObject var dragCoordinator: SplitPaneDragCoordinator
    let onRequestAddPane: (PaneAddAction) -> Void
    let onRequestChangeChannel: () -> Void
    let onRequestHistoryBrowser: (String) -> Void
    let onOpenSettings: (SettingsView.Section) -> Void

    private var palette: ThemePalette { settingsStore.activePalette }

    var body: some View {
        let isDragged = (dragCoordinator.draggedLeafID == leaf.id)
        ChatSplitView(
            engine: engine,
            settingsStore: settingsStore,
            channel: channel,
            leaf: leaf,
            tabID: tabID,
            isFocused: engine.focusedLeafID == leaf.id,
            canClose: totalLeaves > 1,
            isZoomed: engine.zoomedLeafID == leaf.id,
            isTabVisible: isTabVisible,
            isBeingDragged: isDragged,
            workspaceCoordSpaceName: workspaceCoordSpaceName,
            shouldSuppressHeaderTap: { dragCoordinator.didRecentlyFinishDrag },
            onHeaderDragChanged: { title, isLive, location in
                dragCoordinator.updateDrag(leafID: leaf.id, title: title, isLive: isLive, location: location)
            },
            onHeaderDragEnded: { location in
                dragCoordinator.endDrag(leafID: leaf.id, location: location)
                dragCoordinator.resetCancelFlagIfNeeded()
            },
            onRequestAddPane: onRequestAddPane,
            onRequestChangeChannel: onRequestChangeChannel,
            onRequestHistoryBrowser: onRequestHistoryBrowser,
            onOpenSettings: onOpenSettings
        )
        .opacity(isDragged ? 0.42 : 1.0)
        .overlay {
            if isDragged {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(
                        Color(rgb: palette.accent).opacity(0.65),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                    )
                    .padding(2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Emerald-teal accent for equal-width column insertion seams & outer edges.
private let equalColumnTint = Color(red: 0.14, green: 0.74, blue: 0.62)

/// Deterministic workspace geometry computed directly from `SplitNode` (exact match with `SplitBranchView`).
struct SplitWorkspaceLayoutGeometry {
    struct LeafFrame {
        let leaf: SplitLeaf
        let rect: CGRect
    }

    struct HorizontalSeam {
        let x: CGFloat
        let minY: CGFloat
        let maxY: CGFloat
        let rightSubtreeLeaves: [UUID]
        let horizontalDepth: Int
    }

    let leaves: [LeafFrame]
    let seams: [HorizontalSeam]

    static func collect(node: SplitNode, in size: CGSize) -> SplitWorkspaceLayoutGeometry {
        var leaves: [LeafFrame] = []
        var seams: [HorizontalSeam] = []
        walk(
            node: node,
            rect: CGRect(origin: .zero, size: size),
            horizontalDepth: 0,
            insideHorizontalChain: false,
            leaves: &leaves,
            seams: &seams
        )
        return SplitWorkspaceLayoutGeometry(leaves: leaves, seams: seams)
    }

    private static func walk(
        node: SplitNode,
        rect: CGRect,
        horizontalDepth: Int,
        insideHorizontalChain: Bool,
        leaves: inout [LeafFrame],
        seams: inout [HorizontalSeam]
    ) {
        switch node {
        case .leaf(let leaf):
            leaves.append(LeafFrame(leaf: leaf, rect: rect))

        case .branch(_, let axis, let ratio, let first, let second):
            let dividerThickness: CGFloat = 5
            if axis == .horizontal {
                let dims = SplitBranchView.splitSizes(total: rect.width, ratio: ratio)
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: dims.first, height: rect.height)
                let seamX = rect.minX + dims.first + dividerThickness * 0.5
                let secondRect = CGRect(x: rect.minX + dims.first + dividerThickness, y: rect.minY, width: dims.second, height: rect.height)

                seams.append(HorizontalSeam(
                    x: seamX,
                    minY: rect.minY,
                    maxY: rect.maxY,
                    rightSubtreeLeaves: second.allLeaves.map(\.id),
                    horizontalDepth: horizontalDepth
                ))

                walk(node: first, rect: firstRect, horizontalDepth: horizontalDepth, insideHorizontalChain: true, leaves: &leaves, seams: &seams)
                walk(node: second, rect: secondRect, horizontalDepth: horizontalDepth, insideHorizontalChain: true, leaves: &leaves, seams: &seams)
            } else {
                let dims = SplitBranchView.splitSizes(total: rect.height, ratio: ratio)
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: dims.first)
                let secondRect = CGRect(x: rect.minX, y: rect.minY + dims.first + dividerThickness, width: rect.width, height: dims.second)

                let childDepth = insideHorizontalChain ? horizontalDepth + 1 : horizontalDepth
                walk(node: first, rect: firstRect, horizontalDepth: childDepth, insideHorizontalChain: false, leaves: &leaves, seams: &seams)
                walk(node: second, rect: secondRect, horizontalDepth: childDepth, insideHorizontalChain: false, leaves: &leaves, seams: &seams)
            }
        }
    }
}

enum WorkspaceSplitDropTarget: Equatable {
    case rootLeft(columnCount: Int)
    case rootRight(columnCount: Int)
    case seam(x: CGFloat, minY: CGFloat, maxY: CGFloat, beforeLeafID: UUID, horizontalDepth: Int)
    case swap(leafID: UUID, title: String, rect: CGRect)
    case stackAbove(leafID: UUID, title: String, rect: CGRect)
    case stackBelow(leafID: UUID, title: String, rect: CGRect)
}

/// Clean, crisp drop preview rendered in workspace coordinates:
/// - Vertical glowing insertion line + `Move Here` pill right on a unified divider seam
/// - Full-height equal column preview + `Move to Left` / `Move to Right` on outer workspace edges
/// - Full-pane highlight + `Swap with <name>` in pane center
/// - Top/bottom half preview + `Stack Above/Below <name>` on vertical edges
private struct WorkspaceDropPreviewOverlay: View {
    let target: WorkspaceSplitDropTarget?
    let containerSize: CGSize
    let palette: ThemePalette
    let showLeftEdgeHint: Bool
    let showRightEdgeHint: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Subtle, non-intrusive edge bars hinting valid outer column drops before hovering a target
            if target == nil {
                if showLeftEdgeHint {
                    Capsule()
                        .fill(equalColumnTint.opacity(0.65))
                        .frame(width: 3.5, height: min(72, containerSize.height * 0.25))
                        .position(x: 5, y: containerSize.height * 0.5)
                }
                if showRightEdgeHint {
                    Capsule()
                        .fill(equalColumnTint.opacity(0.65))
                        .frame(width: 3.5, height: min(72, containerSize.height * 0.25))
                        .position(x: max(5, containerSize.width - 5), y: containerSize.height * 0.5)
                }
            }

            if let target {
                switch target {
                case .rootLeft(let colCount):
                    rootEdgePreview(isLeft: true, columnCount: colCount)

                case .rootRight(let colCount):
                    rootEdgePreview(isLeft: false, columnCount: colCount)

                case .seam(let x, let minY, let maxY, _, _):
                    seamPreview(x: x, minY: minY, maxY: maxY)

                case .swap(_, let title, let rect):
                    paneHighlight(
                        rect: rect.insetBy(dx: 6, dy: 6),
                        tint: Color(rgb: palette.accent),
                        symbol: "arrow.left.arrow.right",
                        label: "Swap with \(title)"
                    )

                case .stackAbove(_, let title, let rect):
                    let pad: CGFloat = 6
                    let box = CGRect(
                        x: rect.minX + pad,
                        y: rect.minY + pad,
                        width: max(20, rect.width - pad * 2),
                        height: max(20, (rect.height - pad * 2) * 0.48)
                    )
                    paneHighlight(
                        rect: box,
                        tint: Color(rgb: palette.accent),
                        symbol: "rectangle.tophalf.inset.filled",
                        label: "Stack Above \(title)"
                    )

                case .stackBelow(_, let title, let rect):
                    let pad: CGFloat = 6
                    let innerH = max(20, rect.height - pad * 2)
                    let boxH = innerH * 0.48
                    let box = CGRect(
                        x: rect.minX + pad,
                        y: rect.minY + pad + (innerH - boxH),
                        width: max(20, rect.width - pad * 2),
                        height: boxH
                    )
                    paneHighlight(
                        rect: box,
                        tint: Color(rgb: palette.accent),
                        symbol: "rectangle.bottomhalf.inset.filled",
                        label: "Stack Below \(title)"
                    )
                }
            }
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func seamPreview(x: CGFloat, minY: CGFloat, maxY: CGFloat) -> some View {
        let h = max(24, maxY - minY)
        let midY = minY + h * 0.5
        let clampedPillX = min(max(72, x), max(72, containerSize.width - 72))

        LinearGradient(
            colors: [.clear, equalColumnTint.opacity(0.24), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 44, height: max(16, h - 12))
        .position(x: x, y: midY)

        Capsule()
            .fill(equalColumnTint)
            .shadow(color: equalColumnTint.opacity(0.65), radius: 8)
            .frame(width: 4, height: max(16, h - 16))
            .position(x: x, y: midY)

        actionPill(symbol: "rectangle.split.3x1", label: "Move Here", tint: equalColumnTint)
            .position(x: clampedPillX, y: midY)
    }

    @ViewBuilder
    private func rootEdgePreview(isLeft: Bool, columnCount: Int) -> some View {
        let pad: CGFloat = 8
        let usableW = max(120, containerSize.width - pad * 2)
        let usableH = max(60, containerSize.height - pad * 2)
        let colW = max(120, min(usableW * 0.42, usableW / CGFloat(max(2, columnCount))))
        let boxX = isLeft ? pad : (pad + usableW - colW)
        let edgeBarX = isLeft ? pad : (pad + usableW)

        RoundedRectangle(cornerRadius: 10)
            .fill(equalColumnTint.opacity(0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(equalColumnTint.opacity(0.85), lineWidth: 2)
            )
            .overlay(
                actionPill(
                    symbol: isLeft ? "rectangle.leftthird.inset.filled" : "rectangle.rightthird.inset.filled",
                    label: isLeft ? "Move to Left" : "Move to Right",
                    tint: equalColumnTint
                )
            )
            .frame(width: colW, height: usableH)
            .offset(x: boxX, y: pad)

        Capsule()
            .fill(equalColumnTint)
            .shadow(color: equalColumnTint.opacity(0.65), radius: 8)
            .frame(width: 4, height: max(20, usableH - 12))
            .position(x: edgeBarX, y: containerSize.height * 0.5)
    }

    @ViewBuilder
    private func paneHighlight(rect: CGRect, tint: Color, symbol: String, label: String) -> some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(tint.opacity(0.18))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(tint, lineWidth: 2)
            )
            .overlay(
                actionPill(symbol: symbol, label: label, tint: tint)
            )
            .frame(width: max(20, rect.width), height: max(20, rect.height))
            .offset(x: rect.minX, y: rect.minY)
    }

    private func actionPill(symbol: String, label: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tint, in: Capsule())
        .shadow(color: Color.black.opacity(0.38), radius: 8, y: 2)
    }
}

/// Native AppKit split-pane divider view: genuinely hit-testable strictly within its 5pt bounds so
/// AppKit's `resetCursorRects()` + `cursorUpdate(with:)` display `.resizeLeftRight` / `.resizeUpDown`
/// with pixel-exact precision on the divider and nowhere else, with zero hidden-tab cursor leaks.
private struct SplitDragHandle: NSViewRepresentable {
    @Environment(\.chatterCursorTrackingEnabled) private var isCursorTrackingEnabled
    let axis: SplitAxis
    let palette: ThemePalette
    let onReset: () -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: (CGFloat) -> Void

    func makeNSView(context: Context) -> SplitDividerNSView {
        let view = SplitDividerNSView(axis: axis, isTrackingEnabled: isCursorTrackingEnabled)
        update(view)
        return view
    }

    func updateNSView(_ nsView: SplitDividerNSView, context: Context) {
        update(nsView)
    }

    private func update(_ view: SplitDividerNSView) {
        view.axis = axis
        view.isTrackingEnabled = isCursorTrackingEnabled
        view.backgroundColor = palette.windowBackground.nsColor
        view.idleLineColor = palette.border.nsColor
        view.activeLineColor = palette.accent.nsColor
        view.onReset = onReset
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
    }

    final class SplitDividerNSView: NSView {
        var axis: SplitAxis {
            didSet {
                if oldValue != axis {
                    if isHovered || isDragging {
                        PointerCursorCoordinator.shared.enterResize(self, cursor: resizeCursor)
                    }
                    window?.invalidateCursorRects(for: self)
                    needsDisplay = true
                }
            }
        }
        var isTrackingEnabled: Bool {
            didSet {
                guard oldValue != isTrackingEnabled else { return }
                isHidden = !isTrackingEnabled
                if !isTrackingEnabled {
                    teardownInteractionState()
                    if let existing = trackingArea {
                        removeTrackingArea(existing)
                        trackingArea = nil
                    }
                } else {
                    updateTrackingAreas()
                }
                window?.invalidateCursorRects(for: self)
            }
        }
        var backgroundColor: NSColor = .clear { didSet { if oldValue != backgroundColor { needsDisplay = true } } }
        var idleLineColor: NSColor = .separatorColor { didSet { if oldValue != idleLineColor { needsDisplay = true } } }
        var activeLineColor: NSColor = .controlAccentColor { didSet { if oldValue != activeLineColor { needsDisplay = true } } }
        var onReset: (() -> Void)?
        var onDragChanged: ((CGFloat) -> Void)?
        var onDragEnded: ((CGFloat) -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isHovered = false
        private var isDragging = false
        private var dragStartScreenPoint: NSPoint?

        private var resizeCursor: NSCursor {
            axis == .horizontal ? .resizeLeftRight : .resizeUpDown
        }

        init(axis: SplitAxis, isTrackingEnabled: Bool) {
            self.axis = axis
            self.isTrackingEnabled = isTrackingEnabled
            super.init(frame: .zero)
            self.isHidden = !isTrackingEnabled
            self.toolTip = "Drag to resize · Double-click to reset 50/50"
        }

        required init?(coder: NSCoder) {
            self.axis = .horizontal
            self.isTrackingEnabled = true
            super.init(coder: coder)
        }

        override var intrinsicContentSize: NSSize {
            axis == .horizontal
                ? NSSize(width: 5, height: NSView.noIntrinsicMetric)
                : NSSize(width: NSView.noIntrinsicMetric, height: 5)
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return nil }
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                teardownInteractionState()
                window?.invalidateCursorRects(for: self)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.invalidateCursorRects(for: self)
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            let changed = newOrigin != frame.origin
            super.setFrameOrigin(newOrigin)
            if changed {
                window?.invalidateCursorRects(for: self)
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = newSize != frame.size
            super.setFrameSize(newSize)
            if changed {
                window?.invalidateCursorRects(for: self)
            }
        }

        override func resetCursorRects() {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            addCursorRect(bounds, cursor: resizeCursor)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
                trackingArea = nil
            }
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func cursorUpdate(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            if PointerCursorCoordinator.shared.isPaneDragging {
                NSCursor.closedHand.set()
                return
            }
            resizeCursor.set()
        }

        override func mouseEntered(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            guard !PointerCursorCoordinator.shared.isPaneDragging else { return }
            isHovered = true
            needsDisplay = true
            PointerCursorCoordinator.shared.enterResize(self, cursor: resizeCursor)
            resizeCursor.set()
        }

        override func mouseMoved(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            if !PointerCursorCoordinator.shared.isPaneDragging {
                resizeCursor.set()
            }
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            needsDisplay = true
            if !isDragging {
                PointerCursorCoordinator.shared.exitResize(self)
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard isTrackingEnabled else { return }
            if event.clickCount == 2 {
                dragStartScreenPoint = nil
                isDragging = false
                needsDisplay = true
                onReset?()
                return
            }
            isDragging = true
            dragStartScreenPoint = NSEvent.mouseLocation
            PointerCursorCoordinator.shared.enterResize(self, cursor: resizeCursor)
            resizeCursor.set()
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging, let start = dragStartScreenPoint else { return }
            resizeCursor.set()
            let current = NSEvent.mouseLocation
            let delta: CGFloat = axis == .horizontal
                ? (current.x - start.x)
                : (start.y - current.y)
            onDragChanged?(delta)
        }

        override func mouseUp(with event: NSEvent) {
            guard isDragging else { return }
            let delta: CGFloat
            if let start = dragStartScreenPoint {
                let current = NSEvent.mouseLocation
                delta = axis == .horizontal ? (current.x - start.x) : (start.y - current.y)
            } else {
                delta = 0
            }
            isDragging = false
            dragStartScreenPoint = nil

            let localPt = convert(event.locationInWindow, from: nil)
            let stillInside = bounds.contains(localPt)
            isHovered = stillInside
            needsDisplay = true

            if !stillInside {
                PointerCursorCoordinator.shared.exitResize(self)
            }
            PointerCursorCoordinator.shared.applyCurrentCursor()
            onDragEnded?(delta)
        }

        override func draw(_ dirtyRect: NSRect) {
            backgroundColor.setFill()
            bounds.fill()

            let isActive = (isHovered || isDragging) && !PointerCursorCoordinator.shared.isPaneDragging
            let thickness: CGFloat = isActive ? 2.0 : 1.0
            let lineColor = isActive ? activeLineColor : idleLineColor
            lineColor.setFill()

            let lineRect: NSRect
            if axis == .horizontal {
                let x = floor((bounds.width - thickness) * 0.5)
                lineRect = NSRect(x: x, y: 0, width: thickness, height: bounds.height)
            } else {
                let y = floor((bounds.height - thickness) * 0.5)
                lineRect = NSRect(x: 0, y: y, width: bounds.width, height: thickness)
            }
            lineRect.fill()
        }

        private func teardownInteractionState() {
            let wasActive = isHovered || isDragging
            isHovered = false
            isDragging = false
            dragStartScreenPoint = nil
            if wasActive {
                PointerCursorCoordinator.shared.exitResize(self)
                needsDisplay = true
            }
        }
    }
}
