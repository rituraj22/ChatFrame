import SwiftUI
import ChatterCore

/// Clean, unified channel & multi-pane workspace launcher sheet.
/// - In New Tab mode (`allowCustomLayout = true`): enter 1 or ANY number of comma-separated channels
///   (each comma snaps into a numbered removable chip; two-step Backspace arms red then removes),
///   and pick how to arrange them: Smart (default), Columns Only, Rows Only, or Main + Stack.
/// - In Add Column / Add Row mode (`allowsMultipleChannels = true`): tokenized comma-chip entry.
/// - In Single-Pane mode (Split, Switch Channel): crisp single-channel input + 1-click chips.
public struct AddChannelSheet: View {
    public let title: String
    public let subtitle: String?
    public let allowCustomLayout: Bool
    public let allowsMultipleChannels: Bool
    public let recentChannels: [String]
    public let followedLiveStreams: [FollowedLiveStream]
    public let palette: ThemePalette
    public let onConfirmSingle: (String) -> Void
    public let onConfirmCustomLayout: ((SplitLayoutPreset, [String], String?) -> Void)?
    public let onCancel: () -> Void

    @State private var selectedPreset: SplitLayoutPreset = .smart
    @State private var tokenChannels: [String] = []
    @State private var tokenDraft: String = ""
    @State private var singleInput: String = ""
    @State private var customTabTitle: String = ""
    @FocusState private var singleFieldFocused: Bool

    public init(
        title: String,
        subtitle: String? = nil,
        allowCustomLayout: Bool = false,
        allowsMultipleChannels: Bool = true,
        recentChannels: [String],
        followedLiveStreams: [FollowedLiveStream],
        palette: ThemePalette,
        onConfirmSingle: @escaping (String) -> Void,
        onConfirmCustomLayout: ((SplitLayoutPreset, [String], String?) -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.allowCustomLayout = allowCustomLayout
        self.allowsMultipleChannels = allowsMultipleChannels
        self.recentChannels = recentChannels
        self.followedLiveStreams = followedLiveStreams
        self.palette = palette
        self.onConfirmSingle = onConfirmSingle
        self.onConfirmCustomLayout = onConfirmCustomLayout
        self.onCancel = onCancel
    }

    private var resolvedTokenChannels: [String] {
        ChannelTokenInputView.resolve(tokens: tokenChannels, draft: tokenDraft)
    }

    private var canSubmit: Bool {
        if allowsMultipleChannels {
            return !resolvedTokenChannels.isEmpty
        }
        return !ChannelTokenInputView.cleanChannelToken(singleInput).isEmpty
    }

    private var confirmButtonTitle: String {
        if allowsMultipleChannels {
            let count = resolvedTokenChannels.count
            if count >= 2 {
                return allowCustomLayout ? "Open \(count) Panes" : "Add \(count) Panes"
            }
            return allowCustomLayout ? "Open Tab" : "Open"
        }
        return "Open"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Pinned Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                    }
                }
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .buttonStyle(.chatterInteractive)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Channel Input (Tokenized Comma-Chip Input OR Single Channel Field)
                    if allowsMultipleChannels {
                        tokenizedChannelField
                    } else {
                        singleChannelField
                    }

                    // Dynamic Arrangement Selector (New Tab mode: Smart, Columns Only, Rows Only, Main + Stack)
                    if allowCustomLayout {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 6) {
                                Text("ARRANGEMENT")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                                Text("· \(selectedPreset.subtitle)")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                            }

                            HStack(spacing: 7) {
                                ForEach(SplitLayoutPreset.allCases) { preset in
                                    let isSelected = selectedPreset == preset
                                    let glyphCount = resolvedTokenChannels.count >= 2
                                        ? resolvedTokenChannels.count
                                        : defaultGlyphCount(for: preset)
                                    Button {
                                        withAnimation(.easeOut(duration: 0.12)) {
                                            selectedPreset = preset
                                        }
                                    } label: {
                                        VStack(spacing: 5) {
                                            LayoutModeWireframePreview(
                                                preset: preset,
                                                count: glyphCount,
                                                isSelected: isSelected,
                                                palette: palette
                                            )
                                            .frame(width: 36, height: 22)

                                            Text(preset.shortLabel)
                                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                                .foregroundStyle(isSelected ? Color(rgb: palette.primaryText) : Color(rgb: palette.secondaryText))
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8)
                                                .fill(isSelected ? Color(rgb: palette.accent).opacity(0.18) : Color(rgb: palette.elevatedSurface))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8)
                                                .stroke(isSelected ? Color(rgb: palette.accent) : Color(rgb: palette.border).opacity(0.75), lineWidth: isSelected ? 1.25 : 0.6)
                                        )
                                    }
                                    .buttonStyle(.chatterInteractive)
                                    .help("\(preset.rawValue): \(preset.subtitle) (\(SplitNode.layoutDescription(preset: preset, count: glyphCount)))")
                                }
                            }
                        }
                    }

                    // Followed Live Channels (1-click opens when empty, or appends channel chip when building a multi-pane tab!)
                    if !followedLiveStreams.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 5) {
                                Circle().fill(Color.red).frame(width: 6, height: 6)
                                Text("Followed · Live Now")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                                if allowsMultipleChannels && !resolvedTokenChannels.isEmpty {
                                    Text("· Click to add channel")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color(rgb: palette.timestampText))
                                }
                            }

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 122), spacing: 6)], spacing: 6) {
                                ForEach(Array(followedLiveStreams.prefix(9))) { stream in
                                    Button {
                                        handleChipSelection(stream.login)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle().fill(Color.red).frame(width: 5, height: 5)
                                            Text(stream.displayName)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(Color(rgb: palette.primaryText))
                                                .lineLimit(1)
                                            Spacer(minLength: 2)
                                            Text(stream.formattedViewers)
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(Color(rgb: palette.timestampText))
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border), lineWidth: 0.5))
                                    }
                                    .buttonStyle(.chatterInteractive)
                                    .help([stream.gameName, stream.title].filter { !$0.isEmpty }.joined(separator: " · "))
                                }
                            }
                        }
                    }

                    // Recent Channels
                    if !recentChannels.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 5) {
                                Text("Recent Channels")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                                if allowsMultipleChannels && followedLiveStreams.isEmpty && !resolvedTokenChannels.isEmpty {
                                    Text("· Click to add channel")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color(rgb: palette.timestampText))
                                }
                            }

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
                                ForEach(Array(recentChannels.prefix(12)), id: \.self) { ch in
                                    Button {
                                        handleChipSelection(ch)
                                    } label: {
                                        Text("\(ch)")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(Color(rgb: palette.primaryText))
                                            .lineLimit(1)
                                            .frame(maxWidth: .infinity)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 6)
                                            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border), lineWidth: 0.5))
                                    }
                                    .buttonStyle(.chatterInteractive)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }

            Divider().overlay(Color(rgb: palette.border))

            // Pinned Bottom Action Bar
            HStack(spacing: 8) {
                Button {
                    handleChipSelection("/mentions")
                } label: {
                    Label("Mentions", systemImage: "at.badge.plus")
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                }
                .buttonStyle(.chatterInteractive)

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button(confirmButtonTitle, action: submit)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(rgb: palette.accent))
                    .disabled(!canSubmit)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(rgb: palette.surfaceBackground))
        }
        .frame(width: allowCustomLayout ? 540 : 440, height: allowCustomLayout ? 460 : 340)
        .background(Color(rgb: palette.surfaceBackground))
        .onAppear {
            if !allowsMultipleChannels {
                singleFieldFocused = true
            }
        }
    }

    private func defaultGlyphCount(for preset: SplitLayoutPreset) -> Int {
        switch preset {
        case .smart: return 4
        case .columns: return 3
        case .rows: return 3
        case .mainAndStack: return 3
        }
    }

    private var tokenizedChannelField: some View {
        VStack(alignment: .leading, spacing: 8) {
            ChannelTokenInputView(
                tokens: $tokenChannels,
                draft: $tokenDraft,
                placeholder: allowCustomLayout
                    ? "Channels (press Space between names: caedrel lirik shroud…)"
                    : "Channel(s) (press Space to add multiple)…",
                addMorePlaceholder: "Add channel…",
                palette: palette,
                layoutPreset: selectedPreset,
                autoFocus: true,
                showLayoutPreview: allowCustomLayout,
                showSubmitAccessory: false,
                onSubmit: submit,
                onEscape: onCancel
            )

            if allowCustomLayout && resolvedTokenChannels.count >= 2 {
                HStack(spacing: 8) {
                    Text("Tab Name")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    TextField("Optional (defaults to channel names)", text: $customTabTitle)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(rgb: palette.elevatedSurface).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border).opacity(0.6), lineWidth: 0.5))
            }
        }
    }

    private var singleChannelField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(rgb: palette.accent))
            TextField("Enter Twitch channel name…", text: $singleInput)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color(rgb: palette.primaryText))
                .focused($singleFieldFocused)
                .onSubmit(submit)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.accent).opacity(0.6), lineWidth: 1))
    }

    private func handleChipSelection(_ channel: String) {
        if allowsMultipleChannels && (!tokenChannels.isEmpty || !tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
            let pending = ChannelTokenInputView.resolve(tokens: tokenChannels, draft: tokenDraft)
            let cleaned = ChannelTokenInputView.cleanChannelToken(channel)
            guard !cleaned.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.12)) {
                if !pending.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                    tokenChannels = pending + [cleaned]
                } else {
                    tokenChannels = pending
                }
                tokenDraft = ""
            }
            return
        }
        onConfirmSingle(channel)
    }

    private func submit() {
        guard canSubmit else { return }
        if !allowsMultipleChannels {
            let cleaned = ChannelTokenInputView.cleanChannelToken(singleInput)
            guard !cleaned.isEmpty else { return }
            onConfirmSingle(cleaned)
            return
        }

        let channels = resolvedTokenChannels
        guard !channels.isEmpty else { return }

        if allowCustomLayout, let onConfirmCustomLayout {
            onConfirmCustomLayout(selectedPreset, channels, customTabTitle)
        } else {
            onConfirmSingle(channels.joined(separator: " "))
        }
    }
}
