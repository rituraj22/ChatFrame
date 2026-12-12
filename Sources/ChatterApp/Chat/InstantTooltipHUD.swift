import AppKit
import ChatterCore

/// Zero-delay (0ms) native floating tooltip pill for gliding effortlessly across emotes & links.
/// Automatically hides on mouse exit, scroll, click, or app deactivation.
@MainActor
public final class InstantTooltipHUD {
    public static let shared = InstantTooltipHUD()

    private let panel: NSPanel
    private let containerView = NSView()
    private let label = NSTextField(labelWithString: "")
    private var currentText: String = ""
    private var lastPaletteID: ThemeID?
    private var isShowing: Bool = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = true
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = 6.5
        containerView.layer?.borderWidth = 0.75

        label.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        containerView.addSubview(label)

        p.contentView = containerView
        self.panel = p

        let nc = NotificationCenter.default
        let hideNames: [Notification.Name] = [
            NSApplication.didResignActiveNotification,
            NSWindow.didResignKeyNotification
        ]
        for name in hideNames {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hide()
                }
            })
        }
    }

    public func show(text: String, nearScreenPoint screenPoint: NSPoint, palette: ThemePalette) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            hide()
            return
        }

        if lastPaletteID != palette.id {
            lastPaletteID = palette.id
            containerView.layer?.backgroundColor = palette.elevatedSurface.nsColor.withAlphaComponent(0.97).cgColor
            containerView.layer?.borderColor = palette.border.nsColor.cgColor
            label.textColor = palette.primaryText.nsColor
        }

        if trimmed != currentText || !isShowing {
            currentText = trimmed
            label.stringValue = trimmed
            label.sizeToFit()
            let maxW: CGFloat = 340
            let textW = min(maxW, ceil(label.frame.width))
            let textH = ceil(label.frame.height)
            let padX: CGFloat = 9
            let padY: CGFloat = 4.5
            let totalW = textW + padX * 2
            let totalH = textH + padY * 2

            containerView.frame = NSRect(x: 0, y: 0, width: totalW, height: totalH)
            label.frame = NSRect(x: padX, y: padY, width: textW, height: textH)
            panel.setContentSize(NSSize(width: totalW, height: totalH))
            panel.invalidateShadow()
        }

        // Position neatly above-right of the cursor/emote, clamped inside screen visible bounds
        let size = panel.frame.size
        var origin = NSPoint(x: round(screenPoint.x - size.width * 0.5), y: round(screenPoint.y + 14))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            origin.x = max(vf.minX + 6, min(origin.x, vf.maxX - size.width - 6))
            if origin.y + size.height > vf.maxY - 6 {
                origin.y = round(screenPoint.y - size.height - 14)
            }
            origin.y = max(vf.minY + 6, origin.y)
        }

        panel.setFrameOrigin(origin)
        if !isShowing {
            panel.orderFront(nil)
            isShowing = true
        }
    }

    public func hide() {
        guard isShowing else { return }
        panel.orderOut(nil)
        isShowing = false
        currentText = ""
    }
}
