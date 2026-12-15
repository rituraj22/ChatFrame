import AppKit
import Combine
import ChatterCore

/// Manages ChatFrame's macOS Menu Bar status item and zero-render headless background logging lifecycle.
/// When Background Mode is enabled, closing the window (or pressing ⌘⇧B) hides the window, halts all
/// rendering/animation timers, and keeps only configured background channels logging directly to disk.
@MainActor
public final class BackgroundModeController: NSObject, NSMenuDelegate, NSWindowDelegate {
    private weak var engine: ChatEngine?
    private weak var settingsStore: SettingsStore?
    private weak var mainWindow: NSWindow?
    private weak var forwardedWindowDelegate: NSWindowDelegate?

    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    private var isQuitting = false

    public func attach(engine: ChatEngine, settingsStore: SettingsStore) {
        self.engine = engine
        self.settingsStore = settingsStore
        cancellables.removeAll()

        settingsStore.$settings
            .map(\.enableBackgroundMode)
            .removeDuplicates()
            .sink { [weak self] enabled in
                self?.syncStatusItem(enabled: enabled)
            }
            .store(in: &cancellables)

        syncStatusItem(enabled: settingsStore.settings.enableBackgroundMode)
    }

    public var registeredMainWindow: NSWindow? {
        mainWindow
    }

    public func registerMainWindow(_ window: NSWindow) {
        self.mainWindow = window
        if window.delegate !== self {
            self.forwardedWindowDelegate = window.delegate
            window.delegate = self
        }
    }

    public func prepareForTermination() {
        isQuitting = true
    }

    public var isBackgroundModeEnabled: Bool {
        settingsStore?.settings.enableBackgroundMode ?? false
    }

    public var shouldKeepRunningInBackground: Bool {
        guard let settings = settingsStore?.settings else { return false }
        return settings.enableBackgroundMode && (!settings.backgroundLoggedChannels.isEmpty || (engine?.isHeadlessBackgroundMode == true))
    }

    /// Hides the main window and enters zero-render headless background logging mode.
    public func hideToBackgroundMode() {
        guard let engine else { return }
        syncStatusItem(enabled: true)

        // Dismiss open popovers & tooltips and halt all emote animations & rendering
        InstantTooltipHUD.shared.hide()
        UserCardPopoverPresenter.shared.dismiss()
        EmoteInspectorPresenter.shared.dismiss()
        EmoteAnimationClock.shared.isEnabled = false
        for window in NSApp.windows where window.canBecomeMain && window !== statusItem?.button?.window {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
            window.orderOut(nil)
        }
        engine.enterHeadlessBackgroundMode()
        ChatAttributedStringBuilder.clearStaticImageCache()
        NotificationCenter.default.post(name: .chatterDidEnterHeadlessBackgroundMode, object: nil)
    }

    /// Restores the main window from headless background mode and merges all background-logged messages.
    public func restoreFromBackgroundMode(openChannel: String? = nil) {
        guard let engine, let settingsStore else { return }

        EmoteAnimationClock.shared.isEnabled = settingsStore.settings.animateEmotes
        engine.exitHeadlessBackgroundMode()
        syncStatusItem(enabled: settingsStore.settings.enableBackgroundMode)

        if let openChannel {
            if let existingTab = settingsStore.settings.tabs.first(where: {
                $0.root.allLeaves.contains(where: { $0.channel == openChannel })
            }), let leaf = existingTab.root.allLeaves.first(where: { $0.channel == openChannel }) {
                engine.selectTab(id: existingTab.id)
                engine.focusLeaf(leaf.id, channel: leaf.channel)
            } else {
                engine.openChannelInNewTab(openChannel)
            }
        }

        NotificationCenter.default.post(name: .chatterDidExitHeadlessBackgroundMode, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        if let win = mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && !$0.isSheet }) {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: - NSWindowDelegate

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !isQuitting, shouldKeepRunningInBackground else {
            return forwardedWindowDelegate?.windowShouldClose?(sender) ?? true
        }
        hideToBackgroundMode()
        return false
    }

    // MARK: - Menu Bar Status Item

    private static func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            cg.saveGState()
            cg.beginTransparencyLayer(auxiliaryInfo: nil)

            // Left primary chat-bubble pane (inspired by the Clean Bento AppIcon)
            let bubble = NSBezierPath()
            let x0: CGFloat = 1.5, x1: CGFloat = 9.5
            let y0: CGFloat = 3.2, y1: CGFloat = 15.2
            let r: CGFloat = 2.2
            bubble.move(to: NSPoint(x: x0 + r, y: y1))
            bubble.line(to: NSPoint(x: x1 - r, y: y1))
            bubble.appendArc(withCenter: NSPoint(x: x1 - r, y: y1 - r), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
            bubble.line(to: NSPoint(x: x1, y: y0 + r))
            bubble.appendArc(withCenter: NSPoint(x: x1 - r, y: y0 + r), radius: r, startAngle: 0, endAngle: -90, clockwise: true)
            bubble.line(to: NSPoint(x: 4.5, y: y0))
            bubble.curve(to: NSPoint(x: 1.8, y: 1.7), controlPoint1: NSPoint(x: 3.4, y: 2.3), controlPoint2: NSPoint(x: 2.4, y: 1.8))
            bubble.curve(to: NSPoint(x: 2.4, y: 4.2), controlPoint1: NSPoint(x: 1.5, y: 1.8), controlPoint2: NSPoint(x: 2.3, y: 3.0))
            bubble.curve(to: NSPoint(x: x0, y: 5.5), controlPoint1: NSPoint(x: 1.8, y: 4.6), controlPoint2: NSPoint(x: x0, y: 5.0))
            bubble.line(to: NSPoint(x: x0, y: y1 - r))
            bubble.appendArc(withCenter: NSPoint(x: x0 + r, y: y1 - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
            bubble.close()

            NSColor.black.setFill()
            bubble.fill()

            // Two crisp punched-out chat bars inside the primary pane
            cg.setBlendMode(.clear)
            NSBezierPath(roundedRect: NSRect(x: 3.1, y: 10.2, width: 4.8, height: 1.4), xRadius: 0.7, yRadius: 0.7).fill()
            NSBezierPath(roundedRect: NSRect(x: 3.1, y: 7.5, width: 3.4, height: 1.4), xRadius: 0.7, yRadius: 0.7).fill()

            // Right stacked split panes with subtle hierarchical alpha for macOS menu bar clarity
            cg.setBlendMode(.normal)
            NSColor.black.withAlphaComponent(0.78).setFill()
            NSBezierPath(roundedRect: NSRect(x: 11.0, y: 9.9, width: 5.5, height: 5.3), xRadius: 1.7, yRadius: 1.7).fill()
            NSColor.black.withAlphaComponent(0.58).setFill()
            NSBezierPath(roundedRect: NSRect(x: 11.0, y: 3.2, width: 5.5, height: 5.3), xRadius: 1.7, yRadius: 1.7).fill()

            cg.endTransparencyLayer()
            cg.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "ChatFrame Background Logger"
        return image
    }

    private func syncStatusItem(enabled: Bool) {
        if enabled {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                if let btn = item.button {
                    btn.image = Self.makeMenuBarIcon()
                    btn.toolTip = "ChatFrame · Background Chat Logger"
                }
                let menu = NSMenu()
                menu.delegate = self
                item.menu = menu
                statusItem = item
            }
        } else {
            if let item = statusItem {
                NSStatusBar.system.removeStatusItem(item)
                statusItem = nil
            }
            if engine?.isHeadlessBackgroundMode == true {
                restoreFromBackgroundMode()
            }
        }
    }

    // MARK: - NSMenuDelegate (Built on demand — zero background CPU!)

    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let engine, let settingsStore else { return }

        let settings = settingsStore.settings
        let isHeadless = engine.isHeadlessBackgroundMode
        let bgChannels = settings.backgroundLoggedChannels
        let isPaused = settings.pauseBackgroundLogging

        // Header status line
        let statusTitle: String
        if isPaused {
            statusTitle = "Background Logging Paused"
        } else if isHeadless {
            statusTitle = "Headless Mode · \(bgChannels.count) ch · \(engine.totalBackgroundLogged) logged"
        } else {
            statusTitle = "Background Logger Ready · \(bgChannels.count) ch"
        }
        let statusMenuItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        menu.addItem(.separator())

        if isHeadless {
            let openItem = NSMenuItem(title: "Open ChatFrame Window", action: #selector(handleOpenWindow), keyEquivalent: "")
            openItem.target = self
            menu.addItem(openItem)
        } else {
            let hideItem = NSMenuItem(title: "Hide to Background Mode", action: #selector(handleHideToBackground), keyEquivalent: "")
            hideItem.target = self
            menu.addItem(hideItem)
        }

        menu.addItem(.separator())

        // Logged Channels List
        if bgChannels.isEmpty {
            let emptyItem = NSMenuItem(title: "No background channels selected", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            let header = NSMenuItem(title: "Logged Channels", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for ch in bgChannels {
                let count = engine.backgroundLoggedCounts[ch] ?? 0
                let dot = isPaused ? "○" : "●"
                let label = count > 0 ? "\(dot) \(ch)  (\(count) logged)" : "\(dot) \(ch)"
                let item = NSMenuItem(title: label, action: #selector(handleOpenChannel(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = ch
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        let pauseItem = NSMenuItem(
            title: isPaused ? "Resume Background Logging" : "Pause Background Logging",
            action: #selector(handleTogglePause),
            keyEquivalent: ""
        )
        pauseItem.target = self
        menu.addItem(pauseItem)

        let manageItem = NSMenuItem(title: "Manage Background Channels…", action: #selector(handleManageChannels), keyEquivalent: "")
        manageItem.target = self
        menu.addItem(manageItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit ChatFrame", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleOpenWindow() {
        restoreFromBackgroundMode()
    }

    @objc private func handleHideToBackground() {
        hideToBackgroundMode()
    }

    @objc private func handleOpenChannel(_ sender: NSMenuItem) {
        if let ch = sender.representedObject as? String {
            restoreFromBackgroundMode(openChannel: ch)
        }
    }

    @objc private func handleTogglePause() {
        guard let engine, let settingsStore else { return }
        engine.setBackgroundLoggingPaused(!settingsStore.settings.pauseBackgroundLogging)
    }

    @objc private func handleManageChannels() {
        restoreFromBackgroundMode()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NotificationCenter.default.post(name: .chatterOpenSettings, object: SettingsView.Section.history)
        }
    }

    @objc private func handleQuit() {
        isQuitting = true
        NSApp.terminate(nil)
    }
}
