import SwiftUI
import ChatterCore

public struct MainWindowView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore

    @State private var showCommandPalette = false
    @State private var showSettingsSheet = false
    @State private var settingsInitialSection: SettingsView.Section = .appearance
    @State private var showHistorySheet = false
    @State private var historyTargetChannel: String? = nil
    @State private var openHistoryInBookmarksMode = false
    @State private var isZenTopHovered = false
    @State private var welcomeTokens: [String] = []
    @State private var welcomeDraft: String = ""
    @State private var channelSheetContext: ChannelSheetContext? = nil

    public enum ChannelSheetContext: Identifiable {
        case newTab
        case addPane(leafID: UUID, action: PaneAddAction)
        case changeChannel(leafID: UUID, tabID: UUID)

        public var id: String {
            switch self {
            case .newTab: return "newTab"
            case .addPane(let id, let action): return "pane:\(id):\(action)"
            case .changeChannel(let id, _): return "change:\(id)"
            }
        }

        var title: String {
            switch self {
            case .newTab: return "New Channel Tab"
            case .addPane(_, let action):
                switch action {
                case .addColumn: return "Add Equal Column"
                case .addRow: return "Add Equal Row"
                case .splitRight: return "Split Pane Right"
                case .splitDown: return "Split Pane Down"
                }
            case .changeChannel: return "Switch Channel"
            }
        }

        var subtitle: String? {
            switch self {
            case .newTab: return "Enter one channel or separate multiple with Space, and pick an arrangement"
            case .addPane(_, .addColumn): return "Appends new column(s) and distributes all columns equally"
            case .addPane(_, .addRow): return "Appends new row(s) and distributes all rows equally"
            case .addPane(_, .splitRight): return "Splits only the selected pane side-by-side"
            case .addPane(_, .splitDown): return "Splits only the selected pane top-to-bottom"
            case .changeChannel: return nil
            }
        }

        var allowsCustomLayout: Bool {
            if case .newTab = self { return true }
            return false
        }

        var allowsMultipleChannels: Bool {
            switch self {
            case .newTab, .addPane(_, .addColumn), .addPane(_, .addRow):
                return true
            case .addPane(_, .splitRight), .addPane(_, .splitDown), .changeChannel:
                return false
            }
        }
    }

    private var palette: ThemePalette { settingsStore.activePalette }

    public var body: some View {
        rootContent
            .preferredColorScheme(palette.isDark ? .dark : .light)
            .sheet(item: $channelSheetContext) { ctx in
                channelSheetView(for: ctx)
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsView(engine: engine, settingsStore: settingsStore, initialSection: settingsInitialSection) {
                    showSettingsSheet = false
                }
                .preferredColorScheme(palette.isDark ? .dark : .light)
            }
            .sheet(isPresented: $showHistorySheet) {
                HistoryBrowserSheet(
                    engine: engine,
                    settingsStore: settingsStore,
                    initialChannel: historyTargetChannel,
                    startInBookmarks: openHistoryInBookmarksMode
                ) {
                    showHistorySheet = false
                    openHistoryInBookmarksMode = false
                }
            }
            .modifier(windowObserversModifier)
    }

    private var rootContent: some View {
        ZStack {
            VStack(spacing: 0) {
                if !engine.isZenMode {
                    TabBarView(
                        engine: engine,
                        settingsStore: settingsStore,
                        onAddTab: { channelSheetContext = .newTab },
                        onOpenCommandPalette: { withAnimation(.easeOut(duration: 0.12)) { showCommandPalette.toggle() } },
                        onOpenSettings: { openSettings() }
                    )
                }

                HStack(spacing: 0) {
                    if settingsStore.settings.showChannelSidebar && !engine.isZenMode {
                        ChannelSidebarView(
                            engine: engine,
                            settingsStore: settingsStore,
                            onOpenHistory: {
                                openHistory(channel: nil)
                            }
                        )
                        .transition(.move(edge: .leading))
                    }

                    if let activeTab = engine.activeTab {
                        // Warm ZStack Tab Deck: keeps every open tab's NSTableView, attributed-string caches,
                        // and height caches alive in RAM while suspending hidden tabs (0% animation/layout CPU),
                        // delivering near-0ms instant tab switching!
                        ZStack {
                            ForEach(settingsStore.settings.tabs) { tab in
                                let isActiveTab = (tab.id == activeTab.id)
                                let displayNode: SplitNode = {
                                    if isActiveTab,
                                       let zoomedID = engine.zoomedLeafID,
                                       let zoomedLeaf = tab.root.leaf(withID: zoomedID) {
                                        return .leaf(zoomedLeaf)
                                    }
                                    return tab.root
                                }()

                                SplitContainerView(
                                    engine: engine,
                                    settingsStore: settingsStore,
                                    node: displayNode,
                                    tabID: tab.id,
                                    totalLeaves: tab.root.allLeaves.count,
                                    isTabVisible: isActiveTab,
                                    onRequestAddPane: { leafID, action in
                                        engine.zoomedLeafID = nil
                                        engine.focusedLeafID = leafID
                                        channelSheetContext = .addPane(leafID: leafID, action: action)
                                    },
                                    onRequestChangeChannel: { leafID in
                                        channelSheetContext = .changeChannel(leafID: leafID, tabID: tab.id)
                                    },
                                    onRequestHistoryBrowser: { ch in
                                        openHistory(channel: ch)
                                    },
                                    onOpenSettings: openSettings
                                )
                                .opacity(isActiveTab ? 1 : 0)
                                .allowsHitTesting(isActiveTab)
                                .environment(\.chatterCursorTrackingEnabled, isActiveTab && !showCommandPalette)
                                .zIndex(isActiveTab ? 1 : 0)
                            }
                        }
                    } else {
                        emptyStateView
                    }
                }
            }
            .background(Color(rgb: palette.windowBackground))
            .ignoresSafeArea(.container, edges: .top)

            // Subtle Zen Mode exit pill (appears only when hovering top edge in Zen Mode)
            if engine.isZenMode {
                VStack {
                    ZStack(alignment: .top) {
                        // Narrow 8pt top-edge hover strip so clicks on chat messages below aren't intercepted
                        Color.clear
                            .frame(width: 240, height: isZenTopHovered ? 36 : 8)
                            .contentShape(Rectangle())

                        if isZenTopHovered {
                            Button {
                                engine.toggleZenMode()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                                        .font(.system(size: 10))
                                    Text("Exit Zen · ⌘⇧Z")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color(rgb: palette.border), lineWidth: 0.75))
                                .foregroundStyle(Color(rgb: palette.primaryText))
                                .padding(.top, 8)
                            }
                            .buttonStyle(.chatterInteractive)
                            .transition(.opacity)
                        }
                    }
                    .onHover { hovering in
                        withAnimation(.easeOut(duration: 0.14)) { isZenTopHovered = hovering }
                    }
                    Spacer()
                }
                .zIndex(85)
            }

            // Floating tactile status toast (interactive when an action like "View" is attached)
            if let toast = engine.toastMessage {
                VStack {
                    HStack(spacing: 8) {
                        Text(toast)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(rgb: palette.primaryText))

                        if let actionLabel = engine.toastActionLabel, let action = engine.toastAction {
                            Button {
                                engine.dismissToast()
                                action()
                            } label: {
                                Text(actionLabel)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Color(rgb: palette.accent))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color(rgb: palette.accent).opacity(0.16), in: Capsule())
                            }
                            .buttonStyle(.chatterInteractive)
                            .pointingHandCursor()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color(rgb: palette.accent).opacity(0.5), lineWidth: 0.75))
                    .shadow(color: Color.black.opacity(0.32), radius: 10, y: 4)
                    .arrowCursor()
                    .padding(.top, 46)
                    Spacer()
                }
                .allowsHitTesting(engine.toastActionLabel != nil)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .zIndex(90)
            }

            // Optional Performance Telemetry HUD (⌥⌘P)
            if settingsStore.settings.showPerformanceHUD {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        PerformanceHUDView(
                            metrics: engine.metrics,
                            emoteManager: engine.emoteManager,
                            palette: palette,
                            isPaused: engine.isHeadlessBackgroundMode
                        )
                            .padding(.trailing, 14)
                            .padding(.bottom, 56)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // Spotlight-style Command Palette (⌘K)
            if showCommandPalette {
                CommandPaletteView(
                    engine: engine,
                    settingsStore: settingsStore,
                    onDismiss: { withAnimation(.easeOut(duration: 0.1)) { showCommandPalette = false } },
                    onOpenSettings: openSettings
                )
                .transition(.opacity)
                .zIndex(100)
            }
        }
    }

    private func channelSheetView(for ctx: ChannelSheetContext) -> some View {
        AddChannelSheet(
            title: ctx.title,
            subtitle: ctx.subtitle,
            allowCustomLayout: ctx.allowsCustomLayout,
            allowsMultipleChannels: ctx.allowsMultipleChannels,
            recentChannels: settingsStore.settings.recentChannels,
            followedLiveStreams: engine.followedLiveStreams,
            palette: palette,
            onConfirmSingle: { ch in
                switch ctx {
                case .newTab:
                    engine.openChannelsSmart(ch)
                case .addPane(_, let action):
                    switch action {
                    case .addColumn:
                        engine.addPaneToActiveTab(axis: .horizontal, channel: ch)
                    case .addRow:
                        engine.addPaneToActiveTab(axis: .vertical, channel: ch)
                    case .splitRight:
                        engine.splitFocusedPane(axis: .horizontal, channel: ch)
                    case .splitDown:
                        engine.splitFocusedPane(axis: .vertical, channel: ch)
                    }
                case .changeChannel(let leafID, let tabID):
                    engine.changeChannel(forLeaf: leafID, inTab: tabID, to: ch)
                }
                channelSheetContext = nil
            },
            onConfirmCustomLayout: { preset, channels, customTitle in
                engine.openTabWithPreset(preset, channels: channels, customTitle: customTitle)
                channelSheetContext = nil
            },
            onCancel: { channelSheetContext = nil }
        )
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private var windowObserversModifier: MainWindowObserversModifier {
        MainWindowObserversModifier(
            engine: engine,
            settingsStore: settingsStore,
            showCommandPalette: $showCommandPalette,
            channelSheetContext: $channelSheetContext,
            openHistoryInBookmarksMode: $openHistoryInBookmarksMode,
            showHistorySheet: $showHistorySheet,
            hasModalSheet: hasModalSheet,
            hasAnyOverlay: hasAnyOverlay,
            openSettings: openSettings,
            openHistory: openHistory,
            applyWindowLevelAndOpacity: applyWindowLevelAndOpacity,
            applyZenWindowButtons: applyZenWindowButtons,
            invalidateMainWindowCursorRects: invalidateMainWindowCursorRects
        )
    }

    private var hasModalSheet: Bool {
        showSettingsSheet || showHistorySheet || channelSheetContext != nil
    }

    private var hasAnyOverlay: Bool {
        hasModalSheet || showCommandPalette
    }

    private func openSettings(_ section: SettingsView.Section = .appearance) {
        settingsInitialSection = section
        showSettingsSheet = true
    }

    private func openHistory(channel: String?) {
        openHistoryInBookmarksMode = false
        historyTargetChannel = channel
        showHistorySheet = true
    }

    private func invalidateMainWindowCursorRects() {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain && !window.isSheet {
                if let contentView = window.contentView {
                    window.invalidateCursorRects(for: contentView)
                }
            }
            PointerCursorCoordinator.shared.applyCurrentCursor()
        }
    }

    private func applyZenWindowButtons(hidden: Bool) {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain && !window.isSheet {
                window.standardWindowButton(.closeButton)?.isHidden = hidden
                window.standardWindowButton(.miniaturizeButton)?.isHidden = hidden
                window.standardWindowButton(.zoomButton)?.isHidden = hidden
            }
        }
    }

    private func applyWindowLevelAndOpacity(alwaysOnTop: Bool, opacity: Double) {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain && !window.isSheet {
                window.level = alwaysOnTop ? .floating : .normal
                window.alphaValue = CGFloat(max(0.60, min(1.0, opacity)))
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            Spacer()

            // Native Liquid Glass App Icon emblem
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 76, height: 76)
                .shadow(color: Color(rgb: palette.accent).opacity(0.32), radius: 16, y: 6)

            VStack(spacing: 5) {
                Text("ChatFrame")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Text("Enter any Twitch channel — or separate multiple with Space for an instant split")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            }

            // Instant tokenized spotlight channel launcher right on the canvas
            ChannelTokenInputView(
                tokens: $welcomeTokens,
                draft: $welcomeDraft,
                placeholder: "channel  or  caedrel lirik shroud xqc…",
                addMorePlaceholder: "Add channel…",
                palette: palette,
                autoFocus: false,
                showLayoutPreview: true,
                showSubmitAccessory: true,
                onSubmit: submitWelcomeChannels
            )
            .frame(width: 480)
            .shadow(color: Color.black.opacity(0.18), radius: 14, y: 5)

            if !engine.followedLiveStreams.isEmpty {
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                        Text(hasWelcomeInput ? "FOLLOWED · LIVE NOW · CLICK TO ADD" : "FOLLOWED · LIVE NOW")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                    }
                    HStack(spacing: 6) {
                        ForEach(Array(engine.followedLiveStreams.prefix(6))) { stream in
                            Button {
                                handleWelcomeChipTap(stream.login)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 5.5, height: 5.5)
                                    Text(stream.displayName)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(Color(rgb: palette.primaryText))
                                        .lineLimit(1)
                                    Text(stream.formattedViewers)
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(Color(rgb: palette.timestampText))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(rgb: palette.surfaceBackground), in: Capsule())
                                .overlay(Capsule().stroke(Color(rgb: palette.border), lineWidth: 0.6))
                            }
                            .buttonStyle(.chatterInteractive)
                            .help([stream.gameName, stream.title].filter { !$0.isEmpty }.joined(separator: " · "))
                        }
                    }
                }
                .padding(.top, 2)
            }

            if !settingsStore.settings.recentChannels.isEmpty {
                VStack(spacing: 8) {
                    Text(hasWelcomeInput ? "RECENT CHANNELS · CLICK TO ADD" : "RECENT CHANNELS")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    HStack(spacing: 6) {
                        ForEach(Array(settingsStore.settings.recentChannels.prefix(6)), id: \.self) { ch in
                            Button {
                                handleWelcomeChipTap(ch)
                            } label: {
                                Text("\(ch)")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color(rgb: palette.surfaceBackground), in: Capsule())
                                    .overlay(Capsule().stroke(Color(rgb: palette.border), lineWidth: 0.6))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                            }
                            .buttonStyle(.chatterInteractive)
                        }
                    }
                }
                .padding(.top, 2)
            }

            HStack(spacing: 10) {
                if settingsStore.activeAccount.isAnonymous {
                    welcomeShortcutPill("Sign in", icon: "person.crop.circle") {
                        openSettings(.accounts)
                    }
                }
                welcomeShortcutPill("Mentions", icon: "at.badge.plus") {
                    engine.openChannelInNewTab("/mentions")
                }
                welcomeShortcutPill("History & Bookmarks", icon: "clock.arrow.circlepath") {
                    openHistory(channel: nil)
                }
                welcomeShortcutPill("Settings", icon: "gearshape") {
                    openSettings()
                }
            }
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(rgb: palette.chatBackground))
    }

    private var hasWelcomeInput: Bool {
        !welcomeTokens.isEmpty || !welcomeDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func handleWelcomeChipTap(_ channel: String) {
        if hasWelcomeInput {
            let pending = ChannelTokenInputView.resolve(tokens: welcomeTokens, draft: welcomeDraft)
            let cleaned = ChannelTokenInputView.cleanChannelToken(channel)
            guard !cleaned.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                if !pending.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                    welcomeTokens = pending + [cleaned]
                } else {
                    welcomeTokens = pending
                }
                welcomeDraft = ""
            }
        } else {
            engine.openChannelInNewTab(channel)
        }
    }

    private func submitWelcomeChannels() {
        let channels = ChannelTokenInputView.resolve(tokens: welcomeTokens, draft: welcomeDraft)
        guard !channels.isEmpty else { return }
        engine.openChannelsSmart(channels)
        welcomeTokens = []
        welcomeDraft = ""
    }

    private func welcomeShortcutPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(rgb: palette.elevatedSurface).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.chatterInteractive)
    }
}

public extension Notification.Name {
    static let chatterNewTab = Notification.Name("com.chatter.newTab")
    static let chatterSplitHorizontal = Notification.Name("com.chatter.splitHorizontal")
    static let chatterSplitVertical = Notification.Name("com.chatter.splitVertical")
    static let chatterToggleCommandPalette = Notification.Name("com.chatter.toggleCommandPalette")
    static let chatterOpenSettings = Notification.Name("com.chatter.openSettings")
    static let chatterOpenHistoryBrowser = Notification.Name("com.chatter.openHistoryBrowser")
    static let chatterOpenBookmarks = Notification.Name("com.chatter.openBookmarks")
    static let chatterLoadOlderHistory = Notification.Name("com.chatter.loadOlderHistory")
    static let chatterHideToBackgroundMode = Notification.Name("com.chatter.hideToBackgroundMode")
    static let chatterCloseCurrentSplitOrTab = Notification.Name("com.chatter.closeSplitOrTab")
}

private struct MainWindowObserversModifier: ViewModifier {
    @ObservedObject var engine: ChatEngine
    @ObservedObject var settingsStore: SettingsStore
    @Binding var showCommandPalette: Bool
    @Binding var channelSheetContext: MainWindowView.ChannelSheetContext?
    @Binding var openHistoryInBookmarksMode: Bool
    @Binding var showHistorySheet: Bool
    let hasModalSheet: Bool
    let hasAnyOverlay: Bool
    let openSettings: (SettingsView.Section) -> Void
    let openHistory: (String?) -> Void
    let applyWindowLevelAndOpacity: (Bool, Double) -> Void
    let applyZenWindowButtons: (Bool) -> Void
    let invalidateMainWindowCursorRects: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .chatterNewTab)) { _ in
                guard !hasModalSheet else { return }
                channelSheetContext = .newTab
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterSplitHorizontal)) { _ in
                guard !hasModalSheet else { return }
                if let leafID = engine.focusedLeafID ?? engine.activeTab?.root.allLeaves.first?.id {
                    channelSheetContext = .addPane(leafID: leafID, action: .addColumn)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterSplitVertical)) { _ in
                guard !hasModalSheet else { return }
                if let leafID = engine.focusedLeafID ?? engine.activeTab?.root.allLeaves.first?.id {
                    channelSheetContext = .addPane(leafID: leafID, action: .addRow)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterToggleCommandPalette)) { _ in
                guard !hasModalSheet else { return }
                withAnimation(.easeOut(duration: 0.12)) { showCommandPalette.toggle() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterOpenSettings)) { note in
                let section: SettingsView.Section
                if let explicit = note.object as? SettingsView.Section {
                    section = explicit
                } else if let raw = (note.object as? String)?.lowercased() {
                    switch raw {
                    case "behavior": section = .behavior
                    case "history": section = .history
                    case "accounts": section = .accounts
                    case "highlights": section = .highlights
                    default: section = .appearance
                    }
                } else {
                    section = .appearance
                }
                openSettings(section)
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterOpenHistoryBrowser)) { note in
                let target: String?
                if let ch = note.object as? String {
                    target = ch
                } else if let focused = engine.focusedLeafID,
                          let leaf = engine.activeTab?.root.leaf(withID: focused),
                          leaf.kind != .mentions {
                    target = leaf.channel
                } else {
                    target = nil
                }
                openHistory(target)
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterOpenBookmarks)) { _ in
                openHistoryInBookmarksMode = true
                showHistorySheet = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterLoadOlderHistory)) { _ in
                guard !hasAnyOverlay else { return }
                if let focused = engine.focusedLeafID,
                   let leaf = engine.activeTab?.root.leaf(withID: focused),
                   leaf.kind != .mentions {
                    Task { await engine.loadOlderHistory(for: leaf.channel) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .chatterCloseCurrentSplitOrTab)) { _ in
                guard !hasAnyOverlay else { return }
                if let tab = engine.activeTab {
                    if tab.root.allLeaves.count > 1, let focused = engine.focusedLeafID {
                        engine.closeSplit(leafID: focused, inTab: tab.id)
                    } else {
                        engine.closeTab(id: tab.id)
                    }
                }
            }
            .onChange(of: settingsStore.settings.alwaysOnTop) { _, pinned in
                applyWindowLevelAndOpacity(pinned, settingsStore.settings.windowOpacity)
            }
            .onChange(of: settingsStore.settings.windowOpacity) { _, opacity in
                applyWindowLevelAndOpacity(settingsStore.settings.alwaysOnTop, opacity)
            }
            .onChange(of: engine.isZenMode) { _, zen in
                applyZenWindowButtons(zen)
            }
            .onChange(of: engine.activeTab?.id) { _, _ in
                invalidateMainWindowCursorRects()
            }
            .onChange(of: showCommandPalette) { _, _ in
                invalidateMainWindowCursorRects()
            }
            .onChange(of: hasAnyOverlay) { wasOpen, isOpen in
                if wasOpen && !isOpen {
                    // Wait for macOS sheet dismissal to clear `window.attachedSheet` before focusing the active chatbox.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        engine.requestActiveComposerFocus()
                    }
                }
            }
            .onAppear {
                applyWindowLevelAndOpacity(settingsStore.settings.alwaysOnTop, settingsStore.settings.windowOpacity)
                applyZenWindowButtons(engine.isZenMode)
            }
    }
}
