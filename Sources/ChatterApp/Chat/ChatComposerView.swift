import SwiftUI
import AppKit
import ChatterCore

/// Fast chat input bar with Tab/Arrow autocomplete (emotes + @usernames), ↑/↓ sent history,
/// reply banner, character counter, and Emote Picker popover.
public struct ChatComposerView: View {
    public let channel: ChannelModel
    public let isFocused: Bool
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

    public var body: some View {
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

            // Input bar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ComposerTextField(
                        text: $draftText,
                        placeholder: placeholderText,
                        textColor: palette.primaryText.nsColor,
                        placeholderColor: palette.timestampText.nsColor,
                        focusRequestToken: focusRequestToken,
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
                    .frame(height: 22)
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

                    if charCount > 0 {
                        Text("\(charCount)/500")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(charCount > 500 ? Color.red : (charCount > 420 ? Color.orange : Color(rgb: palette.timestampText)))
                    }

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
                            if draftText.isEmpty || draftText.hasSuffix(" ") {
                                draftText += "\(emote.code) "
                            } else {
                                draftText += " \(emote.code) "
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.border), lineWidth: 0.75))

                if account.isAnonymous && channel.kind == .twitch {
                    Button {
                        onOpenSettings(.accounts)
                    } label: {
                        Text("Sign in")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Open Accounts Settings to sign in with Twitch")
                } else {
                    Button(action: submitCurrentDraft) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 12))
                            .frame(width: 28, height: 28)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(draftText.trimmingCharacters(in: .whitespaces).isEmpty ? Color(rgb: palette.elevatedSurface) : Color(rgb: palette.accent))
                            )
                            .foregroundStyle(draftText.trimmingCharacters(in: .whitespaces).isEmpty ? Color(rgb: palette.timestampText) : Color.white)
                    }
                    .buttonStyle(.chatterInteractive)
                    .disabled(draftText.trimmingCharacters(in: .whitespaces).isEmpty || charCount > 500)
                }
            }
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
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500 else { return }
        var history = sentHistoryByChannel[channel.id] ?? []
        history.append(trimmed)
        if history.count > 50 { history.removeFirst() }
        sentHistoryByChannel[channel.id] = history
        historyIndex = nil
        stashedDraft = ""
        suggestions = []
        draftText = ""
        onSend(trimmed)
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
        guard let lastWord = text.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init),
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
        var parts = draftText.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        if parts.isEmpty {
            draftText = item.insertText + " "
        } else {
            parts[parts.count - 1] = item.insertText
            draftText = parts.joined(separator: " ") + " "
        }
        suggestions = []
    }
}

// MARK: - AppKit NSTextField Bridge for Tab, Up/Down History, and Escape Key Handling

private struct ComposerTextField: NSViewRepresentable {
    @Environment(\.chatterCursorTrackingEnabled) private var isCursorTrackingEnabled
    @Binding var text: String
    let placeholder: String
    let textColor: NSColor
    let placeholderColor: NSColor
    let focusRequestToken: Int
    let onBeginEditing: () -> Void
    let onSubmit: () -> Void
    let onTab: () -> Void
    let onHistoryUp: () -> Void
    let onHistoryDown: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.isHidden = !isCursorTrackingEnabled
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        let coord = context.coordinator
        coord.parent = self
        if nsView.isHidden != !isCursorTrackingEnabled {
            nsView.isHidden = !isCursorTrackingEnabled
        }
        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
            }
        }
        if coord.lastTextColor != textColor {
            coord.lastTextColor = textColor
            nsView.textColor = textColor
        }
        if coord.lastPlaceholder != placeholder || coord.lastPlaceholderColor != placeholderColor {
            coord.lastPlaceholder = placeholder
            coord.lastPlaceholderColor = placeholderColor
            nsView.placeholderAttributedString = NSAttributedString(
                string: placeholder,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5),
                    .foregroundColor: placeholderColor
                ]
            )
        }
        if coord.lastFocusToken != focusRequestToken {
            coord.lastFocusToken = focusRequestToken
            DispatchQueue.main.async {
                nsView.window?.makeFirstResponder(nsView)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ComposerTextField
        var lastPlaceholder: String = ""
        var lastTextColor: NSColor?
        var lastPlaceholderColor: NSColor?
        var lastFocusToken: Int = 0

        init(_ parent: ComposerTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onBeginEditing()
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) {
                parent.onTab()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                parent.onHistoryUp()
                return true
            }
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                parent.onHistoryDown()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }
    }
}
