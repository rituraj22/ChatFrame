import AppKit
import SwiftUI
import ChatterCore

/// Presents the rich User Card using a native AppKit NSPopover anchored cleanly to the stationary
/// window content view at the clicked username's coordinates, picking the best on-screen edge and
/// clamping the popover window inside `screen.visibleFrame` even when bio/history finishes loading.
@MainActor
public final class UserCardPopoverPresenter: NSObject, NSPopoverDelegate {
    public static let shared = UserCardPopoverPresenter()

    private var activePopover: NSPopover?
    private var resizeObserver: NSObjectProtocol?

    private override init() {
        super.init()
    }

    public func dismiss() {
        if let obs = resizeObserver {
            NotificationCenter.default.removeObserver(obs)
            resizeObserver = nil
        }
        activePopover?.performClose(nil)
        activePopover?.contentViewController = nil
        activePopover = nil
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === activePopover {
            if let obs = resizeObserver {
                NotificationCenter.default.removeObserver(obs)
                resizeObserver = nil
            }
            closed.contentViewController = nil
            activePopover = nil
        }
    }

    public func present(
        username: String,
        channel: ChannelModel,
        engine: ChatEngine,
        settingsStore: SettingsStore,
        leafID: UUID,
        anchorView: NSView,
        anchorRect: NSRect,
        onInsertDraft: @escaping (String) -> Void
    ) {
        dismiss()
        EmoteInspectorPresenter.shared.dismiss()
        InstantTooltipHUD.shared.hide()
        guard let window = anchorView.window, let contentView = window.contentView else { return }

        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let historyHeight = min(255, max(150, visibleFrame.height - 360))

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let palette = settingsStore.activePalette
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let cardView = UserCardPopover(
            username: username,
            channel: channel,
            palette: palette,
            metadataService: engine.metadataService,
            emoteManager: engine.emoteManager,
            fontSize: max(13.0, min(16.0, CGFloat(settingsStore.settings.fontSize) - 1.0)),
            fontStyle: settingsStore.settings.fontStyle,
            historyHeight: historyHeight,
            animateEmotes: settingsStore.settings.animateEmotes,
            alternatingRowBackgrounds: settingsStore.settings.alternatingRowBackgrounds,
            isHighlighted: engine.isUserHighlighted(username),
            isIgnored: engine.isUserIgnored(username),
            loadRelationship: {
                await engine.fetchUserRelationship(username: username, channel: channel.id)
            },
            loadChannelHistory: {
                await engine.loadFullUserHistory(username: username, channel: channel.id)
            },
            loadGlobalHistory: {
                await engine.loadGlobalUserHistory(username: username)
            },
            onMention: { displayName in
                onInsertDraft("@\(displayName) ")
            },
            onHighlight: { engine.addUserHighlight($0) },
            onIgnore: { engine.ignoreUser($0) },
            onQuickCommand: { cmd in
                guard channel.kind == .twitch else { return }
                if settingsStore.activeAccount.isAnonymous {
                    onInsertDraft(cmd)
                    engine.showToast("Prefilled \(cmd) · Sign in to send")
                } else {
                    engine.sendUserInput(cmd, in: channel.id, leafID: leafID)
                    engine.showToast("Sent \(cmd)")
                }
            },
            onDismiss: { [weak popover] in
                popover?.performClose(nil)
            }
        )
        .preferredColorScheme(palette.isDark ? .dark : .light)

        let hosting = NSHostingController(rootView: cardView)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        self.activePopover = popover

        // Measure expected size before showing so NSPopover chooses an on-screen placement
        let expectedSize = Self.measuredSize(for: hosting, fallback: NSSize(width: 472, height: 280 + historyHeight))
        popover.contentSize = expectedSize

        // Anchor to the stationary window.contentView so scrolling chat cells never drag the popover off-screen
        let safeAnchor = anchorRect.isEmpty
            ? NSRect(x: anchorView.bounds.midX, y: anchorView.bounds.midY, width: 2, height: 2)
            : anchorRect
        let rawInContent = contentView.convert(safeAnchor, from: anchorView)
        let clampedInContent = Self.clampedRect(rawInContent, inside: contentView.bounds)
        let preferredEdge = Self.bestEdge(
            forRectInContent: clampedInContent,
            in: contentView,
            window: window,
            popoverSize: expectedSize,
            preferHorizontal: true
        )

        popover.show(relativeTo: clampedInContent, of: contentView, preferredEdge: preferredEdge)
        Self.clampPopoverWindow(popover, relativeTo: window)
        DispatchQueue.main.async { [weak popover, weak window] in
            guard let popover, let window else { return }
            Self.clampPopoverWindow(popover, relativeTo: window)
        }

        if let popWin = popover.contentViewController?.view.window {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: popWin,
                queue: .main
            ) { [weak popover, weak window] _ in
                MainActor.assumeIsolated {
                    guard let popover, let window else { return }
                    Self.clampPopoverWindow(popover, relativeTo: window)
                }
            }
        }
    }

    // MARK: - Shared Screen-Safe Popover Placement Helpers

    static func measuredSize(for hosting: NSViewController, fallback: NSSize) -> NSSize {
        hosting.view.layoutSubtreeIfNeeded()
        let fitting = hosting.view.fittingSize
        let w = fitting.width > 40 ? fitting.width : fallback.width
        let h = fitting.height > 40 ? fitting.height : fallback.height
        return NSSize(width: ceil(w), height: ceil(h))
    }

    static func clampedRect(_ rect: NSRect, inside bounds: NSRect) -> NSRect {
        guard !bounds.isEmpty else { return rect }
        let w = min(max(2, rect.width), bounds.width)
        let h = min(max(2, rect.height), bounds.height)
        let x = min(max(bounds.minX, rect.minX), bounds.maxX - w)
        let y = min(max(bounds.minY, rect.minY), bounds.maxY - h)
        return NSRect(x: x, y: y, width: w, height: h)
    }

    static func bestEdge(
        forRectInContent rect: NSRect,
        in contentView: NSView,
        window: NSWindow,
        popoverSize: NSSize,
        preferHorizontal: Bool
    ) -> NSRectEdge {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let rectInWin = contentView.convert(rect, to: nil)
        let screenRect = window.convertToScreen(rectInWin)

        let margin: CGFloat = 20
        let spaceRight = visible.maxX - screenRect.maxX
        let spaceLeft = screenRect.minX - visible.minX
        let spaceAbove = visible.maxY - screenRect.maxY
        let spaceBelow = screenRect.minY - visible.minY

        let aboveEdge: NSRectEdge = contentView.isFlipped ? .minY : .maxY
        let belowEdge: NSRectEdge = contentView.isFlipped ? .maxY : .minY

        if preferHorizontal {
            if spaceRight >= popoverSize.width + margin { return .maxX }
            if spaceLeft >= popoverSize.width + margin { return .minX }
            if spaceBelow >= popoverSize.height + margin { return belowEdge }
            if spaceAbove >= popoverSize.height + margin { return aboveEdge }
            return spaceRight >= spaceLeft ? .maxX : .minX
        } else {
            if spaceBelow >= popoverSize.height + margin { return belowEdge }
            if spaceAbove >= popoverSize.height + margin { return aboveEdge }
            if spaceRight >= popoverSize.width + margin { return .maxX }
            if spaceLeft >= popoverSize.width + margin { return .minX }
            return spaceBelow >= spaceAbove ? belowEdge : aboveEdge
        }
    }

    static func clampPopoverWindow(_ popover: NSPopover, relativeTo parentWindow: NSWindow) {
        guard let popWin = popover.contentViewController?.view.window,
              let screen = parentWindow.screen ?? popWin.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        var frame = popWin.frame
        if frame.width > visible.width { frame.size.width = visible.width }
        if frame.height > visible.height { frame.size.height = visible.height }
        if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
        if frame.minX < visible.minX { frame.origin.x = visible.minX }
        if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
        if frame.minY < visible.minY { frame.origin.y = visible.minY }
        if abs(frame.origin.x - popWin.frame.origin.x) > 0.5 ||
           abs(frame.origin.y - popWin.frame.origin.y) > 0.5 ||
           abs(frame.size.width - popWin.frame.size.width) > 0.5 ||
           abs(frame.size.height - popWin.frame.size.height) > 0.5 {
            popWin.setFrame(frame, display: true, animate: false)
        }
    }
}
