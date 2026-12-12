import SwiftUI
import ChatterCore

/// Spotlight-style Quick Switcher & Command Palette (⌘K).
public struct CommandPaletteView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    @ObservedObject private var bookmarkStore: BookmarkStore
    public let onDismiss: () -> Void
    public let onOpenSettings: (SettingsView.Section) -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @State private var keyboardNavToken = 0

    public init(
        engine: ChatEngine,
        settingsStore: SettingsStore,
        onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping (SettingsView.Section) -> Void
    ) {
        self.engine = engine
        self.settingsStore = settingsStore
        self._bookmarkStore = ObservedObject(wrappedValue: engine.bookmarkStore)
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
    }

    private var palette: ThemePalette { settingsStore.activePalette }

    struct PaletteAction: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let shortcut: String?
        let run: () -> Void
    }

    private var actions: [PaletteAction] {
        var staticActions: [PaletteAction] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")

        // Open Tabs
        for tab in settingsStore.settings.tabs {
            staticActions.append(PaletteAction(
                id: "tab:\(tab.id)",
                title: "Switch to \(tab.displayTitle)",
                subtitle: "Open tab",
                icon: "macwindow",
                shortcut: nil,
                run: { engine.selectTab(id: tab.id) }
            ))
        }

        // Live Followed Channels (from official Helix API)
        for stream in engine.followedLiveStreams.prefix(20) {
            let sub = [stream.gameName.isEmpty ? nil : stream.gameName, "\(stream.formattedViewers) viewers", stream.title.isEmpty ? nil : stream.title]
                .compactMap { $0 }
                .joined(separator: " · ")
            staticActions.append(PaletteAction(
                id: "follow:\(stream.login)",
                title: "Live: \(stream.displayName)",
                subtitle: sub,
                icon: "dot.radiowaves.left.and.right",
                shortcut: nil,
                run: { engine.openChannelInNewTab(stream.login) }
            ))
        }

        // Built-in quick actions
        if let active = engine.activeTab {
            staticActions.append(PaletteAction(
                id: "cmd:pin-tab",
                title: active.isPinned ? "Unpin Current Tab" : "Pin Current Tab",
                subtitle: "Pin or unpin \"\(active.displayTitle)\" to the left of the tab bar",
                icon: active.isPinned ? "pin.slash" : "pin.fill",
                shortcut: nil,
                run: { engine.togglePinTab(id: active.id) }
            ))
            staticActions.append(PaletteAction(
                id: "cmd:dup-tab",
                title: "Duplicate Current Tab",
                subtitle: "Clone \"\(active.displayTitle)\" and its split layout",
                icon: "plus.square.on.square",
                shortcut: nil,
                run: { engine.duplicateTab(id: active.id) }
            ))
        }
        staticActions.append(PaletteAction(
            id: "cmd:mentions",
            title: "Open Mentions Feed",
            subtitle: "Aggregated highlights across all channels",
            icon: "at.badge.plus",
            shortcut: nil,
            run: { engine.openChannelInNewTab("/mentions") }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:hud",
            title: settingsStore.settings.showPerformanceHUD ? "Hide Performance HUD" : "Show Performance HUD",
            subtitle: "Live FPS, msg/s, cache hit rate & memory",
            icon: "gauge.with.dots.needle.67percent",
            shortcut: "⌥⌘P",
            run: { settingsStore.settings.showPerformanceHUD.toggle() }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:pause-hover",
            title: settingsStore.settings.pauseOnHover ? "Disable Pause on Hover" : "Enable Pause on Hover",
            subtitle: "Chatterino-style auto-pause when hovering feed",
            icon: "pause.circle",
            shortcut: nil,
            run: { settingsStore.settings.pauseOnHover.toggle() }
        ))

        // Multi-Pane Layout Presets & Sidebar
        staticActions.append(PaletteAction(
            id: "cmd:hide-background",
            title: "Hide to Background Logging Mode",
            subtitle: "Close window & log configured channels to disk with zero rendering",
            icon: "bolt.horizontal.circle.fill",
            shortcut: "⌘⇧B",
            run: { NotificationCenter.default.post(name: .chatterHideToBackgroundMode, object: nil) }
        ))
        if let focused = engine.focusedLeafID,
           let leaf = engine.activeTab?.root.leaf(withID: focused),
           leaf.kind == .twitch {
            let isNotify = engine.isLiveNotificationEnabled(for: leaf.channel)
            staticActions.append(PaletteAction(
                id: "cmd:toggle-live-notify",
                title: isNotify ? "Stop Live Notifications for \(leaf.channel)" : "Notify When \(leaf.channel) Goes Live",
                subtitle: "Send a macOS alert and toast when \(leaf.channel) starts streaming",
                icon: isNotify ? "bell.slash" : "bell.badge.fill",
                shortcut: nil,
                run: { engine.toggleLiveNotification(for: leaf.channel) }
            ))
            let isBg = engine.isChannelBackgroundLogged(leaf.channel)
            staticActions.append(PaletteAction(
                id: "cmd:toggle-bg-focused",
                title: isBg ? "Stop Background Logging \(leaf.channel)" : "Background Log \(leaf.channel)",
                subtitle: "Silently persist \(leaf.channel) chat history even when window is hidden",
                icon: "externaldrive.badge.plus",
                shortcut: nil,
                run: { engine.toggleBackgroundLoggedChannel(leaf.channel) }
            ))
        }
        staticActions.append(PaletteAction(
            id: "cmd:zen",
            title: engine.isZenMode ? "Exit Zen Mode" : "Enter Zen Mode (Frameless)",
            subtitle: "Hide tab bar, split headers & chrome for pure distraction-free chat",
            icon: "sparkles.rectangle.stack",
            shortcut: "⌘⇧Z",
            run: { engine.toggleZenMode() }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:float",
            title: settingsStore.settings.alwaysOnTop ? "Unpin Window (Disable Always on Top)" : "Float Window Always on Top",
            subtitle: "Keep ChatFrame floating over videos, games, or code",
            icon: "pin.fill",
            shortcut: "⌥⌘F",
            run: {
                let prev = settingsStore.settings.alwaysOnTop
                settingsStore.settings.alwaysOnTop.toggle()
                engine.showToast(
                    settingsStore.settings.alwaysOnTop ? "Pinned always on top" : "Window unpinned",
                    duration: 4.0,
                    actionLabel: "Undo"
                ) {
                    settingsStore.settings.alwaysOnTop = prev
                    engine.showToast("Undid change", duration: 1.6)
                }
            }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:bookmarks",
            title: "Saved Bookmarks & Moments (\(bookmarkStore.bookmarks.count))",
            subtitle: "View messages & stream moments you bookmarked",
            icon: "bookmark.fill",
            shortcut: nil,
            run: { NotificationCenter.default.post(name: .chatterOpenBookmarks, object: nil) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:bookmark-latest",
            title: "Bookmark Latest Message",
            subtitle: "Save the most recent message in focused split",
            icon: "bookmark.circle",
            shortcut: "⌘B",
            run: { engine.bookmarkLatestMessageInFocusedSplit() }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:sidebar",
            title: settingsStore.settings.showChannelSidebar ? "Hide Live Channels Sidebar" : "Show Live Channels Sidebar",
            subtitle: "Collapsible multi-tasking channel rail & layout picker",
            icon: "sidebar.left",
            shortcut: "⌘\\",
            run: {
                let prev = settingsStore.settings.showChannelSidebar
                settingsStore.settings.showChannelSidebar.toggle()
                engine.showToast(
                    settingsStore.settings.showChannelSidebar ? "Shown sidebar" : "Hidden sidebar",
                    duration: 4.0,
                    actionLabel: "Undo"
                ) {
                    settingsStore.settings.showChannelSidebar = prev
                    engine.showToast("Undid change", duration: 1.6)
                }
            }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:zoom-split",
            title: engine.zoomedLeafID != nil ? "Restore Split Layout" : "Zoom Focused Split Fullscreen",
            subtitle: "Temporarily focus one split pane at 100% size",
            icon: "arrow.up.left.and.arrow.down.right",
            shortcut: "⌘⇧↵",
            run: { engine.toggleZoomFocusedSplit() }
        ))
        for preset in SplitLayoutPreset.allCases {
            staticActions.append(PaletteAction(
                id: "layout:\(preset.rawValue)",
                title: "Layout: \(preset.rawValue)",
                subtitle: preset.subtitle,
                icon: preset.symbolName,
                shortcut: nil,
                run: { engine.applyLayoutPreset(preset) }
            ))
        }

        // Theme quick switches
        for theme in ThemeID.allCases {
            staticActions.append(PaletteAction(
                id: "theme:\(theme.rawValue)",
                title: "Theme: \(theme.displayName)",
                subtitle: settingsStore.settings.theme == theme ? "Active theme" : "Switch color palette",
                icon: "paintpalette",
                shortcut: nil,
                run: { settingsStore.settings.theme = theme }
            ))
        }

        staticActions.append(PaletteAction(
            id: "cmd:history-browser",
            title: "Chat History & Log Merger",
            subtitle: "Search saved logs, merge channels, import Chatterino logs, export",
            icon: "clock.arrow.circlepath",
            shortcut: "⌘⇧H",
            run: { NotificationCenter.default.post(name: .chatterOpenHistoryBrowser, object: nil) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:load-older",
            title: "Load Older History in Focused Split",
            subtitle: "Fetch & merge older messages before the top of chat",
            icon: "arrow.up.to.line.circle",
            shortcut: "⌘⇧L",
            run: { NotificationCenter.default.post(name: .chatterLoadOlderHistory, object: nil) }
        ))
        let isAnon = settingsStore.activeAccount.isAnonymous
        staticActions.append(PaletteAction(
            id: "cmd:settings-accounts",
            title: isAnon ? "Sign in with Twitch" : "Twitch Accounts & Auth",
            subtitle: isAnon ? "Open Settings → Accounts to connect your Twitch account" : "Manage signed-in Twitch accounts & token refresh",
            icon: "person.crop.circle",
            shortcut: nil,
            run: { onOpenSettings(.accounts) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:settings-highlights",
            title: "Highlights & Filters Settings",
            subtitle: "Keyword highlights, ignored users, and blocked words",
            icon: "sparkles",
            shortcut: nil,
            run: { onOpenSettings(.highlights) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:settings-history",
            title: "History & Background Logging Settings",
            subtitle: "Configure local NDJSON archives, retention, and background channels",
            icon: "tray.and.arrow.down",
            shortcut: nil,
            run: { onOpenSettings(.history) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:settings",
            title: "Open Settings",
            subtitle: "Appearance, behavior, history, accounts, highlights",
            icon: "gearshape",
            shortcut: "⌘,",
            run: { onOpenSettings(.appearance) }
        ))

        if trimmed.isEmpty {
            return staticActions
        }

        let scoredStatic: [(action: PaletteAction, score: Int)] = staticActions.compactMap { action in
            let titleLower = action.title.lowercased()
            let subLower = action.subtitle.lowercased()
            let qLower = trimmed.lowercased()
            if titleLower == qLower { return (action, 100) }
            if titleLower.hasPrefix(qLower) { return (action, 80) }
            if titleLower.contains(qLower) { return (action, 60) }
            if subLower.contains(qLower) { return (action, 20) }
            return nil
        }
        let matchedStatic = scoredStatic.sorted { $0.score > $1.score }.map(\.action)

        // Support space- or comma-separated multi-channel entry right in ⌘K (e.g. "caedrel lirik shroud xqc")
        var channelActions: [PaletteAction] = []
        let multiSeparators = CharacterSet(charactersIn: " \t,;")
        if trimmed.rangeOfCharacter(from: multiSeparators) != nil {
            let rawParts = TwitchChannel.parseChannelList(trimmed)
            let allValidLogins = rawParts.count >= 2 && rawParts.allSatisfy { TwitchChannel.validChannelOrMentions($0) != nil }
            if allValidLogins {
                let layoutDesc = SplitNode.autoLayoutDescription(for: rawParts.count)
                channelActions.append(PaletteAction(
                    id: "join-multi:\(rawParts.joined(separator: ","))",
                    title: "Open \(rawParts.count) Channels (\(layoutDesc))",
                    subtitle: rawParts.joined(separator: " · "),
                    icon: "rectangle.grid.2x2.fill",
                    shortcut: "↵",
                    run: { engine.openChannelsSmart(rawParts) }
                ))
            }
        }

        // Only offer single channel join/split actions for valid Twitch channel login strings
        if let lower = TwitchChannel.validLogin(trimmed) {
            channelActions = [
                PaletteAction(
                    id: "join:\(lower)",
                    title: "Open \(lower) in New Tab",
                    subtitle: "Join live Twitch IRC channel",
                    icon: "plus.bubble.fill",
                    shortcut: "↵",
                    run: { engine.openChannelInNewTab(lower) }
                ),
                PaletteAction(
                    id: "split-h:\(lower)",
                    title: "Split Right with \(lower)",
                    subtitle: "Add side-by-side split in current tab",
                    icon: "rectangle.split.2x1",
                    shortcut: nil,
                    run: { engine.splitFocusedPane(axis: .horizontal, channel: lower) }
                ),
                PaletteAction(
                    id: "split-v:\(lower)",
                    title: "Split Down with \(lower)",
                    subtitle: "Add stacked split in current tab",
                    icon: "rectangle.split.1x2",
                    shortcut: nil,
                    run: { engine.splitFocusedPane(axis: .vertical, channel: lower) }
                )
            ]
        }

        // Prioritize matched commands/tabs first; if none matched, lead with Join #<channel>!
        return matchedStatic.isEmpty ? channelActions : (matchedStatic + channelActions)
    }

    public var body: some View {
        let currentActions = actions

        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 0) {
                Spacer(minLength: 24)
                    .frame(maxHeight: 68)

                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color(rgb: palette.accent))
                        EscapeAwareTextField(
                            text: $query,
                            placeholder: "Jump to channel, split, theme, or command…",
                            fontSize: 15,
                            textColor: NSColor(Color(rgb: palette.primaryText)),
                            placeholderColor: NSColor(Color(rgb: palette.timestampText)),
                            autoFocus: true,
                            onSubmit: { executeSelected(in: currentActions) },
                            onMoveUp: { moveSelection(by: -1, count: currentActions.count) },
                            onMoveDown: { moveSelection(by: 1, count: currentActions.count) },
                            onEscape: onDismiss
                        )
                        .frame(height: 22)

                        Text("ESC")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)

                    Divider().overlay(Color(rgb: palette.border))

                    ScrollViewReader { proxy in
                        if currentActions.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                                Text("No matching commands or channels")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(Array(currentActions.enumerated()), id: \.element.id) { idx, item in
                                        HStack(spacing: 10) {
                                            Image(systemName: item.icon)
                                                .font(.system(size: 13))
                                                .foregroundStyle(idx == selectedIndex ? Color.white : Color(rgb: palette.accent))
                                                .frame(width: 22)

                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(item.title)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(idx == selectedIndex ? Color.white : Color(rgb: palette.primaryText))
                                                Text(item.subtitle)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.8) : Color(rgb: palette.secondaryText))
                                            }
                                            Spacer()
                                            if let sc = item.shortcut {
                                                Text(sc)
                                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(idx == selectedIndex ? Color.white.opacity(0.9) : Color(rgb: palette.timestampText))
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(idx == selectedIndex ? Color(rgb: palette.accent) : .clear)
                                        )
                                        .contentShape(Rectangle())
                                        .id(idx)
                                        .onTapGesture {
                                            item.run()
                                            onDismiss()
                                        }
                                        .onHover { hovering in
                                            if hovering { selectedIndex = idx }
                                        }
                                        .arrowCursor()
                                    }
                                }
                                .padding(8)
                            }
                            .frame(maxHeight: 340)
                            .onChange(of: keyboardNavToken) { _, _ in
                                proxy.scrollTo(selectedIndex, anchor: .center)
                            }
                        }
                    }
                }
                .frame(width: 540)
                .background(Color(rgb: palette.surfaceBackground), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(rgb: palette.border), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.45), radius: 28, y: 12)

                Spacer(minLength: 16)
            }
        }
        .onAppear {
            selectedIndex = 0
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1, count: currentActions.count)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveSelection(by: 1, count: currentActions.count)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onExitCommand(perform: onDismiss)
    }

    private func moveSelection(by delta: Int, count: Int) {
        guard count > 0 else { return }
        let next = min(max(0, selectedIndex + delta), count - 1)
        if next != selectedIndex {
            selectedIndex = next
            keyboardNavToken &+= 1
        }
    }

    private func executeSelected(in currentActions: [PaletteAction]) {
        guard !currentActions.isEmpty else { return }
        let idx = min(selectedIndex, currentActions.count - 1)
        currentActions[idx].run()
        onDismiss()
    }
}
