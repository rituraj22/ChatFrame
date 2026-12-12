import SwiftUI
import AppKit
import ChatterCore

// Disambiguate ChatterCore.RGBColor from legacy QuickDraw C struct RGBColor re-exported by AppKit.
public typealias RGBColor = ChatterCore.RGBColor

public extension Color {
    init(rgb: ChatterCore.RGBColor) {
        self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: rgb.a)
    }
}

/// Searchable emote picker popover with Channel Emotes pinned at the top, followed by Global Emotes,
/// across Twitch, 7TV, BTTV, and FFZ with instant search and live previews.
public struct EmotePickerPopover: View {
    public let channel: String
    public let emoteManager: EmoteManager
    public let palette: ThemePalette
    public let onSelect: (Emote) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedScope: Scope = .all
    @State private var cachedChannelEmotes: [Emote] = []
    @State private var cachedGlobalEmotes: [Emote] = []

    public enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case channel = "Channel"
        case twitch = "Twitch"
        case sevenTV = "7TV"
        case bttv = "BTTV"
        case ffz = "FFZ"
        public var id: String { rawValue }
    }

    private func reloadCatalog() {
        let snap = emoteManager.snapshot(for: channel)
        cachedChannelEmotes = snap.pickerChannelEmotes
        cachedGlobalEmotes = snap.pickerGlobalEmotes
    }

    private func filter(_ emotes: [Emote]) -> [Emote] {
        var list = emotes
        switch selectedScope {
        case .all, .channel: break
        case .twitch: list = list.filter { $0.provider == .twitch }
        case .sevenTV: list = list.filter { $0.provider == .sevenTV }
        case .bttv: list = list.filter { $0.provider == .bttv }
        case .ffz: list = list.filter { $0.provider == .ffz }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter { $0.code.localizedCaseInsensitiveContains(q) }
        }
        return list
    }

    private var groupedEmotes: (channel: [Emote], global: [Emote]) {
        let ch = filter(cachedChannelEmotes)
        let gl = selectedScope == .channel ? [] : filter(cachedGlobalEmotes)
        return (ch, gl)
    }

    public var body: some View {
        let groups = groupedEmotes
        let isEmpty = groups.channel.isEmpty && groups.global.isEmpty
        let firstMatch = groups.channel.first ?? groups.global.first

        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                EscapeAwareTextField(
                    text: $searchText,
                    placeholder: "Search \(channel) & global emotes…",
                    fontSize: 12.5,
                    textColor: palette.primaryText.nsColor,
                    placeholderColor: palette.timestampText.nsColor,
                    autoFocus: true,
                    onSubmit: {
                        if let match = firstMatch {
                            onSelect(match)
                        }
                    },
                    onEscape: { dismiss() }
                )
                .frame(height: 18)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))

            Picker("", selection: $selectedScope) {
                ForEach(Scope.allCases) { scope in
                    Text(scope.rawValue).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            if isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 24))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                    Text(emptyMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 10, pinnedViews: []) {
                        if !groups.channel.isEmpty {
                            sectionHeader("\(channel) Emotes", count: groups.channel.count, isAccent: true)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 50, maximum: 60), spacing: 5)], spacing: 5) {
                                ForEach(groups.channel, id: \.cacheKey) { emote in
                                    EmoteTileButton(emote: emote, emoteManager: emoteManager, palette: palette) {
                                        onSelect(emote)
                                    }
                                }
                            }
                        }

                        if !groups.global.isEmpty {
                            sectionHeader("Global Emotes", count: groups.global.count, isAccent: false)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 50, maximum: 60), spacing: 5)], spacing: 5) {
                                ForEach(groups.global, id: \.cacheKey) { emote in
                                    EmoteTileButton(emote: emote, emoteManager: emoteManager, palette: palette) {
                                        onSelect(emote)
                                    }
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            }
        }
        .padding(10)
        .frame(width: 368, height: 380)
        .background(Color(rgb: palette.surfaceBackground))
        .arrowCursor()
        .onAppear { reloadCatalog() }
        .onChange(of: channel) { _, _ in reloadCatalog() }
        .onReceive(NotificationCenter.default.publisher(for: .chatterEmoteMediaLoaded)) { note in
            if note.userInfo == nil {
                reloadCatalog()
            } else if let loadedChannel = note.userInfo?["channel"] as? String,
                      loadedChannel.caseInsensitiveCompare(channel) == .orderedSame {
                reloadCatalog()
            }
        }
    }

    private var emptyMessage: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No matching emotes"
        }
        if selectedScope != .all {
            return "No \(selectedScope.rawValue) emotes available"
        }
        return "No emotes loaded for \(channel) yet"
    }

    private func sectionHeader(_ title: String, count: Int, isAccent: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(isAccent ? Color(rgb: palette.accent) : Color(rgb: palette.secondaryText))
            Text("\(count)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(rgb: palette.timestampText))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color(rgb: palette.elevatedSurface), in: Capsule())
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

private struct EmoteTileButton: View {
    let emote: Emote
    let emoteManager: EmoteManager
    let palette: ThemePalette
    let action: () -> Void

    @State private var loadedImage: NSImage?
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                if let img = loadedImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                } else {
                    Text(String(emote.code.prefix(4)))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .frame(width: 28, height: 28)
                }
                Text(emote.code)
                    .font(.system(size: 9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            }
            .padding(4)
            .frame(width: 52, height: 48)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered ? Color(rgb: palette.elevatedSurface) : .clear)
            )
        }
        .buttonStyle(.chatterInteractive)
        .help("\(emote.code) (\(emote.provider.rawValue))")
        .onHover { isHovered = $0 }
        .task(id: emote.cacheKey) {
            if let cached = emoteManager.cachedMedia(forKey: emote.cacheKey)?.firstFrame {
                loadedImage = NSImage(cgImage: cached, size: NSSize(width: 28, height: 28))
            } else {
                loadedImage = nil
                emoteManager.loadMedia(key: emote.cacheKey, url: emote.imageURL, maxPixelSize: 64) { media in
                    if let cg = media?.firstFrame {
                        DispatchQueue.main.async {
                            self.loadedImage = NSImage(cgImage: cg, size: NSSize(width: 28, height: 28))
                        }
                    }
                }
            }
        }
    }
}
