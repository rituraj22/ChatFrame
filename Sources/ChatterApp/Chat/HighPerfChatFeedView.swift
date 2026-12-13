import SwiftUI
import AppKit
import Combine
import ChatterCore

public struct ChatMessageInteractionCallbacks {
    public var onClickUsername: (String, ChatMessage, NSView, NSRect) -> Void
    public var onClickEmote: (EmoteStackBox, NSView, NSRect) -> Void
    public var onReply: (ChatMessage) -> Void
    public var onCopyMessage: (ChatMessage) -> Void
    public var onCopyUsername: (String) -> Void
    public var onBookmarkMessage: (ChatMessage) -> Void
    public var isMessageBookmarked: (String) -> Bool
    public var isUserHighlighted: (String) -> Bool
    public var isUserIgnored: (String) -> Bool
    public var onIgnoreUser: (String) -> Void
    public var onHighlightUser: (String) -> Void
    public var onFocusSplit: () -> Void
    public var onPausedStateChanged: (Bool, Int) -> Void
}

/// Ultra-fast AppKit NSTableView-backed chat feed with true incremental insert/remove updates,
/// flipped pixel-accurate cell layout, cached heights, shared-clock animated emotes (with 7TV
/// zero-width overlays), overlay dark/light scrollbars, scroll-pause pill, and hover quick-actions.
public struct HighPerfChatFeedView: NSViewRepresentable {
    public let channel: ChannelModel
    public let settings: AppSettings
    public let palette: ThemePalette
    public let emoteManager: EmoteManager
    public let filterQuery: MessageFilterQuery
    public let searchHighlight: String
    public let isTabVisible: Bool
    public let callbacks: ChatMessageInteractionCallbacks

    public init(
        channel: ChannelModel,
        settings: AppSettings,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        filterQuery: MessageFilterQuery,
        searchHighlight: String,
        isTabVisible: Bool = true,
        callbacks: ChatMessageInteractionCallbacks
    ) {
        self.channel = channel
        self.settings = settings
        self.palette = palette
        self.emoteManager = emoteManager
        self.filterQuery = filterQuery
        self.searchHighlight = searchHighlight
        self.isTabVisible = isTabVisible
        self.callbacks = callbacks
    }

    public func makeNSView(context: Context) -> ChatFeedContainerView {
        ChatFeedContainerView(
            channel: channel,
            settings: settings,
            palette: palette,
            emoteManager: emoteManager,
            isTabVisible: isTabVisible,
            callbacks: callbacks
        )
    }

    public func updateNSView(_ nsView: ChatFeedContainerView, context: Context) {
        nsView.update(
            channel: channel,
            settings: settings,
            palette: palette,
            filterQuery: filterQuery,
            searchHighlight: searchHighlight,
            isTabVisible: isTabVisible,
            callbacks: callbacks
        )
    }
}

// MARK: - Custom Interactive NSTextView for Chat Rows

private final class ChatMessageTextView: NSTextView {
    var onUsernameClicked: ((String, NSView, NSRect) -> Void)?
    var onLinkClicked: ((URL) -> Void)?
    var onEmoteClicked: ((EmoteStackBox, NSView, NSRect) -> Void)?
    var onFocusRequested: (() -> Void)?
    var currentPalette: ThemePalette = ThemeID.dark.palette

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var activeEmoteBindings: [(layer: AnimatedEmoteLayer, range: NSRange)] = []
    private var tooltipTrackingArea: NSTrackingArea?
    private var needsEmoteLayerSync = false
    private var lastEmoteLayoutWidth: CGFloat = 0
    private weak var lastEmoteManager: EmoteManager?
    private var lastAnimateFlag: Bool = true

    convenience init() {
        // Explicit TextKit 1 stack from instant 0: avoids macOS 14+ lazy TextKit 2 -> TextKit 1
        // fallback on first clicks (which caused the first 1-2 username taps to return 0 glyphs!).
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        self.init(frame: .zero, textContainer: container)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        smartInsertDeleteEnabled = false
        enabledTextCheckingTypes = 0
        focusRingType = .none
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        wantsLayer = true
    }

    override func checkTextInDocument(_ sender: Any?) {}
    override func checkTextInSelection(_ sender: Any?) {}
    override func checkText(in range: NSRange, types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:]) {}

    func clearEmoteOverlays() {
        for binding in activeEmoteBindings {
            EmoteAnimationClock.shared.unregister(binding.layer)
            binding.layer.removeFromSuperlayer()
        }
        activeEmoteBindings.removeAll(keepingCapacity: true)
        needsEmoteLayerSync = false
        lastEmoteLayoutWidth = 0
    }

    func scheduleEmoteOverlaySync(emoteManager: EmoteManager, animate: Bool) {
        lastEmoteManager = emoteManager
        lastAnimateFlag = animate
        needsEmoteLayerSync = true
        syncEmoteOverlaysIfNeeded()
    }

    override func draw(_ dirtyRect: NSRect) {
        if let cg = NSGraphicsContext.current?.cgContext {
            cg.saveGState()
            cg.setAllowsAntialiasing(true)
            cg.setShouldAntialias(true)
            cg.setAllowsFontSubpixelPositioning(true)
            cg.setShouldSubpixelPositionFonts(true)
            cg.setAllowsFontSubpixelQuantization(true)
            cg.setShouldSubpixelQuantizeFonts(true)
            cg.setAllowsFontSmoothing(false)
            cg.setShouldSmoothFonts(false)
            super.draw(dirtyRect)
            cg.restoreGState()
        } else {
            super.draw(dirtyRect)
        }
    }

    override func layout() {
        super.layout()
        if needsEmoteLayerSync {
            syncEmoteOverlaysIfNeeded()
        } else if !activeEmoteBindings.isEmpty && abs(bounds.width - lastEmoteLayoutWidth) >= 1.0 && bounds.width > 10 {
            repositionEmoteOverlays()
        }
    }

    /// Zero-allocation in-place repositioning of animated emote CALayers during live window/split resize!
    private func repositionEmoteOverlays() {
        guard let layoutManager = layoutManager,
              let textContainer = textContainer,
              let storage = textStorage,
              storage.length > 0 else { return }

        lastEmoteLayoutWidth = bounds.width
        textContainer.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for binding in activeEmoteBindings {
            guard NSMaxRange(binding.range) <= storage.length else { continue }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: binding.range, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y
            binding.layer.frame = rect
        }
        CATransaction.commit()
    }

    func syncEmoteOverlaysIfNeeded() {
        guard let emoteManager = lastEmoteManager else { return }
        guard bounds.width > 10 && bounds.height > 8 else { return }
        clearEmoteOverlays()
        guard let storage = textStorage,
              let layoutManager = layoutManager,
              let textContainer = textContainer,
              storage.length > 0 else { return }

        lastEmoteLayoutWidth = bounds.width
        textContainer.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let fullRange = NSRange(location: 0, length: storage.length)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        storage.enumerateAttribute(.chatterEmoteStack, in: fullRange, options: []) { value, range, _ in
            guard let stack = value as? EmoteStackBox else { return }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y

            let allEmotes = [stack.base] + stack.overlays
            for emote in allEmotes {
                guard let media = emoteManager.cachedMedia(forKey: emote.cacheKey) else {
                    emoteManager.loadMedia(key: emote.cacheKey, url: emote.imageURL, maxPixelSize: 80, priority: .visible)
                    continue
                }
                let layer = AnimatedEmoteLayer()
                layer.hostView = self
                layer.frame = rect
                layer.media = media
                self.layer?.addSublayer(layer)
                self.activeEmoteBindings.append((layer: layer, range: range))
                if lastAnimateFlag && media.isAnimated {
                    EmoteAnimationClock.shared.register(layer)
                }
            }
        }
        CATransaction.commit()
    }

    /// Exact glyph-based hit-test (avoids NSTextView.characterIndexForInsertion's trailing-boundary rounding bug).
    private func exactHitCharacterIndex(at viewPoint: NSPoint) -> Int? {
        guard let layoutManager = layoutManager,
              let textContainer = textContainer,
              let storage = textStorage,
              storage.length > 0 else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let textPoint = NSPoint(x: viewPoint.x - textContainerOrigin.x, y: viewPoint.y - textContainerOrigin.y)
        let glyphIdx = layoutManager.glyphIndex(for: textPoint, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyphIdx < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: textContainer)
        guard glyphRect.insetBy(dx: -5, dy: -5).contains(textPoint) else { return nil }
        let charIdx = layoutManager.characterIndexForGlyph(at: glyphIdx)
        return charIdx < storage.length ? charIdx : nil
    }

    private func boundingRect(forCharRange range: NSRange) -> NSRect {
        guard let layoutManager = layoutManager, let textContainer = textContainer else {
            return bounds
        }
        layoutManager.ensureLayout(for: textContainer)
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return rect
    }

    override func cursorUpdate(with event: NSEvent) {
        if PointerCursorCoordinator.shared.hasActiveOverride {
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        if let hitView = window?.contentView?.hitTest(event.locationInWindow),
           hitView !== self && !hitView.isDescendant(of: self) {
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        // Never overwrite cursor or show tooltips when a floating overlay (hover action buttons,
        // toast, pause pill, or popover) is directly under the pointer above this text view!
        if PointerCursorCoordinator.shared.hasActiveOverride {
            InstantTooltipHUD.shared.hide()
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        if let hitView = window?.contentView?.hitTest(event.locationInWindow),
           hitView !== self && !hitView.isDescendant(of: self) {
            InstantTooltipHUD.shared.hide()
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        guard let storage = textStorage, let charIdx = exactHitCharacterIndex(at: point) else {
            InstantTooltipHUD.shared.hide()
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        let attrs = storage.attributes(at: charIdx, effectiveRange: nil)
        if let badgeTip = attrs[.chatterBadgeTooltip] as? String {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            InstantTooltipHUD.shared.show(text: badgeTip, nearScreenPoint: screenPt, palette: currentPalette)
        } else if let tooltip = attrs[.chatterEmoteTooltip] as? String {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            InstantTooltipHUD.shared.show(text: tooltip, nearScreenPoint: screenPt, palette: currentPalette)
        } else if let url = attrs[.chatterLinkURL] as? URL {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            InstantTooltipHUD.shared.show(text: url.absoluteString, nearScreenPoint: screenPt, palette: currentPalette)
        } else {
            InstantTooltipHUD.shared.hide()
        }

        if attrs[.chatterUsername] != nil || attrs[.chatterLinkURL] != nil || attrs[.chatterEmoteTooltip] != nil {
            NSCursor.pointingHand.set()
        } else if attrs[.chatterBadgeTooltip] != nil {
            NSCursor.arrow.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        InstantTooltipHUD.shared.hide()
        PointerCursorCoordinator.shared.applyCurrentCursor()
    }

    override func mouseDown(with event: NSEvent) {
        InstantTooltipHUD.shared.hide()
        let point = convert(event.locationInWindow, from: nil)
        if let storage = textStorage, let charIdx = exactHitCharacterIndex(at: point) {
            var effectiveRange = NSRange(location: 0, length: 0)
            let attrs = storage.attributes(at: charIdx, effectiveRange: &effectiveRange)
            if let url = attrs[.chatterLinkURL] as? URL {
                onFocusRequested?()
                onLinkClicked?(url)
                return
            }
            if let username = attrs[.chatterUsername] as? String {
                let rect = boundingRect(forCharRange: effectiveRange)
                onUsernameClicked?(username, self, rect)
                return
            }
            if let stack = attrs[.chatterEmoteInfo] as? EmoteStackBox {
                let rect = boundingRect(forCharRange: effectiveRange)
                onEmoteClicked?(stack, self, rect)
                return
            }
        }
        super.mouseDown(with: event)
        // If the user clicked without selecting text, move focus into the pane's chat composer.
        // If they dragged/double-clicked to select text, preserve selection for ⌘C copy.
        if selectedRange().length == 0 {
            onFocusRequested?()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = tooltipTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tooltipTrackingArea = area
    }
}

/// Sleek pixel-accurate AppKit hover icon button for the chat row floating action pill.
private final class ChatRowHoverButton: NSButton {
    var normalTint: NSColor = .secondaryLabelColor {
        didSet { updateAppearance() }
    }
    var hoverTint: NSColor = .labelColor {
        didSet { updateAppearance() }
    }
    var hoverBackground: NSColor = NSColor.white.withAlphaComponent(0.10) {
        didSet { updateAppearance() }
    }

    private var isPointerInside = false
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .inline
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        wantsLayer = true
        layer?.cornerRadius = 5.5
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func resetHover() {
        guard isPointerInside else { return }
        isPointerInside = false
        updateAppearance()
        PointerCursorCoordinator.shared.exitArrow(self)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            PointerCursorCoordinator.shared.exitArrow(self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func updateAppearance() {
        contentTintColor = isPointerInside ? hoverTint : normalTint
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = isPointerInside ? hoverBackground.cgColor : NSColor.clear.cgColor
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = tracking { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        updateAppearance()
        PointerCursorCoordinator.shared.enterArrow(self)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        updateAppearance()
        PointerCursorCoordinator.shared.exitArrow(self)
    }
}

/// Floating row action pill (`[Reply] [Bookmark] [Copy]`) hosted at the `ChatFeedContainerView` overlay level.
/// - Places inline inside the hovered row's right margin when it does not overlap message text.
/// - Automatically docks above (or below, when near the top of the viewport) the hovered row with a
///   seamless speech-bubble caret + accent border when inline placement would cover chat text.
/// - Locks the cursor to `.arrow` across its entire surface so `.iBeam` and underlying tooltips never bleed through.
private final class ChatRowQuickActionsBar: NSView {
    enum Placement: Equatable {
        case inline
        case above(caretCenterX: CGFloat)
        case below(caretCenterX: CGFloat)

        var linkedEdge: LinkedEdge {
            switch self {
            case .inline: return .inline
            case .above: return .top
            case .below: return .bottom
            }
        }
    }

    enum LinkedEdge: Equatable {
        case none
        case inline
        case top
        case bottom
    }

    static let buttonWidth: CGFloat = 24
    static let buttonHeight: CGFloat = 20
    static let buttonGap: CGFloat = 2
    static let padX: CGFloat = 3
    static let padY: CGFloat = 2
    static let pillWidth: CGFloat = padX * 2 + 3 * buttonWidth + 2 * buttonGap // 82pt
    static let pillHeight: CGFloat = padY * 2 + buttonHeight // 24pt
    static let caretHeight: CGFloat = 5
    static let pillSize = NSSize(width: pillWidth, height: pillHeight)

    private let bubbleLayer = CAShapeLayer()
    private let replyButton = ChatRowHoverButton()
    private let bookmarkButton = ChatRowHoverButton()
    private let copyButton = ChatRowHoverButton()

    private var tracking: NSTrackingArea?
    private(set) var isPointerInside = false
    private var currentMessage: ChatMessage?
    private var currentPalette: ThemePalette?
    private var currentPlacement: Placement = .inline
    private var isBookmarked: Bool = false

    var onReply: ((ChatMessage) -> Void)?
    var onBookmark: ((ChatMessage) -> Void)?
    var onCopy: ((ChatMessage) -> Void)?
    var onFocusRequested: (() -> Void)?
    var onPointerEntered: (() -> Void)?
    var onPointerExited: (() -> Void)?

    private static let bookmarkAmberColor = RGBColor(hex: "#F59E0B").nsColor
    private static let bookmarkOutlineImage = NSImage(
        systemSymbolName: "bookmark",
        accessibilityDescription: "Bookmark Message"
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium))
    private static let bookmarkFilledImage = NSImage(
        systemSymbolName: "bookmark.fill",
        accessibilityDescription: "Remove Bookmark"
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium))

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = false

        bubbleLayer.lineJoin = .round
        bubbleLayer.shadowColor = NSColor.black.cgColor
        bubbleLayer.shadowOpacity = 0.28
        bubbleLayer.shadowRadius = 7
        bubbleLayer.shadowOffset = CGSize(width: 0, height: 2)
        layer?.addSublayer(bubbleLayer)

        configureButton(replyButton, symbol: "arrowshape.turn.up.left", tooltip: "Reply", action: #selector(handleReply))
        configureButton(bookmarkButton, symbol: "bookmark", tooltip: "Bookmark Message", action: #selector(handleBookmark))
        configureButton(copyButton, symbol: "doc.on.doc", tooltip: "Copy Message", action: #selector(handleCopy))

        for btn in [replyButton, bookmarkButton, copyButton] {
            addSubview(btn)
        }
        isHidden = true
    }

    private func configureButton(_ btn: ChatRowHoverButton, symbol: String, tooltip: String, action: Selector) {
        let cfg = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        btn.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?.withSymbolConfiguration(cfg)
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
    }

    func configure(
        message: ChatMessage,
        isBookmarked: Bool,
        palette: ThemePalette,
        placement: Placement
    ) {
        self.currentMessage = message
        self.currentPalette = palette
        self.currentPlacement = placement

        let hoverBG = palette.isDark
            ? NSColor.white.withAlphaComponent(0.11)
            : NSColor.black.withAlphaComponent(0.08)
        for btn in [replyButton, bookmarkButton, copyButton] {
            btn.normalTint = palette.secondaryText.nsColor
            btn.hoverTint = palette.primaryText.nsColor
            btn.hoverBackground = hoverBG
        }
        setBookmarked(isBookmarked)
        updateBubbleAndButtons()
    }

    func setBookmarked(_ bookmarked: Bool) {
        self.isBookmarked = bookmarked
        bookmarkButton.image = bookmarked ? Self.bookmarkFilledImage : Self.bookmarkOutlineImage
        bookmarkButton.toolTip = bookmarked ? "Remove Bookmark" : "Bookmark Message"
        if bookmarked {
            bookmarkButton.normalTint = Self.bookmarkAmberColor
            bookmarkButton.hoverTint = Self.bookmarkAmberColor
        } else if let palette = currentPalette {
            bookmarkButton.normalTint = palette.secondaryText.nsColor
            bookmarkButton.hoverTint = palette.primaryText.nsColor
        }
    }

    func hideAndReset() {
        isHidden = true
        currentMessage = nil
        resetPointerState()
        for btn in [replyButton, bookmarkButton, copyButton] {
            btn.resetHover()
        }
    }

    override func layout() {
        super.layout()
        updateBubbleAndButtons()
    }

    private func updateBubbleAndButtons() {
        let bodyY: CGFloat
        switch currentPlacement {
        case .inline, .above:
            bodyY = 0
        case .below:
            bodyY = Self.caretHeight
        }

        let buttons = [replyButton, bookmarkButton, copyButton]
        for (i, btn) in buttons.enumerated() {
            btn.frame = NSRect(
                x: Self.padX + CGFloat(i) * (Self.buttonWidth + Self.buttonGap),
                y: bodyY + Self.padY,
                width: Self.buttonWidth,
                height: Self.buttonHeight
            )
        }

        let path = Self.makeBubblePath(
            width: bounds.width > 0 ? bounds.width : Self.pillWidth,
            pillHeight: Self.pillHeight,
            caretHeight: Self.caretHeight,
            placement: currentPlacement
        )
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bubbleLayer.frame = bounds
        bubbleLayer.contentsScale = scale
        bubbleLayer.path = path
        bubbleLayer.shadowPath = path
        if let palette = currentPalette {
            bubbleLayer.fillColor = palette.surfaceBackground.nsColor.withAlphaComponent(0.98).cgColor
            switch currentPlacement {
            case .inline:
                bubbleLayer.strokeColor = palette.border.nsColor.withAlphaComponent(0.95).cgColor
                bubbleLayer.lineWidth = 0.75
            case .above, .below:
                bubbleLayer.strokeColor = palette.accent.nsColor.withAlphaComponent(palette.isDark ? 0.72 : 0.62).cgColor
                bubbleLayer.lineWidth = 1.0
            }
        }
        CATransaction.commit()
    }

    private static func makeBubblePath(
        width: CGFloat,
        pillHeight: CGFloat,
        caretHeight: CGFloat,
        placement: Placement
    ) -> CGPath {
        let inset: CGFloat = 0.5
        let r: CGFloat = 7.5
        let halfCaret: CGFloat = 5.0
        let left = inset
        let right = max(left + r * 2, width - inset)

        switch placement {
        case .inline:
            return CGPath(
                roundedRect: CGRect(x: left, y: inset, width: right - left, height: max(2, pillHeight - inset * 2)),
                cornerWidth: r,
                cornerHeight: r,
                transform: nil
            )

        case .above(let rawCenterX):
            let top = inset
            let bottom = pillHeight - inset
            let tipY = pillHeight + caretHeight - inset
            let cx = min(max(left + r + halfCaret + 1, rawCenterX), right - r - halfCaret - 1)

            let path = CGMutablePath()
            path.move(to: CGPoint(x: left + r, y: top))
            path.addLine(to: CGPoint(x: right - r, y: top))
            path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: top + r), radius: r)
            path.addLine(to: CGPoint(x: right, y: bottom - r))
            path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: right - r, y: bottom), radius: r)
            path.addLine(to: CGPoint(x: cx + halfCaret, y: bottom))
            path.addLine(to: CGPoint(x: cx, y: tipY))
            path.addLine(to: CGPoint(x: cx - halfCaret, y: bottom))
            path.addLine(to: CGPoint(x: left + r, y: bottom))
            path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: bottom - r), radius: r)
            path.addLine(to: CGPoint(x: left, y: top + r))
            path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left + r, y: top), radius: r)
            path.closeSubpath()
            return path

        case .below(let rawCenterX):
            let tipY = inset
            let top = caretHeight + inset
            let bottom = caretHeight + pillHeight - inset
            let cx = min(max(left + r + halfCaret + 1, rawCenterX), right - r - halfCaret - 1)

            let path = CGMutablePath()
            path.move(to: CGPoint(x: left + r, y: top))
            path.addLine(to: CGPoint(x: cx - halfCaret, y: top))
            path.addLine(to: CGPoint(x: cx, y: tipY))
            path.addLine(to: CGPoint(x: cx + halfCaret, y: top))
            path.addLine(to: CGPoint(x: right - r, y: top))
            path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: top + r), radius: r)
            path.addLine(to: CGPoint(x: right, y: bottom - r))
            path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: right - r, y: bottom), radius: r)
            path.addLine(to: CGPoint(x: left + r, y: bottom))
            path.addArc(tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: bottom - r), radius: r)
            path.addLine(to: CGPoint(x: left, y: top + r))
            path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left + r, y: top), radius: r)
            path.closeSubpath()
            return path
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            resetPointerState()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = tracking { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        InstantTooltipHUD.shared.hide()
        PointerCursorCoordinator.shared.enterArrow(self)
        onPointerEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        PointerCursorCoordinator.shared.exitArrow(self)
        onPointerExited?()
    }

    override func mouseDown(with event: NSEvent) {
        // Focus this split pane and absorb clicks on pill padding/caret so adjacent rows never receive stray clicks.
        onFocusRequested?()
    }

    private func resetPointerState() {
        guard isPointerInside else { return }
        isPointerInside = false
        PointerCursorCoordinator.shared.exitArrow(self)
    }

    @objc private func handleReply() {
        guard let msg = currentMessage else { return }
        onReply?(msg)
    }

    @objc private func handleBookmark() {
        guard let msg = currentMessage else { return }
        onBookmark?(msg)
    }

    @objc private func handleCopy() {
        guard let msg = currentMessage else { return }
        onCopy?(msg)
    }
}

// MARK: - Recycled Chat Message Table Cell View (Flipped for Top-Down Pixel Precision)

private final class ChatMessageCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ChatMessageCellView")
    static let horizontalLeftInset: CGFloat = 10
    static let horizontalRightInset: CGFloat = 20

    private let accentBar = NSView()
    private let textView = ChatMessageTextView()
    private let dividerLine = NSView()
    private let linkedEdgeLine = NSView()
    private let bookmarkedBadge = NSImageView()

    private var hoverTrackingArea: NSTrackingArea?
    private var currentMessage: ChatMessage?
    private var currentPalette: ThemePalette?
    private var hasMessageAccentColor: Bool = false
    private var isBookmarked: Bool = false
    private var currentVerticalPadding: CGFloat = 4.5
    private var callbacks: ChatMessageInteractionCallbacks?
    private var baseBackgroundColor: NSColor = .clear
    private var hoverBackgroundColor: NSColor = .clear
    private var isHovered: Bool = false
    private var linkedHoverEdge: ChatRowQuickActionsBar.LinkedEdge = .none
    var onHoverChanged: ((ChatMessageCellView, Bool) -> Void)?
    var onPrepareForReuse: ((ChatMessageCellView) -> Void)?

    var message: ChatMessage? { currentMessage }

    func releaseMediaForBackgroundMode() {
        textView.clearEmoteOverlays()
        textView.textStorage?.setAttributedString(NSAttributedString())
    }

    private static let bookmarkAmberColor = RGBColor(hex: "#F59E0B").nsColor
    private static let bookmarkBadgeImage = NSImage(
        systemSymbolName: "bookmark.fill",
        accessibilityDescription: "Bookmarked"
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))

    func setHoverVisualState(hovered: Bool, linkedEdge: ChatRowQuickActionsBar.LinkedEdge) {
        isHovered = hovered
        linkedHoverEdge = hovered ? linkedEdge : .none
        layer?.backgroundColor = (hovered ? hoverBackgroundColor : baseBackgroundColor).cgColor
        bookmarkedBadge.isHidden = !isBookmarked || hovered
        updateLinkedVisualIndicators()
    }

    func clearHoverState() {
        guard isHovered || linkedHoverEdge != .none else { return }
        setHoverVisualState(hovered: false, linkedEdge: .none)
    }

    func inlineActionRectInSelf(pillSize: NSSize) -> NSRect {
        let actionY = max(0, min(4, floor((bounds.height - pillSize.height) * 0.5)))
        // Keep 20pt clear of the right edge so macOS's overlay scrollbar never touches the pill!
        return NSRect(
            x: max(4, bounds.width - pillSize.width - 20),
            y: actionY,
            width: pillSize.width,
            height: pillSize.height
        )
    }

    /// True if placing the action pill inline at `rectInCell` would overlap (or crowd) any rendered glyphs/emotes.
    func doesInlineActionRectOverlapText(_ rectInCell: NSRect) -> Bool {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return false }
        lm.ensureLayout(for: tc)
        let glyphCount = lm.numberOfGlyphs
        guard glyphCount > 0 else { return false }

        // Add a small breathing margin on the left so the pill never crowds the end of a message.
        let paddedInCell = NSRect(
            x: rectInCell.minX - 8,
            y: rectInCell.minY - 2,
            width: rectInCell.width + 12,
            height: rectInCell.height + 4
        )
        let rectInText = textView.convert(paddedInCell, from: self)
        let origin = textView.textContainerOrigin
        var overlaps = false

        lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: glyphCount)) { _, usedRect, _, _, stop in
            var lineBox = usedRect
            lineBox.origin.x += origin.x
            lineBox.origin.y += origin.y
            if lineBox.intersects(rectInText) {
                overlaps = true
                stop.pointee = true
            }
        }
        return overlaps
    }

    private func updateLinkedVisualIndicators() {
        let isExternallyLinked = isHovered && (linkedHoverEdge == .top || linkedHoverEdge == .bottom)
        if isExternallyLinked, let palette = currentPalette {
            let linkColor = palette.accent.nsColor.withAlphaComponent(palette.isDark ? 0.72 : 0.62)
            linkedEdgeLine.isHidden = false
            linkedEdgeLine.layer?.backgroundColor = linkColor.cgColor
            layoutLinkedEdgeLine()

            if !hasMessageAccentColor && !isBookmarked {
                accentBar.isHidden = false
                accentBar.layer?.backgroundColor = linkColor.cgColor
            }
        } else {
            linkedEdgeLine.isHidden = true
            if !hasMessageAccentColor {
                accentBar.isHidden = !isBookmarked
                if isBookmarked {
                    accentBar.layer?.backgroundColor = Self.bookmarkAmberColor.withAlphaComponent(0.85).cgColor
                }
            }
        }
    }

    private func layoutLinkedEdgeLine() {
        let thickness: CGFloat = 1.25
        switch linkedHoverEdge {
        case .top:
            linkedEdgeLine.frame = NSRect(x: 0, y: 0, width: bounds.width, height: thickness)
        case .bottom:
            linkedEdgeLine.frame = NSRect(x: 0, y: max(0, bounds.height - thickness), width: bounds.width, height: thickness)
        case .none, .inline:
            linkedEdgeLine.frame = .zero
        }
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.masksToBounds = true

        accentBar.wantsLayer = true
        addSubview(accentBar)

        addSubview(textView)

        dividerLine.wantsLayer = true
        addSubview(dividerLine)

        linkedEdgeLine.wantsLayer = true
        linkedEdgeLine.isHidden = true
        addSubview(linkedEdgeLine)

        bookmarkedBadge.image = Self.bookmarkBadgeImage
        bookmarkedBadge.contentTintColor = Self.bookmarkAmberColor
        bookmarkedBadge.imageScaling = .scaleNone
        bookmarkedBadge.isHidden = true
        addSubview(bookmarkedBadge)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onPrepareForReuse?(self)
        textView.clearEmoteOverlays()
        bookmarkedBadge.isHidden = true
        linkedEdgeLine.isHidden = true
        isHovered = false
        linkedHoverEdge = .none
        isBookmarked = false
        hasMessageAccentColor = false
        currentMessage = nil
    }

    func configure(
        message: ChatMessage,
        attributedString: NSAttributedString,
        rowIndex: Int,
        settings: AppSettings,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        callbacks: ChatMessageInteractionCallbacks
    ) {
        self.currentMessage = message
        self.currentPalette = palette
        self.currentVerticalPadding = settings.density.verticalPadding
        self.callbacks = callbacks

        var rowColor: NSColor = (settings.alternatingRowBackgrounds && rowIndex % 2 == 1)
            ? palette.alternatingRow.nsColor
            : .clear
        var accentColor: NSColor? = nil

        if let customHL = message.highlightColor {
            rowColor = customHL.nsColor
            accentColor = customHL.nsColor.withAlphaComponent(0.95)
        } else if message.flags.contains(.mention) {
            rowColor = palette.mentionBackground.nsColor
            accentColor = palette.accent.nsColor
        } else if message.flags.contains(.subscription) {
            rowColor = palette.subBackground.nsColor
            accentColor = palette.accent.nsColor
        } else if message.flags.contains(.announcement) {
            rowColor = palette.announcementBackground.nsColor
            accentColor = palette.link.nsColor
        } else if message.flags.contains(.firstMessage) {
            rowColor = palette.firstMessageBackground.nsColor
            accentColor = RGBColor(hex: "#10B981").nsColor
        } else if message.flags.contains(.highlighted) {
            rowColor = palette.mentionBackground.nsColor
            accentColor = palette.accent.nsColor
        }

        baseBackgroundColor = rowColor
        hoverBackgroundColor = palette.hoverRow.nsColor
        // Historical dimming is already applied in ChatAttributedStringBuilder; avoid double-dimming textView alpha.
        textView.alphaValue = 1.0
        layer?.backgroundColor = (isHovered ? hoverBackgroundColor : baseBackgroundColor).cgColor

        if let accentColor {
            hasMessageAccentColor = true
            accentBar.isHidden = false
            accentBar.layer?.backgroundColor = accentColor.cgColor
        } else {
            hasMessageAccentColor = false
            accentBar.isHidden = true
        }

        dividerLine.isHidden = !settings.showMessageDividers
        dividerLine.layer?.backgroundColor = palette.border.nsColor.withAlphaComponent(0.45).cgColor

        setBookmarked(callbacks.isMessageBookmarked(message.id))
        updateLinkedVisualIndicators()

        textView.currentPalette = palette
        textView.textStorage?.setAttributedString(attributedString)
        textView.onUsernameClicked = { [weak self] username, anchorView, anchorRect in
            guard let self, let msg = self.currentMessage else { return }
            self.callbacks?.onClickUsername(username, msg, anchorView, anchorRect)
        }
        textView.onLinkClicked = { url in
            if SafeURL.isHTTPOrHTTPS(url) {
                NSWorkspace.shared.open(url)
            }
        }
        textView.onEmoteClicked = { [weak self] stack, anchorView, anchorRect in
            self?.callbacks?.onClickEmote(stack, anchorView, anchorRect)
        }
        textView.onFocusRequested = { [weak self] in
            self?.callbacks?.onFocusSplit()
        }

        layoutChildren()
        textView.scheduleEmoteOverlaySync(emoteManager: emoteManager, animate: settings.animateEmotes)
    }

    override func layout() {
        super.layout()
        layoutChildren()
    }

    private func layoutChildren() {
        let padV = currentVerticalPadding
        let leftInset = Self.horizontalLeftInset
        let rightInset = Self.horizontalRightInset
        let textWidth = max(40, bounds.width - leftInset - rightInset)
        let textHeight = max(14, bounds.height - padV * 2)

        accentBar.frame = NSRect(x: 0, y: 1, width: 3, height: max(0, bounds.height - 2))
        let rawTextFrame = NSRect(x: leftInset, y: padV, width: textWidth, height: textHeight)
        let targetTextFrame = window != nil
            ? backingAlignedRect(rawTextFrame, options: .alignAllEdgesNearest)
            : rawTextFrame
        let widthChanged = abs(textView.frame.width - textWidth) >= 0.5
        if textView.frame != targetTextFrame {
            textView.frame = targetTextFrame
            textView.textContainer?.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
            if widthChanged {
                if let tc = textView.textContainer {
                    textView.layoutManager?.ensureLayout(for: tc)
                }
                textView.needsDisplay = true
            }
        }
        dividerLine.frame = NSRect(x: leftInset, y: max(0, bounds.height - 0.5), width: max(0, bounds.width - leftInset - rightInset), height: 0.5)
        layoutLinkedEdgeLine()

        let badgeSize: CGFloat = 14
        bookmarkedBadge.frame = NSRect(
            x: max(4, bounds.width - badgeSize - 10),
            y: max(2, floor((bounds.height - badgeSize) * 0.5)),
            width: badgeSize,
            height: badgeSize
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    func setBookmarked(_ bookmarked: Bool) {
        self.isBookmarked = bookmarked
        bookmarkedBadge.isHidden = !bookmarked || isHovered
        updateLinkedVisualIndicators()
    }

    func refreshBookmarkState() {
        guard let msg = currentMessage else { return }
        let bookmarked = callbacks?.isMessageBookmarked(msg.id) ?? false
        if bookmarked != isBookmarked {
            setBookmarked(bookmarked)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(self, true)
    }

    override func mouseExited(with event: NSEvent) {
        InstantTooltipHUD.shared.hide()
        onHoverChanged?(self, false)
    }

    override func mouseDown(with event: NSEvent) {
        callbacks?.onFocusSplit()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        buildContextMenu()
    }

    /// Complete right-click context menu anywhere on the message row.
    private func buildContextMenu() -> NSMenu? {
        guard let msg = currentMessage, !msg.isSystemOnly else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Reply to @\(msg.displayName)", action: #selector(handleReply), keyEquivalent: "").target = self
        menu.addItem(withTitle: isBookmarked ? "Remove Bookmark" : "Bookmark Message", action: #selector(handleBookmark), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Inspect \(msg.displayName)", action: #selector(handleInspectUser), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy Message", action: #selector(handleCopy), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Copy Username", action: #selector(handleCopyUsername), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let isHL = callbacks?.isUserHighlighted(msg.username) ?? false
        let isIgn = callbacks?.isUserIgnored(msg.username) ?? false
        menu.addItem(withTitle: isHL ? "Remove Highlight @\(msg.displayName)" : "Highlight @\(msg.displayName)", action: #selector(handleHighlightUser), keyEquivalent: "").target = self
        menu.addItem(withTitle: isIgn ? "Unignore @\(msg.displayName)" : "Ignore @\(msg.displayName)", action: #selector(handleIgnoreUser), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Twitch Profile", action: #selector(handleOpenProfile), keyEquivalent: "").target = self
        return menu
    }

    @objc private func handleReply() {
        guard let msg = currentMessage else { return }
        callbacks?.onReply(msg)
    }

    @objc private func handleBookmark() {
        guard let msg = currentMessage else { return }
        callbacks?.onBookmarkMessage(msg)
        let nowBookmarked = callbacks?.isMessageBookmarked(msg.id) ?? !isBookmarked
        setBookmarked(nowBookmarked)
    }

    @objc private func handleCopy() {
        guard let msg = currentMessage else { return }
        callbacks?.onCopyMessage(msg)
    }

    @objc private func handleCopyUsername() {
        guard let msg = currentMessage else { return }
        callbacks?.onCopyUsername(msg.displayName)
    }

    @objc private func handleInspectUser() {
        guard let msg = currentMessage else { return }
        callbacks?.onClickUsername(msg.username, msg, textView, NSRect(x: 16, y: 4, width: 80, height: 18))
    }

    @objc private func handleHighlightUser() {
        guard let msg = currentMessage else { return }
        callbacks?.onHighlightUser(msg.username)
    }

    @objc private func handleIgnoreUser() {
        guard let msg = currentMessage else { return }
        callbacks?.onIgnoreUser(msg.username)
    }

    @objc private func handleOpenProfile() {
        guard let msg = currentMessage,
              let url = SafeURL.twitchProfileURL(for: msg.username) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Main High-Perf AppKit Chat Feed Container

private final class PausePillButton: NSButton {
    private var tracking: NSTrackingArea?
    private var isPointerInside = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func resetHover() {
        if isPointerInside {
            isPointerInside = false
            layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            PointerCursorCoordinator.shared.exitArrow(self)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = tracking { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isPointerInside {
            isPointerInside = false
            PointerCursorCoordinator.shared.exitArrow(self)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        isPointerInside = true
        alphaValue = 1.0
        layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        PointerCursorCoordinator.shared.enterArrow(self)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerInside = false
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        PointerCursorCoordinator.shared.exitArrow(self)
    }
}

/// Clip view that mathematically prevents any horizontal scroll offset (trackpad swipe, drag-select, or resize).
private final class VerticalOnlyClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        rect.origin.x = 0
        return rect
    }

    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        var locked = newOrigin
        locked.x = 0
        super.setBoundsOrigin(locked)
    }

    override func scroll(to newOrigin: NSPoint) {
        var locked = newOrigin
        locked.x = 0
        super.scroll(to: locked)
    }
}

/// Scroll view locked strictly to vertical scrolling:
/// strips ALL horizontal deltas (Axis 2) at the CGEvent level BEFORE AppKit responsive scrolling
/// ever sees them — eliminating horizontal panning, elastic rubber-banding, and snap-back completely.
private final class VerticalOnlyScrollView: NSScrollView {
    /// True strictly while processing an explicit user trackpad/mouse scroll wheel event.
    private(set) var isHandlingUserScrollWheel: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let clip = VerticalOnlyClipView(frame: bounds)
        clip.drawsBackground = true
        self.contentView = clip
        self.hasHorizontalScroller = false
        self.horizontalScrollElasticity = .none
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func scrollWheel(with event: NSEvent) {
        let dx = abs(event.scrollingDeltaX)
        let dy = abs(event.scrollingDeltaY)

        // Drop horizontal-dominant swipes entirely (except gesture end/cancel phases so vertical inertia never stalls)
        if dx > 0 && dy < 0.01 && event.phase != .ended && event.phase != .cancelled && event.momentumPhase != .ended {
            return
        }
        if dx > dy * 1.8 && dy < 2.0 && event.phase != .ended && event.phase != .cancelled && event.momentumPhase != .ended {
            return
        }

        isHandlingUserScrollWheel = true
        defer { isHandlingUserScrollWheel = false }

        // Strip horizontal scroll deltas from the CGEvent copy so AppKit's fluid/responsive
        // scroll recognizer NEVER nudges or rubber-bands the horizontal axis.
        if dx > 0 || abs(event.deltaX) > 0, let cgCopy = event.cgEvent?.copy() {
            cgCopy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: 0)
            cgCopy.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: 0)
            cgCopy.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: 0)
            if let verticalEvent = NSEvent(cgEvent: cgCopy) {
                super.scrollWheel(with: verticalEvent)
                return
            }
        }

        super.scrollWheel(with: event)
    }
}

/// Table view subclass that reports clicks on empty background space (below rows, empty channels, margins)
/// so clicking anywhere inside an unfocused split pane immediately focuses it.
private final class FocusAwareTableView: NSTableView {
    var onFocusRequested: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        onFocusRequested?()
        super.mouseDown(with: event)
    }
}

@MainActor
public final class ChatFeedContainerView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let scrollView = VerticalOnlyScrollView()
    private let tableView = FocusAwareTableView()
    private let quickActionsBar = ChatRowQuickActionsBar()
    private let pausePillButton = PausePillButton()

    private var channel: ChannelModel
    private var settings: AppSettings
    private var palette: ThemePalette
    private let emoteManager: EmoteManager
    private var filterQuery: MessageFilterQuery = MessageFilterQuery("")
    private var searchHighlight: String = ""
    private var callbacks: ChatMessageInteractionCallbacks

    private var filteredIndices: [Int]? = nil // nil means direct O(1) ring buffer access
    private var lastRevision: UInt64 = .max
    private var lastTotalAppended: UInt64 = 0
    private var lastKnownRowCount: Int = 0
    private var lastStyleHash: Int = 0
    private var lastMeasuredWidth: CGFloat = 0

    // Scroll pause state
    private var isScrollPaused: Bool = false
    private var isHoverPaused: Bool = false
    private var pausedUnreadCount: Int = 0
    private var isProgrammaticScroll: Bool = false
    private var isUserLiveScrolling: Bool = false
    private var lastObservedScrollY: CGFloat = 0
    private var hoverTrackingArea: NSTrackingArea?
    private weak var activeHoveredCell: ChatMessageCellView?
    private var hoverHideWorkItem: DispatchWorkItem?

    // High-speed caches keyed by messageID
    private struct RowHeightEntry {
        var measuredWidth: CGFloat
        var height: CGFloat
        /// When non-nil, the entire message fit on 1 line with this pixel width,
        /// so any container width >= singleLineWidth reuses `height` in O(1) with ZERO TextKit work!
        var singleLineWidth: CGFloat?
    }

    private var attrStringCache: [String: NSAttributedString] = [:]
    private var heightCache: [String: RowHeightEntry] = [:]
    private let measuringTextStorage = NSTextStorage()
    private let measuringLayoutManager = NSLayoutManager()
    private let measuringTextContainer = NSTextContainer()

    private var mediaReloadWorkItem: DispatchWorkItem?
    private var pendingMediaFlushDeadline: CFAbsoluteTime?
    private var resizeSettleWorkItem: DispatchWorkItem?
    private var pendingLoadedMediaKeys: Set<String> = []
    private var pendingWildcardMediaReload: Bool = false
    private var didSubscribeMediaNotification = false
    private var channelSubscription: AnyCancellable?
    private var subscribedChannelID: String?
    private var isTabVisible: Bool = true
    private var needsSyncOnBecomeVisible: Bool = false

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public init(
        channel: ChannelModel,
        settings: AppSettings,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        isTabVisible: Bool = true,
        callbacks: ChatMessageInteractionCallbacks
    ) {
        self.channel = channel
        self.settings = settings
        self.palette = palette
        self.emoteManager = emoteManager
        self.isTabVisible = isTabVisible
        self.callbacks = callbacks
        super.init(frame: .zero)

        measuringTextContainer.lineFragmentPadding = 0
        measuringLayoutManager.addTextContainer(measuringTextContainer)
        measuringTextStorage.addLayoutManager(measuringLayoutManager)

        setupViews()
        setupNotifications()
        self.isHidden = !isTabVisible
        update(
            channel: channel,
            settings: settings,
            palette: palette,
            filterQuery: filterQuery,
            searchHighlight: searchHighlight,
            isTabVisible: isTabVisible,
            callbacks: callbacks
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    deinit {
        channelSubscription?.cancel()
        channelSubscription = nil
        mediaReloadWorkItem?.cancel()
        resizeSettleWorkItem?.cancel()
        hoverHideWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private func setupViews() {
        wantsLayer = true

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.drawsBackground = true
        scrollView.contentView.postsBoundsChangedNotifications = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MessageColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.focusRingType = .none
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.usesAutomaticRowHeights = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.autoresizingMask = [.width]
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onFocusRequested = { [weak self] in
            self?.callbacks.onFocusSplit()
        }

        scrollView.documentView = tableView
        addSubview(scrollView)

        quickActionsBar.onReply = { [weak self] msg in
            self?.callbacks.onFocusSplit()
            self?.callbacks.onReply(msg)
        }
        quickActionsBar.onBookmark = { [weak self] msg in
            guard let self else { return }
            self.callbacks.onFocusSplit()
            self.callbacks.onBookmarkMessage(msg)
            let nowBookmarked = self.callbacks.isMessageBookmarked(msg.id)
            self.quickActionsBar.setBookmarked(nowBookmarked)
            self.activeHoveredCell?.refreshBookmarkState()
        }
        quickActionsBar.onCopy = { [weak self] msg in
            self?.callbacks.onFocusSplit()
            self?.callbacks.onCopyMessage(msg)
        }
        quickActionsBar.onFocusRequested = { [weak self] in
            self?.callbacks.onFocusSplit()
        }
        quickActionsBar.onPointerEntered = { [weak self] in
            self?.hoverHideWorkItem?.cancel()
            self?.hoverHideWorkItem = nil
        }
        quickActionsBar.onPointerExited = { [weak self] in
            self?.handleQuickActionsBarExited()
        }
        addSubview(quickActionsBar)

        pausePillButton.isBordered = false
        pausePillButton.wantsLayer = true
        pausePillButton.layer?.cornerRadius = 15
        pausePillButton.layer?.borderWidth = 0.75
        pausePillButton.layer?.shadowColor = NSColor.black.cgColor
        pausePillButton.layer?.shadowOpacity = 0.35
        pausePillButton.layer?.shadowRadius = 8
        pausePillButton.layer?.shadowOffset = CGSize(width: 0, height: -2)
        pausePillButton.target = self
        pausePillButton.action = #selector(resumeLiveScroll)
        pausePillButton.isHidden = true
        addSubview(pausePillButton)
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleScrollBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillStartLiveScroll),
            name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEndLiveScroll),
            name: NSScrollView.didEndLiveScrollNotification,
            object: scrollView
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleBookmarksDidChange),
            name: BookmarkStore.didChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppResignActive),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidEnterHeadlessBackgroundMode),
            name: .chatterDidEnterHeadlessBackgroundMode,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidExitHeadlessBackgroundMode),
            name: .chatterDidExitHeadlessBackgroundMode,
            object: nil
        )
    }

    @objc private func handleAppResignActive() {
        clearActiveHover()
    }

    @objc private func handleDidEnterHeadlessBackgroundMode() {
        clearActiveHover()
        mediaReloadWorkItem?.cancel()
        mediaReloadWorkItem = nil
        pendingMediaFlushDeadline = nil
        pendingLoadedMediaKeys.removeAll(keepingCapacity: true)
        pendingWildcardMediaReload = false
        invalidateAllCaches()
        tableView.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? ChatMessageCellView {
                cell.releaseMediaForBackgroundMode()
            }
        }
    }

    @objc private func handleDidExitHeadlessBackgroundMode() {
        invalidateAllCaches()
        if !isTabVisible {
            needsSyncOnBecomeVisible = true
            return
        }
        fullReloadPreservingScroll(wasAtBottom: !isEffectivelyPaused, channelChanged: false)
        EmoteAnimationClock.shared.resumeIfNeeded()
    }

    @objc private func handleBookmarksDidChange() {
        tableView.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? ChatMessageCellView {
                cell.refreshBookmarkState()
            }
        }
        if !quickActionsBar.isHidden, let msg = activeHoveredCell?.message {
            quickActionsBar.setBookmarked(callbacks.isMessageBookmarked(msg.id))
        }
    }

    public func update(
        channel: ChannelModel,
        settings: AppSettings,
        palette: ThemePalette,
        filterQuery: MessageFilterQuery,
        searchHighlight: String,
        isTabVisible: Bool = true,
        callbacks: ChatMessageInteractionCallbacks
    ) {
        let wasVisible = self.isTabVisible
        self.isTabVisible = isTabVisible
        let becameVisible = (!wasVisible && isTabVisible)

        if self.isHidden != !isTabVisible {
            self.isHidden = !isTabVisible
        }

        // Hook up emote-loaded observer and direct ChannelModel message subscription once per channel
        ensureMediaObserverRegistered()

        let channelChanged = self.channel.id != channel.id
        let filterChanged = self.filterQuery != filterQuery || self.searchHighlight != searchHighlight
        let newStyleHash = computeStyleHash(settings: settings, searchHighlight: searchHighlight)
        let styleChanged = newStyleHash != lastStyleHash
        let revisionChanged = channel.revision != lastRevision

        self.channel = channel
        self.settings = settings
        self.palette = palette
        self.filterQuery = filterQuery
        self.searchHighlight = searchHighlight
        self.callbacks = callbacks
        subscribeToChannelIfNeeded(channel)

        // If user disabled pauseOnHover while hovered, release hover-pause immediately.
        if !settings.pauseOnHover && isHoverPaused {
            isHoverPaused = false
            updatePausePill()
        }

        // Zero-CPU suspension when tab is hidden: keep caches 100% warm in RAM and defer all table work until visible!
        if !isTabVisible {
            if wasVisible {
                InstantTooltipHUD.shared.hide()
                clearActiveHover()
            }
            if isHoverPaused {
                isHoverPaused = false
                updatePausePill()
            }
            if channelChanged || styleChanged || filterChanged || revisionChanged {
                needsSyncOnBecomeVisible = true
            }
            return
        }

        if becameVisible {
            EmoteAnimationClock.shared.resumeIfNeeded()
        }

        let hadDeferredSync = needsSyncOnBecomeVisible
        needsSyncOnBecomeVisible = false

        // If tab just became visible and had pending media loads while hidden, flush ONLY affected rows now!
        if becameVisible && (pendingWildcardMediaReload || !pendingLoadedMediaKeys.isEmpty) {
            schedulePendingMediaFlush(delay: 0.01)
        }

        // Fast early exit when nothing changed (< 0.01ms warm tab switch!)
        if !channelChanged && !styleChanged && !filterChanged && !revisionChanged && !hadDeferredSync {
            if becameVisible {
                let currentW = floor(bounds.width)
                if currentW > 40 && abs(currentW - lastMeasuredWidth) >= 1.0 {
                    let prevW = lastMeasuredWidth
                    lastMeasuredWidth = currentW
                    reflowVisibleRowsForWidthChange(newWidth: currentW, previousWidth: prevW)
                } else if !isEffectivelyPaused {
                    scrollToBottom()
                }
            }
            return
        }

        EmoteAnimationClock.shared.isEnabled = settings.animateEmotes

        // Match scrollview scrollbar appearance to dark/light theme!
        let desiredAppearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        if scrollView.appearance != desiredAppearance {
            scrollView.appearance = desiredAppearance
            tableView.appearance = desiredAppearance
        }
        scrollView.scrollerStyle = .overlay
        scrollView.backgroundColor = palette.chatBackground.nsColor
        layer?.backgroundColor = palette.chatBackground.nsColor.cgColor

        syncTableWithChannel(
            channelChanged: channelChanged,
            styleChanged: styleChanged,
            filterChanged: filterChanged,
            newStyleHash: newStyleHash
        )
    }

    private func subscribeToChannelIfNeeded(_ target: ChannelModel) {
        let targetID = target.id
        guard subscribedChannelID != targetID || channelSubscription == nil else { return }
        subscribedChannelID = targetID
        channelSubscription = target.messageUpdates.sink { [weak self] _ in
            guard let self else { return }
            self.handleChannelMessagesUpdated()
        }
    }

    /// Direct live-chat update path bypassing SwiftUI body re-evaluation completely.
    private func handleChannelMessagesUpdated() {
        guard channel.revision != lastRevision else { return }
        if !isTabVisible {
            needsSyncOnBecomeVisible = true
            return
        }
        syncTableWithChannel(
            channelChanged: false,
            styleChanged: false,
            filterChanged: false,
            newStyleHash: lastStyleHash
        )
    }

    private func syncTableWithChannel(
        channelChanged: Bool,
        styleChanged: Bool,
        filterChanged: Bool,
        newStyleHash: Int
    ) {
        let delta = channel.lastDelta
        let isConsecutiveIncremental = !channelChanged
            && !styleChanged
            && !filterChanged
            && filterQuery.isEmpty
            && delta.revision == lastRevision &+ 1
            && !delta.requiresFullReload

        // Safe unsigned subtraction: when swapping/switching channels, the new channel may have
        // fewer totalAppended messages than the previous channel (which previously underflowed UInt64 -> Int crash!).
        let newDelta: Int = (!channelChanged && channel.messages.totalAppended >= lastTotalAppended)
            ? Int(min(UInt64(Int.max), channel.messages.totalAppended - lastTotalAppended))
            : 0
        lastTotalAppended = channel.messages.totalAppended
        lastRevision = channel.revision
        lastStyleHash = newStyleHash

        if channelChanged {
            isScrollPaused = false
            isHoverPaused = false
            pausedUnreadCount = 0
            invalidateAllCaches()
        } else if styleChanged || filterChanged {
            invalidateAllCaches()
        }

        if !filterQuery.isEmpty {
            rebuildFilteredIndices()
        } else {
            filteredIndices = nil
        }

        let wasAtBottom = !isEffectivelyPaused
        if isEffectivelyPaused && newDelta > 0 && !channelChanged {
            pausedUnreadCount += newDelta
        }

        if isConsecutiveIncremental && !delta.modifiedRows.isEmpty && delta.insertedAtEnd == 0 && delta.evictedFromStart == 0 {
            // In-place message deletion / timeout / emote retokenize update: reload ONLY the affected rows!
            let validIndices = IndexSet(delta.modifiedRows.filter { $0 >= 0 && $0 < rowCount })
            for idx in validIndices {
                if let msg = message(at: idx) {
                    attrStringCache.removeValue(forKey: msg.id)
                    heightCache.removeValue(forKey: msg.id)
                }
            }
            if !validIndices.isEmpty {
                let anchor = capturePausedScrollAnchor()
                isProgrammaticScroll = true
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                tableView.reloadData(forRowIndexes: validIndices, columnIndexes: IndexSet(integer: 0))
                tableView.noteHeightOfRows(withIndexesChanged: validIndices)
                NSAnimationContext.endGrouping()
                isProgrammaticScroll = false
                if wasAtBottom {
                    scrollToBottom()
                } else {
                    restorePausedScrollAnchor(anchor)
                }
            }
        } else if isConsecutiveIncremental && (delta.insertedAtEnd > 0 || delta.evictedFromStart > 0) && lastKnownRowCount >= delta.evictedFromStart {
            // TRUE O(delta) INCREMENTAL UPDATE — existing visible rows are NEVER touched!
            let expectedFinalCount = lastKnownRowCount - delta.evictedFromStart + delta.insertedAtEnd
            if expectedFinalCount == rowCount {
                let savedOriginY = scrollView.contentView.bounds.origin.y
                var evictedHeight: CGFloat = 0
                if delta.evictedFromStart > 0 && isEffectivelyPaused {
                    for r in 0..<delta.evictedFromStart {
                        evictedHeight += tableView.rect(ofRow: r).height
                    }
                }

                isProgrammaticScroll = true
                tableView.beginUpdates()
                if delta.evictedFromStart > 0 {
                    tableView.removeRows(at: IndexSet(integersIn: 0..<delta.evictedFromStart), withAnimation: [])
                }
                if delta.insertedAtEnd > 0 {
                    let insertStart = lastKnownRowCount - delta.evictedFromStart
                    tableView.insertRows(at: IndexSet(integersIn: insertStart..<(insertStart + delta.insertedAtEnd)), withAnimation: [])
                }
                tableView.endUpdates()
                isProgrammaticScroll = false

                if wasAtBottom {
                    scrollToBottom()
                } else if evictedHeight > 0 {
                    isProgrammaticScroll = true
                    scrollView.contentView.scroll(to: NSPoint(x: 0, y: max(0, savedOriginY - evictedHeight)))
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                    isProgrammaticScroll = false
                }
            } else {
                fullReloadPreservingScroll(wasAtBottom: wasAtBottom, channelChanged: channelChanged)
            }
        } else {
            fullReloadPreservingScroll(wasAtBottom: wasAtBottom, channelChanged: channelChanged)
        }

        lastKnownRowCount = rowCount
        updatePausePill()
    }

    private func ensureMediaObserverRegistered() {
        // Hook up emote-loaded refresh callback once (always dispatch onto Main thread with the loaded media key
        // so ONLY rows referencing that exact emote or badge reload — zero global cache wipes or cross-pane flicker!)
        if emoteManager.onMediaLoaded == nil {
            emoteManager.onMediaLoaded = { loadedKey in
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: .chatterEmoteMediaLoaded,
                        object: nil,
                        userInfo: ["key": loadedKey]
                    )
                }
            }
        }
        if !didSubscribeMediaNotification {
            didSubscribeMediaNotification = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleEmoteMediaLoaded(_:)),
                name: .chatterEmoteMediaLoaded,
                object: nil
            )
        }
    }

    private func fullReloadPreservingScroll(wasAtBottom: Bool, channelChanged: Bool) {
        let savedAnchorY = scrollView.contentView.bounds.origin.y
        isProgrammaticScroll = true
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        tableView.reloadData()
        NSAnimationContext.endGrouping()
        isProgrammaticScroll = false

        if wasAtBottom {
            scrollToBottom()
        } else if !channelChanged {
            isProgrammaticScroll = true
            let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, savedAnchorY))))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
        }
    }

    private func capturePausedScrollAnchor() -> (row: Int, offsetFromBottom: CGFloat)? {
        guard isEffectivelyPaused else { return nil }
        let count = rowCount
        let visibleRange = tableView.rows(in: scrollView.contentView.bounds)
        guard count > 0, visibleRange.length > 0 else { return nil }
        let row = min(count - 1, visibleRange.location + visibleRange.length - 1)
        let rowRect = tableView.rect(ofRow: row)
        return (row, scrollView.contentView.bounds.maxY - rowRect.maxY)
    }

    private func restorePausedScrollAnchor(_ anchor: (row: Int, offsetFromBottom: CGFloat)?) {
        guard let anchor, anchor.row >= 0, anchor.row < rowCount else { return }
        let newRect = tableView.rect(ofRow: anchor.row)
        let maxY = max(0, tableView.bounds.height - scrollView.contentView.bounds.height)
        let targetY = min(maxY, max(0, newRect.maxY + anchor.offsetFromBottom - scrollView.contentView.bounds.height))
        isProgrammaticScroll = true
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        isProgrammaticScroll = false
    }

    @objc private func handleEmoteMediaLoaded(_ notification: Notification) {
        if let scopedChannel = notification.userInfo?["channel"] as? String,
           scopedChannel.lowercased() != channel.id.lowercased() {
            return
        }
        if let key = notification.userInfo?["key"] as? String {
            pendingLoadedMediaKeys.insert(key)
        } else {
            pendingWildcardMediaReload = true
        }

        // Hidden background tabs accumulate loaded keys with zero table churn until switched to!
        guard isTabVisible else { return }
        schedulePendingMediaFlush(delay: 0.032)
    }

    private func schedulePendingMediaFlush(delay: TimeInterval) {
        // Bounded throttle (not resetting debounce!): coalesce burst arrivals within `delay`
        // without starving paint updates when multiple panes finish decoding emotes continuously.
        let now = CFAbsoluteTimeGetCurrent()
        let desiredDeadline = now + delay
        if let existingDeadline = pendingMediaFlushDeadline,
           mediaReloadWorkItem != nil,
           existingDeadline <= desiredDeadline + 0.005 {
            return
        }
        mediaReloadWorkItem?.cancel()
        pendingMediaFlushDeadline = desiredDeadline
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.mediaReloadWorkItem = nil
            self.pendingMediaFlushDeadline = nil
            guard self.isTabVisible else { return }
            let loadedKeys = self.pendingLoadedMediaKeys
            let wildcard = self.pendingWildcardMediaReload
            self.pendingLoadedMediaKeys.removeAll(keepingCapacity: true)
            self.pendingWildcardMediaReload = false

            guard wildcard || !loadedKeys.isEmpty else { return }

            let count = self.rowCount
            guard count > 0 else { return }

            let visibleRows = self.tableView.rows(in: self.scrollView.contentView.bounds)
            let visStart = visibleRows.location
            let visEnd = visibleRows.location + visibleRows.length
            var affectedVisible = IndexSet()

            let hasBadgeKeys = !wildcard && loadedKeys.contains(where: { $0.hasPrefix("badge:") })
            for i in 0..<count {
                guard let msg = self.message(at: i) else { continue }
                let matches = wildcard
                    ? self.messageHasMedia(msg)
                    : self.messageReferencesAnyMediaKey(msg, keys: loadedKeys, checkBadges: hasBadgeKeys)
                guard matches else { continue }
                self.attrStringCache.removeValue(forKey: msg.id)
                self.heightCache.removeValue(forKey: msg.id)
                if visibleRows.length > 0 && i >= visStart && i < visEnd {
                    affectedVisible.insert(i)
                }
            }

            guard !affectedVisible.isEmpty else { return }

            let wasLive = !self.isEffectivelyPaused
            let anchor = self.capturePausedScrollAnchor()
            self.isProgrammaticScroll = true
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            self.tableView.reloadData(forRowIndexes: affectedVisible, columnIndexes: IndexSet(integer: 0))
            self.tableView.noteHeightOfRows(withIndexesChanged: affectedVisible)
            NSAnimationContext.endGrouping()
            self.isProgrammaticScroll = false

            if wasLive {
                self.scrollToBottom()
            } else {
                self.restorePausedScrollAnchor(anchor)
            }
        }
        mediaReloadWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func messageReferencesAnyMediaKey(_ msg: ChatMessage, keys: Set<String>, checkBadges: Bool) -> Bool {
        if checkBadges && settings.showBadges && !msg.badges.isEmpty {
            for ref in msg.badges {
                if let badge = emoteManager.badge(for: ref, channel: msg.channel),
                   keys.contains(ChatAttributedStringBuilder.badgeMediaKey(for: badge)) {
                    return true
                }
            }
        }
        for seg in msg.segments {
            if case .emote(let emote, let overlays) = seg {
                if keys.contains(emote.cacheKey) { return true }
                for ov in overlays where keys.contains(ov.cacheKey) {
                    return true
                }
            }
        }
        return false
    }

    private func messageHasMedia(_ msg: ChatMessage) -> Bool {
        if !msg.badges.isEmpty { return true }
        for seg in msg.segments {
            if case .emote = seg { return true }
        }
        return false
    }

    public override func layout() {
        super.layout()
        let wasProgrammatic = isProgrammaticScroll
        isProgrammaticScroll = true
        defer { isProgrammaticScroll = wasProgrammatic }

        scrollView.frame = bounds
        let targetColW = max(80, floor(scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width))
        if let col = tableView.tableColumns.first, abs(col.width - targetColW) > 0.5 {
            col.width = targetColW
        }
        if abs(tableView.frame.width - targetColW) > 0.5 {
            var tf = tableView.frame
            tf.size.width = targetColW
            tableView.frame = tf
        }
        if scrollView.contentView.bounds.origin.x != 0 {
            var origin = scrollView.contentView.bounds.origin
            origin.x = 0
            scrollView.contentView.setBoundsOrigin(origin)
        }

        // Hidden background tabs skip ALL CoreText reflow & scroll work during window resize/zoom!
        // Leaving `lastMeasuredWidth` untouched ensures a single instant reflow when that tab becomes visible.
        guard isTabVisible else { return }

        let newWidth = floor(bounds.width)
        if abs(newWidth - lastMeasuredWidth) >= 1.0 && newWidth > 40 {
            let previousWidth = lastMeasuredWidth
            lastMeasuredWidth = newWidth
            reflowVisibleRowsForWidthChange(newWidth: newWidth, previousWidth: previousWidth)
        } else if !isEffectivelyPaused && rowCount > 0 {
            scrollToBottom()
        }

        layoutPausePill()
        repositionQuickActionsIfVisible()
    }

    public override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        settleOffscreenRowHeights()
    }

    /// Ultra-fast 120fps live reflow with zero stale/sparse rows after mounting, swapping, or resizing!
    private func reflowVisibleRowsForWidthChange(newWidth: CGFloat, previousWidth: CGFloat) {
        let count = rowCount
        guard count > 0 else { return }

        let wasLive = !isEffectivelyPaused
        let textWidth = currentTextWidth(forContainerWidth: newWidth)

        // On first real layout (previousWidth == 0, e.g. right after mounting or swapping panes),
        // invalidate any stale pre-layout heights (measured before bounds existed) and measure ALL rows cleanly!
        if previousWidth <= 40 {
            heightCache.removeAll(keepingCapacity: true)
            // Measure ONLY the bottom 70 rows synchronously for <3ms instant first mount;
            // remaining off-screen rows use an O(1) estimate and settle smoothly on idle/scroll!
            let start = max(0, count - 70)
            isProgrammaticScroll = true
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: start..<count))
            NSAnimationContext.endGrouping()
            isProgrammaticScroll = false
            relayoutVisibleCells()
            if wasLive {
                scrollToBottom()
            }
            if start > 0 {
                resizeSettleWorkItem?.cancel()
                let settle = DispatchWorkItem { [weak self] in
                    self?.settleOffscreenRowHeights()
                }
                resizeSettleWorkItem = settle
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: settle)
            }
            return
        }

        let visibleRange = tableView.rows(in: scrollView.contentView.bounds)
        let anchorRow: Int? = (!wasLive && visibleRange.length > 0)
            ? min(count - 1, visibleRange.location + visibleRange.length - 1)
            : nil
        let anchorOffsetFromBottom: CGFloat = anchorRow.map { r in
            let rowRect = tableView.rect(ofRow: r)
            return scrollView.contentView.bounds.maxY - rowRect.maxY
        } ?? 0

        // During live resize, re-layout visible rows + 30 overscan rows immediately.
        // If visibleRange is empty (mid-transition), anchor to the BOTTOM 60 rows (live end), not 0..<60!
        let startRow: Int
        let endRow: Int
        if visibleRange.length > 0 {
            startRow = max(0, visibleRange.location - 30)
            endRow = min(count, visibleRange.location + visibleRange.length + 30)
        } else {
            startRow = max(0, count - 60)
            endRow = count
        }

        var changedRows = IndexSet()
        for r in startRow..<endRow {
            guard let msg = message(at: r) else { continue }
            if rowNeedsHeightRecalc(msg: msg, textWidth: textWidth) {
                changedRows.insert(r)
            }
        }

        if !changedRows.isEmpty {
            isProgrammaticScroll = true
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: changedRows)
            NSAnimationContext.endGrouping()
            isProgrammaticScroll = false
        }
        relayoutVisibleCells()

        if wasLive {
            scrollToBottom()
        } else if let anchorRow, anchorRow < rowCount {
            let newRect = tableView.rect(ofRow: anchorRow)
            let targetY = max(0, newRect.maxY + anchorOffsetFromBottom - scrollView.contentView.bounds.height)
            isProgrammaticScroll = true
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false
        }

        // Always schedule a lightweight trailing settle pass for remaining off-screen rows once resize stops
        if count > (endRow - startRow) {
            resizeSettleWorkItem?.cancel()
            let settle = DispatchWorkItem { [weak self] in
                self?.settleOffscreenRowHeights()
            }
            resizeSettleWorkItem = settle
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: settle)
        }
    }

    private func relayoutVisibleCells() {
        let vis = tableView.rows(in: scrollView.contentView.bounds)
        guard vis.length > 0 else { return }
        for r in vis.location..<(vis.location + vis.length) {
            if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? ChatMessageCellView {
                cell.needsLayout = true
            }
        }
    }

    private func settleOffscreenRowHeights() {
        resizeSettleWorkItem?.cancel()
        resizeSettleWorkItem = nil
        let count = rowCount
        guard isTabVisible, count > 0, bounds.width > 40 else { return }

        let textWidth = currentTextWidth(forContainerWidth: floor(bounds.width))
        let wasLive = !isEffectivelyPaused
        // When following live chat at the bottom, only settle the recent tail (~90 rows);
        // older rows are measured lazily on-demand if the user scrolls up (eliminates resize stalls!).
        let startIdx = wasLive ? max(0, count - 90) : 0
        var staleRows = IndexSet()
        for r in startIdx..<count {
            guard let msg = message(at: r) else { continue }
            if rowNeedsHeightRecalc(msg: msg, textWidth: textWidth) {
                staleRows.insert(r)
            }
        }

        guard !staleRows.isEmpty else { return }
        let anchor = capturePausedScrollAnchor()
        isProgrammaticScroll = true
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        tableView.noteHeightOfRows(withIndexesChanged: staleRows)
        NSAnimationContext.endGrouping()
        isProgrammaticScroll = false
        relayoutVisibleCells()
        if wasLive {
            scrollToBottom()
        } else {
            restorePausedScrollAnchor(anchor)
        }
    }

    @inline(__always)
    private func currentTextWidth(forContainerWidth containerW: CGFloat) -> CGFloat {
        max(60, containerW - ChatMessageCellView.horizontalLeftInset - ChatMessageCellView.horizontalRightInset)
    }

    @inline(__always)
    private func rowNeedsHeightRecalc(msg: ChatMessage, textWidth: CGFloat) -> Bool {
        guard let cached = heightCache[msg.id] else { return true }
        if abs(cached.measuredWidth - textWidth) < 1.0 { return false }
        if let slw = cached.singleLineWidth, slw <= textWidth {
            // Single-line row still fits comfortably at new width — height cannot change!
            return false
        }
        return true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        guard isTabVisible else { return }
        if settings.pauseOnHover {
            isHoverPaused = true
            updatePausePill()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        clearActiveHover()
        PointerCursorCoordinator.shared.applyCurrentCursor()
        if isHoverPaused {
            isHoverPaused = false
            if !isScrollPaused {
                pausedUnreadCount = 0
                scrollToBottom()
            }
            updatePausePill()
        }
    }

    // MARK: - Smart Non-Overlapping Row Quick Actions

    private func clearActiveHover() {
        hoverHideWorkItem?.cancel()
        hoverHideWorkItem = nil
        activeHoveredCell?.clearHoverState()
        activeHoveredCell = nil
        quickActionsBar.hideAndReset()
    }

    private func handleCellHoverChanged(_ cell: ChatMessageCellView, entered: Bool) {
        if entered {
            // While pointer is directly over the floating quick-actions pill (which may sit over an adjacent row),
            // never let the covered row behind the pill steal hover focus.
            if quickActionsBar.isPointerInside { return }
            hoverHideWorkItem?.cancel()
            hoverHideWorkItem = nil
            presentQuickActions(for: cell)
        } else if activeHoveredCell === cell {
            // If pointer moved straight from the hovered row onto its docked quick-actions bar, keep active!
            if isPointerInsideQuickActionsBar(tolerance: 2) {
                return
            }
            // Brief grace window so crossing the 1px boundary between the row and its docked bar never flickers.
            hoverHideWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self, weak cell] in
                guard let self, self.activeHoveredCell === cell else { return }
                if self.quickActionsBar.isPointerInside || self.isPointerInsideQuickActionsBar(tolerance: 2) {
                    return
                }
                if let cell, self.isPointerInsideView(cell) {
                    return
                }
                self.clearActiveHover()
            }
            hoverHideWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.065, execute: item)
        }
    }

    private func handleQuickActionsBarExited() {
        guard let window else {
            clearActiveHover()
            return
        }
        let ptInWindow = window.mouseLocationOutsideOfEventStream
        let ptInSelf = convert(ptInWindow, from: nil)
        guard bounds.contains(ptInSelf) else {
            clearActiveHover()
            return
        }
        // If pointer returned to the active hovered row, keep it active seamlessly.
        if let active = activeHoveredCell, isPointerInsideView(active) {
            return
        }
        // If pointer moved onto a different visible message row (e.g. the row the docked bar sat above/below),
        // transition hover cleanly to that row!
        let ptInTable = tableView.convert(ptInWindow, from: nil)
        let row = tableView.row(at: ptInTable)
        if row >= 0,
           let nextCell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ChatMessageCellView {
            presentQuickActions(for: nextCell)
            return
        }
        clearActiveHover()
    }

    private func isPointerInsideView(_ view: NSView) -> Bool {
        guard let window else { return false }
        let pt = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.bounds.contains(pt)
    }

    private func isPointerInsideQuickActionsBar(tolerance: CGFloat) -> Bool {
        guard !quickActionsBar.isHidden, let window else { return false }
        let ptInSelf = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return quickActionsBar.frame.insetBy(dx: -tolerance, dy: -tolerance).contains(ptInSelf)
    }

    private func presentQuickActions(for cell: ChatMessageCellView) {
        if activeHoveredCell !== cell {
            activeHoveredCell?.clearHoverState()
            activeHoveredCell = cell
        }
        guard let msg = cell.message, !msg.isSystemOnly else {
            cell.setHoverVisualState(hovered: true, linkedEdge: .none)
            quickActionsBar.hideAndReset()
            return
        }
        positionQuickActions(for: cell, message: msg)
    }

    private func repositionQuickActionsIfVisible() {
        guard let cell = activeHoveredCell,
              let msg = cell.message,
              !msg.isSystemOnly else { return }
        positionQuickActions(for: cell, message: msg)
    }

    private func positionQuickActions(for cell: ChatMessageCellView, message: ChatMessage) {
        let rowRectInSelf = convert(cell.bounds, from: cell)
        guard rowRectInSelf.maxY > 4, rowRectInSelf.minY < bounds.height - 4 else {
            clearActiveHover()
            return
        }

        let pillSize = ChatRowQuickActionsBar.pillSize
        let inlineRectInCell = cell.inlineActionRectInSelf(pillSize: pillSize)
        let inlineRectInSelf = convert(inlineRectInCell, from: cell)
        let overlapsText = cell.doesInlineActionRectOverlapText(inlineRectInCell)
        let inlineFullyVisible = inlineRectInSelf.minY >= 2 && inlineRectInSelf.maxY <= bounds.height - 2

        let placement: ChatRowQuickActionsBar.Placement
        let barFrame: NSRect

        if !overlapsText && inlineFullyVisible {
            placement = .inline
            barFrame = inlineRectInSelf
        } else {
            let barW = ChatRowQuickActionsBar.pillWidth
            let barH = ChatRowQuickActionsBar.pillHeight + ChatRowQuickActionsBar.caretHeight
            let barX = max(8, min(bounds.width - barW - 20, inlineRectInSelf.minX))
            let caretCenterX = barW * 0.5

            // Prefer docking directly ABOVE the hovered row; fall back to BELOW when near the top of the feed.
            let aboveY = rowRectInSelf.maxY - 1
            let belowY = rowRectInSelf.minY - barH + 1
            let fitsAbove = (aboveY + barH) <= bounds.height - 2
            let fitsBelow = belowY >= 2 && (pausePillButton.isHidden || !NSRect(x: barX, y: belowY, width: barW, height: barH).intersects(pausePillButton.frame))

            if fitsAbove {
                placement = .above(caretCenterX: caretCenterX)
                barFrame = NSRect(x: barX, y: aboveY, width: barW, height: barH)
            } else if fitsBelow {
                placement = .below(caretCenterX: caretCenterX)
                barFrame = NSRect(x: barX, y: belowY, width: barW, height: barH)
            } else {
                // Single message taller than the entire viewport: dock cleanly at top edge without covering top text.
                placement = .above(caretCenterX: caretCenterX)
                barFrame = NSRect(x: barX, y: max(2, bounds.height - barH - 2), width: barW, height: barH)
            }
        }

        cell.setHoverVisualState(hovered: true, linkedEdge: placement.linkedEdge)
        quickActionsBar.frame = barFrame
        quickActionsBar.configure(
            message: message,
            isBookmarked: callbacks.isMessageBookmarked(message.id),
            palette: palette,
            placement: placement
        )
        quickActionsBar.isHidden = false
    }

    @objc private func handleWillStartLiveScroll() {
        isUserLiveScrolling = true
        lastObservedScrollY = scrollView.contentView.bounds.origin.y
    }

    @objc private func handleDidEndLiveScroll() {
        isUserLiveScrolling = false
        guard isTabVisible, !isProgrammaticScroll else { return }
        if isNearBottom(tolerance: 24), isScrollPaused {
            isScrollPaused = false
            pausedUnreadCount = 0
            updatePausePill()
        }
    }

    @objc private func handleScrollBoundsChanged() {
        InstantTooltipHUD.shared.hide()
        let currentY = scrollView.contentView.bounds.origin.y
        let previousY = lastObservedScrollY
        lastObservedScrollY = currentY

        // Never alter pause state while hidden or during programmatic scroll / reload / layout
        guard isTabVisible, !isProgrammaticScroll else { return }

        if activeHoveredCell != nil {
            clearActiveHover()
        }

        let atBottom = isNearBottom(tolerance: 24)
        if atBottom {
            if isScrollPaused {
                isScrollPaused = false
                pausedUnreadCount = 0
                updatePausePill()
            }
            return
        }

        // ONLY pause when the user is explicitly scrolling upward past a clear threshold —
        // NEVER pause due to tab switching, window resizing, row height updates, or emote loads!
        let isExplicitUserScroll = isUserLiveScrolling || scrollView.isHandlingUserScrollWheel || isScrollbarDragging()
        let scrolledUp = currentY < previousY - 0.5
        let distanceFromBottom = currentDistanceFromBottom()

        if !isScrollPaused && rowCount > 0 && isExplicitUserScroll && scrolledUp && distanceFromBottom >= 36 {
            isScrollPaused = true
            updatePausePill()
            // Settle any older estimated row heights so scrolled-up history never clips or overlaps.
            DispatchQueue.main.async { [weak self] in
                self?.settleOffscreenRowHeights()
            }
        }
    }

    private func isScrollbarDragging() -> Bool {
        guard let scroller = scrollView.verticalScroller else { return false }
        return scroller.hitPart == .knob || scroller.hitPart == .knobSlot
    }

    private func currentDistanceFromBottom() -> CGFloat {
        let count = rowCount
        let lastRowMaxY = count > 0 ? tableView.rect(ofRow: count - 1).maxY : 0
        let docHeight = max(tableView.bounds.height, lastRowMaxY)
        let clipHeight = scrollView.contentView.bounds.height
        if docHeight <= clipHeight + 4 { return 0 }
        let maxY = docHeight - clipHeight
        let currentY = scrollView.contentView.bounds.origin.y
        return max(0, maxY - currentY)
    }

    public override func mouseDown(with event: NSEvent) {
        callbacks.onFocusSplit()
        super.mouseDown(with: event)
    }

    @objc public func resumeLiveScroll() {
        callbacks.onFocusSplit()
        isScrollPaused = false
        isHoverPaused = false
        pausedUnreadCount = 0
        updatePausePill()
        scrollToBottom()
    }

    public override func cancelOperation(_ sender: Any?) {
        if isEffectivelyPaused {
            resumeLiveScroll()
        }
    }

    private var isEffectivelyPaused: Bool {
        isScrollPaused || isHoverPaused
    }

    private func isNearBottom(tolerance: CGFloat) -> Bool {
        currentDistanceFromBottom() <= tolerance
    }

    /// Ultra-fast deterministic scroll to the exact bottom of the feed!
    private func scrollToBottom() {
        let count = rowCount
        guard count > 0 else { return }
        clearActiveHover()
        let wasProgrammatic = isProgrammaticScroll
        isProgrammaticScroll = true
        let lastRowMaxY = tableView.rect(ofRow: count - 1).maxY
        let docHeight = max(tableView.bounds.height, lastRowMaxY)
        let clipHeight = scrollView.contentView.bounds.height
        if docHeight > clipHeight {
            let maxY = max(0, docHeight - clipHeight)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            lastObservedScrollY = scrollView.contentView.bounds.origin.y
        } else {
            tableView.scrollRowToVisible(count - 1)
            lastObservedScrollY = scrollView.contentView.bounds.origin.y
        }
        isProgrammaticScroll = wasProgrammatic
    }

    private var lastReportedPaused: Bool = false
    private var lastReportedUnread: Int = 0

    private func updatePausePill() {
        let show = isEffectivelyPaused
        if !show {
            pausePillButton.resetHover()
        }
        pausePillButton.isHidden = !show
        if show != lastReportedPaused || pausedUnreadCount != lastReportedUnread {
            lastReportedPaused = show
            lastReportedUnread = pausedUnreadCount
            let reportPaused = show
            let reportUnread = pausedUnreadCount
            let notify = callbacks.onPausedStateChanged
            // Dispatch async so SwiftUI @State is never mutated synchronously inside updateNSView.
            DispatchQueue.main.async {
                notify(reportPaused, reportUnread)
            }
        }
        guard show else { return }

        let title: String
        if isHoverPaused && !isScrollPaused {
            title = pausedUnreadCount > 0 ? "Paused (hover) · \(pausedUnreadCount) new ↓" : "Paused on hover"
        } else if pausedUnreadCount > 0 {
            title = "Chat paused · \(pausedUnreadCount) new ↓"
        } else {
            title = "Jump to latest ↓"
        }

        let attrTitle = NSAttributedString(
            string: "  \(title)  ",
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
        pausePillButton.attributedTitle = attrTitle
        pausePillButton.layer?.backgroundColor = palette.accent.nsColor.withAlphaComponent(0.94).cgColor
        pausePillButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        layoutPausePill()
        repositionQuickActionsIfVisible()
    }

    private func layoutPausePill() {
        let size = pausePillButton.attributedTitle.size()
        let pillW = max(130, ceil(size.width) + 18)
        let pillH: CGFloat = 30
        // Avoid colliding with the bottom-trailing "Catch up" pill on narrower split panes.
        let catchUpVisible = isEffectivelyPaused && pausedUnreadCount >= 5
        let rightReserve: CGFloat = catchUpVisible ? 108 : 12
        let centeredX = round((bounds.width - pillW) * 0.5)
        let clampedX = max(10, min(centeredX, bounds.width - pillW - rightReserve))
        pausePillButton.frame = NSRect(
            x: clampedX,
            y: 12,
            width: pillW,
            height: pillH
        )
    }

    // MARK: - Data Access & Caching

    private var rowCount: Int {
        filteredIndices?.count ?? channel.messages.count
    }

    private func message(at row: Int) -> ChatMessage? {
        if let filteredIndices {
            guard row >= 0 && row < filteredIndices.count else { return nil }
            let idx = filteredIndices[row]
            guard idx >= 0 && idx < channel.messages.count else { return nil }
            return channel.messages[idx]
        } else {
            guard row >= 0 && row < channel.messages.count else { return nil }
            return channel.messages[row]
        }
    }

    private func rebuildFilteredIndices() {
        var indices: [Int] = []
        let total = channel.messages.count
        indices.reserveCapacity(min(total, 256))
        for i in 0..<total {
            if filterQuery.matches(channel.messages[i]) {
                indices.append(i)
            }
        }
        filteredIndices = indices
    }

    private func attributedString(for message: ChatMessage, triggerMediaLoads: Bool) -> NSAttributedString {
        if let cached = attrStringCache[message.id] {
            if triggerMediaLoads {
                ensureVisibleRowMediaLoaded(for: message)
            }
            return cached
        }
        let built = ChatAttributedStringBuilder.build(
            message: message,
            settings: settings,
            palette: palette,
            emoteManager: emoteManager,
            searchHighlight: searchHighlight,
            triggerMediaLoads: triggerMediaLoads,
            mediaLoadPriority: .visible
        )
        if attrStringCache.count > 2600 {
            pruneEvictedCacheEntries()
        }
        attrStringCache[message.id] = built
        return built
    }

    /// Triggers or promotes `.visible`-priority emote & badge fetches strictly for rows entering the viewport,
    /// so off-screen height measurements never flood CDN queues in fast-moving chats.
    private func ensureVisibleRowMediaLoaded(for message: ChatMessage) {
        if settings.showBadges && !message.badges.isEmpty {
            for ref in message.badges {
                if let badge = emoteManager.badge(for: ref, channel: message.channel) {
                    let cacheKey = ChatAttributedStringBuilder.badgeMediaKey(for: badge)
                    if emoteManager.cachedMedia(forKey: cacheKey) == nil {
                        emoteManager.loadMedia(key: cacheKey, url: badge.imageURL, maxPixelSize: 48, priority: .visible)
                    }
                }
            }
        }
        for seg in message.segments {
            if case .emote(let emote, let overlays) = seg {
                if emoteManager.cachedMedia(forKey: emote.cacheKey) == nil {
                    emoteManager.loadMedia(key: emote.cacheKey, url: emote.imageURL, maxPixelSize: 80, priority: .visible)
                }
                for ov in overlays where emoteManager.cachedMedia(forKey: ov.cacheKey) == nil {
                    emoteManager.loadMedia(key: ov.cacheKey, url: ov.imageURL, maxPixelSize: 80, priority: .visible)
                }
            }
        }
    }

    private func pruneEvictedCacheEntries() {
        var liveIDs = Set<String>()
        liveIDs.reserveCapacity(channel.messages.count)
        for i in 0..<channel.messages.count {
            liveIDs.insert(channel.messages[i].id)
        }
        attrStringCache = attrStringCache.filter { liveIDs.contains($0.key) }
        heightCache = heightCache.filter { liveIDs.contains($0.key) }
    }

    private func invalidateAllCaches() {
        attrStringCache.removeAll(keepingCapacity: true)
        heightCache.removeAll(keepingCapacity: true)
    }

    private func computeStyleHash(settings: AppSettings, searchHighlight: String) -> Int {
        var hasher = Hasher()
        hasher.combine(settings.theme)
        hasher.combine(settings.fontStyle)
        hasher.combine(settings.fontSize)
        hasher.combine(settings.density)
        hasher.combine(settings.showTimestamps)
        hasher.combine(settings.showSecondsInTimestamps)
        hasher.combine(settings.use24HourClock)
        hasher.combine(settings.alternatingRowBackgrounds)
        hasher.combine(settings.showBadges)
        hasher.combine(settings.animateEmotes)
        hasher.combine(settings.showDeletedMessagesStrikethrough)
        hasher.combine(settings.adjustUsernameContrast)
        hasher.combine(settings.showMessageDividers)
        hasher.combine(settings.dimHistoricalMessages)
        hasher.combine(searchHighlight)
        return hasher.finalize()
    }

    // MARK: - NSTableViewDataSource & NSTableViewDelegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        rowCount
    }

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard let msg = message(at: row) else { return 24 }
        let colWidth = bounds.width > 40 ? floor(bounds.width) : (tableView.tableColumns.first?.width ?? 360)
        let textWidth = currentTextWidth(forContainerWidth: colWidth)

        if let cached = heightCache[msg.id] {
            if abs(cached.measuredWidth - textWidth) < 1.0 {
                return cached.height
            }
            if let slw = cached.singleLineWidth, slw <= textWidth {
                return cached.height
            }
        }

        // Fast O(1) zero-TextKit height estimate for far-offscreen rows during initial mount/reload
        // so opening a 5-pane tab with 2,000 messages takes <3ms instead of blocking the main thread!
        let count = rowCount
        let recentExactTail = max(90, Int(ceil(scrollView.contentView.bounds.height / 18.0)) + 20)
        if !isScrollPaused && count > recentExactTail && row < count - recentExactTail {
            return estimatedRowHeight(for: msg, textWidth: textWidth)
        }

        let attr = attributedString(for: msg, triggerMediaLoads: false)
        measuringTextContainer.containerSize = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        measuringTextStorage.setAttributedString(attr)
        measuringLayoutManager.ensureLayout(for: measuringTextContainer)
        let usedRect = measuringLayoutManager.usedRect(for: measuringTextContainer)

        // Detect single-line rows so future widen/narrow resizes >= singleLineWidth skip TextKit completely!
        var singleLineWidth: CGFloat? = nil
        if measuringLayoutManager.numberOfGlyphs > 0 {
            var lineRange = NSRange(location: 0, length: 0)
            _ = measuringLayoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &lineRange, withoutAdditionalLayout: true)
            if NSMaxRange(lineRange) >= measuringLayoutManager.numberOfGlyphs {
                singleLineWidth = ceil(usedRect.width) + 4.0
            }
        }

        let totalHeight = max(18, ceil(usedRect.height + settings.density.verticalPadding * 2.0 + 1.0))
        if heightCache.count > 2600 {
            pruneEvictedCacheEntries()
        }
        heightCache[msg.id] = RowHeightEntry(
            measuredWidth: textWidth,
            height: totalHeight,
            singleLineWidth: singleLineWidth
        )
        return totalHeight
    }

    private func estimatedRowHeight(for msg: ChatMessage, textWidth: CGFloat) -> CGFloat {
        let fontSize = CGFloat(settings.fontSize)
        let avgCharW = max(5.5, fontSize * 0.56)
        let charsPerLine = max(12.0, floor(textWidth / avgCharW))
        let prefixChars = (settings.showTimestamps ? 6 : 0) + msg.badges.count * 3 + msg.displayName.count + 2
        let totalChars = prefixChars + msg.rawText.count
        let lines = max(1.0, ceil(Double(totalChars) / Double(charsPerLine)))
        let extraLines = (msg.reply != nil ? 1.0 : 0.0) + (msg.systemBanner != nil ? 1.2 : 0.0)
        let lineH = fontSize * 1.42 + settings.density.lineSpacing
        return max(18, ceil((lines + extraLines) * lineH + settings.density.verticalPadding * 2.0 + 1.0))
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let msg = message(at: row) else { return nil }
        let rowHeight = self.tableView(tableView, heightOfRow: row)
        let cell: ChatMessageCellView
        if let reused = tableView.makeView(withIdentifier: ChatMessageCellView.identifier, owner: self) as? ChatMessageCellView {
            cell = reused
            cell.frame = NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight)
        } else {
            cell = ChatMessageCellView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: rowHeight))
            cell.identifier = ChatMessageCellView.identifier
        }
        let attr = attributedString(for: msg, triggerMediaLoads: true)
        cell.onHoverChanged = { [weak self] hoveredCell, entered in
            self?.handleCellHoverChanged(hoveredCell, entered: entered)
        }
        cell.onPrepareForReuse = { [weak self] reusedCell in
            guard let self, self.activeHoveredCell === reusedCell else { return }
            self.clearActiveHover()
        }
        // Convert clicked username & emote rects into the stable ChatFeedContainerView coordinate space
        // so NSPopovers never detach when NSTableView scrolls or recycles cells!
        var stableCallbacks = callbacks
        let originalClickUsername = callbacks.onClickUsername
        stableCallbacks.onClickUsername = { [weak self] username, message, sourceView, sourceRect in
            guard let self else { return }
            let rectInContainer = self.convert(sourceRect, from: sourceView)
            originalClickUsername(username, message, self, rectInContainer)
        }
        let originalClickEmote = callbacks.onClickEmote
        stableCallbacks.onClickEmote = { [weak self] stack, sourceView, sourceRect in
            guard let self else { return }
            let rectInContainer = self.convert(sourceRect, from: sourceView)
            originalClickEmote(stack, self, rectInContainer)
        }

        cell.configure(
            message: msg,
            attributedString: attr,
            rowIndex: row,
            settings: settings,
            palette: palette,
            emoteManager: emoteManager,
            callbacks: stableCallbacks
        )
        return cell
    }
}

public extension Notification.Name {
    static let chatterEmoteMediaLoaded = Notification.Name("com.chatter.emoteMediaLoaded")
    static let chatterDidEnterHeadlessBackgroundMode = Notification.Name("com.chatter.didEnterHeadlessBackgroundMode")
    static let chatterDidExitHeadlessBackgroundMode = Notification.Name("com.chatter.didExitHeadlessBackgroundMode")
}
