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

        NSApp.activate(ignoringOtherApps: true)
        if let win = mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain }) {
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

    private func syncStatusItem(enabled: Bool) {
        if enabled {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                if let btn = item.button {
                    let img = NSImage(systemSymbolName: "bolt.horizontal.circle.fill", accessibilityDescription: "ChatFrame Background Logger")
                    img?.isTemplate = true
                    btn.image = img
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
