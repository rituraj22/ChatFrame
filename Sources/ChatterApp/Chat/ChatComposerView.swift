import SwiftUI
import AppKit
import ChatterCore

/// Fast auto-growing chat input bar with Tab/Arrow autocomplete (emotes + @usernames),
/// ↑/↓ sent history, reply banner, character counter, and Emote Picker popover.
/// Starts as a compact single-line bar and expands cleanly to multiline when text would
/// overflow, moving the emoji picker, character counter, and Send button below the text.
public struct ChatComposerView: View {
    public let channel: ChannelModel
    public let isFocused: Bool
    public let externalFocusToken: Int
    public let palette: ThemePalette
    public let emoteManager: EmoteManager
    public let account: TwitchAccount
    @Binding public var draftText: String
    public let replyingTo: ChatMessage?
    public let onCancelReply: () -> Void
    public var onEscapeFallback: (() -> Void)? = nil
    public var onFocus: (() -> Void)? = nil
    public let onSend: (String) -> Void
    public let onOpenSettings: (SettingsView.Section) -> Void

    @State private var showEmotePicker = false
    @State private var sentHistoryByChannel: [String: [String]] = [:]
    @State private var historyIndex: Int? = nil
    @State private var stashedDraft: String = ""
    @State private var suggestions: [AutocompleteItem] = []
    @State private var selectedSuggestionIndex: Int = 0
    @State private var focusRequestToken: Int = 0
    @State private var composerWidth: CGFloat = 0
    @State private var textHeight: CGFloat = ComposerTextView.singleLineHeight

    public enum AutocompleteItem: Identifiable, Hashable {
        case emote(Emote)
        case user(String)

        public var id: String {
            switch self {
            case .emote(let e): return "e:\(e.cacheKey)"
            case .user(let u): return "u:\(u.lowercased())"
            }
        }

        public var insertText: String {
            switch self {
            case .emote(let e): return e.code
            case .user(let u): return "@\(u)"
            }
        }
    }

    private var charCount: Int { draftText.count }

    /// Hysteresis-free overflow check measured against the fixed single-line width so moving
    /// buttons down never causes single-line <-> multiline oscillation.
    private var isMultiline: Bool {
        guard !draftText.isEmpty else { return false }
        if draftText.contains("\n") { return true }
        guard composerWidth > 40 else { return false }
        let sendWidth: CGFloat = (account.isAnonymous && channel.kind == .twitch) ? 68 : 28
        let charWidth: CGFloat = charCount > 0 ? 46 : 0
        let reservedInline = 8 + sendWidth + 20 + 12 + 24 + charWidth
        let availableSingleLine = max(48, composerWidth - reservedInline)
        let renderedWidth = (draftText as NSString).size(withAttributes: [.font: ComposerTextView.composerFont]).width
        return renderedWidth > availableSingleLine - 6
    }

    public var body: some View {
        let expanded = isMultiline

        VStack(spacing: 0) {
            // Autocomplete suggestion strip
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(suggestions.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                applySuggestion(item)
                            } label: {
                                HStack(spacing: 5) {
                                    switch item {
                                    case .emote(let e):
                                        if let cg = emoteManager.cachedMedia(forKey: e.cacheKey)?.firstFrame {
                                            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: 16, height: 16)))
                                                .resizable()
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 16, height: 16)
                                        }
                                        Text(e.code)
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(e.provider.shortTag)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(Color(rgb: palette.secondaryText))
                                    case .user(let u):
                                        Text("@\(u)")
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(idx == selectedSuggestionIndex ? Color(rgb: palette.accent).opacity(0.28) : Color(rgb: palette.elevatedSurface))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(idx == selectedSuggestionIndex ? Color(rgb: palette.accent) : Color(rgb: palette.border), lineWidth: 0.75)
                                )
                                .foregroundStyle(Color(rgb: palette.primaryText))
                            }
                            .buttonStyle(.chatterInteractive)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                }
                .background(Color(rgb: palette.surfaceBackground))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
                }
            }

            // Reply banner
            if let reply = replyingTo {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.accent))
                    Text("Replying to @\(reply.displayName):")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                    Text(reply.rawText)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .lineLimit(1)
                    Spacer()
                    ChatterGhostIconButton(
                        symbol: "xmark",
                        iconSize: 10,
                        iconWeight: .semibold,
                        width: 20,
                        height: 20,
                        cornerRadius: 5,
                        palette: palette,
                        action: onCancelReply
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(rgb: palette.elevatedSurface))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
                }
            }

            // Input bar — ComposerTextView keeps a constant structural identity across single-line
            // and multiline layouts so keyboard focus & caret position never drop on expansion.
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: expanded ? 6 : 0) {
                    HStack(alignment: .center, spacing: 6) {
                        ComposerTextView(
                            text: $draftText,
                            measuredHeight: $textHeight,
                            placeholder: placeholderText,
                            textColor: palette.primaryText.nsColor,
                            placeholderColor: palette.timestampText.nsColor,
                            focusRequestToken: focusRequestToken &+ externalFocusToken,
                            hasSuggestions: !suggestions.isEmpty,
                            onBeginEditing: { onFocus?() },
                            onSubmit: {
                                if !suggestions.isEmpty {
                                    let idx = min(selectedSuggestionIndex, suggestions.count - 1)
                                    applySuggestion(suggestions[idx])
                                } else {
                                    submitCurrentDraft()
                                }
                            },
                            onTab: handleTabCompletion,
                            onHistoryUp: handleUpArrow,
                            onHistoryDown: handleDownArrow,
                            onEscape: {
                                if !suggestions.isEmpty {
                                    suggestions = []
                                } else if replyingTo != nil {
                                    onCancelReply()
                                } else {
                                    onEscapeFallback?()
                                }
                            }
                        )
                        .frame(height: expanded ? textHeight : ComposerTextView.singleLineHeight)
                        .onChange(of: draftText) { _, newValue in
                            updateAutocompleteSuggestions(for: newValue)
                        }
                        .onChange(of: replyingTo?.id) { _, newID in
                            if newID != nil {
                                focusRequestToken &+= 1
                            }
                        }
                        .onChange(of: channel.id) { _, _ in
                            historyIndex = nil
                            stashedDraft = ""
                            suggestions = []
                        }

                        if !expanded {
                            charCountBadge
                            emojiPickerButton
                        }
                    }

                    if expanded {
                        HStack(spacing: 6) {
                            Spacer(minLength: 4)
                            charCountBadge
                            emojiPickerButton
                            sendOrSignInButton(compact: true)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, expanded ? 6 : 5)
                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.border), lineWidth: 0.75))

                if !expanded {
                    sendOrSignInButton(compact: false)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { composerWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, w in composerWidth = w }
                }
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(rgb: palette.surfaceBackground))
            .overlay(alignment: .top) {
                Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .chatterToggleEmotePickerInFocusedSplit)) { _ in
            if isFocused {
                showEmotePicker.toggle()
            }
        }
    }

    @ViewBuilder
    private var charCountBadge: some View {
        if charCount > 0 {
            Text("\(charCount)/500")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(charCount > 500 ? Color.red : (charCount > 420 ? Color.orange : Color(rgb: palette.timestampText)))
                .fixedSize()
        }
    }

    private var emojiPickerButton: some View {
        ChatterGhostIconButton(
            symbol: "face.smiling",
            iconSize: 14,
            iconWeight: .regular,
            width: 24,
            height: 22,
            cornerRadius: 6,
            active: showEmotePicker,
            palette: palette,
            action: { showEmotePicker.toggle() }
        )
        .help("Emote Picker (⌘E)")
        .popover(isPresented: $showEmotePicker, arrowEdge: .top) {
            EmotePickerPopover(channel: channel.id, emoteManager: emoteManager, palette: palette) { emote in
                if draftText.isEmpty || draftText.hasSuffix(" ") || draftText.hasSuffix("\n") {
                    draftText += "\(emote.code) "
                } else {
                    draftText += " \(emote.code) "
                }
            }
        }
    }

    @ViewBuilder
    private func sendOrSignInButton(compact: Bool) -> some View {
        if account.isAnonymous && channel.kind == .twitch {
            Button {
                onOpenSettings(.accounts)
            } label: {
                Text("Sign in")
                    .font(.system(size: compact ? 11 : 11.5, weight: .semibold))
                    .padding(.horizontal, compact ? 8 : 10)
                    .padding(.vertical, compact ? 4 : 6)
                    .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.chatterInteractive)
            .help("Open Accounts Settings to sign in with Twitch")
        } else {
            let isEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button(action: submitCurrentDraft) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: compact ? 11 : 12))
                    .frame(width: compact ? 24 : 28, height: compact ? 22 : 28)
                    .background(
                        RoundedRectangle(cornerRadius: compact ? 6 : 7)
                            .fill(isEmpty ? Color(rgb: palette.surfaceBackground) : Color(rgb: palette.accent))
                    )
                    .foregroundStyle(isEmpty ? Color(rgb: palette.timestampText) : Color.white)
            }
            .buttonStyle(.chatterInteractive)
            .disabled(isEmpty || charCount > 500)
        }
    }

    private var placeholderText: String {
        if account.isAnonymous {
            return "Viewing \(channel.id) read-only · Sign in to chat"
        }
        return "Send a message in \(channel.id)…"
    }

    private func submitCurrentDraft() {
        if account.isAnonymous && channel.kind == .twitch {
            onOpenSettings(.accounts)
            return
        }
        let normalized = draftText
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.count <= 500 else { return }
        var history = sentHistoryByChannel[channel.id] ?? []
        history.append(normalized)
        if history.count > 50 { history.removeFirst() }
        sentHistoryByChannel[channel.id] = history
        historyIndex = nil
        stashedDraft = ""
        suggestions = []
        draftText = ""
        onSend(normalized)
    }

    private func handleUpArrow() {
        if !suggestions.isEmpty {
            selectedSuggestionIndex = (selectedSuggestionIndex - 1 + suggestions.count) % suggestions.count
            return
        }
        navigateHistoryUp()
    }

    private func handleDownArrow() {
        if !suggestions.isEmpty {
            selectedSuggestionIndex = (selectedSuggestionIndex + 1) % suggestions.count
            return
        }
        navigateHistoryDown()
    }

    private func navigateHistoryUp() {
        let history = sentHistoryByChannel[channel.id] ?? []
        guard !history.isEmpty else { return }
        if let idx = historyIndex {
            let next = max(0, idx - 1)
            historyIndex = next
            draftText = history[next]
        } else {
            stashedDraft = draftText
            historyIndex = history.count - 1
            draftText = history.last ?? ""
        }
    }

    private func navigateHistoryDown() {
        let history = sentHistoryByChannel[channel.id] ?? []
        guard let idx = historyIndex else { return }
        if idx + 1 < history.count {
            historyIndex = idx + 1
            draftText = history[idx + 1]
        } else {
            historyIndex = nil
            draftText = stashedDraft
            stashedDraft = ""
        }
    }

    private func handleTabCompletion() {
        if !suggestions.isEmpty {
            let item = suggestions[selectedSuggestionIndex % suggestions.count]
            applySuggestion(item)
            return
        }
        updateAutocompleteSuggestions(for: draftText, force: true)
        if let first = suggestions.first {
            applySuggestion(first)
        }
    }

    private func updateAutocompleteSuggestions(for text: String, force: Bool = false) {
        let lastToken = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).last.map(String.init)
        guard let lastWord = lastToken,
              !text.hasSuffix(" "),
              !text.hasSuffix("\n"),
              !lastWord.isEmpty else {
            suggestions = []
            return
        }

        if lastWord.hasPrefix("@") {
            let prefix = String(lastWord.dropFirst())
            let matches: [String]
            if prefix.isEmpty {
                matches = Array(channel.recentChatters.prefix(8))
            } else {
                let lowerPrefix = prefix.lowercased()
                let startsWith = channel.recentChatters.filter { $0.lowercased().hasPrefix(lowerPrefix) }
                let contains = channel.recentChatters.filter {
                    let l = $0.lowercased()
                    return !l.hasPrefix(lowerPrefix) && l.contains(lowerPrefix)
                }
                matches = Array((startsWith + contains).prefix(8))
            }
            suggestions = matches.map { .user($0) }
            selectedSuggestionIndex = 0
            return
        }

        if lastWord.hasPrefix(":") && lastWord.count >= 2 {
            let query = String(lastWord.dropFirst())
            let matches = emoteManager.snapshot(for: channel.id).matchingEmotes(query: query, limit: 10)
            suggestions = matches.map { .emote($0) }
            selectedSuggestionIndex = 0
            return
        }

        if force && lastWord.count >= 2 {
            let matches = emoteManager.snapshot(for: channel.id).matchingEmotes(query: lastWord, limit: 10)
            suggestions = matches.map { .emote($0) }
            selectedSuggestionIndex = 0
            return
        }

        suggestions = []
    }

    private func applySuggestion(_ item: AutocompleteItem) {
        if let sepIdx = draftText.lastIndex(where: { $0 == " " || $0 == "\n" }) {
            let prefix = draftText[...sepIdx]
            draftText = String(prefix) + item.insertText + " "
        } else {
            draftText = item.insertText + " "
        }
        suggestions = []
    }
}

// MARK: - Native Auto-Growing Multiline AppKit NSTextView Bridge

private struct ComposerTextView: NSViewRepresentable {
    static let composerFont = NSFont.systemFont(ofSize: 13)
    static let placeholderFont = NSFont.systemFont(ofSize: 12.5)
    static let singleLineHeight: CGFloat = 22
    static let maxHeight: CGFloat = 102

    @Environment(\.chatterCursorTrackingEnabled) private var isCursorTrackingEnabled
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let placeholder: String
    let textColor: NSColor
    let placeholderColor: NSColor
    let focusRequestToken: Int
    let hasSuggestions: Bool
    let onBeginEditing: () -> Void
    let onSubmit: () -> Void
    let onTab: () -> Void
    let onHistoryUp: () -> Void
    let onHistoryDown: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> ComposerScrollView {
        let scrollView = ComposerScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.focusRingType = .none
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.isHidden = !isCursorTrackingEnabled

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.focusRingType = .none
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = Self.composerFont
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.typingAttributes = [.font: Self.composerFont, .foregroundColor: textColor]
        textView.placeholderText = placeholder
        textView.placeholderColor = placeholderColor
        textView.textContainerInset = NSSize(width: 0, height: 3)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.containerSize = NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: Self.singleLineHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.onBecameFirstResponder = { [weak coord = context.coordinator] in
            coord?.parent.onBeginEditing()
        }

        scrollView.documentView = textView
        scrollView.onWidthChanged = { [weak coord = context.coordinator] in
            coord?.recalculateHeight(for: scrollView)
        }
        context.coordinator.scrollView = scrollView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ nsView: ComposerScrollView, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        guard let textView = coord.textView else { return }

        if nsView.isHidden != !isCursorTrackingEnabled {
            nsView.isHidden = !isCursorTrackingEnabled
        }

        if textView.string != text {
            textView.string = text
            textView.typingAttributes = [.font: Self.composerFont, .foregroundColor: textColor]
            textView.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            textView.needsDisplay = true
            coord.recalculateHeight(for: nsView)
        }

        if coord.lastTextColor != textColor {
            coord.lastTextColor = textColor
            textView.textColor = textColor
            textView.insertionPointColor = textColor
            textView.typingAttributes = [.font: Self.composerFont, .foregroundColor: textColor]
        }

        if coord.lastPlaceholder != placeholder || coord.lastPlaceholderColor != placeholderColor {
            coord.lastPlaceholder = placeholder
            coord.lastPlaceholderColor = placeholderColor
            textView.placeholderText = placeholder
            textView.placeholderColor = placeholderColor
            textView.needsDisplay = true
        }

        if coord.lastFocusToken != focusRequestToken {
            coord.lastFocusToken = focusRequestToken
            let focusBlock = {
                guard let window = textView.window,
                      window.attachedSheet == nil,
                      !nsView.isHiddenOrHasHiddenAncestor else { return false }
                if window.firstResponder !== textView {
                    window.makeFirstResponder(textView)
                }
                let end = (textView.string as NSString).length
                textView.selectedRange = NSRange(location: end, length: 0)
                return true
            }
            DispatchQueue.main.async {
                if !focusBlock() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        _ = focusBlock()
                    }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class ComposerScrollView: NSScrollView {
        var onWidthChanged: (() -> Void)?
        private var lastWidth: CGFloat = 0

        override func layout() {
            super.layout()
            let w = contentSize.width
            if abs(w - lastWidth) > 0.5 && w > 10 {
                lastWidth = w
                if let tv = documentView as? NSTextView {
                    tv.frame.size.width = w
                    tv.textContainer?.containerSize = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
                }
                onWidthChanged?()
            }
        }
    }

    final class ComposerNSTextView: NSTextView {
        var placeholderText: String = ""
        var placeholderColor: NSColor = .secondaryLabelColor
        var onBecameFirstResponder: (() -> Void)?

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok {
                onBecameFirstResponder?()
            }
            return ok
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if string.isEmpty && !placeholderText.isEmpty {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: ComposerTextView.placeholderFont,
                    .foregroundColor: placeholderColor,
                    .paragraphStyle: style
                ]
                let drawRect = NSRect(
                    x: textContainerInset.width,
                    y: textContainerInset.height,
                    width: max(0, bounds.width - textContainerInset.width * 2),
                    height: max(0, bounds.height - textContainerInset.height * 2)
                )
                (placeholderText as NSString).draw(in: drawRect, withAttributes: attrs)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var scrollView: ComposerScrollView?
        weak var textView: ComposerNSTextView?
        var lastPlaceholder: String = ""
        var lastTextColor: NSColor?
        var lastPlaceholderColor: NSColor?
        var lastFocusToken: Int = 0

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            tv.needsDisplay = true
            if let sv = scrollView {
                recalculateHeight(for: sv)
            }
        }

        func recalculateHeight(for scrollView: ComposerScrollView) {
            guard let tv = textView,
                  let layoutManager = tv.layoutManager,
                  let textContainer = tv.textContainer else { return }

            let containerWidth = scrollView.contentSize.width
            if containerWidth > 10 {
                textContainer.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height
            let rawHeight = ceil(usedHeight + tv.textContainerInset.height * 2)
            let clamped = min(ComposerTextView.maxHeight, max(ComposerTextView.singleLineHeight, rawHeight))
            let needsScroll = rawHeight > ComposerTextView.maxHeight + 1

            if scrollView.hasVerticalScroller != needsScroll {
                scrollView.hasVerticalScroller = needsScroll
            }
            if abs(parent.measuredHeight - clamped) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if abs(self.parent.measuredHeight - clamped) > 0.5 {
                        self.parent.measuredHeight = clamped
                    }
                }
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if NSEvent.modifierFlags.contains(.shift) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                parent.onTab()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                if parent.hasSuggestions || isCaretOnFirstVisualLine(textView) {
                    parent.onHistoryUp()
                    return true
                }
                return false
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                if parent.hasSuggestions || isCaretOnLastVisualLine(textView) {
                    parent.onHistoryDown()
                    return true
                }
                return false
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }

        private func isCaretOnFirstVisualLine(_ tv: NSTextView) -> Bool {
            guard !tv.string.isEmpty,
                  let lm = tv.layoutManager,
                  let tc = tv.textContainer else { return true }
            lm.ensureLayout(for: tc)
            let loc = min(tv.selectedRange().location, (tv.string as NSString).length)
            if loc == 0 { return true }
            let glyphIdx = min(lm.glyphIndexForCharacter(at: max(0, loc - 1)), max(0, lm.numberOfGlyphs - 1))
            var firstLineRange = NSRange(location: 0, length: 0)
            _ = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLineRange)
            return glyphIdx < NSMaxRange(firstLineRange)
        }

        private func isCaretOnLastVisualLine(_ tv: NSTextView) -> Bool {
            guard !tv.string.isEmpty,
                  let lm = tv.layoutManager,
                  let tc = tv.textContainer else { return true }
            lm.ensureLayout(for: tc)
            let totalGlyphs = lm.numberOfGlyphs
            guard totalGlyphs > 0 else { return true }
            let loc = min(tv.selectedRange().location, (tv.string as NSString).length)
            if loc >= (tv.string as NSString).length { return true }
            let glyphIdx = min(lm.glyphIndexForCharacter(at: loc), totalGlyphs - 1)
            var lastLineRange = NSRange(location: 0, length: 0)
            _ = lm.lineFragmentRect(forGlyphAt: totalGlyphs - 1, effectiveRange: &lastLineRange)
            return glyphIdx >= lastLineRange.location
        }
    }
}
