import SwiftUI
import ChatterCore

/// Collapsible macOS Live Channel Sidebar (⌘\) for effortless multi-tasking across live streams,
/// one-click splitting, layout presets, and Mentions monitoring.
public struct ChannelSidebarView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    public let onOpenHistory: () -> Void

    @State private var quickJoinTokens: [String] = []
    @State private var quickJoinDraft: String = ""

    private var palette: ThemePalette { settingsStore.activePalette }

    private var openChannels: [ChannelModel] {
        engine.channels.values
            .filter { $0.kind != .mentions }
            .sorted { lhs, rhs in
                if lhs.streamInfo.isLive != rhs.streamInfo.isLive {
                    return lhs.streamInfo.isLive
                }
                return lhs.id < rhs.id
            }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Quick Join / Multi-Split tokenized comma-chip input
            ChannelTokenInputView(
                tokens: $quickJoinTokens,
                draft: $quickJoinDraft,
                placeholder: "Join or a b c…",
                addMorePlaceholder: "Add…",
                palette: palette,
                autoFocus: false,
                showLayoutPreview: true,
                showSubmitAccessory: false,
                onSubmit: {
                    let channels = ChannelTokenInputView.resolve(tokens: quickJoinTokens, draft: quickJoinDraft)
                    guard !channels.isEmpty else { return }
                    engine.openChannelsSmart(channels)
                    quickJoinTokens = []
                    quickJoinDraft = ""
                }
            )
            .padding(10)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Quick Multi-Pane Layout Presets
                    VStack(alignment: .leading, spacing: 5) {
                        sectionHeader("SPLIT LAYOUTS")
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                            ForEach(SplitLayoutPreset.allCases) { preset in
                                Button {
                                    engine.applyLayoutPreset(preset)
                                } label: {
                                    VStack(spacing: 2) {
                                        Image(systemName: preset.symbolName)
                                            .font(.system(size: 12.5))
                                        Text(preset.shortLabel)
                                            .font(.system(size: 9, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(rgb: palette.border).opacity(0.7), lineWidth: 0.5))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                                }
                                .buttonStyle(.chatterInteractive)
                                .help("Apply \(preset.rawValue) layout")
                            }
                        }
                    }

                    // Active Channels List
                    VStack(alignment: .leading, spacing: 3) {
                        sectionHeader("CHANNELS")
                        ForEach(openChannels) { ch in
                            SidebarChannelRow(
                                channel: ch,
                                palette: palette,
                                isFocused: isChannelInFocusedLeaf(ch.id),
                                onSelect: { jumpToChannel(ch.id) },
                                onSplitRight: {
                                    engine.zoomedLeafID = nil
                                    engine.splitFocusedPane(axis: .horizontal, channel: ch.id)
                                },
                                onSplitDown: {
                                    engine.zoomedLeafID = nil
                                    engine.splitFocusedPane(axis: .vertical, channel: ch.id)
                                }
                            )
                        }
                    }

                    // Utilities
                    VStack(alignment: .leading, spacing: 3) {
                        sectionHeader("FEEDS & ARCHIVES")
                        if let mentionsModel = engine.channels["/mentions"] {
                            SidebarMentionsRow(mentionsChannel: mentionsModel, palette: palette) {
                                jumpToChannel("/mentions")
                            }
                        }

                        Button(action: onOpenHistory) {
                            HStack(spacing: 7) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                                Text("History & Merger")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                                Spacer()
                                Text("⌘⇧H")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(rgb: palette.elevatedSurface).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.chatterInteractive)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
        }
        .frame(width: 210)
        .background(Color(rgb: palette.windowBackground))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color(rgb: palette.border)).frame(width: 0.5)
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(Color(rgb: palette.timestampText))
            .padding(.horizontal, 2)
    }

    private func isChannelInFocusedLeaf(_ channelID: String) -> Bool {
        guard let focused = engine.focusedLeafID,
              let leaf = engine.activeTab?.root.leaf(withID: focused) else { return false }
        return leaf.channel == channelID
    }

    private func jumpToChannel(_ channelID: String) {
        for tab in settingsStore.settings.tabs {
            if let leaf = tab.root.allLeaves.first(where: { $0.channel == channelID }) {
                engine.selectTab(id: tab.id)
                engine.focusLeaf(leaf.id, channel: leaf.channel)
                return
            }
        }
        engine.openChannelInNewTab(channelID)
    }
}

private struct SidebarChannelRow: View {
    @ObservedObject var channel: ChannelModel
    let palette: ThemePalette
    let isFocused: Bool
    let onSelect: () -> Void
    let onSplitRight: () -> Void
    let onSplitDown: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onSelect) {
                HStack(spacing: 7) {
                    if channel.streamInfo.isLive {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6.5, height: 6.5)
                    } else {
                        Circle()
                            .stroke(Color(rgb: palette.timestampText).opacity(0.55), lineWidth: 1.2)
                            .frame(width: 6, height: 6)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(channel.streamInfo.displayName.isEmpty ? channel.id : channel.streamInfo.displayName)")
                            .font(.system(size: 12, weight: isFocused ? .semibold : .medium))
                            .foregroundStyle(Color(rgb: palette.primaryText))
                            .lineLimit(1)

                        if channel.streamInfo.isLive && !channel.streamInfo.category.isEmpty {
                            Text(channel.streamInfo.category)
                                .font(.system(size: 9.5))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHovered {
                HStack(spacing: 3) {
                    Button(action: onSplitRight) {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(rgb: palette.accent))
                            .frame(width: 20, height: 20)
                            .background(Color(rgb: palette.surfaceBackground), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Split Right with \(channel.id)")

                    Button(action: onSplitDown) {
                        Image(systemName: "rectangle.split.1x2")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(rgb: palette.accent))
                            .frame(width: 20, height: 20)
                            .background(Color(rgb: palette.surfaceBackground), in: RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Split Down with \(channel.id)")
                }
            } else if channel.streamInfo.isLive && channel.streamInfo.viewerCount > 0 {
                Text(channel.streamInfo.formattedViewers)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(isFocused ? Color(rgb: palette.accent).opacity(0.18) : (isHovered ? Color(rgb: palette.elevatedSurface) : .clear))
        )
        .onHover { isHovered = $0 }
        .arrowCursor()
    }
}

private struct SidebarMentionsRow: View {
    @ObservedObject var mentionsChannel: ChannelModel
    let palette: ThemePalette
    let action: () -> Void

    var body: some View {
        let count = mentionsChannel.mentionCount
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "at.badge.plus")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(rgb: palette.accent))
                Text("Mentions")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color(rgb: palette.accent), in: Capsule())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(rgb: palette.elevatedSurface).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.chatterInteractive)
    }
}
