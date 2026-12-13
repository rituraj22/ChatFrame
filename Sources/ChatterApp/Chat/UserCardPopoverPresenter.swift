import AppKit
import SwiftUI
import ChatterCore

/// Presents the rich User Card using a native AppKit NSPopover anchored directly to the exact
/// clicked username rect in NSTextView. Works reliably on the very first click even in unfocused
/// panes/windows and never conflicts with SwiftUI gesture recognizers or table updates.
@MainActor
public final class UserCardPopoverPresenter: NSObject, NSPopoverDelegate {
    public static let shared = UserCardPopoverPresenter()

    private var activePopover: NSPopover?

    private override init() {
        super.init()
    }

    public func dismiss() {
        activePopover?.performClose(nil)
        activePopover?.contentViewController = nil
        activePopover = nil
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === activePopover {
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
        guard anchorView.window != nil else { return }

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
        popover.contentViewController = hosting
        self.activePopover = popover

        let safeRect = anchorRect.isEmpty ? NSRect(x: anchorView.bounds.midX, y: anchorView.bounds.midY, width: 2, height: 2) : anchorRect
        popover.show(relativeTo: safeRect, of: anchorView, preferredEdge: .maxX)
    }
}
