import SwiftUI
import AppKit
import UserNotifications
import ChatterCore

@main
struct ChatterApp: App {
    @NSApplicationDelegateAdaptor(ChatterAppDelegate.self) private var appDelegate
    @StateObject private var settingsStore: SettingsStore
    @StateObject private var engine: ChatEngine
    private let backgroundController = BackgroundModeController()

    init() {
        // Set macOS AppKit tooltip delay to 1ms (0 is ignored by AppKit and falls back to 1000ms)
        // BEFORE NSToolTipManager initializes so every button/tab/header tooltip is instantaneous!
        UserDefaults.standard.set(1, forKey: "NSInitialToolTipDelay")
        let store = SettingsStore()
        _settingsStore = StateObject(wrappedValue: store)
        _engine = StateObject(wrappedValue: ChatEngine(settingsStore: store))
    }

    var body: some Scene {
        Window("ChatFrame", id: "main") {
            MainWindowView(engine: engine, settingsStore: settingsStore)
                .frame(minWidth: 740, minHeight: 480)
                .onAppear {
                    engine.start()
                    backgroundController.attach(engine: engine, settingsStore: settingsStore)
                    appDelegate.backgroundController = backgroundController
                    appDelegate.engine = engine
                    TabShortcutMonitor.shared.attach(engine: engine)
                    LiveNotificationCenterBridge.shared.attach(
                        engine: engine,
                        settingsStore: settingsStore,
                        backgroundController: backgroundController
                    )
                    configureMainWindowChrome()
                }
                .onReceive(NotificationCenter.default.publisher(for: .chatterHideToBackgroundMode)) { _ in
                    backgroundController.hideToBackgroundMode()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About ChatFrame") {
                    showAboutPanel()
                }
            }

            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    NotificationCenter.default.post(name: .chatterOpenSettings, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .help) {
                Button("ChatFrame Website & Downloads") {
                    if let url = URL(string: "https://rituraj.xyz/chat") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("GitHub Repository") {
                    if let url = URL(string: "https://github.com/rituraj22/ChatFrame") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Privacy & Data Disclosure") {
                    if let url = URL(string: "https://rituraj.xyz/chat#privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Divider()
                Button("Report an Issue…") {
                    if let url = URL(string: "https://github.com/rituraj22/ChatFrame/issues") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("New Channel Tab…") {
                    NotificationCenter.default.post(name: .chatterNewTab, object: nil)
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Add Column · Equal Width…") {
                    NotificationCenter.default.post(name: .chatterSplitHorizontal, object: nil)
                }
                .keyboardShortcut("d", modifiers: .command)

                Button("Add Row · Equal Height…") {
                    NotificationCenter.default.post(name: .chatterSplitVertical, object: nil)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("Zoom / Restore Focused Split") {
                    engine.toggleZoomFocusedSplit()
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])

                Button("Rotate Split Axis") {
                    engine.rotateFocusedSplitAxis()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])

                Button("Swap Split Panes") {
                    engine.swapFocusedSplit()
                }
                .keyboardShortcut("s", modifiers: [.command, .option])

                Divider()

                Button("Close Split / Tab") {
                    NotificationCenter.default.post(name: .chatterCloseCurrentSplitOrTab, object: nil)
                }
                .keyboardShortcut("w", modifiers: .command)

                Button("Hide to Background Logger") {
                    backgroundController.hideToBackgroundMode()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            }

            CommandMenu("Navigate") {
                Button("Quick Switcher & Commands") {
                    NotificationCenter.default.post(name: .chatterToggleCommandPalette, object: nil)
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("Filter / Search Chat") {
                    NotificationCenter.default.post(name: .chatterToggleFilterInFocusedSplit, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Chat History & Log Merger…") {
                    NotificationCenter.default.post(name: .chatterOpenHistoryBrowser, object: nil)
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                Button("Load Older History") {
                    NotificationCenter.default.post(name: .chatterLoadOlderHistory, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Bookmark Latest Message") {
                    engine.bookmarkLatestMessageInFocusedSplit()
                }
                .keyboardShortcut("b", modifiers: .command)

                Button("Saved Bookmarks…") {
                    NotificationCenter.default.post(name: .chatterOpenBookmarks, object: nil)
                }

                Button("Toggle Emote Picker") {
                    NotificationCenter.default.post(name: .chatterToggleEmotePickerInFocusedSplit, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)

                Button("Focus Next Split") {
                    focusAdjacentSplit(direction: 1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])

                Button("Focus Previous Split") {
                    focusAdjacentSplit(direction: -1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])

                Divider()

                Button("Next Tab") {
                    engine.selectAdjacentTab(direction: 1)
                }
                .keyboardShortcut(.tab, modifiers: .control)

                Button("Previous Tab") {
                    engine.selectAdjacentTab(direction: -1)
                }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])

                Button("Move Tab Left") {
                    engine.moveActiveTab(direction: -1)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.control, .shift])

                Button("Move Tab Right") {
                    engine.moveActiveTab(direction: 1)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.control, .shift])

                Divider()

                ForEach(0..<9, id: \.self) { index in
                    Button("Tab \(index + 1)") {
                        if index < settingsStore.settings.tabs.count {
                            engine.selectTab(id: settingsStore.settings.tabs[index].id)
                        }
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                }
            }

            CommandMenu("View") {
                Button("Increase Font Size") {
                    settingsStore.settings.fontSize = min(20.0, settingsStore.settings.fontSize + 1.0)
                }
                .keyboardShortcut("=", modifiers: .command)

                Button("Decrease Font Size") {
                    settingsStore.settings.fontSize = max(10.5, settingsStore.settings.fontSize - 1.0)
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Reset Font Size") {
                    settingsStore.settings.fontSize = AppSettings.defaultFontSize
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Toggle("Live Channels Sidebar", isOn: $settingsStore.settings.showChannelSidebar)
                    .keyboardShortcut("\\", modifiers: .command)
                Button(engine.isZenMode ? "Exit Zen Mode" : "Zen Mode") {
                    engine.toggleZenMode()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                Toggle("Float Window Always on Top", isOn: $settingsStore.settings.alwaysOnTop)
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Toggle("Live Stream Title Sub-Bar", isOn: $settingsStore.settings.showStreamInfoSubbar)
                Toggle("Hype Sparkline & Emote Combos", isOn: $settingsStore.settings.showHypePulse)
                Toggle("Pause on Hover", isOn: $settingsStore.settings.pauseOnHover)
                Toggle("Performance HUD", isOn: $settingsStore.settings.showPerformanceHUD)
                    .keyboardShortcut("p", modifiers: [.command, .option])

                Divider()

                Menu("Theme") {
                    ForEach(ThemeID.allCases) { theme in
                        Button(theme.displayName) {
                            settingsStore.settings.theme = theme
                        }
                    }
                }
            }
        }
    }

    private func focusAdjacentSplit(direction: Int) {
        guard let tab = engine.activeTab else { return }
        let leaves = tab.root.allLeaves
        guard leaves.count > 1 else { return }
        let currentIdx = leaves.firstIndex(where: { $0.id == engine.focusedLeafID }) ?? 0
        let nextIdx = (currentIdx + direction + leaves.count) % leaves.count
        let target = leaves[nextIdx]
        engine.focusLeaf(target.id, channel: target.channel, focusComposer: true)
    }

    private func showAboutPanel() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.1.2"
        let build = info?["CFBundleVersion"] as? String ?? "4"

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 4

        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11.5),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]
        let credits = NSMutableAttributedString(
            string: "Native macOS Twitch chat client built in Swift & AppKit.\n",
            attributes: baseAttrs
        )

        func appendLink(_ title: String, url: String) {
            credits.append(NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
                .link: url,
                .paragraphStyle: paragraph
            ]))
        }

        appendLink("Website", url: "https://rituraj.xyz/chat")
        credits.append(NSAttributedString(string: "  ·  ", attributes: baseAttrs))
        appendLink("GitHub", url: "https://github.com/rituraj22/ChatFrame")
        credits.append(NSAttributedString(string: "  ·  ", attributes: baseAttrs))
        appendLink("Privacy", url: "https://rituraj.xyz/chat#privacy")
        credits.append(NSAttributedString(string: "  ·  ", attributes: baseAttrs))
        appendLink("Issues", url: "https://github.com/rituraj22/ChatFrame/issues")

        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "ChatFrame",
            .applicationVersion: version,
            .version: build,
            .credits: credits,
            NSApplication.AboutPanelOptionKey(rawValue: "Copyright"): "Copyright © 2026 Rituraj. MIT License."
        ])
    }

    private func configureMainWindowChrome() {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain && !window.isSheet {
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.styleMask.insert(.fullSizeContentView)
                window.isMovableByWindowBackground = false
                window.isMovable = true
                window.collectionBehavior.remove([.canJoinAllSpaces, .moveToActiveSpace])
                window.tabbingMode = .disallowed
                window.toolbar = nil
                TrafficLightAligner.shared.attach(to: window, titlebarHeight: 40)
                backgroundController.registerMainWindow(window)
            }
        }
    }
}

/// Intercepts Ctrl+Tab / Ctrl+Shift+Tab (tab switching) and Ctrl+Shift+Left/Right (tab reordering)
/// at the AppKit event level so they work reliably even when an NSTextField / chat composer has focus.
@MainActor
private final class TabShortcutMonitor {
    static let shared = TabShortcutMonitor()
    private var monitor: Any?
    private weak var engine: ChatEngine?

    private init() {}

    func attach(engine: ChatEngine) {
        self.engine = engine
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Do not hijack tab shortcuts while a modal sheet is presented.
            if let keyWin = NSApp.keyWindow, keyWin.isSheet || keyWin.attachedSheet != nil {
                return event
            }
            let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
            // Hardware keyCode 48 == Tab (handles both regular Tab and Shift+Tab / backtab character 0x19)
            if event.keyCode == 48 {
                if mods == [.control] {
                    self?.engine?.selectAdjacentTab(direction: 1)
                    return nil
                } else if mods == [.control, .shift] {
                    self?.engine?.selectAdjacentTab(direction: -1)
                    return nil
                }
            }
            // Hardware keyCode 123 == Left Arrow, 124 == Right Arrow (Ctrl+Shift+Left/Right reorders active tab)
            if mods == [.control, .shift] {
                if event.keyCode == 123 {
                    self?.engine?.moveActiveTab(direction: -1)
                    return nil
                } else if event.keyCode == 124 {
                    self?.engine?.moveActiveTab(direction: 1)
                    return nil
                }
            }
            return event
        }
    }
}

/// Keeps macOS traffic lights vertically centered inside ChatFrame's 40pt custom titlebar
/// with balanced corner inset (x = 14, 34, 54) across resizes, focus changes, and fullscreen exits.
@MainActor
private final class TrafficLightAligner {
    static let shared = TrafficLightAligner()

    private var observersByWindow: [Int: [NSObjectProtocol]] = [:]
    private var targetHeight: CGFloat = 40

    private init() {}

    func attach(to window: NSWindow, titlebarHeight: CGFloat) {
        self.targetHeight = titlebarHeight
        alignButtons(in: window)

        let winNum = window.windowNumber
        guard observersByWindow[winNum] == nil else { return }

        let nc = NotificationCenter.default
        let events: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didExitFullScreenNotification
        ]
        var tokens: [NSObjectProtocol] = []
        for name in events {
            tokens.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    self.alignButtons(in: window)
                }
            })
        }
        tokens.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let existing = self.observersByWindow.removeValue(forKey: winNum) else { return }
                for token in existing {
                    NotificationCenter.default.removeObserver(token)
                }
            }
        })
        observersByWindow[winNum] = tokens
    }

    func alignButtons(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let buttons = types.compactMap { window.standardWindowButton($0) }
        guard buttons.count == 3, let superview = buttons[0].superview else { return }

        let superHeight = superview.bounds.height
        guard superHeight > 0 else { return }

        let buttonH = buttons[0].frame.height
        let centerFromTop = targetHeight * 0.5
        let originY: CGFloat = superview.isFlipped
            ? round(centerFromTop - buttonH * 0.5)
            : round(superHeight - centerFromTop - buttonH * 0.5)

        let startX: CGFloat = 14
        let stepX: CGFloat = 20
        for (idx, btn) in buttons.enumerated() {
            var f = btn.frame
            f.origin.x = startX + CGFloat(idx) * stepX
            f.origin.y = originY
            if btn.frame != f {
                btn.frame = f
            }
        }

        // Prevent NSTitlebarContainerView (top ~28-32pt) from registering a WindowServer drag region
        // over our custom titlebar while keeping window.isMovable = true for Spaces & Mission Control.
        // All clicks/drags pass through (hitTest -> nil) to traffic lights, tabs, or WindowDragArea.
        let dragHost = superview.superview ?? superview
        let shieldFrame = dragHost.bounds
        if let existing = dragHost.subviews.first(where: { $0 is TitlebarDragShieldView }) {
            if existing.frame != shieldFrame {
                existing.frame = shieldFrame
            }
        } else {
            let shield = TitlebarDragShieldView(frame: shieldFrame)
            shield.autoresizingMask = [.width, .height]
            dragHost.addSubview(shield)
        }
    }
}

/// Transparent pass-through view placed inside `NSTitlebarContainerView` over the titlebar
/// so AppKit / WindowServer does not hijack tab drags as window moves when `window.isMovable == true`.
private final class TitlebarDragShieldView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class ChatterAppDelegate: NSObject, NSApplicationDelegate {
    weak var backgroundController: BackgroundModeController?
    weak var engine: ChatEngine?
    private var wakeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.engine?.handleSystemWake()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(backgroundController?.shouldKeepRunningInBackground ?? false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            if self.engine?.isHeadlessBackgroundMode == true {
                self.backgroundController?.restoreFromBackgroundMode()
            } else if let win = self.backgroundController?.registeredMainWindow
                ?? NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
            }
        }
        // Always return false so AppKit / SwiftUI never spawns a duplicate window on Dock click or reopen.
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            wakeObserver = nil
        }
        // Run MainActor teardown synchronously before waiting on background history flush.
        MainActor.assumeIsolated {
            self.backgroundController?.prepareForTermination()
            self.engine?.settingsStore.saveImmediately()
            self.engine?.stop()
        }
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            await ChatHistoryStore.shared.flushNow()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
    }
}

/// Bridges `ChatEngine.onChannelWentLive` to native macOS UserNotifications + subtle sound,
/// safely guarded when running outside a `.app` bundle (e.g. `swift test`).
@MainActor
private final class LiveNotificationCenterBridge: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LiveNotificationCenterBridge()
    private var isAttached = false
    private weak var engine: ChatEngine?
    private weak var settingsStore: SettingsStore?
    private weak var backgroundController: BackgroundModeController?

    private var canUseUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func attach(engine: ChatEngine, settingsStore: SettingsStore, backgroundController: BackgroundModeController) {
        self.engine = engine
        self.settingsStore = settingsStore
        self.backgroundController = backgroundController
        guard !isAttached else { return }
        isAttached = true

        if canUseUserNotifications {
            UNUserNotificationCenter.current().delegate = self
            if !settingsStore.settings.liveNotificationChannels.isEmpty {
                requestPermissionIfNeeded()
            }
        }

        engine.onRequestLiveNotificationPermission = { [weak self] in
            self?.requestPermissionIfNeeded()
        }

        engine.onChannelWentLive = { [weak self, weak settingsStore] channel, info in
            let playSound = settingsStore?.settings.playHighlightSounds ?? true
            if self?.canUseUserNotifications == true {
                self?.postLiveNotification(channel: channel, info: info, withSound: playSound)
            } else if playSound {
                NSSound(named: "Glass")?.play()
            }
        }
    }

    func requestPermissionIfNeeded() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func postLiveNotification(channel: String, info: StreamInfo, withSound: Bool) {
        guard canUseUserNotifications else { return }
        let displayName = info.displayName.isEmpty ? channel : info.displayName
        let content = UNMutableNotificationContent()
        content.title = "\(displayName) is now live!"
        if !info.category.isEmpty {
            content.subtitle = info.category
        }
        content.body = info.title.isEmpty ? "Click to watch or join chat in ChatFrame." : info.title
        content.sound = withSound ? .default : nil
        content.userInfo = ["channel": channel]

        let req = UNNotificationRequest(
            identifier: "live-\(channel)-\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let hasSound = notification.request.content.sound != nil
        completionHandler(hasSound ? [.banner, .sound] : [.banner])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let channel = response.notification.request.content.userInfo["channel"] as? String
        Task { @MainActor in
            if let bg = self.backgroundController, self.engine?.isHeadlessBackgroundMode == true {
                bg.restoreFromBackgroundMode(openChannel: channel)
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            if let win = self.backgroundController?.registeredMainWindow
                ?? NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) {
                if win.isMiniaturized {
                    win.deminiaturize(nil)
                }
                win.makeKeyAndOrderFront(nil)
            }
            if let channel, let engine = self.engine, let settingsStore = self.settingsStore {
                if let existingTab = settingsStore.settings.tabs.first(where: {
                    $0.root.allLeaves.contains(where: { $0.channel == channel })
                }) {
                    engine.selectTab(id: existingTab.id)
                } else {
                    engine.openChannelInNewTab(channel)
                }
            }
        }
        completionHandler()
    }
}
