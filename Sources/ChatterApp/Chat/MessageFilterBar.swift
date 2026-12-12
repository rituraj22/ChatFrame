import SwiftUI
import AppKit
import ChatterCore

/// Inline filter & search bar supporting Chatterino-style tokens (`is:mod`, `is:sub`, `has:link`, `author:user`, `-word`).
public struct MessageFilterBar: View {
    @Binding public var queryText: String
    public let palette: ThemePalette
    public let onClose: () -> Void

    private let quickFilters: [(label: String, token: String)] = [
        ("Mods", "is:mod"),
        ("Subs", "is:sub"),
        ("First", "is:first"),
        ("Links", "has:link"),
        ("Highlights", "is:highlight")
    ]

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(rgb: palette.accent))

                EscapeAwareTextField(
                    text: $queryText,
                    placeholder: "Filter chat (e.g. author:name, is:mod, has:link, -spam)…",
                    fontSize: 12,
                    textColor: palette.primaryText.nsColor,
                    placeholderColor: palette.timestampText.nsColor,
                    autoFocus: true,
                    onEscape: onClose
                )
                .frame(height: 18)

                if !queryText.isEmpty {
                    ChatterGhostIconButton(
                        symbol: "xmark.circle.fill",
                        iconSize: 11.5,
                        iconWeight: .regular,
                        width: 22,
                        height: 22,
                        cornerRadius: 6,
                        palette: palette,
                        action: { queryText = "" }
                    )
                    .help("Clear filter text")
                }

                ChatterGhostIconButton(
                    symbol: "xmark",
                    iconSize: 10.5,
                    iconWeight: .semibold,
                    width: 22,
                    height: 22,
                    cornerRadius: 6,
                    palette: palette,
                    action: onClose
                )
                .help("Close filter bar (Esc)")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(quickFilters, id: \.token) { chip in
                        let isActive = hasExactToken(chip.token)
                        Button {
                            toggleToken(chip.token)
                        } label: {
                            Text(chip.label)
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule().fill(isActive ? Color(rgb: palette.accent) : Color(rgb: palette.elevatedSurface))
                                )
                                .foregroundStyle(isActive ? Color.white : Color(rgb: palette.secondaryText))
                        }
                        .buttonStyle(.chatterInteractive)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(rgb: palette.surfaceBackground))
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
        }
        .onExitCommand(perform: onClose)
    }

    private func hasExactToken(_ token: String) -> Bool {
        queryText
            .split(whereSeparator: { $0.isWhitespace })
            .contains { $0.caseInsensitiveCompare(token) == .orderedSame }
    }

    private func toggleToken(_ token: String) {
        let parts = queryText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if parts.contains(where: { $0.caseInsensitiveCompare(token) == .orderedSame }) {
            queryText = parts.filter { $0.caseInsensitiveCompare(token) != .orderedSame }.joined(separator: " ")
        } else {
            queryText = parts.isEmpty ? token : (parts + [token]).joined(separator: " ")
        }
    }
}
