import SwiftUI
import AppKit
import ChatterCore

private struct ChatterCursorTrackingEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

public extension EnvironmentValues {
    /// Controls whether AppKit cursor-rect / tracking-area overlays inside a subtree are active.
    /// Set to `false` on hidden tabs in the warm tab deck (which use `.opacity(0)` rather than unmounting)
    /// so background split dividers and buttons never leak resize/arrow cursors onto the active chat!
    var chatterCursorTrackingEnabled: Bool {
        get { self[ChatterCursorTrackingEnabledKey.self] }
        set { self[ChatterCursorTrackingEnabledKey.self] = newValue }
    }
}

/// Central ref-counted macOS cursor coordinator matching native macOS & Chrome conventions:
/// - UI chrome (tabs, toolbar pills, buttons, headers, menus): crisp `.arrow` (NEVER leaks `.iBeam` from chat text!)
/// - Split pane dividers: `.resizeLeftRight` / `.resizeUpDown`
/// - Inline content links, usernames, and clickable emotes: `.pointingHand` (handled by `ChatMessageTextView`)
@MainActor
public final class PointerCursorCoordinator {
    public static let shared = PointerCursorCoordinator()

    private let activeArrowViews = NSHashTable<NSView>.weakObjects()
    private let activeResizeCursors = NSMapTable<NSView, NSCursor>.weakToStrongObjects()
    public var isPaneDragging: Bool = false

    private init() {}

    /// True whenever the pointer is over a registered chrome control or split divider,
    /// or actively dragging a split pane header — telling underlying `NSTextView`s NOT to overwrite the cursor with `.iBeam`.
    public var hasActiveOverride: Bool {
        isPaneDragging || currentLiveResizeCursor != nil || hasLiveArrow
    }

    private func isViewLiveUnderPointer(_ view: NSView, allowDuringDrag: Bool) -> Bool {
        guard let window = view.window,
              !view.isHiddenOrHasHiddenAncestor,
              !view.bounds.isEmpty else {
            return false
        }
        // Keep active split-divider resize cursor locked while the user is actively dragging,
        // even if the pointer briefly outruns the 5pt handle.
        if allowDuringDrag && NSEvent.pressedMouseButtons != 0 {
            return true
        }
        let pt = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return view.bounds.contains(pt)
    }

    private var currentLiveResizeCursor: NSCursor? {
        let enumerator = activeResizeCursors.keyEnumerator()
        var found: NSCursor?
        var stale: [NSView] = []
        while let view = enumerator.nextObject() as? NSView {
            if isViewLiveUnderPointer(view, allowDuringDrag: true) {
                found = activeResizeCursors.object(forKey: view)
            } else {
                stale.append(view)
            }
        }
        for view in stale {
            activeResizeCursors.removeObject(forKey: view)
        }
        return found
    }

    private var hasLiveArrow: Bool {
        var found = false
        var stale: [NSView] = []
        for view in activeArrowViews.allObjects {
            if isViewLiveUnderPointer(view, allowDuringDrag: false) {
                found = true
            } else {
                stale.append(view)
            }
        }
        for view in stale {
            activeArrowViews.remove(view)
        }
        return found
    }

    public func enterArrow(_ view: NSView) {
        activeArrowViews.add(view)
        applyCurrentCursor()
    }

    public func exitArrow(_ view: NSView) {
        activeArrowViews.remove(view)
        applyCurrentCursor()
    }

    public func enterResize(_ view: NSView, cursor: NSCursor) {
        activeResizeCursors.setObject(cursor, forKey: view)
        applyCurrentCursor()
    }

    public func exitResize(_ view: NSView) {
        activeResizeCursors.removeObject(forKey: view)
        applyCurrentCursor()
    }

    public func applyCurrentCursor() {
        if isPaneDragging {
            NSCursor.closedHand.set()
        } else if let resizeCursor = currentLiveResizeCursor {
            resizeCursor.set()
        } else if hasLiveArrow {
            NSCursor.arrow.set()
        } else {
            NSCursor.arrow.set()
        }
    }
}

/// Zero-leak AppKit cursor overlay combining `resetCursorRects()` + passive `NSTrackingArea`
/// coordinated through `PointerCursorCoordinator`. Never intercepts clicks (`hitTest -> nil`).
private struct CursorOverlay: NSViewRepresentable {
    enum Mode: Equatable {
        case arrow
        case pointingHand
        case resizeHorizontal
        case resizeVertical

        var nsCursor: NSCursor {
            switch self {
            case .arrow: return .arrow
            case .pointingHand: return .pointingHand
            case .resizeHorizontal: return .resizeLeftRight
            case .resizeVertical: return .resizeUpDown
            }
        }
    }

    @Environment(\.chatterCursorTrackingEnabled) private var isEnabled
    let mode: Mode

    func makeNSView(context: Context) -> CursorTrackingNSView {
        CursorTrackingNSView(mode: mode, isTrackingEnabled: isEnabled)
    }

    func updateNSView(_ nsView: CursorTrackingNSView, context: Context) {
        nsView.mode = mode
        nsView.isTrackingEnabled = isEnabled
    }

    final class CursorTrackingNSView: NSView {
        var mode: Mode {
            didSet {
                if oldValue != mode {
                    if isPointerInside {
                        unregisterFromCoordinator(mode: oldValue)
                        if isTrackingEnabled {
                            registerWithCoordinator(mode: mode)
                        } else {
                            isPointerInside = false
                        }
                    }
                    window?.invalidateCursorRects(for: self)
                }
            }
        }
        var isTrackingEnabled: Bool {
            didSet {
                guard oldValue != isTrackingEnabled else { return }
                isHidden = !isTrackingEnabled
                if !isTrackingEnabled {
                    if isPointerInside {
                        isPointerInside = false
                        unregisterFromCoordinator(mode: mode)
                    }
                    if let existing = trackingArea {
                        removeTrackingArea(existing)
                        trackingArea = nil
                    }
                } else {
                    updateTrackingAreas()
                }
                window?.invalidateCursorRects(for: self)
            }
        }
        private var trackingArea: NSTrackingArea?
        private var isPointerInside = false

        init(mode: Mode, isTrackingEnabled: Bool) {
            self.mode = mode
            self.isTrackingEnabled = isTrackingEnabled
            super.init(frame: .zero)
            self.isHidden = !isTrackingEnabled
        }

        required init?(coder: NSCoder) {
            self.mode = .arrow
            self.isTrackingEnabled = true
            super.init(coder: coder)
        }

        // Never intercept mouse clicks or drags — pass straight through to SwiftUI Button/controls!
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var mouseDownCanMoveWindow: Bool { false }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                if isPointerInside {
                    isPointerInside = false
                    unregisterFromCoordinator(mode: mode)
                }
                window?.invalidateCursorRects(for: self)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.invalidateCursorRects(for: self)
        }

        override func resetCursorRects() {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            addCursorRect(bounds, cursor: mode.nsCursor)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
                trackingArea = nil
            }
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
            syncPointerContainmentIfNeeded()
        }

        private func syncPointerContainmentIfNeeded() {
            guard let window, isTrackingEnabled, !isHiddenOrHasHiddenAncestor, !bounds.isEmpty else { return }
            let localPt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let insideNow = bounds.contains(localPt)
            if insideNow && !isPointerInside {
                isPointerInside = true
                registerWithCoordinator(mode: mode)
            } else if !insideNow && isPointerInside {
                isPointerInside = false
                unregisterFromCoordinator(mode: mode)
            }
        }

        override func cursorUpdate(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            syncPointerContainmentIfNeeded()
            PointerCursorCoordinator.shared.applyCurrentCursor()
        }

        override func mouseMoved(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            syncPointerContainmentIfNeeded()
            PointerCursorCoordinator.shared.applyCurrentCursor()
        }

        override func mouseEntered(with event: NSEvent) {
            guard isTrackingEnabled && !isHiddenOrHasHiddenAncestor else { return }
            isPointerInside = true
            registerWithCoordinator(mode: mode)
        }

        override func mouseExited(with event: NSEvent) {
            isPointerInside = false
            unregisterFromCoordinator(mode: mode)
        }

        private func registerWithCoordinator(mode targetMode: Mode) {
            switch targetMode {
            case .arrow:
                PointerCursorCoordinator.shared.enterArrow(self)
            case .pointingHand, .resizeHorizontal, .resizeVertical:
                PointerCursorCoordinator.shared.enterResize(self, cursor: targetMode.nsCursor)
            }
        }

        private func unregisterFromCoordinator(mode targetMode: Mode) {
            switch targetMode {
            case .arrow:
                PointerCursorCoordinator.shared.exitArrow(self)
            case .pointingHand, .resizeHorizontal, .resizeVertical:
                PointerCursorCoordinator.shared.exitResize(self)
            }
        }
    }
}

/// Consistent native macOS interactive button style:
/// - Full-rect hit area (`contentShape(Rectangle())`)
/// - Clear native macOS hover brightness & tactile press feedback when enabled
/// - Explicit `.arrow` cursor lock so `.iBeam` from chat text NEVER leaks onto buttons
public struct ChatterInteractiveButtonStyle: ButtonStyle {
    public var pressedScale: CGFloat
    public var pressedOpacity: Double
    public var showsHoverHighlight: Bool

    public init(pressedScale: CGFloat = 0.97, pressedOpacity: Double = 0.78, showsHoverHighlight: Bool = true) {
        self.pressedScale = pressedScale
        self.pressedOpacity = pressedOpacity
        self.showsHoverHighlight = showsHoverHighlight
    }

    public func makeBody(configuration: Configuration) -> some View {
        InteractiveButtonBody(
            configuration: configuration,
            pressedScale: pressedScale,
            pressedOpacity: pressedOpacity,
            showsHoverHighlight: showsHoverHighlight
        )
    }

    private struct InteractiveButtonBody: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @State private var isHovered = false
        let configuration: Configuration
        let pressedScale: CGFloat
        let pressedOpacity: Double
        let showsHoverHighlight: Bool

        var body: some View {
            let hoverDelta = colorScheme == .dark ? 0.055 : -0.04
            configuration.label
                .contentShape(Rectangle())
                .brightness(isEnabled && showsHoverHighlight && isHovered && !configuration.isPressed ? hoverDelta : 0)
                .opacity(isEnabled && configuration.isPressed ? pressedOpacity : 1.0)
                .scaleEffect(isEnabled && configuration.isPressed ? pressedScale : 1.0)
                .animation(.easeOut(duration: 0.09), value: isHovered)
                .animation(.easeOut(duration: 0.07), value: configuration.isPressed)
                .onHover { hovering in
                    isHovered = hovering
                }
                .arrowCursor()
        }
    }
}

public extension ButtonStyle where Self == ChatterInteractiveButtonStyle {
    static var chatterInteractive: ChatterInteractiveButtonStyle {
        ChatterInteractiveButtonStyle()
    }

    /// Chrome controls that render their own canonical `ChatterChromeStyle` hover surface
    /// (preserves tactile press feedback and `.arrow` cursor without double-brightening on hover).
    static var chatterChrome: ChatterInteractiveButtonStyle {
        ChatterInteractiveButtonStyle(pressedScale: 0.96, pressedOpacity: 0.82, showsHoverHighlight: false)
    }
}

/// Single source of truth for chrome hover surfaces across the entire app
/// (titlebar pills, split headers, tab close buttons, chat row actions, composer & filter icons).
public enum ChatterChromeStyle {
    public static func hoverFill(palette: ThemePalette) -> Color {
        palette.isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
    }

    public static func hoverBorder(palette: ThemePalette) -> Color {
        palette.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.12)
    }

    public static func subtleRestFill(palette: ThemePalette) -> Color {
        palette.isDark ? Color.white.opacity(0.045) : Color.black.opacity(0.04)
    }

    public static func subtleRestBorder(palette: ThemePalette) -> Color {
        palette.isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.07)
    }

    public static func activeFill(palette: ThemePalette) -> Color {
        Color(rgb: palette.accent).opacity(0.16)
    }

    public static func activeBorder(palette: ThemePalette) -> Color {
        Color(rgb: palette.accent).opacity(0.42)
    }
}

/// Reusable ghost icon button sharing the app-wide `ChatterChromeStyle` hover surface & timing.
public struct ChatterGhostIconButton: View {
    public let symbol: String
    public let iconSize: CGFloat
    public let iconWeight: Font.Weight
    public let width: CGFloat
    public let height: CGFloat
    public let cornerRadius: CGFloat
    public let active: Bool
    public let palette: ThemePalette
    public let action: () -> Void

    @State private var isHovered = false

    public init(
        symbol: String,
        iconSize: CGFloat = 11,
        iconWeight: Font.Weight = .medium,
        width: CGFloat = 24,
        height: CGFloat = 22,
        cornerRadius: CGFloat = 6,
        active: Bool = false,
        palette: ThemePalette,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.iconSize = iconSize
        self.iconWeight = iconWeight
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.active = active
        self.palette = palette
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: iconWeight))
                .foregroundStyle(foregroundColor)
                .frame(width: width, height: height)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(backgroundColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(borderColor, lineWidth: 0.6)
                )
        }
        .buttonStyle(.chatterChrome)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) { isHovered = hovering }
        }
    }

    private var foregroundColor: Color {
        if active { return Color(rgb: palette.accent) }
        return isHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText)
    }

    private var backgroundColor: Color {
        if active { return isHovered ? Color(rgb: palette.accent).opacity(0.22) : ChatterChromeStyle.activeFill(palette: palette) }
        return isHovered ? ChatterChromeStyle.hoverFill(palette: palette) : Color.clear
    }

    private var borderColor: Color {
        if active { return ChatterChromeStyle.activeBorder(palette: palette) }
        return isHovered ? ChatterChromeStyle.hoverBorder(palette: palette) : Color.clear
    }
}

public extension View {
    /// Locks the cursor to standard macOS `.arrow` over UI chrome, preventing stray `.iBeam` text cursors.
    func arrowCursor() -> some View {
        overlay(CursorOverlay(mode: .arrow).allowsHitTesting(false))
    }

    /// Displays the pointing-hand cursor over interactive inline/toast action buttons, blocking underlying `.iBeam`.
    func pointingHandCursor() -> some View {
        overlay(CursorOverlay(mode: .pointingHand).allowsHitTesting(false))
    }

    /// Reliably displays the horizontal/vertical split-resize cursor without leaking NSCursor stacks.
    func splitResizeCursor(axis: SplitAxis) -> some View {
        overlay(CursorOverlay(mode: axis == .horizontal ? .resizeHorizontal : .resizeVertical).allowsHitTesting(false))
    }
}

/// Native AppKit NSTextField wrapper for search/filter/rename inputs that intercepts `Escape` (`cancelOperation:`),
/// `Enter` (`insertNewline:`), and optional `↑`/`↓` arrows directly at the field-editor level so macOS
/// NEVER swallows `Escape` into a completion dropdown or ignores SwiftUI `.onKeyPress(.escape)`.
public struct EscapeAwareTextField: NSViewRepresentable {
    @Environment(\.chatterCursorTrackingEnabled) private var isCursorTrackingEnabled
    @Binding public var text: String
    public let placeholder: String
    public let fontSize: CGFloat
    public let fontWeight: NSFont.Weight
    public let textColor: NSColor
    public let placeholderColor: NSColor
    public let autoFocus: Bool
    public let selectAllOnFocus: Bool
    public let onSubmit: (() -> Void)?
    public let onMoveUp: (() -> Void)?
    public let onMoveDown: (() -> Void)?
    public let onEscape: () -> Void

    public init(
        text: Binding<String>,
        placeholder: String,
        fontSize: CGFloat = 12.5,
        fontWeight: NSFont.Weight = .regular,
        textColor: NSColor,
        placeholderColor: NSColor,
        autoFocus: Bool = true,
        selectAllOnFocus: Bool = false,
        onSubmit: (() -> Void)? = nil,
        onMoveUp: (() -> Void)? = nil,
        onMoveDown: (() -> Void)? = nil,
        onEscape: @escaping () -> Void
    ) {
        self._text = text
        self.placeholder = placeholder
        self.fontSize = fontSize
        self.fontWeight = fontWeight
        self.textColor = textColor
        self.placeholderColor = placeholderColor
        self.autoFocus = autoFocus
        self.selectAllOnFocus = selectAllOnFocus
        self.onSubmit = onSubmit
        self.onMoveUp = onMoveUp
        self.onMoveDown = onMoveDown
        self.onEscape = onEscape
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeNSView(context: Context) -> AutoFocusField {
        let field = AutoFocusField(autoFocus: autoFocus, selectAllOnFocus: selectAllOnFocus)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: fontSize, weight: fontWeight)
        field.textColor = textColor
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        field.isHidden = !isCursorTrackingEnabled
        applyPlaceholder(to: field)
        context.coordinator.lastPlaceholder = placeholder
        context.coordinator.lastFontSize = fontSize
        context.coordinator.lastTextColor = textColor
        context.coordinator.lastPlaceholderColor = placeholderColor
        return field
    }

    public func updateNSView(_ nsView: AutoFocusField, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        if nsView.isHidden != !isCursorTrackingEnabled {
            nsView.isHidden = !isCursorTrackingEnabled
        }
        if coord.lastTextColor != textColor {
            coord.lastTextColor = textColor
            nsView.textColor = textColor
        }
        if coord.lastFontSize != fontSize {
            coord.lastFontSize = fontSize
            nsView.font = .systemFont(ofSize: fontSize, weight: fontWeight)
            applyPlaceholder(to: nsView)
        } else if coord.lastPlaceholder != placeholder || coord.lastPlaceholderColor != placeholderColor {
            coord.lastPlaceholder = placeholder
            coord.lastPlaceholderColor = placeholderColor
            applyPlaceholder(to: nsView)
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView {
                if editor.string != text {
                    editor.string = text
                }
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }
    }

    private func applyPlaceholder(to field: NSTextField) {
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: placeholderColor,
                .font: NSFont.systemFont(ofSize: fontSize, weight: .regular)
            ]
        )
    }

    public final class AutoFocusField: NSTextField {
        private let shouldAutoFocus: Bool
        private let selectAllOnFocus: Bool
        private var didInitialFocus = false

        init(autoFocus: Bool, selectAllOnFocus: Bool) {
            self.shouldAutoFocus = autoFocus
            self.selectAllOnFocus = selectAllOnFocus
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            self.shouldAutoFocus = false
            self.selectAllOnFocus = false
            super.init(coder: coder)
        }

        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard shouldAutoFocus, !didInitialFocus, let window else { return }
            didInitialFocus = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
                if self.selectAllOnFocus {
                    self.selectText(nil)
                }
            }
        }
    }

    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: EscapeAwareTextField
        var lastPlaceholder: String = ""
        var lastFontSize: CGFloat = 0
        var lastTextColor: NSColor?
        var lastPlaceholderColor: NSColor?

        init(_ parent: EscapeAwareTextField) {
            self.parent = parent
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)), let onSubmit = parent.onSubmit {
                onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)), let onMoveUp = parent.onMoveUp {
                onMoveUp()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)), let onMoveDown = parent.onMoveDown {
                onMoveDown()
                return true
            }
            return false
        }
    }
}
