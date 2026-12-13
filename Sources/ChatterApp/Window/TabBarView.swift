import SwiftUI
import AppKit
import Combine
import ChatterCore

/// Pure deterministic slot geometry for Chrome-style uniform tab sizing + always-reserved drag gutter.
private struct TabStripMetrics {
    let spacing: CGFloat = 4
    let plusWidth: CGFloat = 28
    let pinnedWidth: CGFloat
    let regularWidth: CGFloat
    let plusOriginX: CGFloat
    let dragGutterOriginX: CGFloat

    init(tabs: [WorkspaceTab], totalWidth: CGFloat) {
        let maxPinnedW: CGFloat = 92
        let minPinnedW: CGFloat = 52
        let maxRegularW: CGFloat = 184
        let minRegularW: CGFloat = 68
        let minDragGutter: CGFloat = 96

        let pCount = tabs.filter(\.isPinned).count
        let rCount = tabs.count - pCount

        let safeWidth = max(plusWidth, totalWidth)
        let reservedGutter = min(minDragGutter, safeWidth * 0.30)
        let gapsCount = max(0, tabs.count) // gaps between tabs + gap before '+'
        let totalGaps = CGFloat(gapsCount) * spacing
        let availableForTabs = max(0, safeWidth - plusWidth - reservedGutter - totalGaps)

        var pW = maxPinnedW
        var rW = maxRegularW

        let idealTotal = CGFloat(pCount) * maxPinnedW + CGFloat(rCount) * maxRegularW
        if idealTotal > availableForTabs, !tabs.isEmpty {
            if rCount > 0 {
                // Keep pinned tabs comfortable while shrinking regular tabs uniformly (Chrome style)
                let pTotal = CGFloat(pCount) * pW
                let remForRegular = availableForTabs - pTotal
                let candidateR = remForRegular / CGFloat(rCount)
                if candidateR >= minRegularW {
                    rW = min(maxRegularW, candidateR)
                } else {
                    // Shrink pinned down toward minPinnedW first, then share space proportionally
                    pW = minPinnedW
                    let remAfterMinPin = availableForTabs - CGFloat(pCount) * pW
                    let candidateR2 = remAfterMinPin / CGFloat(rCount)
                    if candidateR2 >= minRegularW {
                        rW = min(maxRegularW, candidateR2)
                    } else {
                        let desiredMin = max(1, CGFloat(pCount) * minPinnedW + CGFloat(rCount) * minRegularW)
                        let scale = min(1.0, availableForTabs / desiredMin)
                        pW = max(36, floor(minPinnedW * scale))
                        let remFinal = max(0, availableForTabs - CGFloat(pCount) * pW)
                        rW = max(44, floor(remFinal / CGFloat(rCount)))
                    }
                }
            } else {
                pW = max(36, min(maxPinnedW, floor(availableForTabs / CGFloat(pCount))))
            }
        }

        self.pinnedWidth = pW
        self.regularWidth = rW

        var cursorX: CGFloat = 0
        for tab in tabs {
            cursorX += (tab.isPinned ? pW : rW) + spacing
        }
        self.plusOriginX = min(cursorX, max(0, safeWidth - plusWidth))
        self.dragGutterOriginX = min(safeWidth, self.plusOriginX + plusWidth)
    }

    func width(for tab: WorkspaceTab) -> CGFloat {
        tab.isPinned ? pinnedWidth : regularWidth
    }

    func step(forPinned isPinned: Bool) -> CGFloat {
        (isPinned ? pinnedWidth : regularWidth) + spacing
    }

    func slotOriginX(at index: Int, tabs: [WorkspaceTab]) -> CGFloat {
        var x: CGFloat = 0
        for i in 0..<min(index, tabs.count) {
            x += width(for: tabs[i]) + spacing
        }
        return x
    }

    func zoneBounds(forPinned isPinned: Bool, tabs: [WorkspaceTab]) -> (range: ClosedRange<Int>, minX: CGFloat, maxX: CGFloat)? {
        let matchingIndices = tabs.indices.filter { tabs[$0].isPinned == isPinned }
        guard let first = matchingIndices.first, let last = matchingIndices.last else { return nil }
        let minX = slotOriginX(at: first, tabs: tabs)
        let maxX = slotOriginX(at: last, tabs: tabs) + (isPinned ? pinnedWidth : regularWidth)
        return (first...last, minX, maxX)
    }
}

private struct ActiveTabDragState: Equatable {
    let tabID: UUID
    let isPinned: Bool
    let originalIndex: Int
    var targetIndex: Int
    var clampedOffsetX: CGFloat
    var isPulledAway: Bool
}

/// Ultra-clean, unified 38pt macOS titlebar tab strip.
/// - Pure deterministic Chrome-style uniform tab sizing that fills the full window width and shrinks smoothly.
/// - Zero-glitch native AppKit horizontal slide reordering (model updates ONLY on mouseUp — zero mid-drag
///   SwiftUI gesture conflicts, zero preference loops, zero ZStack thrash).
/// - Always reserves a >= 44pt trailing drag gutter + 5pt top-edge drag strip + left 78pt gutter + ⌘+drag
///   so moving and double-click-zooming the window always works effortlessly.
public struct TabBarView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    public let onAddTab: () -> Void
    public let onOpenCommandPalette: () -> Void
    public let onOpenSettings: () -> Void

    @State private var dragState: ActiveTabDragState? = nil

    private var palette: ThemePalette { settingsStore.activePalette }

    public var body: some View {
        HStack(spacing: 0) {
            // Left traffic-light safe zone (82×40pt draggable & double-click-zoomable around traffic lights)
            WindowDragArea()
                .frame(width: 82, height: 40)

            // Full-width deterministic tab strip + '+' button + generous (>= 72pt) trailing WindowDragArea
            GeometryReader { geo in
                let tabs = settingsStore.settings.tabs
                let metrics = TabStripMetrics(tabs: tabs, totalWidth: geo.size.width)
                let controlTopY: CGFloat = 8 // 8pt top drag strip + 26pt controls + 6pt bottom drag strip = 40pt

                ZStack(alignment: .topLeading) {
                    // True-frame trailing draggable area (no .offset transform — spans flush from '+' to right utility cluster)
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: metrics.dragGutterOriginX, height: geo.size.height)
                            .allowsHitTesting(false)
                        WindowDragArea()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)

                    // '+' New Tab button (28×26pt touch target) cleanly placed right after the last tab
                    TitlebarHoverPill(palette: palette, action: onAddTab) { isHovered in
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                            .frame(width: 28, height: 26)
                    }
                    .help("New Channel Tab (⌘T)")
                    .offset(x: metrics.plusOriginX, y: controlTopY)

                    // Tabs: positioned deterministically with zero preference-key loops
                    ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                        let tabW = metrics.width(for: tab)
                        let baseX = metrics.slotOriginX(at: index, tabs: tabs)
                        let isDragged = (dragState?.tabID == tab.id)
                        let visualOffset = computeVisualOffsetX(
                            index: index,
                            tab: tab,
                            metrics: metrics
                        )

                        TabItemView(
                            tab: tab,
                            isActive: engine.activeTab?.id == tab.id,
                            isBeingDragged: isDragged && !(dragState?.isPulledAway ?? false),
                            layoutOriginX: baseX,
                            layoutWidth: tabW,
                            engine: engine,
                            palette: palette,
                            onSelect: { engine.selectTab(id: tab.id) },
                            onClose: { engine.closeTab(id: tab.id) },
                            onSlideChanged: { dx, dy in
                                handleTabSlideChanged(tab: tab, index: index, dx: dx, dy: dy, tabs: tabs, metrics: metrics)
                            },
                            onSlideEnded: {
                                handleTabSlideEnded(tabs: tabs)
                            }
                        )
                        .frame(width: tabW, height: 26)
                        .offset(x: baseX + visualOffset, y: controlTopY)
                        .scaleEffect(isDragged && !(dragState?.isPulledAway ?? false) ? 1.015 : 1.0)
                        .shadow(
                            color: isDragged && !(dragState?.isPulledAway ?? false)
                                ? Color.black.opacity(palette.isDark ? 0.36 : 0.16)
                                : .clear,
                            radius: isDragged ? 7 : 0,
                            y: isDragged ? 3 : 0
                        )
                        .zIndex(isDragged ? 20 : 1)
                        .animation(
                            isDragged ? nil : .spring(response: 0.18, dampingFraction: 0.86),
                            value: dragState?.targetIndex
                        )
                        .animation(
                            isDragged ? nil : .spring(response: 0.18, dampingFraction: 0.86),
                            value: dragState?.isPulledAway
                        )
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Right utility cluster: uniform 26pt controls aligned with tabs (y = 8..34)
            // Explicit WindowDragArea spacers close every gap between pills so zero dead pixels exist.
            HStack(spacing: 0) {
                if engine.connectionStatus != .connected {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 6, height: 6)
                        Text(connectionLabel)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(Color(rgb: palette.elevatedSurface).opacity(0.65), in: RoundedRectangle(cornerRadius: 6.5))
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .help(connectionLabel)

                    WindowDragArea()
                        .frame(width: 6, height: 40)
                }

                if settingsStore.settings.alwaysOnTop {
                    Button {
                        settingsStore.settings.alwaysOnTop = false
                        engine.showToast("Window unpinned", duration: 4.0, actionLabel: "Undo") {
                            settingsStore.settings.alwaysOnTop = true
                            engine.showToast("Undid change", duration: 1.6)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5))
                            Text("Pinned")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6.5))
                    }
                    .buttonStyle(.chatterInteractive)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .help("Always on Top · Click or ⌥⌘F to unpin")

                    WindowDragArea()
                        .frame(width: 6, height: 40)
                }

                // Self-hiding Saved Bookmarks pill (0px clutter when empty; pops open anchored list when > 0)
                BookmarksTitlebarPill(
                    bookmarkStore: engine.bookmarkStore,
                    palette: palette,
                    onCopyFeedback: { msg in engine.showToast(msg) }
                )

                // Command Palette (⌘K)
                TitlebarHoverPill(palette: palette, action: onOpenCommandPalette) { isHovered in
                    HStack(spacing: 4) {
                        Image(systemName: "bolt")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("⌘K")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(isHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                }
                .padding(.top, 8)
                .padding(.bottom, 6)
                .help("Quick Switcher, Layouts & Commands (⌘K)")

                WindowDragArea()
                    .frame(width: 6, height: 40)

                // Settings (28×26pt touch target)
                TitlebarHoverPill(palette: palette, action: onOpenSettings) { isHovered in
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                        .frame(width: 28, height: 26)
                }
                .padding(.top, 8)
                .padding(.bottom, 6)
                .help("Settings (⌘,)")
            }

            // Right-edge draggable corner margin (12×40pt)
            WindowDragArea()
                .frame(width: 12, height: 40)
        }
        .frame(height: 40)
        .background(Color(rgb: palette.windowBackground))
        // Full-width 8pt top-edge drag strip (above all tabs & controls — zero overlap!)
        .overlay(alignment: .top) {
            WindowDragArea()
                .frame(height: 8)
                .padding(.leading, 82)
        }
        // Full-width 6pt bottom-edge drag strip (below all tabs & controls — zero overlap!)
        .overlay(alignment: .bottom) {
            WindowDragArea()
                .frame(height: 6)
                .padding(.leading, 82)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
        }
        .arrowCursor()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if dragState != nil {
                dragState = nil
            }
        }
    }

    private func computeVisualOffsetX(index: Int, tab: WorkspaceTab, metrics: TabStripMetrics) -> CGFloat {
        guard let drag = dragState else { return 0 }
        if drag.tabID == tab.id {
            return drag.isPulledAway ? 0 : drag.clampedOffsetX
        }
        guard !drag.isPulledAway, drag.isPinned == tab.isPinned else { return 0 }
        let shift = metrics.step(forPinned: drag.isPinned)
        if drag.originalIndex < drag.targetIndex {
            // Dragging right: tabs between (originalIndex+1)...targetIndex slide left by 1 slot
            if index > drag.originalIndex && index <= drag.targetIndex {
                return -shift
            }
        } else if drag.targetIndex < drag.originalIndex {
            // Dragging left: tabs between targetIndex...(originalIndex-1) slide right by 1 slot
            if index >= drag.targetIndex && index < drag.originalIndex {
                return shift
            }
        }
        return 0
    }

    private func handleTabSlideChanged(
        tab: WorkspaceTab,
        index: Int,
        dx: CGFloat,
        dy: CGFloat,
        tabs: [WorkspaceTab],
        metrics: TabStripMetrics
    ) {
        guard let zone = metrics.zoneBounds(forPinned: tab.isPinned, tabs: tabs),
              zone.range.lowerBound < zone.range.upperBound else { return }
        let startIdx = dragState?.tabID == tab.id ? dragState!.originalIndex : index
        guard startIdx >= zone.range.lowerBound, startIdx <= zone.range.upperBound else { return }

        let pulledAway = abs(dy) > 72
        let slotW = metrics.width(for: tab)
        let origX = metrics.slotOriginX(at: startIdx, tabs: tabs)
        let minOffset = zone.minX - origX
        let maxOffset = (zone.maxX - slotW) - origX
        let clampedOffset = max(minOffset, min(maxOffset, dx))

        let step = metrics.step(forPinned: tab.isPinned)
        let deltaSlots = step > 0 ? Int(round(clampedOffset / step)) : 0
        let targetIdx = pulledAway
            ? startIdx
            : max(zone.range.lowerBound, min(zone.range.upperBound, startIdx + deltaSlots))

        dragState = ActiveTabDragState(
            tabID: tab.id,
            isPinned: tab.isPinned,
            originalIndex: startIdx,
            targetIndex: targetIdx,
            clampedOffsetX: clampedOffset,
            isPulledAway: pulledAway
        )
    }

    private func handleTabSlideEnded(tabs: [WorkspaceTab]) {
        guard let drag = dragState else { return }
        if !drag.isPulledAway,
           drag.targetIndex != drag.originalIndex,
           drag.targetIndex >= 0,
           drag.targetIndex < tabs.count {
            let destinationTabID = tabs[drag.targetIndex].id
            // Commit the reorder AND clear dragState in a single non-animated transaction so
            // neighbors (already visually in their final positions) stay rock-steady with zero bounce!
            var txn = Transaction()
            txn.disablesAnimations = true
            withTransaction(txn) {
                engine.moveTab(fromID: drag.tabID, toID: destinationTabID)
                dragState = nil
            }
        } else {
            withAnimation(.spring(response: 0.2, dampingFraction: 0.86)) {
                dragState = nil
            }
        }
    }

    private var statusColor: Color {
        switch engine.connectionStatus {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        }
    }

    private var connectionLabel: String {
        let acc = settingsStore.activeAccount
        switch engine.connectionStatus {
        case .connected:
            return acc.isAnonymous ? "Twitch IRC Connected" : "Signed in as @\(acc.displayName)"
        case .connecting:
            return "Connecting…"
        case .reconnecting:
            return "Reconnecting…"
        case .disconnected:
            return "Offline"
        }
    }
}

private struct TabItemView: View {
    let tab: WorkspaceTab
    let isActive: Bool
    let isBeingDragged: Bool
    let layoutOriginX: CGFloat
    let layoutWidth: CGFloat
    @ObservedObject var engine: ChatEngine
    let palette: ThemePalette
    let onSelect: () -> Void
    let onClose: () -> Void
    let onSlideChanged: (CGFloat, CGFloat) -> Void
    let onSlideEnded: () -> Void

    @State private var isHovered = false
    @State private var isCloseHovered = false
    @State private var isRenaming = false
    @State private var draftTitle = ""

    var body: some View {
        let leaves = tab.root.allLeaves
        let effectivelyHovered = isHovered || isCloseHovered
        let showClose = !tab.isPinned && (effectivelyHovered || isActive) && !isBeingDragged
        let tabFill = isActive
            ? Color(rgb: palette.elevatedSurface)
            : (effectivelyHovered ? Color(rgb: palette.elevatedSurface).opacity(0.62) : Color(rgb: palette.windowBackground))

        ZStack(alignment: .trailing) {
            // 1. Visual tab content (non-hit-testing so pointer tracking is 100% unified)
            HStack(spacing: 5) {
                tabLeadingIcon(leaves: leaves)
                    .layoutPriority(2)

                Text(tab.displayTitle)
                    .font(.system(size: 12, weight: isActive ? .semibold : .medium))
                    .foregroundStyle(isActive || effectivelyHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsTightening(true)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

                if !isActive {
                    TabUnreadIndicator(leaves: leaves, engine: engine, palette: palette)
                        .layoutPriority(1)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, maxHeight: 26, alignment: .leading)
            .allowsHitTesting(false)

            // 2. Native AppKit pointer surface: instant 0ms select, double-click rename,
            //    120Hz screen-space slide drag, ⌘+drag window move, hover tracking, and native NSMenu right-click.
            TabPointerSurface(
                isActive: isActive,
                isPinned: tab.isPinned,
                layoutOriginX: layoutOriginX,
                layoutWidth: layoutWidth,
                tooltip: tab.displayTitle,
                closeButtonExcludedWidth: showClose ? 25 : 0,
                onSelect: onSelect,
                onDoubleClick: beginRename,
                onHoverChanged: { hovering in
                    withAnimation(.easeOut(duration: 0.1)) {
                        isHovered = hovering
                        if !hovering {
                            isCloseHovered = false
                        }
                    }
                },
                onDragChanged: onSlideChanged,
                onDragEnded: onSlideEnded,
                onMenuRename: beginRename,
                onMenuTogglePin: { engine.togglePinTab(id: tab.id) },
                onMenuDuplicate: { engine.duplicateTab(id: tab.id) },
                onMenuCloseOthers: { engine.closeOtherTabs(keepingID: tab.id) },
                onMenuClose: { engine.closeTab(id: tab.id, force: true) }
            )

            // 3. Close '×' button (20×20pt hit target) overlaid cleanly on the trailing edge
            if !tab.isPinned {
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [tabFill.opacity(0), tabFill],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 10)
                    .allowsHitTesting(false)

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(isCloseHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                            .frame(width: 20, height: 20)
                            .background(
                                Circle()
                                    .fill(isCloseHovered ? ChatterChromeStyle.hoverFill(palette: palette) : Color.clear)
                                    .frame(width: 18, height: 18)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.chatterChrome)
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.1)) {
                            isCloseHovered = hovering
                        }
                    }
                    .padding(.trailing, 3)
                    .background(tabFill)
                    .help("Close Tab (⌘W)")
                }
                .frame(height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5.5))
                .opacity(showClose ? 1 : 0)
                .allowsHitTesting(showClose)
            }
        }
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6.5)
                .fill(
                    isActive
                        ? Color(rgb: palette.elevatedSurface)
                        : (effectivelyHovered ? Color(rgb: palette.elevatedSurface).opacity(0.62) : .clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6.5)
                .stroke(
                    isBeingDragged
                        ? Color(rgb: palette.accent).opacity(0.75)
                        : (isActive
                            ? Color(rgb: palette.border)
                            : (effectivelyHovered ? Color(rgb: palette.border).opacity(0.65) : .clear)),
                    lineWidth: isBeingDragged ? 1.0 : 0.75
                )
        )
        .clipped()
        .onChange(of: showClose) { _, visible in
            if !visible && isCloseHovered {
                isCloseHovered = false
            }
        }
        .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
            TabRenamePopoverView(
                draftTitle: $draftTitle,
                hasCustomTitle: tab.customTitle != nil,
                palette: palette,
                onSave: {
                    engine.renameTab(id: tab.id, title: draftTitle)
                    isRenaming = false
                },
                onReset: {
                    engine.renameTab(id: tab.id, title: "")
                    isRenaming = false
                },
                onCancel: {
                    isRenaming = false
                }
            )
        }
    }

    private func beginRename() {
        draftTitle = tab.customTitle ?? tab.displayTitle
        DispatchQueue.main.async {
            isRenaming = true
        }
    }

    @ViewBuilder
    private func tabLeadingIcon(leaves: [SplitLeaf]) -> some View {
        if tab.isPinned {
            Image(systemName: "pin.fill")
                .font(.system(size: 8.5))
                .foregroundStyle(Color(rgb: palette.accent))
        }

        if leaves.count > 1 {
            MiniSplitWireframeView(node: tab.root, engine: engine, palette: palette, isActiveTab: isActive)
        } else if leaves.first?.kind == .mentions {
            Image(systemName: "at")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color(rgb: palette.accent))
        } else if let leaf = leaves.first, let ch = engine.channels[leaf.channel] {
            TabLiveStatusDot(channel: ch, palette: palette)
        } else {
            Circle()
                .stroke(Color(rgb: palette.timestampText).opacity(0.55), lineWidth: 1.2)
                .frame(width: 5.5, height: 5.5)
        }
    }
}

/// Observes a single channel's live status directly so tab live dots update reactively.
private struct TabLiveStatusDot: View {
    @ObservedObject var channel: ChannelModel
    let palette: ThemePalette

    var body: some View {
        if channel.streamInfo.isLive {
            Circle()
                .fill(Color.red)
                .frame(width: 6, height: 6)
        } else {
            Circle()
                .stroke(Color(rgb: palette.timestampText).opacity(0.55), lineWidth: 1.2)
                .frame(width: 5.5, height: 5.5)
        }
    }
}

/// Reactively observes unread/mention counts across a tab's channel(s).
private struct TabUnreadIndicator: View {
    let leaves: [SplitLeaf]
    @ObservedObject var engine: ChatEngine
    let palette: ThemePalette

    var body: some View {
        if leaves.count == 1, let leaf = leaves.first, let ch = engine.channels[leaf.channel] {
            SingleChannelUnreadBadge(channel: ch, palette: palette)
        } else {
            let channels = leaves.compactMap { engine.channels[$0.channel] }
            MultiChannelUnreadBadge(channels: channels, palette: palette)
        }
    }
}

private struct SingleChannelUnreadBadge: View {
    @ObservedObject var channel: ChannelModel
    let palette: ThemePalette

    var body: some View {
        UnreadPillView(mentions: channel.mentionCount, unread: channel.unreadCount, palette: palette)
    }
}

private struct MultiChannelUnreadBadge: View {
    let channels: [ChannelModel]
    let palette: ThemePalette
    @State private var revision: Int = 0

    var body: some View {
        let _ = revision
        let mentions = channels.reduce(0) { $0 + $1.mentionCount }
        let unread = channels.reduce(0) { $0 + $1.unreadCount }
        UnreadPillView(mentions: mentions, unread: unread, palette: palette)
            .onReceive(Publishers.MergeMany(channels.map(\.objectWillChange))) { _ in
                revision &+= 1
            }
    }
}

private struct UnreadPillView: View {
    let mentions: Int
    let unread: Int
    let palette: ThemePalette

    var body: some View {
        if mentions > 0 {
            Text(mentions > 99 ? "99+" : "\(mentions)")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color(rgb: palette.accent), in: Capsule())
        } else if unread > 0 {
            Circle()
                .fill(Color(rgb: palette.accent).opacity(0.85))
                .frame(width: 5, height: 5)
        }
    }
}

/// Native AppKit mouse-event surface for a single tab:
/// - Instant 0ms click selection on mouseDown (Chrome/Safari behavior)
/// - Double-click on active tab triggers rename popover
/// - Screen-space `NSEvent.mouseLocation` delta drives 1:1 horizontal slide reordering with a 5pt dead-zone
/// - `⌘ + drag` delegates immediately to `window.performDrag(with:)` to move the window
/// - Native `NSMenu` right-click context menu (zero SwiftUI NSViewRepresentable menu conflicts)
private struct TabPointerSurface: NSViewRepresentable {
    let isActive: Bool
    let isPinned: Bool
    let layoutOriginX: CGFloat
    let layoutWidth: CGFloat
    let tooltip: String
    let closeButtonExcludedWidth: CGFloat
    let onSelect: () -> Void
    let onDoubleClick: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onDragChanged: (CGFloat, CGFloat) -> Void
    let onDragEnded: () -> Void
    let onMenuRename: () -> Void
    let onMenuTogglePin: () -> Void
    let onMenuDuplicate: () -> Void
    let onMenuCloseOthers: () -> Void
    let onMenuClose: () -> Void

    func makeNSView(context: Context) -> PointerNSView {
        let view = PointerNSView()
        updateCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: PointerNSView, context: Context) {
        let slotMoved = abs(nsView.lastLayoutOriginX - layoutOriginX) > 0.5
            || abs(nsView.lastLayoutWidth - layoutWidth) > 0.5
        nsView.lastLayoutOriginX = layoutOriginX
        nsView.lastLayoutWidth = layoutWidth
        updateCallbacks(on: nsView)
        if slotMoved {
            // Re-register NSTrackingArea after SwiftUI applies the updated .offset/.frame layout pass
            // so reordered, shifted, or newly resized tabs never retain stale hover rects.
            DispatchQueue.main.async { [weak nsView] in
                nsView?.rebuildTrackingAreaAndSyncHover()
            }
        }
    }

    private func updateCallbacks(on view: PointerNSView) {
        view.isTabActive = isActive
        view.isTabPinned = isPinned
        view.toolTip = tooltip
        view.closeButtonExcludedWidth = closeButtonExcludedWidth
        view.onSelect = onSelect
        view.onDoubleClick = onDoubleClick
        view.onHoverChanged = onHoverChanged
        view.onDragChanged = onDragChanged
        view.onDragEnded = onDragEnded
        view.onMenuRename = onMenuRename
        view.onMenuTogglePin = onMenuTogglePin
        view.onMenuDuplicate = onMenuDuplicate
        view.onMenuCloseOthers = onMenuCloseOthers
        view.onMenuClose = onMenuClose
    }

    final class PointerNSView: NSControl {
        var isTabActive: Bool = false
        var isTabPinned: Bool = false
        var lastLayoutOriginX: CGFloat = -.greatestFiniteMagnitude
        var lastLayoutWidth: CGFloat = -1
        var closeButtonExcludedWidth: CGFloat = 0
        var onSelect: (() -> Void)?
        var onDoubleClick: (() -> Void)?
        var onHoverChanged: ((Bool) -> Void)?
        var onDragChanged: ((CGFloat, CGFloat) -> Void)?
        var onDragEnded: (() -> Void)?
        var onMenuRename: (() -> Void)?
        var onMenuTogglePin: (() -> Void)?
        var onMenuDuplicate: (() -> Void)?
        var onMenuCloseOthers: (() -> Void)?
        var onMenuClose: (() -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isPointerInside: Bool = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            // Keep the trailing close '×' hit rect unobstructed so the SwiftUI close Button receives clicks directly!
            if closeButtonExcludedWidth > 0 && local.x >= bounds.width - closeButtonExcludedWidth {
                return nil
            }
            return self
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .arrow)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                setPointerInside(false)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            rebuildTrackingAreaAndSyncHover()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            rebuildTrackingAreaAndSyncHover()
        }

        func rebuildTrackingAreaAndSyncHover() {
            if let existing = trackingArea {
                removeTrackingArea(existing)
                trackingArea = nil
            }
            guard !bounds.isEmpty else {
                setPointerInside(false)
                return
            }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
            syncHoverState()
        }

        private func setPointerInside(_ inside: Bool) {
            guard isPointerInside != inside else { return }
            isPointerInside = inside
            onHoverChanged?(inside)
        }

        private func syncHoverState() {
            guard let window, !isHiddenOrHasHiddenAncestor, !bounds.isEmpty else {
                setPointerInside(false)
                return
            }
            let localPt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            setPointerInside(bounds.contains(localPt))
        }

        override func mouseEntered(with event: NSEvent) {
            PointerCursorCoordinator.shared.applyCurrentCursor()
            setPointerInside(true)
        }

        override func mouseMoved(with event: NSEvent) {
            syncHoverState()
        }

        override func mouseExited(with event: NSEvent) {
            setPointerInside(false)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu()
            let renameItem = NSMenuItem(title: "Rename Tab…", action: #selector(handleMenuRename), keyEquivalent: "")
            renameItem.target = self
            menu.addItem(renameItem)

            let pinItem = NSMenuItem(title: isTabPinned ? "Unpin Tab" : "Pin Tab", action: #selector(handleMenuTogglePin), keyEquivalent: "")
            pinItem.target = self
            menu.addItem(pinItem)

            let dupItem = NSMenuItem(title: "Duplicate Tab", action: #selector(handleMenuDuplicate), keyEquivalent: "")
            dupItem.target = self
            menu.addItem(dupItem)

            menu.addItem(.separator())

            let closeOthersItem = NSMenuItem(title: "Close Other Tabs", action: #selector(handleMenuCloseOthers), keyEquivalent: "")
            closeOthersItem.target = self
            menu.addItem(closeOthersItem)

            let closeItem = NSMenuItem(
                title: isTabPinned ? "Unpin & Close Tab" : "Close Tab",
                action: #selector(handleMenuClose),
                keyEquivalent: ""
            )
            closeItem.target = self
            menu.addItem(closeItem)
            return menu
        }

        @objc private func handleMenuRename() { onMenuRename?() }
        @objc private func handleMenuTogglePin() { onMenuTogglePin?() }
        @objc private func handleMenuDuplicate() { onMenuDuplicate?() }
        @objc private func handleMenuCloseOthers() { onMenuCloseOthers?() }
        @objc private func handleMenuClose() { onMenuClose?() }

        override func mouseDown(with event: NSEvent) {
            // ⌘+drag escape hatch: move the window directly with 0ms latency
            if event.modifierFlags.contains(.command), let window {
                WindowDragCoordinator.trackDirectWindowDrag(window: window)
                return
            }

            // Double-click on an active tab opens rename popover
            if isTabActive && event.clickCount >= 2 {
                onDoubleClick?()
                return
            }

            // Select immediately on mouseDown (0ms latency, matches Chrome & Safari)
            if !isTabActive {
                onSelect?()
            }

            // Track tab drags synchronously in screen coordinates so AppKit never intercepts
            // leftMouseDragged as a titlebar drag and SwiftUI re-renders never drop the drag.
            guard let window else { return }
            let startMouse = NSEvent.mouseLocation
            var sliding = false

            window.trackEvents(
                matching: [.leftMouseDragged, .leftMouseUp],
                timeout: .greatestFiniteMagnitude,
                mode: .eventTracking
            ) { trackEvent, stop in
                guard let trackEvent else {
                    stop.pointee = true
                    return
                }
                if trackEvent.type == .leftMouseUp {
                    stop.pointee = true
                    return
                }

                let current = NSEvent.mouseLocation
                let dx = current.x - startMouse.x
                // Screen Y increases upward; invert so pulling downward is positive
                let dy = startMouse.y - current.y

                if !sliding {
                    guard abs(dx) >= 5 else { return }
                    sliding = true
                }
                self.onDragChanged?(dx, dy)
            }

            if sliding {
                onDragEnded?()
            }
            syncHoverState()
        }
    }
}

/// Coordinates direct 0ms synchronous window dragging and instant double-click maximize / restore
/// on the custom titlebar while keeping `NSWindow.isMovable = true` for native macOS Spaces.
@MainActor
enum WindowDragCoordinator {
    private static var preZoomFrames: [Int: NSRect] = [:]

    /// Synchronously tracks a window drag from the current mouse-down until `.leftMouseUp`
    /// using global `NSEvent.mouseLocation` + `window.setFrameOrigin(_:)`.
    /// Avoids async SkyLight `performDrag(with:)` 250ms handoff lag and dropped drags on custom titlebars.
    static func trackDirectWindowDrag(window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }

        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        let windowSize = window.frame.size
        var didCrossThreshold = false

        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: .greatestFiniteMagnitude,
            mode: .eventTracking
        ) { event, stop in
            guard let event else {
                stop.pointee = true
                return
            }
            if event.type == .leftMouseUp {
                stop.pointee = true
                return
            }

            let currentMouse = NSEvent.mouseLocation
            let dx = currentMouse.x - startMouse.x
            let dy = currentMouse.y - startMouse.y
            if !didCrossThreshold {
                guard hypot(dx, dy) >= 2.5 else { return }
                didCrossThreshold = true
            }

            let candidate = NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy)
            let clamped = constrainedOrigin(candidate, windowSize: windowSize, cursor: currentMouse)
            window.setFrameOrigin(clamped)
        }
    }

    /// Prevents dragging the titlebar behind the macOS menu bar on displays that have no
    /// other monitor stacked above them, while allowing seamless multi-monitor dragging.
    private static func constrainedOrigin(_ candidate: NSPoint, windowSize: NSSize, cursor: NSPoint) -> NSPoint {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) else {
            return candidate
        }
        let hasScreenAbove = NSScreen.screens.contains { other in
            other != screen &&
            other.frame.minY >= screen.frame.maxY - 2 &&
            other.frame.maxX > candidate.x &&
            other.frame.minX < candidate.x + windowSize.width
        }
        if hasScreenAbove {
            return candidate
        }
        let maxOriginY = screen.visibleFrame.maxY - windowSize.height
        return NSPoint(x: candidate.x, y: min(candidate.y, maxOriginY))
    }

    /// Instant single-frame maximize / restore (zero 15-frame AppKit zoom CoreText reflow crawl).
    static func toggleInstantMaximize(window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        guard let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame else {
            window.zoom(nil)
            return
        }
        let current = window.frame
        let isAlreadyMaximized =
            abs(current.width - visibleFrame.width) <= 8 &&
            abs(current.height - visibleFrame.height) <= 8 &&
            abs(current.minX - visibleFrame.minX) <= 8 &&
            abs(current.minY - visibleFrame.minY) <= 8

        let targetFrame: NSRect
        if isAlreadyMaximized {
            if let saved = preZoomFrames.removeValue(forKey: window.windowNumber) {
                targetFrame = saved
            } else {
                let defaultW = min(1180, visibleFrame.width * 0.8)
                let defaultH = min(760, visibleFrame.height * 0.8)
                targetFrame = NSRect(
                    x: visibleFrame.midX - defaultW * 0.5,
                    y: visibleFrame.midY - defaultH * 0.5,
                    width: defaultW,
                    height: defaultH
                )
            }
        } else {
            preZoomFrames[window.windowNumber] = current
            targetFrame = visibleFrame
        }

        window.setFrame(targetFrame, display: true, animate: false)
    }
}

/// Allows dragging the hidden-titlebar macOS window by empty areas of the tab bar,
/// and supports standard macOS double-click on the title bar to expand/zoom (or minimize per System Settings).
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DragNSView { DragNSView() }
    func updateNSView(_ nsView: DragNSView, context: Context) {}

    final class DragNSView: NSView {
        private var tracking: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .arrow)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = tracking { removeTrackingArea(existing) }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            PointerCursorCoordinator.shared.applyCurrentCursor()
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount >= 2 {
                let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick")
                if action == "None" {
                    return
                } else if action == "Minimize" {
                    window.miniaturize(nil)
                } else {
                    WindowDragCoordinator.toggleInstantMaximize(window: window)
                }
                return
            }
            WindowDragCoordinator.trackDirectWindowDrag(window: window)
        }
    }
}

/// Tactile hover-highlighted pill button for uniform 26pt macOS titlebar controls,
/// sharing the exact same `ChatterChromeStyle` hover surface as split headers and toolbar icons.
private struct TitlebarHoverPill<Content: View>: View {
    let palette: ThemePalette
    let action: () -> Void
    @ViewBuilder let content: (Bool) -> Content

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            content(isHovered)
                .background(
                    RoundedRectangle(cornerRadius: 6.5)
                        .fill(isHovered ? ChatterChromeStyle.hoverFill(palette: palette) : ChatterChromeStyle.subtleRestFill(palette: palette))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5)
                        .stroke(isHovered ? ChatterChromeStyle.hoverBorder(palette: palette) : ChatterChromeStyle.subtleRestBorder(palette: palette), lineWidth: 0.65)
                )
        }
        .buttonStyle(.chatterChrome)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) { isHovered = hovering }
        }
    }
}

/// Proportional graphical wireframe thumbnail of a SplitNode tree (used inside tabs).
public struct MiniSplitWireframeView: View {
    public let node: SplitNode
    public let engine: ChatEngine
    public let palette: ThemePalette
    public let isActiveTab: Bool

    public var body: some View {
        Canvas { context, size in
            drawNode(node, in: CGRect(origin: .zero, size: size), context: &context)
        }
        .frame(width: 17, height: 12)
    }

    private func drawNode(_ n: SplitNode, in rect: CGRect, context: inout GraphicsContext) {
        switch n {
        case .leaf(let leaf):
            let isLive = engine.channels[leaf.channel]?.streamInfo.isLive == true
            let isFocused = isActiveTab && engine.focusedLeafID == leaf.id
            let fill: Color = isFocused
                ? Color(rgb: palette.accent).opacity(0.85)
                : (isLive ? Color.red.opacity(0.65) : Color(rgb: palette.secondaryText).opacity(0.45))
            let path = Path(roundedRect: rect, cornerRadius: 1.5)
            context.fill(path, with: .color(fill))

        case .branch(_, let axis, let ratio, let first, let second):
            let gap: CGFloat = 1.5
            if axis == .horizontal {
                let avail = max(0, rect.width - gap)
                let firstW = avail * ratio
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: firstW, height: rect.height)
                let secondRect = CGRect(x: rect.minX + firstW + gap, y: rect.minY, width: max(0, avail - firstW), height: rect.height)
                drawNode(first, in: firstRect, context: &context)
                drawNode(second, in: secondRect, context: &context)
            } else {
                let avail = max(0, rect.height - gap)
                let firstH = avail * ratio
                let firstRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: firstH)
                let secondRect = CGRect(x: rect.minX, y: rect.minY + firstH + gap, width: rect.width, height: max(0, avail - firstH))
                drawNode(first, in: firstRect, context: &context)
                drawNode(second, in: secondRect, context: &context)
            }
        }
    }
}

/// Crisp anchored popover for renaming a tab (auto-focuses and selects all text immediately,
/// works reliably even on narrow/pinned tabs and never conflicts with tab drag-and-drop).
private struct TabRenamePopoverView: View {
    @Binding var draftTitle: String
    let hasCustomTitle: Bool
    let palette: ThemePalette
    let onSave: () -> Void
    let onReset: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rename Tab")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(rgb: palette.primaryText))

            EscapeAwareTextField(
                text: $draftTitle,
                placeholder: "Tab name (leave blank for default)",
                fontSize: 12.5,
                fontWeight: .medium,
                textColor: NSColor(Color(rgb: palette.primaryText)),
                placeholderColor: NSColor(Color(rgb: palette.timestampText)),
                autoFocus: true,
                selectAllOnFocus: true,
                onSubmit: onSave,
                onEscape: onCancel
            )
            .frame(height: 22)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.accent).opacity(0.75), lineWidth: 1))

            HStack(spacing: 6) {
                if hasCustomTitle {
                    Button("Reset", action: onReset)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Save", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(rgb: palette.accent))
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 240)
        .background(Color(rgb: palette.surfaceBackground))
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }
}

/// Self-hiding titlebar pill that appears ONLY once you have at least 1 saved bookmark
/// (zero clutter by default) and opens a fast anchored popover to browse, search, copy,
/// remove, or reveal `bookmarks.json` in Finder.
private struct BookmarksTitlebarPill: View {
    @ObservedObject var bookmarkStore: BookmarkStore
    let palette: ThemePalette
    let onCopyFeedback: (String) -> Void

    @State private var showPopover = false

    var body: some View {
        if !bookmarkStore.bookmarks.isEmpty {
            HStack(spacing: 0) {
                TitlebarHoverPill(palette: palette, action: { showPopover.toggle() }) { isHovered in
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(rgb: RGBColor(hex: "#F59E0B")))
                        Text("\(bookmarkStore.bookmarks.count)")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(isHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                }
                .padding(.top, 8)
                .padding(.bottom, 6)
                .help("Saved Bookmarks (\(bookmarkStore.bookmarks.count)) · Click to browse")
                .popover(isPresented: $showPopover, arrowEdge: .bottom) {
                    BookmarksQuickPopover(
                        bookmarkStore: bookmarkStore,
                        palette: palette,
                        onCopyFeedback: onCopyFeedback,
                        onOpenFullHistory: {
                            showPopover = false
                            NotificationCenter.default.post(name: .chatterOpenBookmarks, object: nil)
                        },
                        onClose: { showPopover = false }
                    )
                }

                WindowDragArea()
                    .frame(width: 6, height: 40)
            }
        }
    }
}

private struct BookmarksQuickPopover: View {
    @ObservedObject var bookmarkStore: BookmarkStore
    let palette: ThemePalette
    let onCopyFeedback: (String) -> Void
    let onOpenFullHistory: () -> Void
    let onClose: () -> Void

    @State private var query: String = ""
    @State private var selectedChannel: String? = nil

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d · HH:mm"
        return f
    }()

    private func computeDistinctChannels() -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for bm in bookmarkStore.bookmarks {
            if seen.insert(bm.channel).inserted {
                result.append(bm.channel)
            }
        }
        return result
    }

    private func computeFilteredBookmarks(activeChannel: String?) -> [BookmarkedMessage] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return bookmarkStore.bookmarks.filter { bm in
            if let ch = activeChannel, bm.channel != ch { return false }
            if q.isEmpty { return true }
            return bm.text.localizedCaseInsensitiveContains(q)
                || bm.displayName.localizedCaseInsensitiveContains(q)
                || bm.channel.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        let channels = computeDistinctChannels()
        let activeChannel = selectedChannel.flatMap { channels.contains($0) ? $0 : nil }
        let items = computeFilteredBookmarks(activeChannel: activeChannel)

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(rgb: RGBColor(hex: "#F59E0B")))
                Text("Saved Bookmarks")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Text("\(bookmarkStore.bookmarks.count)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color(rgb: palette.elevatedSurface), in: Capsule())
                Spacer()
                Button("Full History…", action: onOpenFullHistory)
                    .buttonStyle(.chatterInteractive)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.accent))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            // Search bar (Esc closes popover)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                EscapeAwareTextField(
                    text: $query,
                    placeholder: "Search bookmarks by message, user, or channel…",
                    fontSize: 12,
                    textColor: NSColor(Color(rgb: palette.primaryText)),
                    placeholderColor: NSColor(Color(rgb: palette.timestampText)),
                    autoFocus: true,
                    onEscape: onClose
                )
                .frame(height: 18)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                    }
                    .buttonStyle(.chatterInteractive)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border).opacity(0.6), lineWidth: 0.7))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // Optional channel filter chips when bookmarks span > 1 channel
            if channels.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        channelChip(title: "All", active: activeChannel == nil) {
                            selectedChannel = nil
                        }
                        ForEach(channels, id: \.self) { ch in
                            channelChip(title: ch, active: activeChannel == ch) {
                                selectedChannel = (activeChannel == ch) ? nil : ch
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.bottom, 8)
            }

            Divider()

            // List
            if items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 22))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    Text(query.isEmpty ? "No saved bookmarks" : "No bookmarks match \"\(query)\"")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(items) { bm in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(bm.channel)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(Color(rgb: palette.accent))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color(rgb: palette.accent).opacity(0.14), in: Capsule())
                                    Text(bm.displayName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color(rgb: bm.userColor.adjustedForReadability(on: palette.elevatedSurface)))
                                        .lineLimit(1)
                                    Text(Self.dateFormatter.string(from: bm.messageTimestamp))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Color(rgb: palette.timestampText))
                                    Spacer(minLength: 4)
                                    ChatterGhostIconButton(
                                        symbol: "doc.on.doc",
                                        iconSize: 10.5,
                                        iconWeight: .medium,
                                        width: 22,
                                        height: 20,
                                        cornerRadius: 5.5,
                                        palette: palette
                                    ) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString("\(bm.displayName): \(bm.text)", forType: .string)
                                        onCopyFeedback("Copied bookmarked message")
                                    }
                                    .help("Copy message")
                                    ChatterGhostIconButton(
                                        symbol: "trash",
                                        iconSize: 10.5,
                                        iconWeight: .medium,
                                        width: 22,
                                        height: 20,
                                        cornerRadius: 5.5,
                                        palette: palette
                                    ) {
                                        bookmarkStore.remove(id: bm.id)
                                        if bookmarkStore.bookmarks.isEmpty {
                                            onClose()
                                        }
                                    }
                                    .help("Remove bookmark")
                                }

                                Text(bm.text)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(rgb: palette.elevatedSurface).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 320)
            }

            Divider()

            // Clear on-disk storage footer
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                Text("Saved locally · bookmarks.json")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([bookmarkStore.storageURL])
                } label: {
                    Text("Reveal in Finder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .buttonStyle(.chatterInteractive)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(rgb: palette.surfaceBackground))
        }
        .frame(width: 400)
        .background(Color(rgb: palette.windowBackground))
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onChange(of: bookmarkStore.bookmarks.count) { _, _ in
            if let ch = selectedChannel, !bookmarkStore.bookmarks.contains(where: { $0.channel == ch }) {
                selectedChannel = nil
            }
        }
        .onExitCommand(perform: onClose)
    }

    private func channelChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color(rgb: palette.accent) : Color(rgb: palette.secondaryText))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    active ? Color(rgb: palette.accent).opacity(0.16) : Color(rgb: palette.elevatedSurface),
                    in: Capsule()
                )
        }
        .buttonStyle(.chatterInteractive)
    }
}
