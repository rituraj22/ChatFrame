import SwiftUI
import AppKit
import ChatterCore

public enum PaneAddAction: Hashable, Sendable {
    case addColumn   // Appends a new equal-width column to the tab (1->2, 2->3 equal 33% cols!)
    case addRow      // Appends a new equal-height row to the tab
    case splitRight  // Splits ONLY this pane 50/50 horizontally
    case splitDown   // Splits ONLY this pane 50/50 vertically
}

/// Ultra-clean, self-explanatory single chat split pane.
/// - At rest: ONLY `#channel`, live dot, viewers, active room modes, and dynamic Hype/Combo pulse.
/// - On hover: Drag grip (grab header anywhere to Swap or Dock Left/Right/Top/Bottom!) + `Split` menu + `🔍` + `•••` + `×`.
///   Zero cryptic icon soup!
public struct ChatSplitView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    @ObservedObject public var channel: ChannelModel
    public let leaf: SplitLeaf
    public let tabID: UUID
    public let isFocused: Bool
    public let canClose: Bool
    public let isZoomed: Bool
    public let isTabVisible: Bool
    public let isBeingDragged: Bool
    public let workspaceCoordSpaceName: String
    public let shouldSuppressHeaderTap: () -> Bool
    public let onHeaderDragChanged: (String, Bool, CGPoint) -> Void
    public let onHeaderDragEnded: (CGPoint) -> Void
    public let onRequestAddPane: (PaneAddAction) -> Void
    public let onRequestChangeChannel: () -> Void
    public let onRequestHistoryBrowser: (String) -> Void
    public let onOpenSettings: (SettingsView.Section) -> Void

    @State private var showFilterBar = false
    @State private var filterText = ""
    @State private var draftText = ""
    @State private var inspectedUserFromCommand: String? = nil
    @State private var showCommandUserCard = false
    @State private var isHeaderHovered = false
    @State private var isChannelTitleHovered = false
    @State private var isStreamTitleHovered = false
    @State private var showStreamInfoPopover = false
    @State private var isFeedPaused = false
    @State private var pausedMissedCount = 0
    @State private var showCatchUpPopover = false
    @State private var cachedCatchUpDigest: CatchUpDigest? = nil
    @State private var composerFocusToken: Int = 0

    private var palette: ThemePalette { settingsStore.activePalette }

    private func focusPane(focusComposer: Bool) {
        engine.focusLeaf(leaf.id, channel: leaf.channel)
        if focusComposer && !showFilterBar && leaf.kind != .mentions {
            composerFocusToken &+= 1
        }
    }

    private func appendToDraft(_ snippet: String, trailingSpace: Bool = true) {
        let suffix = trailingSpace ? " " : ""
        if draftText.isEmpty || draftText.hasSuffix(" ") {
            draftText += snippet + suffix
        } else {
            draftText += " " + snippet + suffix
        }
    }

    private func plainSearchTerm(from query: MessageFilterQuery) -> String {
        for token in query.tokens {
            if case .text(let s, let neg) = token, !neg {
                return s
            }
        }
        return ""
    }

    private var showHeaderControls: Bool {
        isHeaderHovered || showFilterBar || isZoomed
    }

    public var body: some View {
        let activeFilterQuery = showFilterBar ? MessageFilterQuery(filterText) : MessageFilterQuery("")
        let activeSearchTerm = showFilterBar ? plainSearchTerm(from: activeFilterQuery) : ""

        VStack(spacing: 0) {
            if !engine.isZenMode {
                splitHeader

                if settingsStore.settings.showStreamInfoSubbar && channel.streamInfo.isLive && (!channel.streamInfo.title.isEmpty || !channel.streamInfo.category.isEmpty) {
                    streamInfoSubbar
                }
            }

            if showFilterBar {
                MessageFilterBar(queryText: $filterText, palette: palette) {
                    showFilterBar = false
                    filterText = ""
                }
            }

            ZStack(alignment: .bottomTrailing) {
                HighPerfChatFeedView(
                    channel: channel,
                    settings: settingsStore.settings,
                    palette: palette,
                    emoteManager: engine.emoteManager,
                    filterQuery: activeFilterQuery,
                    searchHighlight: activeSearchTerm,
                    isTabVisible: isTabVisible,
                    callbacks: ChatMessageInteractionCallbacks(
                        onClickUsername: { username, _, anchorView, anchorRect in
                            focusPane(focusComposer: false)
                            UserCardPopoverPresenter.shared.present(
                                username: username,
                                channel: channel,
                                engine: engine,
                                settingsStore: settingsStore,
                                leafID: leaf.id,
                                anchorView: anchorView,
                                anchorRect: anchorRect,
                                onInsertDraft: { snippet in
                                    appendToDraft(snippet, trailingSpace: false)
                                }
                            )
                        },
                        onClickEmote: { emoteStack, anchorView, anchorRect in
                            focusPane(focusComposer: false)
                            EmoteInspectorPresenter.shared.present(
                                emoteStack: emoteStack,
                                palette: palette,
                                emoteManager: engine.emoteManager,
                                animateEmotes: settingsStore.settings.animateEmotes,
                                canInsert: leaf.kind != .mentions,
                                anchorView: anchorView,
                                anchorRect: anchorRect,
                                onInsert: { phrase in
                                    engine.focusLeaf(leaf.id, channel: leaf.channel)
                                    appendToDraft(phrase)
                                },
                                onShowToast: { msg in
                                    engine.showToast(msg)
                                }
                            )
                        },
                        onReply: { message in
                            engine.focusLeaf(leaf.id, channel: leaf.channel)
                            engine.replyingTo[leaf.id] = message
                        },
                        onCopyMessage: { message in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(message.displayName): \(message.rawText)", forType: .string)
                            engine.showToast("Copied message")
                        },
                        onCopyUsername: { displayName in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(displayName, forType: .string)
                            engine.showToast("Copied @\(displayName)")
                        },
                        onBookmarkMessage: { message in
                            engine.toggleBookmark(message)
                        },
                        isMessageBookmarked: { messageID in
                            engine.bookmarkStore.isBookmarked(messageID)
                        },
                        isUserHighlighted: { username in
                            engine.isUserHighlighted(username)
                        },
                        isUserIgnored: { username in
                            engine.isUserIgnored(username)
                        },
                        onIgnoreUser: { username in
                            engine.ignoreUser(username)
                        },
                        onHighlightUser: { username in
                            engine.addUserHighlight(username)
                        },
                        onFocusSplit: {
                            focusPane(focusComposer: true)
                        },
                        onPausedStateChanged: { paused, missed in
                            if isFeedPaused != paused { isFeedPaused = paused }
                            if pausedMissedCount != missed { pausedMissedCount = missed }
                            if !paused {
                                showCatchUpPopover = false
                                cachedCatchUpDigest = nil
                            }
                        }
                    )
                )
                .focusEffectDisabled()

                // Instant local Catch-Up Digest trigger — appears ONLY when paused with 5+ missed messages!
                if isFeedPaused && pausedMissedCount >= 5 {
                    Button {
                        if !showCatchUpPopover {
                            cachedCatchUpDigest = channel.catchUpDigest(forLast: max(pausedMissedCount, 1))
                        }
                        showCatchUpPopover.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                            Text("Catch up")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color(rgb: palette.accent).opacity(0.55), lineWidth: 0.75))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                        .shadow(color: Color.black.opacity(0.28), radius: 6, y: 2)
                    }
                    .buttonStyle(.chatterInteractive)
                    .padding(.trailing, 14)
                    .padding(.bottom, 13)
                    .popover(isPresented: $showCatchUpPopover, arrowEdge: .top) {
                        catchUpDigestPopover
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .popover(isPresented: $showCommandUserCard, arrowEdge: .bottom) {
                if let user = inspectedUserFromCommand {
                    UserCardPopover(
                        username: user,
                        channel: channel,
                        palette: palette,
                        metadataService: engine.metadataService,
                        emoteManager: engine.emoteManager,
                        fontSize: max(13.0, min(16.0, CGFloat(settingsStore.settings.fontSize) - 1.0)),
                        fontStyle: settingsStore.settings.fontStyle,
                        animateEmotes: settingsStore.settings.animateEmotes,
                        alternatingRowBackgrounds: settingsStore.settings.alternatingRowBackgrounds,
                        isHighlighted: engine.isUserHighlighted(user),
                        isIgnored: engine.isUserIgnored(user),
                        loadRelationship: {
                            await engine.fetchUserRelationship(username: user, channel: channel.id)
                        },
                        loadChannelHistory: {
                            await engine.loadFullUserHistory(username: user, channel: channel.id)
                        },
                        loadGlobalHistory: {
                            await engine.loadGlobalUserHistory(username: user)
                        },
                        onMention: { displayName in
                            appendToDraft("@\(displayName)")
                        },
                        onHighlight: { engine.addUserHighlight($0) },
                        onIgnore: { engine.ignoreUser($0) },
                        onQuickCommand: { cmd in
                            guard leaf.kind == .twitch else { return }
                            if settingsStore.activeAccount.isAnonymous {
                                draftText = cmd
                                engine.showToast("Prefilled \(cmd) · Sign in to send")
                            } else {
                                engine.sendUserInput(cmd, in: leaf.channel, leafID: leaf.id)
                                engine.showToast("Sent \(cmd)")
                            }
                        },
                        onDismiss: { showCommandUserCard = false }
                    )
                }
            }

            if leaf.kind != .mentions {
                ChatComposerView(
                    channel: channel,
                    isFocused: isFocused,
                    externalFocusToken: composerFocusToken,
                    palette: palette,
                    emoteManager: engine.emoteManager,
                    account: settingsStore.activeAccount,
                    draftText: $draftText,
                    replyingTo: engine.replyingTo[leaf.id],
                    onCancelReply: { engine.replyingTo.removeValue(forKey: leaf.id) },
                    onEscapeFallback: {
                        if showFilterBar {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showFilterBar = false
                                filterText = ""
                            }
                        }
                    },
                    onFocus: {
                        engine.focusLeaf(leaf.id, channel: leaf.channel)
                    },
                    onSend: { text in
                        engine.sendUserInput(text, in: leaf.channel, leafID: leaf.id)
                    },
                    onOpenSettings: onOpenSettings
                )
            }
        }
        .onAppear {
            if isTabVisible && isFocused && !showFilterBar && leaf.kind != .mentions {
                composerFocusToken &+= 1
            }
        }
        .onChange(of: engine.composerFocusNonce) { _, _ in
            if isTabVisible && isFocused && !showFilterBar && leaf.kind != .mentions {
                composerFocusToken &+= 1
            }
        }
        .onChange(of: isTabVisible) { _, visible in
            if visible {
                if isFocused && !showFilterBar && leaf.kind != .mentions {
                    composerFocusToken &+= 1
                }
            } else {
                UserCardPopoverPresenter.shared.dismiss()
                EmoteInspectorPresenter.shared.dismiss()
                InstantTooltipHUD.shared.hide()
                showCatchUpPopover = false
                showStreamInfoPopover = false
            }
        }
        .background(Color(rgb: palette.chatBackground))
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                engine.focusLeaf(leaf.id, channel: leaf.channel)
            }
        )
        .focusEffectDisabled()
        .overlay(alignment: .top) {
            if isFocused && !engine.isZenMode {
                LinearGradient(
                    colors: [
                        Color(rgb: palette.accent).opacity(0.95),
                        Color(rgb: palette.accent).opacity(0.35)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: 1.8)
            }
        }
        .overlay(
            Rectangle()
                .stroke(Color(rgb: palette.border).opacity(engine.isZenMode ? 0 : 0.6), lineWidth: 0.5)
        )
        .onExitCommand {
            if showFilterBar {
                withAnimation(.easeOut(duration: 0.14)) {
                    showFilterBar = false
                    filterText = ""
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatterToggleFilterInFocusedSplit)) { _ in
            if isFocused {
                withAnimation(.easeOut(duration: 0.14)) {
                    showFilterBar.toggle()
                    if !showFilterBar { filterText = "" }
                }
            }
        }
        .onChange(of: engine.requestedUserCard?.username) { _, _ in
            if let req = engine.requestedUserCard, req.leafID == leaf.id {
                inspectedUserFromCommand = req.username
                showCommandUserCard = true
                engine.requestedUserCard = nil
            }
        }
    }

    // MARK: - Unified Minimal Split Header (Draggable to Rearrange!)

    private var splitHeader: some View {
        let displayChannelName = leaf.kind == .twitch
            ? (channel.streamInfo.displayName.isEmpty ? leaf.channel : channel.streamInfo.displayName)
            : leaf.displayTitle

        return GeometryReader { geo in
            splitHeaderContent(width: geo.size.width, displayChannelName: displayChannelName)
        }
        .frame(height: 34)
        .background(Color(rgb: palette.surfaceBackground))
        .arrowCursor()
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(rgb: palette.border).opacity(0.65)).frame(height: 0.5)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHeaderHovered = hovering
            }
        }
        .contextMenu {
            streamerContextMenu
        }
    }

    private func headerDragGesture(displayChannelName: String) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(workspaceCoordSpaceName))
            .onChanged { value in
                guard canClose else { return }
                onHeaderDragChanged(displayChannelName, channel.streamInfo.isLive, value.location)
            }
            .onEnded { value in
                guard canClose else { return }
                onHeaderDragEnded(value.location)
            }
    }

    @ViewBuilder
    private func splitHeaderContent(width w: CGFloat, displayChannelName: String) -> some View {
        let isCompact = w < 310
        let isUltraTight = w < 220
        let showPaneLabel = w >= 330
        let showViewers = channel.streamInfo.isLive
            && channel.streamInfo.viewerCount > 0
            && w >= 210
        let showStatusIcons = w >= 185
        // Keep thresholds stable across hover so Stream Title and Hype Pulse never vanish under the pointer!
        let showInlineTitle = channel.streamInfo.isLive
            && !channel.streamInfo.title.isEmpty
            && !settingsStore.settings.showStreamInfoSubbar
            && w >= 270
        let allowHypeBadge = settingsStore.settings.showHypePulse && w >= 240

        HStack(spacing: isUltraTight ? 4 : 6) {
            // Left + middle draggable region: grab streamer name, live title, or blank header space to rearrange panes.
            HStack(spacing: isUltraTight ? 4 : 6) {
                streamerIdentityChip(
                    displayChannelName: displayChannelName,
                    isUltraTight: isUltraTight,
                    showViewers: showViewers,
                    showStatusIcons: showStatusIcons
                )

                if showInlineTitle {
                    inlineStreamTitleView
                }

                Spacer(minLength: 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !shouldSuppressHeaderTap() else { return }
                focusPane(focusComposer: true)
            }
            .simultaneousGesture(headerDragGesture(displayChannelName: displayChannelName))

            if allowHypeBadge {
                SplitHypePulseBadgeView(
                    pulseStore: channel.pulseStore,
                    channelID: channel.id,
                    canInsert: leaf.kind != .mentions,
                    isTabVisible: isTabVisible,
                    palette: palette,
                    onRefreshPulse: { channel.refreshPulse(force: true) },
                    onInsertEmote: { code in appendToDraft(code) }
                )
            }

            if channel.isSyncingHistory && !isUltraTight {
                ProgressView().controlSize(.mini)
                    .help("Syncing chat history…")
            }

            if isZoomed {
                Button {
                    engine.toggleZoomFocusedSplit()
                } label: {
                    Text(isCompact ? "Restore" : "Restore Split")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.accent))
                        .padding(.horizontal, isCompact ? 6 : 8)
                        .frame(height: 22)
                        .background(Color(rgb: palette.accent).opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.chatterInteractive)
                .fixedSize()
                .layoutPriority(2)
                .help("Restore split layout (⌘⇧↵)")
            }

            if showHeaderControls {
                headerActionControls(isCompact: isCompact, showPaneLabel: showPaneLabel)
            }
        }
        .padding(.horizontal, isUltraTight ? 6 : 10)
        .frame(width: w, height: 34, alignment: .leading)
        .clipped()
    }

    @ViewBuilder
    private func streamerIdentityChip(
        displayChannelName: String,
        isUltraTight: Bool,
        showViewers: Bool,
        showStatusIcons: Bool
    ) -> some View {
        let isBgLogged = (leaf.kind == .twitch) && engine.isChannelBackgroundLogged(leaf.channel)
        let isNotifyLive = (leaf.kind == .twitch) && engine.isLiveNotificationEnabled(for: leaf.channel)

        HStack(spacing: isUltraTight ? 4 : 5) {
            if canClose && (isHeaderHovered || isChannelTitleHovered || isBeingDragged) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                    .fixedSize()
                    .transition(.opacity)
            }

            if channel.streamInfo.isLive {
                Circle()
                    .fill(Color.red)
                    .frame(width: 6.5, height: 6.5)
                    .shadow(color: Color.red.opacity(0.55), radius: 2.5)
                    .fixedSize()
            } else if leaf.kind == .mentions {
                Image(systemName: "at")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.accent))
                    .fixedSize()
            } else {
                Circle()
                    .stroke(Color(rgb: palette.timestampText).opacity(0.55), lineWidth: 1.25)
                    .frame(width: 6, height: 6)
                    .fixedSize()
            }

            Text(displayChannelName)
                .font(.system(size: 12.5, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(isFocused || isChannelTitleHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                .lineLimit(1)
                .truncationMode(.tail)

            if showViewers {
                Text(channel.streamInfo.formattedViewers)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                    .fixedSize()
            }

            if showStatusIcons && isBgLogged {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.teal)
                    .fixedSize()
                    .help("Logging chat in background · Right-click to toggle")
            }

            if showStatusIcons && isNotifyLive {
                Image(systemName: "bell.fill")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .fixedSize()
                    .help("Notify when live enabled · Right-click to toggle")
            }
        }
        .padding(.horizontal, isUltraTight ? 5 : 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(
                    isChannelTitleHovered
                        ? ChatterChromeStyle.hoverFill(palette: palette)
                        : (isHeaderHovered && canClose ? ChatterChromeStyle.subtleRestFill(palette: palette) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    isChannelTitleHovered
                        ? ChatterChromeStyle.hoverBorder(palette: palette)
                        : (isHeaderHovered && canClose ? ChatterChromeStyle.subtleRestBorder(palette: palette) : Color.clear),
                    lineWidth: 0.6
                )
        )
        .contentShape(Rectangle())
        .layoutPriority(1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) { isChannelTitleHovered = hovering }
        }
        .onTapGesture {
            guard !shouldSuppressHeaderTap() else { return }
            engine.focusLeaf(leaf.id, channel: leaf.channel)
            onRequestChangeChannel()
        }
        .help(canClose ? "Click to switch channel · Drag header to rearrange" : "Click to switch channel")
    }

    private var inlineStreamTitleView: some View {
        HStack(spacing: 5) {
            Text("·")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(rgb: palette.timestampText).opacity(0.65))
            Text(channel.streamInfo.title)
                .font(.system(size: 11.5))
                .foregroundStyle(isStreamTitleHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.timestampText))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isStreamTitleHovered ? ChatterChromeStyle.hoverFill(palette: palette) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isStreamTitleHovered ? ChatterChromeStyle.hoverBorder(palette: palette) : Color.clear, lineWidth: 0.6)
        )
        .contentShape(Rectangle())
        .layoutPriority(-1)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) { isStreamTitleHovered = hovering }
        }
        .onTapGesture {
            guard !shouldSuppressHeaderTap() else { return }
            showStreamInfoPopover.toggle()
        }
        .help(canClose ? "\(streamTooltip)\nDrag to rearrange pane" : streamTooltip)
        .popover(isPresented: $showStreamInfoPopover, arrowEdge: .bottom) {
            streamInfoPopoverView
        }
    }

    @ViewBuilder
    private func headerActionControls(isCompact: Bool, showPaneLabel: Bool) -> some View {
        HStack(spacing: isCompact ? 2.5 : 4) {
            if showFilterBar {
                // Find mode is active: remove other icons (+ Pane, ⋯, × Close Pane) so there are never two stacked '×' buttons
                headerIconButton("magnifyingglass", active: true, help: "Close Find (Esc)") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showFilterBar = false
                        filterText = ""
                    }
                }
            } else {
                // 1. "+ Pane" menu (compact '+' icon when narrow, '+ Pane' when roomy)
                SplitHeaderHoverContainer(palette: palette) { isBtnHovered in
                    Menu {
                        Button { onRequestAddPane(.addColumn) } label: {
                            Label("Add Column · Equal Width", systemImage: "rectangle.split.2x1")
                        }
                        Button { onRequestAddPane(.addRow) } label: {
                            Label("Add Row · Equal Height", systemImage: "rectangle.split.1x2")
                        }
                        Divider()
                        Button { onRequestAddPane(.splitRight) } label: {
                            Label("Split This Pane Right", systemImage: "rectangle.righthalf.inset.filled")
                        }
                        Button { onRequestAddPane(.splitDown) } label: {
                            Label("Split This Pane Down", systemImage: "rectangle.bottomhalf.inset.filled")
                        }
                        if canClose {
                            Divider()
                            Button {
                                engine.equalizeActiveTabPanes()
                            } label: {
                                Label("Equalize All Pane Sizes", systemImage: "rectangle.split.3x1")
                            }
                            Button {
                                engine.focusLeaf(leaf.id, channel: leaf.channel)
                                engine.toggleZoomFocusedSplit()
                            } label: {
                                Label(
                                    isZoomed ? "Restore Split Layout" : "Zoom This Pane",
                                    systemImage: isZoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: showPaneLabel ? 9.5 : 10.5, weight: .bold))
                            if showPaneLabel {
                                Text("Pane")
                                    .font(.system(size: 11, weight: .medium))
                            }
                        }
                        .foregroundStyle(isBtnHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                        .frame(width: showPaneLabel ? nil : 24, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, showPaneLabel ? 7 : 0)
                    .frame(height: 22)
                }
                .help("Add an equal column/row, split this pane, or equalize sizes")

                // 2. Universal Search toggle
                headerIconButton("magnifyingglass", active: false, help: "Filter & Search (⌘F)") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        showFilterBar = true
                    }
                }

                // 3. More menu — exact same clean menu as right-clicking the streamer header
                SplitHeaderHoverContainer(palette: palette) { isBtnHovered in
                    Menu {
                        streamerContextMenu
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isBtnHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                            .frame(width: 24, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(width: 24, height: 22)
                }
                .help("Channel Options & History")

                // 4. Close split (only when 2+ panes; consistent chrome hover)
                if canClose && !isZoomed {
                    headerIconButton("xmark", active: false, help: "Close Pane (⌘W)") {
                        engine.closeSplit(leafID: leaf.id, inTab: tabID)
                    }
                }
            }
        }
        .fixedSize()
        .layoutPriority(2)
        .transition(.opacity)
    }

    @ViewBuilder
    private var streamerContextMenu: some View {
        if leaf.kind == .twitch {
            let isNotify = engine.isLiveNotificationEnabled(for: leaf.channel)
            Button {
                engine.toggleLiveNotification(for: leaf.channel)
            } label: {
                Label(
                    isNotify ? "Stop Live Notifications" : "Notify When Live",
                    systemImage: isNotify ? "bell.slash" : "bell.badge"
                )
            }

            let isBg = engine.isChannelBackgroundLogged(leaf.channel)
            Button {
                engine.toggleBackgroundLoggedChannel(leaf.channel)
            } label: {
                Label(
                    isBg ? "Stop Logging Streamer Chat" : "Log Streamer Chat in Background",
                    systemImage: isBg ? "externaldrive.badge.minus" : "externaldrive.badge.plus"
                )
            }

            Divider()

            Button {
                if let url = SafeURL.twitchProfileURL(for: leaf.channel) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Watch on Twitch", systemImage: "safari")
            }

            Button {
                onRequestHistoryBrowser(leaf.channel)
            } label: {
                Label("Chat History…", systemImage: "clock.arrow.circlepath")
            }

            let bookmarkCount = engine.bookmarkStore.bookmarks.count
            Button {
                NotificationCenter.default.post(name: .chatterOpenBookmarks, object: nil)
            } label: {
                Label(
                    bookmarkCount > 0 ? "Saved Bookmarks (\(bookmarkCount))…" : "Saved Bookmarks…",
                    systemImage: "bookmark"
                )
            }

            Button {
                Task { await engine.loadOlderHistory(for: leaf.channel) }
            } label: {
                Label("Load Older Messages", systemImage: "arrow.clockwise")
            }

            Button {
                onRequestChangeChannel()
            } label: {
                Label("Switch Channel…", systemImage: "arrow.triangle.2.circlepath")
            }

            Divider()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("https://twitch.tv/\(leaf.channel)", forType: .string)
                engine.showToast("Copied twitch.tv/\(leaf.channel)")
            } label: {
                Label("Copy Channel URL", systemImage: "link")
            }

            if !channel.streamInfo.title.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(channel.streamInfo.title, forType: .string)
                    engine.showToast("Copied stream title")
                } label: {
                    Label("Copy Stream Title", systemImage: "doc.on.doc")
                }
            }

            Divider()

            Button {
                channel.clearMessages()
            } label: {
                Label("Clear Local Chat", systemImage: "trash")
            }
        } else {
            Button {
                onRequestChangeChannel()
            } label: {
                Label("Switch Channel…", systemImage: "arrow.triangle.2.circlepath")
            }

            Divider()

            Button {
                channel.clearMessages()
            } label: {
                Label("Clear Local Chat", systemImage: "trash")
            }
        }
    }

    // MARK: - Popovers

    private var streamInfoPopoverView: some View {
        let info = channel.streamInfo
        let displayName = info.displayName.isEmpty ? leaf.channel : info.displayName
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                AsyncImage(url: info.avatarURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Circle().fill(Color(rgb: palette.accent).opacity(0.25))
                    }
                }
                .frame(width: 36, height: 36)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.red.opacity(0.75), lineWidth: 1.5))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(displayName)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(Color(rgb: palette.primaryText))
                        Text("LIVE")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.red, in: Capsule())
                    }

                    HStack(spacing: 6) {
                        if info.viewerCount > 0 {
                            Text("\(info.viewerCount.formatted()) viewers")
                        }
                        if let started = info.startedAt {
                            Text("·")
                            Text("Up \(formatUptime(since: started))")
                        }
                    }
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                }
                Spacer()
            }

            if !info.title.isEmpty {
                Text(info.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if !info.category.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Color(rgb: palette.accent))
                    Text(info.category)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Color(rgb: palette.elevatedSurface), in: Capsule())
            }

            if !channel.roomState.activeModeBadges.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(channel.roomState.activeModeBadges, id: \.self) { mode in
                            Text(mode)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Color(rgb: palette.accent))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(rgb: palette.accent).opacity(0.13), in: Capsule())
                        }
                    }
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            HStack(spacing: 6) {
                Button {
                    if let url = SafeURL.twitchProfileURL(for: leaf.channel) {
                        NSWorkspace.shared.open(url)
                    }
                    showStreamInfoPopover = false
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5))
                        Text("Watch Stream")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 6.5))
                }
                .buttonStyle(.chatterInteractive)

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("https://twitch.tv/\(leaf.channel)", forType: .string)
                    engine.showToast("Copied twitch.tv/\(leaf.channel)")
                    showStreamInfoPopover = false
                } label: {
                    Text("Copy Link")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 6.5))
                        .overlay(RoundedRectangle(cornerRadius: 6.5).stroke(Color(rgb: palette.border), lineWidth: 0.5))
                }
                .buttonStyle(.chatterInteractive)

                Spacer()

                Button {
                    settingsStore.settings.showStreamInfoSubbar.toggle()
                    showStreamInfoPopover = false
                } label: {
                    Text(settingsStore.settings.showStreamInfoSubbar ? "Unpin Bar" : "Pin Bar")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(Color(rgb: palette.elevatedSurface).opacity(0.65), in: RoundedRectangle(cornerRadius: 6.5))
                }
                .buttonStyle(.chatterInteractive)
                .help("Toggle persistent stream title bar below the split header")
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(Color(rgb: palette.surfaceBackground))
    }

    private var catchUpDigestPopover: some View {
        let digest = cachedCatchUpDigest ?? channel.catchUpDigest(forLast: max(pausedMissedCount, 1))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Missed While Paused", systemImage: "sparkles")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Text("\(digest.totalMissed) msgs · \(digest.uniqueChatters) chatters")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            }

            if !digest.topEmotes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        Text("Vibe:")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                        ForEach(digest.topEmotes, id: \.self) { code in
                            Text(code)
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(rgb: palette.accent).opacity(0.16), in: Capsule())
                                .foregroundStyle(Color(rgb: palette.accent))
                        }
                    }
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            if digest.notableMessages.isEmpty {
                Text("No mentions, mod messages, subs, or links missed.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                    .padding(.vertical, 6)
            } else {
                Text("HIGHLIGHTS, MODS & LINKS (\(digest.notableMessages.count))")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(digest.notableMessages) { msg in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("\(msg.displayName):")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(rgb: msg.userColor.adjustedForReadability(on: palette.surfaceBackground)))
                                Text(msg.rawText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                                    .lineLimit(2)
                                Spacer(minLength: 2)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 190)
            }
        }
        .padding(12)
        .frame(width: 340)
        .background(Color(rgb: palette.surfaceBackground))
    }

    private var streamInfoSubbar: some View {
        Button {
            showStreamInfoPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                if !channel.streamInfo.category.isEmpty {
                    Text(channel.streamInfo.category)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.accent))
                        .lineLimit(1)
                }
                if !channel.streamInfo.category.isEmpty && !channel.streamInfo.title.isEmpty {
                    Text("·")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                }
                if !channel.streamInfo.title.isEmpty {
                    Text(channel.streamInfo.title)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 4)
                if let started = channel.streamInfo.startedAt {
                    Text(formatUptime(since: started))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color(rgb: palette.windowBackground).opacity(0.65))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(rgb: palette.border).opacity(0.5)).frame(height: 0.5)
        }
        .arrowCursor()
        .help("Click for stream details or to unpin bar")
        .popover(isPresented: $showStreamInfoPopover, arrowEdge: .bottom) {
            streamInfoPopoverView
        }
    }

    private func formatUptime(since date: Date) -> String {
        let secs = max(0, Int(Date().timeIntervalSince(date)))
        let h = secs / 3600
        let m = (secs % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    private func headerIconButton(_ symbol: String, active: Bool, help: String, action: @escaping () -> Void) -> some View {
        ChatterGhostIconButton(
            symbol: symbol,
            iconSize: 11,
            iconWeight: .medium,
            width: 24,
            height: 22,
            cornerRadius: 6,
            active: active,
            palette: palette,
            action: action
        )
        .help(help)
    }

    private var streamTooltip: String {
        if channel.streamInfo.isLive {
            var parts: [String] = []
            if !channel.streamInfo.title.isEmpty { parts.append(channel.streamInfo.title) }
            if !channel.streamInfo.category.isEmpty { parts.append("Category: \(channel.streamInfo.category)") }
            if channel.streamInfo.viewerCount > 0 { parts.append("\(channel.streamInfo.viewerCount.formatted()) viewers") }
            parts.append("Click for stream details")
            return parts.joined(separator: "\n")
        }
        return "Click for stream details"
    }
}

private struct HypeSparklineView: View {
    let bins: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let maxVal = max(1.0, bins.max() ?? 1.0)
            let count = max(2, bins.count)
            let stepX = geo.size.width / CGFloat(count - 1)

            Path { path in
                for (i, v) in bins.enumerated() {
                    let x = CGFloat(i) * stepX
                    let norm = CGFloat(v / maxVal)
                    let y = geo.size.height - max(1.0, norm * (geo.size.height - 2.0))
                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

public extension Notification.Name {
    static let chatterToggleFilterInFocusedSplit = Notification.Name("com.chatter.toggleFilter")
    static let chatterToggleEmotePickerInFocusedSplit = Notification.Name("com.chatter.toggleEmotePicker")
}

/// Unified hover container for split-header Menus (`+ Pane`, `⋯`), matching `ChatterGhostIconButton` pixel-for-pixel.
private struct SplitHeaderHoverContainer<Content: View>: View {
    let palette: ThemePalette
    @ViewBuilder let content: (Bool) -> Content

    @State private var isHovered = false

    var body: some View {
        content(isHovered)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered ? ChatterChromeStyle.hoverFill(palette: palette) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isHovered ? ChatterChromeStyle.hoverBorder(palette: palette) : Color.clear, lineWidth: 0.6)
            )
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.1)) { isHovered = hovering }
            }
            .arrowCursor()
    }
}

/// Isolated leaf view for the 1Hz Hype/Combo header badge and popover.
/// Observing `ChannelPulseStore` here prevents 1Hz velocity ticks from rebuilding `ChatSplitView.body`.
private struct SplitHypePulseBadgeView: View {
    @ObservedObject var pulseStore: ChannelPulseStore
    let channelID: String
    let canInsert: Bool
    let isTabVisible: Bool
    let palette: ThemePalette
    let onRefreshPulse: () -> Void
    let onInsertEmote: (String) -> Void

    @State private var showPulsePopover = false

    private var pulse: ChannelPulseSnapshot { pulseStore.snapshot }

    var body: some View {
        if pulse.isHypeSpike || pulse.activeCombo != nil || showPulsePopover {
            Button {
                showPulsePopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    if pulse.isHypeSpike {
                        HypeSparklineView(bins: pulse.velocityBins, color: Color(rgb: palette.accent))
                            .frame(width: 24, height: 11)
                        Text(String(format: "%.0f/s", pulse.currentRatePerSec))
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color(rgb: palette.accent))
                    }
                    if let combo = pulse.activeCombo {
                        Text("\(combo.count)× \(combo.code)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color.orange)
                            .lineLimit(1)
                    } else if let top = pulse.topTrendingEmotes.first {
                        Text(top.code)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color(rgb: palette.accent).opacity(0.14), in: Capsule())
            }
            .buttonStyle(.chatterInteractive)
            .fixedSize()
            .onChange(of: showPulsePopover) { _, open in
                pulseStore.isPopoverOpen = open
                if open {
                    onRefreshPulse()
                }
            }
            .onChange(of: isTabVisible) { _, visible in
                if !visible {
                    showPulsePopover = false
                    pulseStore.isPopoverOpen = false
                }
            }
            .onDisappear {
                pulseStore.isPopoverOpen = false
            }
            .popover(isPresented: $showPulsePopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Chat Pulse · \(channelID)", systemImage: "waveform.path.ecg")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Color(rgb: palette.primaryText))
                        Spacer()
                        Text(String(format: "%.1f msg/s", pulse.currentRatePerSec))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(rgb: palette.accent))
                    }

                    HypeSparklineView(bins: pulse.velocityBins, color: Color(rgb: palette.accent))
                        .frame(height: 28)
                        .padding(.vertical, 2)

                    if !pulse.topTrendingEmotes.isEmpty {
                        Text("TRENDING EMOTES (15s)")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(rgb: palette.timestampText))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(pulse.topTrendingEmotes, id: \.code) { item in
                                    Button {
                                        if canInsert {
                                            onInsertEmote(item.code)
                                        }
                                        showPulsePopover = false
                                    } label: {
                                        HStack(spacing: 4) {
                                            Text(item.code)
                                                .font(.system(size: 11, weight: .semibold))
                                            Text("\(item.count)")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(Color(rgb: palette.accent))
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color(rgb: palette.elevatedSurface), in: Capsule())
                                        .foregroundStyle(Color(rgb: palette.primaryText))
                                    }
                                    .buttonStyle(.chatterInteractive)
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .frame(width: 260)
                .background(Color(rgb: palette.surfaceBackground))
            }
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
    }
}
