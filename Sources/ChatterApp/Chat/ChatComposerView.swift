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
        let snapshot = emoteManager.snapshot(for: channel.id)
        let renderedWidth = ComposerEmoteCodec.estimatedSingleLineWidth(
            for: draftText,
            snapshot: snapshot,
            emoteManager: emoteManager
        )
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
                            channelID: channel.id,
                            emoteManager: emoteManager,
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

// MARK: - Inline Composer Emote Attachment & Codec

@MainActor
private final class ComposerEmoteAttachment: NSTextAttachment {
    let emote: Emote
    let isAnimatedOverlay: Bool

    init(emote: Emote, media: DecodedEmoteMedia, font: NSFont, emoteHeight: CGFloat, animate: Bool) {
        self.emote = emote
        let useAnimatedOverlay = animate && media.isAnimated
        self.isAnimatedOverlay = useAnimatedOverlay
        super.init(data: nil, ofType: nil)

        let ratio: Double
        if let cg = media.firstFrame, cg.height > 0 {
            ratio = max(0.4, min(3.2, Double(cg.width) / Double(cg.height)))
        } else {
            ratio = max(0.4, min(3.2, emote.aspectRatio))
        }
        let width = round(emoteHeight * CGFloat(ratio))
        let size = NSSize(width: width, height: emoteHeight)
        let yOffset = round((font.ascender + font.descender - emoteHeight) * 0.5)
        self.bounds = CGRect(x: 0, y: yOffset, width: width, height: emoteHeight)

        if useAnimatedOverlay {
            self.image = ComposerEmoteCodec.transparentPlaceholder(size: size)
        } else if let cg = media.firstFrame {
            self.image = NSImage(cgImage: cg, size: size)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
private enum ComposerEmoteCodec {
    static let emoteHeight: CGFloat = 18
    private static var transparentCache: [String: NSImage] = [:]

    static func transparentPlaceholder(size: NSSize) -> NSImage {
        let key = "\(Int(size.width))x\(Int(size.height))"
        if let cached = transparentCache[key] { return cached }
        let img = NSImage(size: size)
        transparentCache[key] = img
        return img
    }

    /// Serializes an attributed string containing `ComposerEmoteAttachment`s back to plain Twitch text.
    static func plainText(from attributed: NSAttributedString) -> String {
        let total = attributed.length
        guard total > 0 else { return "" }
        let nsStr = attributed.string as NSString
        var output = ""
        output.reserveCapacity(total)

        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: total), options: []) { value, range, _ in
            if let emoteAttachment = value as? ComposerEmoteAttachment {
                for _ in 0..<range.length {
                    output.append(emoteAttachment.emote.code)
                }
            } else {
                let chunk = nsStr.substring(with: range)
                if chunk.contains("\u{FFFC}") {
                    output.append(chunk.replacingOccurrences(of: "\u{FFFC}", with: ""))
                } else {
                    output.append(chunk)
                }
            }
        }
        return output
    }

    /// Estimates the visual single-line width accounting for whitespace-terminated inline emotes.
    static func estimatedSingleLineWidth(
        for text: String,
        snapshot: ChannelEmoteSnapshot,
        emoteManager: EmoteManager
    ) -> CGFloat {
        let font = ComposerTextView.composerFont
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let ns = text as NSString
        let len = ns.length
        var totalWidth: CGFloat = 0
        var i = 0

        while i < len {
            let ch = ns.character(at: i)
            if isWhitespaceUTF16(ch) {
                let start = i
                while i < len && isWhitespaceUTF16(ns.character(at: i)) { i += 1 }
                totalWidth += ns.substring(with: NSRange(location: start, length: i - start)).size(withAttributes: attrs).width
            } else {
                let start = i
                while i < len && !isWhitespaceUTF16(ns.character(at: i)) { i += 1 }
                let token = ns.substring(with: NSRange(location: start, length: i - start))
                // Only tokens followed by whitespace are converted to inline emotes
                if i < len, let emote = snapshot.lookupAll(token), let media = emoteManager.cachedMedia(forKey: emote.cacheKey) {
                    let ratio: Double
                    if let cg = media.firstFrame, cg.height > 0 {
                        ratio = max(0.4, min(3.2, Double(cg.width) / Double(cg.height)))
                    } else {
                        ratio = max(0.4, min(3.2, emote.aspectRatio))
                    }
                    totalWidth += round(emoteHeight * CGFloat(ratio))
                } else {
                    totalWidth += (token as NSString).size(withAttributes: attrs).width
                }
            }
        }
        return totalWidth
    }

    /// Builds an attributed string from plain text, converting every whitespace-terminated emote
    /// code into an inline `ComposerEmoteAttachment` (and triggering loads for uncached emotes).
    static func buildAttributedString(
        from text: String,
        textColor: NSColor,
        snapshot: ChannelEmoteSnapshot,
        emoteManager: EmoteManager,
        onMediaReady: @escaping @MainActor () -> Void
    ) -> NSAttributedString {
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: ComposerTextView.composerFont,
            .foregroundColor: textColor
        ]
        let result = NSMutableAttributedString()
        let ns = text as NSString
        let len = ns.length
        var i = 0
        let animate = EmoteAnimationClock.shared.isEnabled

        while i < len {
            let ch = ns.character(at: i)
            if isWhitespaceUTF16(ch) {
                let start = i
                while i < len && isWhitespaceUTF16(ns.character(at: i)) { i += 1 }
                result.append(NSAttributedString(string: ns.substring(with: NSRange(location: start, length: i - start)), attributes: baseAttrs))
            } else {
                let start = i
                while i < len && !isWhitespaceUTF16(ns.character(at: i)) { i += 1 }
                let token = ns.substring(with: NSRange(location: start, length: i - start))
                if i < len, let emote = snapshot.lookupAll(token) {
                    if let media = emoteManager.cachedMedia(forKey: emote.cacheKey) {
                        let attachment = ComposerEmoteAttachment(
                            emote: emote,
                            media: media,
                            font: ComposerTextView.composerFont,
                            emoteHeight: emoteHeight,
                            animate: animate
                        )
                        let attStr = NSMutableAttributedString(attachment: attachment)
                        attStr.addAttributes(baseAttrs, range: NSRange(location: 0, length: attStr.length))
                        result.append(attStr)
                    } else {
                        result.append(NSAttributedString(string: token, attributes: baseAttrs))
                        emoteManager.loadMedia(key: emote.cacheKey, url: emote.imageURL, maxPixelSize: 64) { loaded in
                            guard loaded != nil else { return }
                            Task { @MainActor in onMediaReady() }
                        }
                    }
                } else {
                    result.append(NSAttributedString(string: token, attributes: baseAttrs))
                }
            }
        }
        return result
    }

    @inline(__always)
    static func isWhitespaceUTF16(_ u: unichar) -> Bool {
        u == 0x20 || u == 0x09 || u == 0x0A || u == 0x0D || u == 0xA0
    }

    @inline(__always)
    static func isBoundaryUTF16(_ u: unichar) -> Bool {
        isWhitespaceUTF16(u) || u == 0xFFFC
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
    let channelID: String
    let emoteManager: EmoteManager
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
        textView.wantsLayer = true
        textView.drawsBackground = false
        textView.focusRingType = .none
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.allowsUndo = true
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.enabledTextCheckingTypes = 0
        textView.font = Self.composerFont
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.typingAttributes = [.font: Self.composerFont, .foregroundColor: textColor]
        textView.placeholderText = placeholder
        textView.placeholderColor = placeholderColor
        textView.textContainerInset = NSSize(width: 0, height: 2)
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
            coord?.textView?.repositionEmoteOverlays()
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

        let currentPlain = ComposerEmoteCodec.plainText(from: textView.attributedString())
        let channelChanged = coord.lastChannelID != channelID
        if currentPlain != text || channelChanged {
            coord.lastChannelID = channelID
            coord.applyExternalText(text, to: textView, scrollView: nsView)
        }

        if coord.lastTextColor != textColor {
            coord.lastTextColor = textColor
            textView.textColor = textColor
            textView.insertionPointColor = textColor
            textView.typingAttributes = [.font: Self.composerFont, .foregroundColor: textColor]
            if let storage = textView.textStorage, storage.length > 0 {
                storage.addAttribute(.foregroundColor, value: textColor, range: NSRange(location: 0, length: storage.length))
            }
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
                let end = textView.textStorage?.length ?? 0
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
        private var activeEmoteBindings: [(layer: AnimatedEmoteLayer, range: NSRange)] = []

        deinit {
            let bindings = activeEmoteBindings
            Task { @MainActor in
                for binding in bindings {
                    EmoteAnimationClock.shared.unregister(binding.layer)
                }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                clearEmoteOverlays()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func becomeFirstResponder() -> Bool {
            let ok = super.becomeFirstResponder()
            if ok {
                onBecameFirstResponder?()
            }
            return ok
        }

        // Preserve plain Twitch emote codes when copying or cutting inline emotes.
        override func copy(_ sender: Any?) {
            let sel = selectedRange()
            guard sel.length > 0, let storage = textStorage else { return }
            let sub = storage.attributedSubstring(from: sel)
            let plain = ComposerEmoteCodec.plainText(from: sub)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(plain, forType: .string)
        }

        override func cut(_ sender: Any?) {
            let sel = selectedRange()
            guard sel.length > 0, let storage = textStorage else { return }
            copy(sender)
            if shouldChangeText(in: sel, replacementString: "") {
                storage.replaceCharacters(in: sel, with: "")
                didChangeText()
            }
        }

        override func paste(_ sender: Any?) {
            pasteAsPlainText(sender)
        }

        func clearEmoteOverlays() {
            for binding in activeEmoteBindings {
                EmoteAnimationClock.shared.unregister(binding.layer)
                binding.layer.removeFromSuperlayer()
            }
            activeEmoteBindings.removeAll(keepingCapacity: true)
        }

        func syncEmoteOverlays(emoteManager: EmoteManager) {
            clearEmoteOverlays()
            guard EmoteAnimationClock.shared.isEnabled,
                  let storage = textStorage,
                  let lm = layoutManager,
                  let tc = textContainer,
                  storage.length > 0 else { return }

            lm.ensureLayout(for: tc)
            let fullRange = NSRange(location: 0, length: storage.length)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            storage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
                guard let emoteAtt = value as? ComposerEmoteAttachment,
                      emoteAtt.isAnimatedOverlay,
                      let media = emoteManager.cachedMedia(forKey: emoteAtt.emote.cacheKey),
                      media.isAnimated else { return }
                let gr = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var rect = lm.boundingRect(forGlyphRange: gr, in: tc)
                rect.origin.x += textContainerOrigin.x
                rect.origin.y += textContainerOrigin.y
                let layer = AnimatedEmoteLayer()
                layer.hostView = self
                layer.frame = rect
                layer.media = media
                self.layer?.addSublayer(layer)
                self.activeEmoteBindings.append((layer: layer, range: range))
                EmoteAnimationClock.shared.register(layer)
            }
            CATransaction.commit()
        }

        func repositionEmoteOverlays() {
            guard !activeEmoteBindings.isEmpty,
                  let storage = textStorage,
                  let lm = layoutManager,
                  let tc = textContainer,
                  storage.length > 0 else { return }
            lm.ensureLayout(for: tc)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for binding in activeEmoteBindings where NSMaxRange(binding.range) <= storage.length {
                let gr = lm.glyphRange(forCharacterRange: binding.range, actualCharacterRange: nil)
                var rect = lm.boundingRect(forGlyphRange: gr, in: tc)
                rect.origin.x += textContainerOrigin.x
                rect.origin.y += textContainerOrigin.y
                binding.layer.frame = rect
            }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            if !activeEmoteBindings.isEmpty {
                repositionEmoteOverlays()
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            if (textStorage?.length ?? 0) == 0 && !placeholderText.isEmpty {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: ComposerTextView.placeholderFont,
                    .foregroundColor: placeholderColor,
                    .paragraphStyle: style
                ]
                let drawRect = NSRect(
                    x: textContainerInset.width,
                    y: textContainerInset.height + 1,
                    width: max(0, bounds.width - textContainerInset.width * 2),
                    height: max(0, bounds.height - textContainerInset.height * 2)
                )
                (placeholderText as NSString).draw(in: drawRect, withAttributes: attrs)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var scrollView: ComposerScrollView?
        weak var textView: ComposerNSTextView?
        var lastChannelID: String = ""
        var lastPlaceholder: String = ""
        var lastTextColor: NSColor?
        var lastPlaceholderColor: NSColor?
        var lastFocusToken: Int = 0
        private var isTransformingEmotes = false

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func applyExternalText(_ newText: String, to tv: ComposerNSTextView, scrollView: ComposerScrollView) {
            guard !isTransformingEmotes else { return }
            isTransformingEmotes = true
            defer { isTransformingEmotes = false }

            let snapshot = parent.emoteManager.snapshot(for: parent.channelID)
            let channelID = parent.channelID
            let built = ComposerEmoteCodec.buildAttributedString(
                from: newText,
                textColor: parent.textColor,
                snapshot: snapshot,
                emoteManager: parent.emoteManager
            ) { [weak self] in
                guard let self, self.parent.channelID == channelID, let tv = self.textView else { return }
                self.replaceCompletedEmoteTokens(in: tv)
            }

            tv.undoManager?.removeAllActions()
            tv.textStorage?.setAttributedString(built)
            tv.typingAttributes = [.font: ComposerTextView.composerFont, .foregroundColor: parent.textColor]
            tv.selectedRange = NSRange(location: built.length, length: 0)
            tv.needsDisplay = true
            recalculateHeight(for: scrollView)
            tv.syncEmoteOverlays(emoteManager: parent.emoteManager)
        }

        func textDidChange(_ notification: Notification) {
            guard !isTransformingEmotes, let tv = notification.object as? ComposerNSTextView else { return }
            let isUndoing = tv.undoManager?.isUndoing ?? false
            if !tv.hasMarkedText() && !isUndoing {
                replaceCompletedEmoteTokens(in: tv)
            }
            let plain = ComposerEmoteCodec.plainText(from: tv.attributedString())
            if parent.text != plain {
                parent.text = plain
            }
            tv.typingAttributes = [.font: ComposerTextView.composerFont, .foregroundColor: parent.textColor]
            tv.needsDisplay = true
            if let sv = scrollView {
                recalculateHeight(for: sv)
            }
            tv.syncEmoteOverlays(emoteManager: parent.emoteManager)
        }

        /// Scans the composer textStorage for plain-text emote codes immediately followed by
        /// whitespace and swaps them in-place for `ComposerEmoteAttachment`s while preserving caret position.
        func replaceCompletedEmoteTokens(in tv: ComposerNSTextView) {
            guard !isTransformingEmotes,
                  !tv.hasMarkedText(),
                  let storage = tv.textStorage,
                  storage.length > 0 else { return }

            let snapshot = parent.emoteManager.snapshot(for: parent.channelID)
            let ns = storage.string as NSString
            let len = ns.length
            let selection = tv.selectedRange()
            let channelID = parent.channelID

            struct Match {
                let range: NSRange
                let emote: Emote
                let media: DecodedEmoteMedia
            }

            var matches: [Match] = []
            var i = 0
            while i < len {
                let ch = ns.character(at: i)
                if ComposerEmoteCodec.isBoundaryUTF16(ch) {
                    i += 1
                    continue
                }
                let start = i
                while i < len && !ComposerEmoteCodec.isBoundaryUTF16(ns.character(at: i)) {
                    i += 1
                }
                // Only replace once terminated by whitespace (space / tab / newline)
                guard i < len && ComposerEmoteCodec.isWhitespaceUTF16(ns.character(at: i)) else {
                    continue
                }
                let tokenRange = NSRange(location: start, length: i - start)
                // Do not disturb active non-empty text selection
                if selection.length > 0 && NSIntersectionRange(selection, tokenRange).length > 0 {
                    continue
                }
                let token = ns.substring(with: tokenRange)
                guard let emote = snapshot.lookupAll(token) else { continue }

                if let media = parent.emoteManager.cachedMedia(forKey: emote.cacheKey) {
                    matches.append(Match(range: tokenRange, emote: emote, media: media))
                } else {
                    parent.emoteManager.loadMedia(key: emote.cacheKey, url: emote.imageURL, maxPixelSize: 64) { [weak self] loaded in
                        guard loaded != nil else { return }
                        Task { @MainActor in
                            guard let self, self.parent.channelID == channelID, let tv = self.textView else { return }
                            self.replaceCompletedEmoteTokens(in: tv)
                        }
                    }
                }
            }

            guard !matches.isEmpty else { return }

            isTransformingEmotes = true
            defer { isTransformingEmotes = false }

            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: ComposerTextView.composerFont,
                .foregroundColor: parent.textColor
            ]
            let animate = EmoteAnimationClock.shared.isEnabled
            var newSel = selection

            // Use undo-aware insertText(_:replacementRange:) back-to-front so ⌘Z cleanly reverts
            // an inline emote back to its text code without ever corrupting undo ranges.
            tv.undoManager?.beginUndoGrouping()
            for match in matches.reversed() {
                let attachment = ComposerEmoteAttachment(
                    emote: match.emote,
                    media: match.media,
                    font: ComposerTextView.composerFont,
                    emoteHeight: ComposerEmoteCodec.emoteHeight,
                    animate: animate
                )
                let attStr = NSMutableAttributedString(attachment: attachment)
                attStr.addAttributes(baseAttrs, range: NSRange(location: 0, length: attStr.length))
                tv.insertText(attStr, replacementRange: match.range)

                let delta = attStr.length - match.range.length
                if newSel.location >= NSMaxRange(match.range) {
                    newSel.location += delta
                } else if newSel.location > match.range.location {
                    newSel.location = match.range.location + attStr.length
                }
            }
            tv.undoManager?.endUndoGrouping()

            newSel.location = max(0, min(newSel.location, storage.length))
            newSel.length = min(newSel.length, storage.length - newSel.location)
            tv.selectedRange = newSel
            tv.typingAttributes = baseAttrs
            tv.needsDisplay = true
            if let sv = scrollView {
                recalculateHeight(for: sv)
            }
            tv.syncEmoteOverlays(emoteManager: parent.emoteManager)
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
