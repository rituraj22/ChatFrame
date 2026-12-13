import SwiftUI
import AppKit
import ChatterCore

/// Spotlight-style Quick Switcher & Command Palette (⌘K).
public struct CommandPaletteView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    @ObservedObject private var bookmarkStore: BookmarkStore
    public let onDismiss: () -> Void
    public let onOpenSettings: (SettingsView.Section) -> Void

    @StateObject private var controller = CommandPaletteController()
    @FocusState private var isSearchFocused: Bool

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

    enum PaletteCategory: Int, CaseIterable {
        case channels
        case channelSplit
        case appearance
        case window
        case historySettings

        var title: String {
            switch self {
            case .channels: return "Jump & Channels"
            case .channelSplit: return "Current Channel & Splits"
            case .appearance: return "Themes & Appearance"
            case .window: return "Window & Behavior"
            case .historySettings: return "History, Bookmarks & Settings"
            }
        }
    }

    struct PaletteAction: Identifiable {
        let id: String
        let category: PaletteCategory
        let title: String
        let subtitle: String
        let icon: String
        let swatch: (bg: RGBColor, accent: RGBColor)?
        let badge: String?
        let shortcut: String?
        let primaryKeywords: [String]
        let keywords: [String]
        let allowPrimarySubstring: Bool
        let showWhenEmpty: Bool
        let run: () -> Void

        init(
            id: String,
            category: PaletteCategory,
            title: String,
            subtitle: String,
            icon: String,
            swatch: (bg: RGBColor, accent: RGBColor)? = nil,
            badge: String? = nil,
            shortcut: String? = nil,
            primaryKeywords: [String] = [],
            keywords: [String] = [],
            allowPrimarySubstring: Bool = false,
            showWhenEmpty: Bool = true,
            run: @escaping () -> Void
        ) {
            self.id = id
            self.category = category
            self.title = title
            self.subtitle = subtitle
            self.icon = icon
            self.swatch = swatch
            self.badge = badge
            self.shortcut = shortcut
            self.primaryKeywords = primaryKeywords
            self.keywords = keywords
            self.allowPrimarySubstring = allowPrimarySubstring
            self.showWhenEmpty = showWhenEmpty
            self.run = run
        }
    }

    private func themeKeywords(for theme: ThemeID) -> [String] {
        switch theme {
        case .dark:
            return ["theme", "dark mode", "black", "violet", "purple", "night"]
        case .graphite:
            return ["theme", "dark mode", "gray", "grey", "charcoal", "macos"]
        case .ocean:
            return ["theme", "dark mode", "navy", "blue", "cyan", "teal", "midnight"]
        case .forest:
            return ["theme", "dark mode", "green", "emerald", "pine"]
        case .light:
            return ["theme", "light mode", "white", "day", "bright"]
        case .sand:
            return ["theme", "light mode", "warm", "cream", "beige", "sepia", "parchment", "solarized"]
        }
    }

    private func densityKeywords(for density: ChatDensity) -> [String] {
        switch density {
        case .compact: return ["density", "spacing", "tight", "dense"]
        case .cozy: return ["density", "spacing", "balanced", "default"]
        case .relaxed: return ["density", "spacing", "airy", "spacious"]
        }
    }

    private struct SearchComputation {
        let items: [PaletteAction]
        let isBrowsing: Bool
        let channelHintLogin: String?
    }

    private func computeSearch() -> SearchComputation {
        let rawTrimmed = controller.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitChannelPrefix = rawTrimmed.hasPrefix("#")
        let cleanQuery = explicitChannelPrefix
            ? String(rawTrimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            : rawTrimmed

        let s = settingsStore.settings
        var staticActions: [PaletteAction] = []

        // MARK: 1. Jump & Channels
        for tab in s.tabs {
            let isCurrent = tab.id == engine.activeTab?.id
            let tabChannels = tab.root.allLeaves.map(\.channel)
            staticActions.append(PaletteAction(
                id: "tab:\(tab.id)",
                category: .channels,
                title: "Switch to \(tab.displayTitle)",
                subtitle: isCurrent ? "Current open tab" : "Open tab",
                icon: "macwindow",
                badge: isCurrent ? "Current" : nil,
                primaryKeywords: [tab.displayTitle] + tabChannels,
                keywords: ["tab", "switch", "jump"],
                allowPrimarySubstring: true,
                showWhenEmpty: !isCurrent,
                run: { engine.selectTab(id: tab.id) }
            ))
        }

        for (index, stream) in engine.followedLiveStreams.prefix(25).enumerated() {
            let sub = [
                stream.gameName.isEmpty ? nil : stream.gameName,
                "\(stream.formattedViewers) viewers",
                stream.title.isEmpty ? nil : stream.title
            ].compactMap { $0 }.joined(separator: " · ")
            var kw = ["live", "stream", "followed"]
            if !stream.gameName.isEmpty { kw.append(stream.gameName) }
            staticActions.append(PaletteAction(
                id: "follow:\(stream.login)",
                category: .channels,
                title: "Live: \(stream.displayName)",
                subtitle: sub,
                icon: "dot.radiowaves.left.and.right",
                primaryKeywords: [stream.login, stream.displayName],
                keywords: kw,
                allowPrimarySubstring: true,
                showWhenEmpty: index < 4,
                run: { engine.openChannelInNewTab(stream.login) }
            ))
        }

        staticActions.append(PaletteAction(
            id: "cmd:mentions",
            category: .channels,
            title: "Open Mentions Feed",
            subtitle: "Aggregated @mentions & highlights across all channels",
            icon: "at.badge.plus",
            primaryKeywords: ["mentions"],
            keywords: ["pings", "feed"],
            run: { engine.openChannelInNewTab("/mentions") }
        ))

        // MARK: 2. Current Channel & Splits
        if let focused = engine.focusedLeafID,
           let leaf = engine.activeTab?.root.leaf(withID: focused),
           leaf.kind == .twitch {
            let isNotify = engine.isLiveNotificationEnabled(for: leaf.channel)
            staticActions.append(PaletteAction(
                id: "cmd:toggle-live-notify",
                category: .channelSplit,
                title: isNotify ? "Stop Live Alerts for \(leaf.channel)" : "Notify When \(leaf.channel) Goes Live",
                subtitle: "Send a macOS alert when \(leaf.channel) starts streaming",
                icon: isNotify ? "bell.slash" : "bell.badge.fill",
                badge: isNotify ? "On" : "Off",
                keywords: ["notify", "notification", "alert", leaf.channel],
                run: { engine.toggleLiveNotification(for: leaf.channel) }
            ))

            let isBg = engine.isChannelBackgroundLogged(leaf.channel)
            staticActions.append(PaletteAction(
                id: "cmd:toggle-bg-focused",
                category: .channelSplit,
                title: isBg ? "Stop Background Logging \(leaf.channel)" : "Background Log \(leaf.channel)",
                subtitle: "Save \(leaf.channel) chat logs even when window is hidden",
                icon: "externaldrive.badge.plus",
                badge: isBg ? "On" : "Off",
                keywords: ["background", "bg", "log", "archive", "record", leaf.channel],
                run: { engine.toggleBackgroundLoggedChannel(leaf.channel) }
            ))
        }

        staticActions.append(PaletteAction(
            id: "cmd:bookmark-latest",
            category: .channelSplit,
            title: "Bookmark Latest Message",
            subtitle: "Save the most recent message in focused split",
            icon: "bookmark.circle",
            shortcut: "⌘B",
            keywords: ["bookmark", "save", "moment", "clip"],
            run: { engine.bookmarkLatestMessageInFocusedSplit() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:load-older",
            category: .channelSplit,
            title: "Load Older History in Focused Split",
            subtitle: "Fetch & merge older messages above current chat",
            icon: "arrow.up.to.line.circle",
            shortcut: "⌘⇧L",
            keywords: ["older", "backfill", "scrollback"],
            run: { NotificationCenter.default.post(name: .chatterLoadOlderHistory, object: nil) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:zoom-split",
            category: .channelSplit,
            title: engine.zoomedLeafID != nil ? "Restore Split Layout" : "Zoom Focused Split Fullscreen",
            subtitle: "Temporarily focus one split pane at 100% size",
            icon: "arrow.up.left.and.arrow.down.right",
            shortcut: "⌘⇧↵",
            keywords: ["zoom", "maximize", "expand", "pane"],
            run: { engine.toggleZoomFocusedSplit() }
        ))

        if let active = engine.activeTab {
            staticActions.append(PaletteAction(
                id: "cmd:pin-tab",
                category: .channelSplit,
                title: active.isPinned ? "Unpin Current Tab" : "Pin Current Tab",
                subtitle: "Pin or unpin \"\(active.displayTitle)\" on the left of the tab bar",
                icon: active.isPinned ? "pin.slash" : "pin.fill",
                keywords: ["pin", "unpin"],
                showWhenEmpty: false,
                run: { engine.togglePinTab(id: active.id) }
            ))
            staticActions.append(PaletteAction(
                id: "cmd:dup-tab",
                category: .channelSplit,
                title: "Duplicate Current Tab",
                subtitle: "Clone \"\(active.displayTitle)\" and its split layout",
                icon: "plus.square.on.square",
                keywords: ["duplicate", "clone", "copy"],
                showWhenEmpty: false,
                run: { engine.duplicateTab(id: active.id) }
            ))
        }

        for preset in SplitLayoutPreset.allCases {
            staticActions.append(PaletteAction(
                id: "layout:\(preset.rawValue)",
                category: .channelSplit,
                title: "Layout: \(preset.rawValue)",
                subtitle: preset.subtitle,
                icon: preset.symbolName,
                primaryKeywords: [preset.rawValue],
                keywords: ["layout", "split", "grid", "panes"],
                showWhenEmpty: false,
                run: { engine.applyLayoutPreset(preset) }
            ))
        }

        // MARK: 3. Themes & Appearance
        for theme in ThemeID.allCases {
            let p = theme.palette
            let isActive = s.theme == theme
            staticActions.append(PaletteAction(
                id: "theme:\(theme.rawValue)",
                category: .appearance,
                title: "Theme: \(theme.displayName)",
                subtitle: isActive ? "Active color palette" : "Switch color theme to \(theme.displayName)",
                icon: "paintpalette",
                swatch: (bg: p.chatBackground, accent: p.accent),
                badge: isActive ? "Active" : nil,
                primaryKeywords: [theme.displayName, theme.rawValue],
                keywords: themeKeywords(for: theme),
                run: { settingsStore.settings.theme = theme }
            ))
        }

        for density in ChatDensity.allCases {
            let isActive = s.density == density
            staticActions.append(PaletteAction(
                id: "density:\(density.rawValue)",
                category: .appearance,
                title: "Density: \(density.displayName)",
                subtitle: isActive ? "Active message spacing" : "Set chat row spacing to \(density.displayName)",
                icon: "text.alignleft",
                badge: isActive ? "Active" : nil,
                primaryKeywords: [density.displayName, density.rawValue],
                keywords: densityKeywords(for: density),
                showWhenEmpty: false,
                run: { settingsStore.settings.density = density }
            ))
        }

        for fontStyle in ChatFontStyle.allCases {
            let isActive = s.fontStyle == fontStyle
            staticActions.append(PaletteAction(
                id: "font:\(fontStyle.rawValue)",
                category: .appearance,
                title: "Font: \(fontStyle.displayName)",
                subtitle: isActive ? "Active chat typeface" : "Switch chat font to \(fontStyle.displayName)",
                icon: "textformat",
                badge: isActive ? "Active" : nil,
                primaryKeywords: [fontStyle.displayName, fontStyle.rawValue],
                keywords: ["font", "typeface", "family"],
                showWhenEmpty: false,
                run: { settingsStore.settings.fontStyle = fontStyle }
            ))
        }

        staticActions.append(PaletteAction(
            id: "cmd:font-up",
            category: .appearance,
            title: "Increase Font Size",
            subtitle: "Current size: \(String(format: "%.1f", s.fontSize)) pt",
            icon: "textformat.size.larger",
            shortcut: "⌘+",
            keywords: ["font", "size", "bigger", "larger", "increase"],
            showWhenEmpty: false,
            run: { settingsStore.settings.fontSize = min(20.0, settingsStore.settings.fontSize + 1.0) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:font-down",
            category: .appearance,
            title: "Decrease Font Size",
            subtitle: "Current size: \(String(format: "%.1f", s.fontSize)) pt",
            icon: "textformat.size.smaller",
            shortcut: "⌘-",
            keywords: ["font", "size", "smaller", "shrink", "decrease"],
            showWhenEmpty: false,
            run: { settingsStore.settings.fontSize = max(10.5, settingsStore.settings.fontSize - 1.0) }
        ))
        staticActions.append(PaletteAction(
            id: "cmd:font-reset",
            category: .appearance,
            title: "Reset Font Size",
            subtitle: "Restore default \(String(format: "%.1f", AppSettings.defaultFontSize)) pt size",
            icon: "textformat.size",
            shortcut: "⌘0",
            keywords: ["font", "size", "reset"],
            showWhenEmpty: false,
            run: { settingsStore.settings.fontSize = AppSettings.defaultFontSize }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:alternating-rows",
            category: .appearance,
            title: s.alternatingRowBackgrounds ? "Hide Alternating Row Striping" : "Show Alternating Row Striping",
            subtitle: "Toggle subtle alternating shading on chat rows",
            icon: "line.3.horizontal",
            badge: s.alternatingRowBackgrounds ? "On" : "Off",
            primaryKeywords: ["striping", "zebra", "alternating"],
            keywords: ["rows", "checker", "checkbox", "shading", "bands"],
            run: { settingsStore.settings.alternatingRowBackgrounds.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:timestamps",
            category: .appearance,
            title: s.showTimestamps ? "Hide Timestamps" : "Show Timestamps",
            subtitle: "Show or hide message timestamps in chat",
            icon: "clock",
            badge: s.showTimestamps ? "On" : "Off",
            primaryKeywords: ["timestamps", "time"],
            keywords: ["clock", "ts"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showTimestamps.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:timestamps-seconds",
            category: .appearance,
            title: s.showSecondsInTimestamps ? "Hide Seconds in Timestamps" : "Show Seconds in Timestamps",
            subtitle: "Switch between HH:mm and HH:mm:ss",
            icon: "clock.badge.checkmark",
            badge: s.showSecondsInTimestamps ? "On" : "Off",
            keywords: ["timestamps", "seconds", "clock"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showSecondsInTimestamps.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:clock-24h",
            category: .appearance,
            title: s.use24HourClock ? "Switch to 12-Hour Clock" : "Switch to 24-Hour Clock",
            subtitle: "Change timestamp format between 12h AM/PM and 24h",
            icon: "clock.arrow.2.circlepath",
            badge: s.use24HourClock ? "24h" : "12h",
            keywords: ["clock", "12h", "24h", "timestamps"],
            showWhenEmpty: false,
            run: { settingsStore.settings.use24HourClock.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:badges",
            category: .appearance,
            title: s.showBadges ? "Hide User Badges" : "Show User Badges",
            subtitle: "Broadcaster, Mod, VIP, Sub, and Staff badges",
            icon: "checkmark.seal",
            badge: s.showBadges ? "On" : "Off",
            primaryKeywords: ["badges"],
            keywords: ["mod", "vip", "sub", "verified"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showBadges.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:animate-emotes",
            category: .appearance,
            title: s.animateEmotes ? "Pause Animated Emotes" : "Enable Animated Emotes",
            subtitle: "Animate 7TV, BTTV, FFZ, and Twitch emotes",
            icon: "face.smiling",
            badge: s.animateEmotes ? "On" : "Off",
            primaryKeywords: ["emotes"],
            keywords: ["animate", "gif", "webp", "7tv", "bttv", "ffz"],
            showWhenEmpty: false,
            run: { settingsStore.settings.animateEmotes.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:username-contrast",
            category: .appearance,
            title: s.adjustUsernameContrast ? "Disable Auto Username Contrast" : "Enable Auto Username Contrast",
            subtitle: "Automatically lift or darken hard-to-read username colors",
            icon: "circle.lefthalf.filled",
            badge: s.adjustUsernameContrast ? "On" : "Off",
            primaryKeywords: ["contrast"],
            keywords: ["brightness", "username", "readability", "wcag", "oklch"],
            showWhenEmpty: false,
            run: { settingsStore.settings.adjustUsernameContrast.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:dividers",
            category: .appearance,
            title: s.showMessageDividers ? "Hide Message Dividers" : "Show Message Dividers",
            subtitle: "Subtle hairline borders between chat messages",
            icon: "minus",
            badge: s.showMessageDividers ? "On" : "Off",
            primaryKeywords: ["dividers"],
            keywords: ["lines", "borders", "separators"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showMessageDividers.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:deleted-strike",
            category: .appearance,
            title: s.showDeletedMessagesStrikethrough ? "Hide Strikethrough on Deleted Chats" : "Show Strikethrough on Deleted Chats",
            subtitle: "Visually strike through moderated & timed-out messages",
            icon: "strikethrough",
            badge: s.showDeletedMessagesStrikethrough ? "On" : "Off",
            keywords: ["deleted", "strikethrough", "timeout", "moderation"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showDeletedMessagesStrikethrough.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:stream-info",
            category: .appearance,
            title: s.showStreamInfoSubbar ? "Hide Stream Title & Category Bar" : "Show Stream Title & Category Bar",
            subtitle: "Show live title & game sub-bar under split headers",
            icon: "info.circle",
            badge: s.showStreamInfoSubbar ? "On" : "Off",
            keywords: ["stream", "title", "category", "game", "subbar"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showStreamInfoSubbar.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:hype-pulse",
            category: .appearance,
            title: s.showHypePulse ? "Hide Hype Sparkline & Combos" : "Show Hype Sparkline & Combos",
            subtitle: "Live chat velocity sparkline & emote combo indicators",
            icon: "waveform.path.ecg",
            badge: s.showHypePulse ? "On" : "Off",
            primaryKeywords: ["hype", "sparkline"],
            keywords: ["combo", "pulse", "velocity", "graph"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showHypePulse.toggle() }
        ))

        // MARK: 4. Window & Behavior
        staticActions.append(PaletteAction(
            id: "cmd:zen",
            category: .window,
            title: engine.isZenMode ? "Exit Zen Mode" : "Enter Zen Mode (Frameless)",
            subtitle: "Hide tab bar & chrome for pure distraction-free chat",
            icon: "sparkles.rectangle.stack",
            badge: engine.isZenMode ? "On" : nil,
            shortcut: "⌘⇧Z",
            primaryKeywords: ["zen", "frameless"],
            keywords: ["minimal", "focus", "chrome"],
            run: { engine.toggleZenMode() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:float",
            category: .window,
            title: s.alwaysOnTop ? "Disable Always on Top" : "Float Window Always on Top",
            subtitle: "Keep ChatFrame floating over videos, games, or code",
            icon: "pin.fill",
            badge: s.alwaysOnTop ? "On" : nil,
            shortcut: "⌥⌘F",
            primaryKeywords: ["float", "ontop", "always on top"],
            keywords: ["pin", "overlay"],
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
            id: "cmd:sidebar",
            category: .window,
            title: s.showChannelSidebar ? "Hide Live Channels Sidebar" : "Show Live Channels Sidebar",
            subtitle: "Collapsible channel rail & layout switcher",
            icon: "sidebar.left",
            badge: s.showChannelSidebar ? "On" : nil,
            shortcut: "⌘\\",
            primaryKeywords: ["sidebar"],
            keywords: ["channels", "rail", "panel"],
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
            id: "cmd:hide-background",
            category: .window,
            title: "Hide to Background Logging Mode",
            subtitle: "Hide window to menu bar & keep logging channels at near-zero CPU",
            icon: "menubar.rectangle",
            shortcut: "⌘⇧B",
            primaryKeywords: ["background", "headless"],
            keywords: ["bg", "menu bar", "tray", "monitor"],
            run: { NotificationCenter.default.post(name: .chatterHideToBackgroundMode, object: nil) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:pause-hover",
            category: .window,
            title: s.pauseOnHover ? "Disable Pause on Hover" : "Enable Pause on Hover",
            subtitle: "Chatterino-style auto-pause when hovering over chat",
            icon: "pause.circle",
            badge: s.pauseOnHover ? "On" : "Off",
            primaryKeywords: ["pause"],
            keywords: ["hover", "scroll", "freeze", "chatterino"],
            showWhenEmpty: false,
            run: { settingsStore.settings.pauseOnHover.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:sounds",
            category: .window,
            title: s.playHighlightSounds ? "Mute Highlight Alert Sounds" : "Enable Highlight Alert Sounds",
            subtitle: "Play subtle sound on @mentions & keyword highlights",
            icon: s.playHighlightSounds ? "speaker.slash" : "speaker.wave.2",
            badge: s.playHighlightSounds ? "On" : "Off",
            primaryKeywords: ["sounds", "mute"],
            keywords: ["audio", "ping", "alert"],
            showWhenEmpty: false,
            run: { settingsStore.settings.playHighlightSounds.toggle() }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:hud",
            category: .window,
            title: s.showPerformanceHUD ? "Hide Performance HUD" : "Show Performance HUD",
            subtitle: "Live FPS, msg/s, cache hit rate & memory telemetry",
            icon: "gauge.with.dots.needle.67percent",
            badge: s.showPerformanceHUD ? "On" : nil,
            shortcut: "⌥⌘P",
            primaryKeywords: ["hud", "fps"],
            keywords: ["performance", "telemetry", "debug", "memory", "stats"],
            showWhenEmpty: false,
            run: { settingsStore.settings.showPerformanceHUD.toggle() }
        ))

        for level in [1.0, 0.90, 0.80] {
            let pct = Int(round(level * 100))
            let isCurrent = abs(s.windowOpacity - level) < 0.03
            staticActions.append(PaletteAction(
                id: "opacity:\(pct)",
                category: .window,
                title: "Window Opacity: \(pct)%",
                subtitle: isCurrent ? "Current window opacity" : "Set window transparency to \(pct)%",
                icon: "square.on.square.dashed",
                badge: isCurrent ? "Active" : nil,
                primaryKeywords: ["opacity"],
                keywords: ["transparency", "transparent", "alpha", "\(pct)"],
                showWhenEmpty: false,
                run: { settingsStore.settings.windowOpacity = level }
            ))
        }

        // MARK: 5. History, Bookmarks & Settings
        staticActions.append(PaletteAction(
            id: "cmd:bookmarks",
            category: .historySettings,
            title: "Saved Bookmarks & Moments (\(bookmarkStore.bookmarks.count))",
            subtitle: "Browse bookmarked chat messages & stream moments",
            icon: "bookmark.fill",
            primaryKeywords: ["bookmarks", "bookmark"],
            keywords: ["saved", "moments", "stars", "favorites"],
            run: { NotificationCenter.default.post(name: .chatterOpenBookmarks, object: nil) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:history-browser",
            category: .historySettings,
            title: "Chat History & Log Merger",
            subtitle: "Search saved logs, merge channels, import/export Chatterino logs",
            icon: "clock.arrow.circlepath",
            shortcut: "⌘⇧H",
            primaryKeywords: ["history", "logs"],
            keywords: ["archive", "export", "import", "chatterino", "deleted"],
            run: { NotificationCenter.default.post(name: .chatterOpenHistoryBrowser, object: nil) }
        ))

        let isAnon = settingsStore.activeAccount.isAnonymous
        staticActions.append(PaletteAction(
            id: "cmd:settings-accounts",
            category: .historySettings,
            title: isAnon ? "Sign in with Twitch" : "Twitch Accounts & Auth",
            subtitle: isAnon ? "Open Settings → Accounts to connect your Twitch account" : "Manage signed-in Twitch accounts & token refresh",
            icon: "person.crop.circle",
            primaryKeywords: ["login", "signin", "account", "accounts"],
            keywords: ["twitch", "auth", "oauth", "sign in"],
            run: { onOpenSettings(.accounts) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:settings-highlights",
            category: .historySettings,
            title: "Highlights & Filters Settings",
            subtitle: "Keyword highlights, ignored users, and blocked words",
            icon: "sparkles",
            primaryKeywords: ["highlights", "filters"],
            keywords: ["ignore", "block", "keywords", "regex"],
            showWhenEmpty: false,
            run: { onOpenSettings(.highlights) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:settings-history",
            category: .historySettings,
            title: "History & Background Logging Settings",
            subtitle: "Configure local NDJSON archives, retention, and background channels",
            icon: "tray.and.arrow.down",
            keywords: ["retention", "ndjson", "archive"],
            showWhenEmpty: false,
            run: { onOpenSettings(.history) }
        ))

        staticActions.append(PaletteAction(
            id: "cmd:settings",
            category: .historySettings,
            title: "Open Settings",
            subtitle: "Appearance, behavior, history, accounts, highlights",
            icon: "gearshape",
            shortcut: "⌘,",
            primaryKeywords: ["settings", "preferences"],
            keywords: ["config"],
            run: { onOpenSettings(.appearance) }
        ))

        if cleanQuery.isEmpty {
            return SearchComputation(
                items: staticActions.filter(\.showWhenEmpty),
                isBrowsing: true,
                channelHintLogin: nil
            )
        }

        // Helper for single-channel join/split actions
        func makeSingleChannelActions(for login: String, full: Bool) -> [PaletteAction] {
            let primary = PaletteAction(
                id: "join:\(login)",
                category: .channels,
                title: "Open \(login) in New Tab",
                subtitle: "Join live Twitch IRC channel",
                icon: "plus.bubble.fill",
                shortcut: "↵",
                run: { engine.openChannelInNewTab(login) }
            )
            guard full else { return [primary] }
            return [
                primary,
                PaletteAction(
                    id: "split-h:\(login)",
                    category: .channels,
                    title: "Split Right with \(login)",
                    subtitle: "Add side-by-side split in current tab",
                    icon: "rectangle.split.2x1",
                    run: { engine.splitFocusedPane(axis: .horizontal, channel: login) }
                ),
                PaletteAction(
                    id: "split-v:\(login)",
                    category: .channels,
                    title: "Split Down with \(login)",
                    subtitle: "Add stacked split in current tab",
                    icon: "rectangle.split.1x2",
                    run: { engine.splitFocusedPane(axis: .vertical, channel: login) }
                )
            ]
        }

        // Explicit `#channel` query: prioritize direct Twitch channel open/split
        if explicitChannelPrefix {
            let multiSeparators = CharacterSet(charactersIn: " \t,;")
            if cleanQuery.rangeOfCharacter(from: multiSeparators) != nil {
                let rawParts = TwitchChannel.parseChannelList(cleanQuery)
                let allValidLogins = rawParts.count >= 2 && rawParts.allSatisfy { TwitchChannel.validChannelOrMentions($0) != nil }
                if allValidLogins {
                    let layoutDesc = SplitNode.autoLayoutDescription(for: rawParts.count)
                    return SearchComputation(
                        items: [
                            PaletteAction(
                                id: "join-multi:\(rawParts.joined(separator: ","))",
                                category: .channels,
                                title: "Open \(rawParts.count) Channels (\(layoutDesc))",
                                subtitle: rawParts.joined(separator: " · "),
                                icon: "rectangle.grid.2x2.fill",
                                shortcut: "↵",
                                run: { engine.openChannelsSmart(rawParts) }
                            )
                        ],
                        isBrowsing: false,
                        channelHintLogin: nil
                    )
                }
            }
            if let lower = TwitchChannel.validLogin(cleanQuery) {
                return SearchComputation(
                    items: makeSingleChannelActions(for: lower, full: true),
                    isBrowsing: false,
                    channelHintLogin: nil
                )
            }
        }

        // Strict high-precision scoring across all commands, themes, tabs, and followed live streams
        let scoredStatic: [(index: Int, action: PaletteAction, score: Int)] = staticActions.enumerated().compactMap { idx, action in
            guard let s = CommandPaletteMatcher.score(
                query: cleanQuery,
                title: action.title,
                subtitle: action.subtitle,
                primaryKeywords: action.primaryKeywords,
                keywords: action.keywords,
                allowPrimarySubstring: action.allowPrimarySubstring
            ) else {
                return nil
            }
            return (idx, action, s)
        }

        let sortedScored = scoredStatic.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.index < rhs.index
        }
        let matchedStatic = sortedScored.map(\.action)
        let topScore = sortedScored.first?.score ?? 0

        // Multi-channel join (e.g. "caedrel lirik shroud") — ONLY when no command matched,
        // so queries like "sand theme" or "bigger font" never offer fake channel joins.
        let multiSeparators = CharacterSet(charactersIn: " \t,;")
        if matchedStatic.isEmpty, cleanQuery.rangeOfCharacter(from: multiSeparators) != nil {
            let rawParts = TwitchChannel.parseChannelList(cleanQuery)
            let allValidLogins = rawParts.count >= 2 && rawParts.allSatisfy { TwitchChannel.validChannelOrMentions($0) != nil }
            if allValidLogins {
                let layoutDesc = SplitNode.autoLayoutDescription(for: rawParts.count)
                return SearchComputation(
                    items: [
                        PaletteAction(
                            id: "join-multi:\(rawParts.joined(separator: ","))",
                            category: .channels,
                            title: "Open \(rawParts.count) Channels (\(layoutDesc))",
                            subtitle: rawParts.joined(separator: " · "),
                            icon: "rectangle.grid.2x2.fill",
                            shortcut: "↵",
                            run: { engine.openChannelsSmart(rawParts) }
                        )
                    ],
                    isBrowsing: false,
                    channelHintLogin: nil
                )
            }
        }

        // Single-channel join/split actions:
        // - If no command matched, show full Open / Split Right / Split Down actions immediately.
        // - If a strong command matched (e.g. "sand", "dark", "compact", "theme", "striping"),
        //   keep results focused strictly on the matching commands and show a subtle `#login` footer hint.
        // - If only a lower-confidence match hit, include 1 compact Open Channel fallback at the bottom.
        if let lower = TwitchChannel.validLogin(cleanQuery) {
            if matchedStatic.isEmpty {
                return SearchComputation(
                    items: makeSingleChannelActions(for: lower, full: true),
                    isBrowsing: false,
                    channelHintLogin: nil
                )
            } else if topScore >= 145 {
                return SearchComputation(
                    items: matchedStatic,
                    isBrowsing: false,
                    channelHintLogin: lower
                )
            } else {
                return SearchComputation(
                    items: matchedStatic + makeSingleChannelActions(for: lower, full: false),
                    isBrowsing: false,
                    channelHintLogin: nil
                )
            }
        }

        return SearchComputation(
            items: matchedStatic,
            isBrowsing: false,
            channelHintLogin: nil
        )
    }

    public var body: some View {
        let search = computeSearch()
        let currentActions = search.items
        let isBrowsing = search.isBrowsing
        let safeSelectedIndex = currentActions.isEmpty ? 0 : min(controller.selectedIndex, currentActions.count - 1)

        // Keep controller's live snapshot in sync for hardware keyboard navigation (no @Published mutation).
        let _ = controller.sync(items: currentActions, onDismiss: onDismiss)

        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 0) {
                Spacer(minLength: 24)
                    .frame(maxHeight: 68)

                VStack(spacing: 0) {
                    // Search bar header
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color(rgb: palette.accent))

                        TextField(
                            "",
                            text: $controller.query,
                            prompt: Text("Jump to channel, theme (e.g. sand), density, or setting…")
                                .foregroundColor(Color(rgb: palette.timestampText))
                        )
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                        .focused($isSearchFocused)
                        .onSubmit {
                            controller.executeSelected()
                        }
                        .frame(height: 22)

                        if !controller.query.isEmpty {
                            Button {
                                controller.query = ""
                                isSearchFocused = true
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                            }
                            .buttonStyle(.plain)
                            .help("Clear search")
                            .arrowCursor()
                        }

                        Button(action: onDismiss) {
                            Text("ESC")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                        .arrowCursor()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        isSearchFocused = true
                    }

                    Divider().overlay(Color(rgb: palette.border))

                    // Results list
                    ScrollViewReader { proxy in
                        if currentActions.isEmpty {
                            VStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                                Text("No matching commands or channels")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                                Text("Try a theme name (sand, ocean, forest), a setting, or #channel")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(Array(currentActions.enumerated()), id: \.element.id) { idx, item in
                                        if isBrowsing && (idx == 0 || currentActions[idx - 1].category != item.category) {
                                            Text(item.category.title.uppercased())
                                                .font(.system(size: 10, weight: .semibold))
                                                .tracking(0.6)
                                                .foregroundStyle(Color(rgb: palette.timestampText))
                                                .padding(.horizontal, 12)
                                                .padding(.top, idx == 0 ? 4 : 10)
                                                .padding(.bottom, 3)
                                        }

                                        actionRow(item: item, idx: idx, isSelected: idx == safeSelectedIndex)
                                            .id(item.id)
                                    }
                                }
                                .padding(8)
                            }
                            .frame(maxHeight: 380)
                            .onChange(of: controller.scrollRequestToken) { _, _ in
                                let items = controller.items
                                guard !items.isEmpty else { return }
                                let clamped = min(max(0, controller.selectedIndex), items.count - 1)
                                proxy.scrollTo(items[clamped].id)
                            }
                            .onChange(of: controller.query) { _, _ in
                                if let firstID = currentActions.first?.id {
                                    proxy.scrollTo(firstID, anchor: .top)
                                }
                            }
                        }
                    }

                    Divider().overlay(Color(rgb: palette.border))

                    // Compact keyboard hint & live count footer
                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            footerHint("↑↓", "Navigate")
                            footerHint("↵", "Run")
                            footerHint("Esc", "Close")
                        }

                        Spacer(minLength: 8)

                        if let login = search.channelHintLogin {
                            Text("Type #\(login) to open channel")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                        } else if !isBrowsing {
                            Text(currentActions.count == 1 ? "1 match" : "\(currentActions.count) matches")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                        } else {
                            Text("Type a channel, theme, or setting")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(rgb: palette.windowBackground).opacity(0.55))
                }
                .frame(width: 560)
                .background(Color(rgb: palette.surfaceBackground), in: RoundedRectangle(cornerRadius: 14))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(rgb: palette.border), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.45), radius: 28, y: 12)

                Spacer(minLength: 16)
            }
        }
        .onChange(of: controller.query) { _, _ in
            controller.selectedIndex = 0
        }
        .onAppear {
            controller.selectedIndex = 0
            controller.installMonitors()
            // Relinquish any underlying AppKit NSTextView focus (e.g. chat composer) so SwiftUI TextField grabs focus immediately.
            NSApp.keyWindow?.makeFirstResponder(nil)
            isSearchFocused = true
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onDisappear {
            controller.removeMonitors()
        }
        .onExitCommand(perform: onDismiss)
    }

    private func footerHint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(rgb: palette.secondaryText))
                .padding(.horizontal, 4.5)
                .padding(.vertical, 1.5)
                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 3.5))
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(Color(rgb: palette.timestampText))
        }
    }

    @ViewBuilder
    private func actionRow(item: PaletteAction, idx: Int, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            if let swatch = item.swatch {
                ZStack {
                    Circle()
                        .fill(Color(rgb: swatch.bg))
                        .frame(width: 18, height: 18)
                    Circle()
                        .fill(Color(rgb: swatch.accent))
                        .frame(width: 8, height: 8)
                }
                .overlay(
                    Circle()
                        .stroke(isSelected ? Color.white.opacity(0.85) : Color(rgb: palette.border), lineWidth: 1)
                )
                .frame(width: 22)
            } else {
                Image(systemName: item.icon)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.white : Color(rgb: palette.accent))
                    .frame(width: 22)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Color.white : Color(rgb: palette.primaryText))
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.84) : Color(rgb: palette.secondaryText))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let badge = item.badge {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : Color(rgb: palette.secondaryText))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.white.opacity(0.22) : Color(rgb: palette.elevatedSurface),
                        in: Capsule()
                    )
            }

            if let sc = item.shortcut {
                Text(sc)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isSelected ? Color.white.opacity(0.92) : Color(rgb: palette.timestampText))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color(rgb: palette.accent) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            item.run()
            onDismiss()
        }
        .onHover { hovering in
            if hovering && !controller.isKeyboardNavigating {
                controller.selectedIndex = idx
            }
        }
        .arrowCursor()
    }
}

/// Manages Command Palette query, selection, and scoped AppKit hardware keyboard/mouse monitors
/// so ↑/↓/PageUp/PageDown/Enter/Esc work 100% reliably regardless of field-editor state and never
/// fight mouse hover while scrolling.
@MainActor
private final class CommandPaletteController: ObservableObject {
    @Published var query: String = ""
    @Published var selectedIndex: Int = 0
    @Published var scrollRequestToken: Int = 0
    @Published var isKeyboardNavigating: Bool = false

    // Plain (non-@Published) live snapshot synced from view body for event handlers.
    var items: [CommandPaletteView.PaletteAction] = []
    private var onDismiss: (() -> Void)?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var keyboardNavMouseOrigin: NSPoint?

    func sync(items: [CommandPaletteView.PaletteAction], onDismiss: @escaping () -> Void) {
        self.items = items
        self.onDismiss = onDismiss
    }

    func installMonitors() {
        guard keyMonitor == nil else { return }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if let keyWin = NSApp.keyWindow, keyWin.isSheet || keyWin.attachedSheet != nil {
                return event
            }
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.hasMarkedText() {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            switch event.keyCode {
            case 53: // Escape
                self.onDismiss?()
                return nil

            case 36, 76: // Return / Numpad Enter
                if mods.isEmpty {
                    self.executeSelected()
                    return nil
                }

            case 126: // Up Arrow
                if mods.isEmpty {
                    self.moveSelection(by: -1, wrap: true)
                    return nil
                }

            case 125: // Down Arrow
                if mods.isEmpty {
                    self.moveSelection(by: 1, wrap: true)
                    return nil
                }

            case 116: // Page Up
                if mods.isEmpty {
                    self.moveSelection(by: -6, wrap: false)
                    return nil
                }

            case 121: // Page Down
                if mods.isEmpty {
                    self.moveSelection(by: 6, wrap: false)
                    return nil
                }

            case 35 where mods == [.control]: // Ctrl+P (previous)
                self.moveSelection(by: -1, wrap: true)
                return nil

            case 45 where mods == [.control]: // Ctrl+N (next)
                self.moveSelection(by: 1, wrap: true)
                return nil

            default:
                break
            }
            return event
        }

        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            guard let self else { return event }
            if self.isKeyboardNavigating {
                let current = NSEvent.mouseLocation
                if let origin = self.keyboardNavMouseOrigin {
                    let dx = current.x - origin.x
                    let dy = current.y - origin.y
                    if (dx * dx + dy * dy) > 9.0 { // > 3pt deliberate mouse movement
                        self.isKeyboardNavigating = false
                        self.keyboardNavMouseOrigin = nil
                    }
                } else {
                    self.isKeyboardNavigating = false
                }
            }
            return event
        }
    }

    func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
        }
    }

    func moveSelection(by delta: Int, wrap: Bool) {
        let count = items.count
        guard count > 0 else { return }

        isKeyboardNavigating = true
        keyboardNavMouseOrigin = NSEvent.mouseLocation

        let clampedCurrent = min(max(0, selectedIndex), count - 1)
        let next: Int
        if wrap {
            next = (clampedCurrent + delta % count + count) % count
        } else {
            next = min(max(0, clampedCurrent + delta), count - 1)
        }

        selectedIndex = next
        scrollRequestToken &+= 1
    }

    func executeSelected() {
        guard !items.isEmpty else { return }
        let idx = min(max(0, selectedIndex), items.count - 1)
        let action = items[idx]
        action.run()
        onDismiss?()
    }
}
