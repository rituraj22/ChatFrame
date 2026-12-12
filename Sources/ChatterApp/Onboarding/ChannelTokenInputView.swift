import SwiftUI
import AppKit
import ChatterCore

/// Tactile tokenized channel input where pressing Space (or pasting space/comma/newline-separated names)
/// immediately splits channels into clearly visible, numbered, removable pill chips — supporting
/// 1, 2, 3, 4, 5, 6, 8, 9+ channels with a live layout preview.
///
/// Backspace UX (two-step safe delete):
/// 1. First Backspace on empty draft (including right after Space committed a chip) arms the previous chip in red.
/// 2. Second Backspace removes that channel chip completely.
public struct ChannelTokenInputView: View {
    @Binding public var tokens: [String]
    @Binding public var draft: String
    public let placeholder: String
    public let addMorePlaceholder: String
    public let palette: ThemePalette
    public let layoutPreset: SplitLayoutPreset
    public let autoFocus: Bool
    public let showLayoutPreview: Bool
    public let showSubmitAccessory: Bool
    public let onSubmit: () -> Void
    public let onEscape: (() -> Void)?

    @State private var armedForDeleteIndex: Int? = nil
    @State private var isFieldFocused: Bool = false
    @State private var focusRequestID: Int = 0

    public init(
        tokens: Binding<[String]>,
        draft: Binding<String>,
        placeholder: String = "Channels (press Space between names: caedrel lirik shroud…)",
        addMorePlaceholder: String = "Add channel…",
        palette: ThemePalette,
        layoutPreset: SplitLayoutPreset = .smart,
        autoFocus: Bool = false,
        showLayoutPreview: Bool = true,
        showSubmitAccessory: Bool = false,
        onSubmit: @escaping () -> Void,
        onEscape: (() -> Void)? = nil
    ) {
        self._tokens = tokens
        self._draft = draft
        self.placeholder = placeholder
        self.addMorePlaceholder = addMorePlaceholder
        self.palette = palette
        self.layoutPreset = layoutPreset
        self.autoFocus = autoFocus
        self.showLayoutPreview = showLayoutPreview
        self.showSubmitAccessory = showSubmitAccessory
        self.onSubmit = onSubmit
        self.onEscape = onEscape
    }

    /// All channels currently represented (committed chips + any non-empty draft text).
    public var resolvedChannels: [String] {
        Self.resolve(tokens: tokens, draft: draft)
    }

    private static let tokenSeparators = CharacterSet(charactersIn: " \t\n\r,;")

    public static func resolve(tokens: [String], draft: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in tokens {
            let clean = cleanChannelToken(raw)
            guard !clean.isEmpty, seen.insert(clean.lowercased()).inserted else { continue }
            result.append(clean)
        }
        let extra = draft
            .components(separatedBy: tokenSeparators)
            .map { cleanChannelToken($0) }
            .filter { !$0.isEmpty }
        for ch in extra where seen.insert(ch.lowercased()).inserted {
            result.append(ch)
        }
        return result
    }

    public static func cleanChannelToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
    }

    public var body: some View {
        let allChannels = resolvedChannels
        let isMulti = allChannels.count >= 2

        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isMulti ? layoutPreset.symbolName : "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.accent))
                    .padding(.top, 5)

                TokenWrapLayout(horizontalSpacing: 5, verticalSpacing: 5, minTrailingWidth: tokens.isEmpty ? 120 : 88) {
                    ForEach(Array(tokens.enumerated()), id: \.element) { idx, channel in
                        tokenChipView(index: idx, channel: channel)
                    }

                    draftTextFieldView
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showSubmitAccessory {
                    Button(action: onSubmit) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(allChannels.isEmpty ? Color(rgb: palette.timestampText) : Color(rgb: palette.accent))
                    }
                    .buttonStyle(.chatterInteractive)
                    .disabled(allChannels.isEmpty)
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 9))
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(
                        isFieldFocused ? Color(rgb: palette.accent).opacity(0.75) : Color(rgb: palette.border),
                        lineWidth: isFieldFocused ? 1.15 : 0.85
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                armedForDeleteIndex = nil
                focusRequestID += 1
            }

            if showLayoutPreview && isMulti {
                HStack(spacing: 8) {
                    LayoutModeWireframePreview(preset: layoutPreset, count: allChannels.count, isSelected: true, palette: palette)
                        .frame(width: 24, height: 15)

                    Text("\(allChannels.count) channels · \(SplitNode.layoutDescription(preset: layoutPreset, count: allChannels.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.primaryText))

                    Text("· Space to add")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(rgb: palette.timestampText))

                    Spacer(minLength: 4)

                    if !tokens.isEmpty || !draft.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) {
                                tokens.removeAll()
                                draft = ""
                                armedForDeleteIndex = nil
                            }
                            focusRequestID += 1
                        } label: {
                            Text("Clear")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color(rgb: palette.secondaryText))
                        }
                        .buttonStyle(.chatterInteractive)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(rgb: palette.accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color(rgb: palette.accent).opacity(0.22), lineWidth: 0.6)
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onChange(of: tokens.count) { _, newCount in
            if let armed = armedForDeleteIndex, armed >= newCount {
                armedForDeleteIndex = nil
            }
        }
    }

    private func tokenChipView(index idx: Int, channel: String) -> some View {
        ChannelTokenChip(
            index: idx + 1,
            channel: channel,
            isArmedForDelete: armedForDeleteIndex == idx,
            palette: palette,
            onRemove: {
                withAnimation(.easeOut(duration: 0.12)) {
                    if idx < tokens.count {
                        tokens.remove(at: idx)
                    }
                    armedForDeleteIndex = nil
                }
                focusRequestID += 1
            }
        )
    }

    private var draftTextFieldView: some View {
        TokenDraftTextField(
            text: $draft,
            placeholder: tokens.isEmpty ? placeholder : addMorePlaceholder,
            textColor: NSColor(Color(rgb: palette.primaryText)),
            placeholderColor: NSColor(Color(rgb: palette.timestampText)),
            autoFocus: autoFocus,
            focusRequestID: focusRequestID,
            onFocusChanged: { focused in
                isFieldFocused = focused
                if !focused {
                    armedForDeleteIndex = nil
                }
            },
            onTextEdited: { newValue in
                if !newValue.isEmpty {
                    armedForDeleteIndex = nil
                }
                commitSeparatedTokensIfNeeded(from: newValue)
            },
            onBackspaceWhenEmpty: {
                handleBackspaceOnEmptyOrSpace()
            },
            onEscape: {
                if armedForDeleteIndex != nil {
                    withAnimation(.easeOut(duration: 0.1)) {
                        armedForDeleteIndex = nil
                    }
                    return true
                }
                if let onEscape {
                    onEscape()
                    return true
                }
                return false
            },
            onSubmit: onSubmit
        )
        .frame(height: 19)
    }

    private func handleBackspaceOnEmptyOrSpace() {
        guard !tokens.isEmpty else {
            draft = ""
            armedForDeleteIndex = nil
            return
        }
        // Clear any trailing spaces right after the previous chip
        if !draft.isEmpty {
            draft = ""
        }
        let lastIdx = tokens.count - 1
        if armedForDeleteIndex == lastIdx {
            withAnimation(.easeOut(duration: 0.12)) {
                tokens.removeLast()
                armedForDeleteIndex = nil
            }
        } else {
            withAnimation(.easeOut(duration: 0.1)) {
                armedForDeleteIndex = lastIdx
            }
        }
    }

    private func commitSeparatedTokensIfNeeded(from raw: String) {
        guard raw.rangeOfCharacter(from: Self.tokenSeparators) != nil else { return }
        let parts = raw.components(separatedBy: Self.tokenSeparators)
        guard parts.count >= 2 else { return }

        let completed = parts.dropLast()
            .map { Self.cleanChannelToken($0) }
            .filter { !$0.isEmpty }
        let trailing = parts.last.map { Self.cleanChannelToken($0) } ?? ""

        if !completed.isEmpty {
            var seen = Set(tokens.map { $0.lowercased() })
            let uniqueCompleted = completed.filter { seen.insert($0.lowercased()).inserted }
            if !uniqueCompleted.isEmpty {
                withAnimation(.easeOut(duration: 0.12)) {
                    tokens.append(contentsOf: uniqueCompleted)
                    armedForDeleteIndex = nil
                }
            }
        }
        draft = trailing
    }
}

/// Native AppKit NSTextField wrapper that intercepts `deleteBackward:` at the field-editor level
/// so two-step red-arm backspace works 100% reliably even right after whitespace (`"shroud, "`).
private struct TokenDraftTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let textColor: NSColor
    let placeholderColor: NSColor
    let autoFocus: Bool
    let focusRequestID: Int
    let onFocusChanged: (Bool) -> Void
    let onTextEdited: (String) -> Void
    let onBackspaceWhenEmpty: () -> Void
    let onEscape: () -> Bool
    let onSubmit: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> FocusAwareTokenTextField {
        let field = FocusAwareTokenTextField()
        field.autoFocusOnAttach = autoFocus
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13.5, weight: .regular)
        field.textColor = textColor
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        applyPlaceholderIfNeeded(to: field, coordinator: context.coordinator)
        return field
    }

    func updateNSView(_ nsView: FocusAwareTokenTextField, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastTextColor != textColor {
            context.coordinator.lastTextColor = textColor
            nsView.textColor = textColor
        }
        applyPlaceholderIfNeeded(to: nsView, coordinator: context.coordinator)

        if nsView.stringValue != text {
            nsView.stringValue = text
            if let editor = nsView.currentEditor() as? NSTextView {
                if editor.string != text {
                    editor.string = text
                }
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            }
        }

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            DispatchQueue.main.async { [weak nsView] in
                nsView?.window?.makeFirstResponder(nsView)
            }
        }
    }

    private func applyPlaceholderIfNeeded(to field: NSTextField, coordinator: Coordinator) {
        guard coordinator.lastPlaceholder != placeholder || coordinator.lastPlaceholderColor != placeholderColor else {
            return
        }
        coordinator.lastPlaceholder = placeholder
        coordinator.lastPlaceholderColor = placeholderColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: placeholderColor,
                .font: NSFont.systemFont(ofSize: 13.5, weight: .regular)
            ]
        )
    }

    final class FocusAwareTokenTextField: NSTextField {
        var autoFocusOnAttach = false
        private var didAutoFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard autoFocusOnAttach, !didAutoFocus, let window else { return }
            didAutoFocus = true
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window else { return }
                window.makeFirstResponder(self)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TokenDraftTextField
        var lastFocusRequestID: Int = 0
        var lastPlaceholder: String?
        var lastPlaceholderColor: NSColor?
        var lastTextColor: NSColor?

        init(_ parent: TokenDraftTextField) {
            self.parent = parent
            self.lastFocusRequestID = parent.focusRequestID
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChanged(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChanged(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let val = field.stringValue
            parent.text = val
            parent.onTextEdited(val)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
                let current = textView.string
                // Empty OR whitespace-only (e.g. right after typing a space after a comma):
                // trigger two-step red-arm -> delete on previous channel chip!
                if current.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !current.isEmpty {
                        textView.string = ""
                        if let field = control as? NSTextField {
                            field.stringValue = ""
                        }
                        parent.text = ""
                    }
                    parent.onBackspaceWhenEmpty()
                    return true
                }
                return false
            }

            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }

            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                return parent.onEscape()
            }

            return false
        }
    }
}

/// Crisp numbered pill chip representing one comma-separated channel.
/// Turns vivid red when armed for deletion on first Backspace.
private struct ChannelTokenChip: View {
    let index: Int
    let channel: String
    let isArmedForDelete: Bool
    let palette: ThemePalette
    let onRemove: () -> Void

    @State private var isRemoveHovered = false

    var body: some View {
        let tint: Color = isArmedForDelete ? .red : Color(rgb: palette.accent)

        HStack(spacing: 5) {
            Text("\(index)")
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(isArmedForDelete ? .white : tint)
                .frame(minWidth: 15, minHeight: 15)
                .padding(.horizontal, index >= 10 ? 3 : 0)
                .background(isArmedForDelete ? Color.red : tint.opacity(0.18), in: Capsule())

            Text(channel == "/mentions" ? "Mentions" : channel)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isArmedForDelete ? Color.red : Color(rgb: palette.primaryText))
                .lineLimit(1)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(
                        isArmedForDelete
                            ? Color.red
                            : (isRemoveHovered ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                    )
                    .frame(width: 14, height: 14)
                    .background(
                        Circle()
                            .fill(isRemoveHovered ? tint.opacity(0.25) : Color.clear)
                    )
            }
            .buttonStyle(.chatterInteractive)
            .onHover { hovering in
                isRemoveHovered = hovering
            }
            .help(isArmedForDelete ? "Press Backspace again to remove \(channel)" : "Remove \(channel)")
        }
        .padding(.leading, 5)
        .padding(.trailing, 5)
        .padding(.vertical, 3.5)
        .background(tint.opacity(isArmedForDelete ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 6.5))
        .overlay(
            RoundedRectangle(cornerRadius: 6.5)
                .stroke(tint.opacity(isArmedForDelete ? 0.88 : 0.42), lineWidth: isArmedForDelete ? 1.25 : 0.85)
        )
        .arrowCursor()
    }
}

/// Live miniature wireframe preview for ANY dynamic layout mode (`Smart`, `Columns Only`, `Rows Only`, `Main + Stack`)
/// and ANY number of panes!
public struct LayoutModeWireframePreview: View {
    public let preset: SplitLayoutPreset
    public let count: Int
    public let isSelected: Bool
    public let palette: ThemePalette

    private var paneFill: Color {
        isSelected ? Color(rgb: palette.accent).opacity(0.72) : Color(rgb: palette.secondaryText).opacity(0.36)
    }

    public var body: some View {
        let effectiveCount = max(1, count)
        let gap: CGFloat = 2
        Group {
            switch preset {
            case .smart:
                let rows = SplitNode.autoLayoutRowCounts(for: effectiveCount)
                VStack(spacing: gap) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, cols in
                        HStack(spacing: gap) {
                            ForEach(0..<cols, id: \.self) { _ in pane }
                        }
                    }
                }
            case .columns:
                let shownCols = min(max(effectiveCount, 1), 6)
                HStack(spacing: gap) {
                    ForEach(0..<shownCols, id: \.self) { _ in pane }
                }
            case .rows:
                let shownRows = min(max(effectiveCount, 1), 5)
                VStack(spacing: gap) {
                    ForEach(0..<shownRows, id: \.self) { _ in pane }
                }
            case .mainAndStack:
                if effectiveCount <= 1 {
                    pane
                } else {
                    let stackCount = min(effectiveCount - 1, 4)
                    GeometryReader { geo in
                        let avail = max(0, geo.size.width - gap)
                        let mainW = avail * 0.58
                        let stackW = max(0, avail - mainW)
                        HStack(spacing: gap) {
                            pane.frame(width: mainW)
                            VStack(spacing: gap) {
                                ForEach(0..<stackCount, id: \.self) { _ in pane }
                            }
                            .frame(width: stackW)
                        }
                    }
                }
            }
        }
    }

    private var pane: some View {
        RoundedRectangle(cornerRadius: 1.8)
            .fill(paneFill)
    }
}

/// Native SwiftUI wrapping flow layout for token chips + trailing flexible text field.
private struct TokenWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5
    var minTrailingWidth: CGFloat = 110

    private struct PlacedRow {
        var indices: [Int]
        var sizes: [CGSize]
        var height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = max(120, proposal.width ?? 420)
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { $0 + $1.height }
            + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        return CGSize(width: maxWidth, height: max(24, totalHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(120, bounds.width)
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)

        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for (itemPos, subviewIndex) in row.indices.enumerated() {
                let isLastOverall = (subviewIndex == subviews.count - 1)
                let size = row.sizes[itemPos]
                let offeredWidth: CGFloat = isLastOverall ? max(size.width, bounds.maxX - x) : size.width
                let itemY = y + (row.height - size.height) * 0.5
                subviews[subviewIndex].place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: offeredWidth, height: size.height)
                )
                x += offeredWidth + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [PlacedRow] {
        guard !subviews.isEmpty else { return [] }
        var rows: [PlacedRow] = []
        var currentIndices: [Int] = []
        var currentSizes: [CGSize] = []
        var currentWidth: CGFloat = 0
        var currentHeight: CGFloat = 0

        for idx in subviews.indices {
            let isLast = (idx == subviews.count - 1)
            let rawSize = subviews[idx].sizeThatFits(.unspecified)
            let itemWidth: CGFloat = isLast
                ? min(maxWidth, max(minTrailingWidth, rawSize.width))
                : min(maxWidth, rawSize.width)
            let itemSize = CGSize(width: itemWidth, height: rawSize.height)

            let neededWidth = currentIndices.isEmpty ? itemSize.width : (currentWidth + horizontalSpacing + itemSize.width)
            if !currentIndices.isEmpty && neededWidth > maxWidth {
                rows.append(PlacedRow(indices: currentIndices, sizes: currentSizes, height: currentHeight))
                currentIndices = [idx]
                currentSizes = [itemSize]
                currentWidth = itemSize.width
                currentHeight = itemSize.height
            } else {
                currentIndices.append(idx)
                currentSizes.append(itemSize)
                currentWidth = neededWidth
                currentHeight = max(currentHeight, itemSize.height)
            }
        }

        if !currentIndices.isEmpty {
            rows.append(PlacedRow(indices: currentIndices, sizes: currentSizes, height: currentHeight))
        }
        return rows
    }
}
