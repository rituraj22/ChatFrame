import Foundation
#if canImport(AppKit)
import AppKit
#endif

public struct RGBColor: Codable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: String, alpha: Double = 1.0) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        if cleaned.count == 6, let value = UInt64(cleaned, radix: 16) {
            self.r = Double((value & 0xFF0000) >> 16) / 255.0
            self.g = Double((value & 0x00FF00) >> 8) / 255.0
            self.b = Double(value & 0x0000FF) / 255.0
            self.a = alpha
        } else {
            self.r = 0.65
            self.g = 0.55
            self.b = 0.98
            self.a = alpha
        }
    }

    /// Relative luminance per WCAG 2.1.
    public var relativeLuminance: Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public func contrastRatio(against other: RGBColor) -> Double {
        let l1 = max(self.relativeLuminance, other.relativeLuminance)
        let l2 = min(self.relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// Adjusts a Twitch username color so it always has crisp readability against the theme background.
    /// Preserves hue while lifting luminance on dark themes or darkening on light themes.
    public func adjustedForReadability(on background: RGBColor, minContrast: Double = 4.6) -> RGBColor {
        if self.contrastRatio(against: background) >= minContrast {
            return self
        }

        var h: Double = 0, s: Double = 0, l: Double = 0
        rgbToHSL(r: r, g: g, b: b, h: &h, s: &s, l: &l)

        let bgIsDark = background.relativeLuminance < 0.35
        // Binary search lightness toward light (on dark bg) or dark (on light bg)
        var lo = bgIsDark ? l : 0.05
        var hi = bgIsDark ? 0.92 : l
        var best = self

        for _ in 0..<14 {
            let mid = (lo + hi) * 0.5
            let candidate = hslToRGB(h: h, s: min(s, bgIsDark ? 0.92 : 0.85), l: mid, a: a)
            let cr = candidate.contrastRatio(against: background)
            if cr >= minContrast {
                best = candidate
                if bgIsDark {
                    hi = mid
                } else {
                    lo = mid
                }
            } else {
                if bgIsDark {
                    lo = mid
                } else {
                    hi = mid
                }
            }
        }

        if best.contrastRatio(against: background) < minContrast {
            return hslToRGB(h: h, s: min(s, 0.85), l: bgIsDark ? 0.82 : 0.24, a: a)
        }
        return best
    }

    private static let defaultTwitchPalette: [RGBColor] = [
        "#FF4D4F", "#3B82F6", "#22C55E", "#B22222", "#FF7F50",
        "#9ACD32", "#FF69B4", "#5F9EA0", "#D2691E", "#10B981",
        "#A855F7", "#F59E0B", "#06B6D4", "#EC4899", "#8B5CF6"
    ].map { RGBColor(hex: $0) }

    /// Deterministic fallback Twitch-style color for users who haven't picked a color.
    public static func defaultTwitchColor(for username: String) -> RGBColor {
        var hash: UInt64 = 5381
        for byte in username.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return defaultTwitchPalette[Int(hash % UInt64(defaultTwitchPalette.count))]
    }

    #if canImport(AppKit)
    public var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
    #endif
}

private func rgbToHSL(r: Double, g: Double, b: Double, h: inout Double, s: inout Double, l: inout Double) {
    let maxV = max(r, max(g, b))
    let minV = min(r, min(g, b))
    l = (maxV + minV) / 2.0

    if maxV == minV {
        h = 0
        s = 0
    } else {
        let d = maxV - minV
        s = l > 0.5 ? d / (2.0 - maxV - minV) : d / (maxV + minV)
        switch maxV {
        case r:
            h = (g - b) / d + (g < b ? 6.0 : 0.0)
        case g:
            h = (b - r) / d + 2.0
        default:
            h = (r - g) / d + 4.0
        }
        h /= 6.0
    }
}

private func hslToRGB(h: Double, s: Double, l: Double, a: Double) -> RGBColor {
    if s == 0 {
        return RGBColor(r: l, g: l, b: l, a: a)
    }
    func hue2rgb(_ p: Double, _ q: Double, _ tInput: Double) -> Double {
        var t = tInput
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6.0 { return p + (q - p) * 6.0 * t }
        if t < 1.0 / 2.0 { return q }
        if t < 2.0 / 3.0 { return p + (q - p) * (2.0 / 3.0 - t) * 6.0 }
        return p
    }
    let q = l < 0.5 ? l * (1.0 + s) : l + s - l * s
    let p = 2.0 * l - q
    return RGBColor(
        r: hue2rgb(p, q, h + 1.0 / 3.0),
        g: hue2rgb(p, q, h),
        b: hue2rgb(p, q, h - 1.0 / 3.0),
        a: a
    )
}

public enum ThemeID: String, Codable, CaseIterable, Identifiable, Sendable {
    case obsidian
    case graphite
    case twitchMidnight
    case paperLight

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .obsidian: return "Obsidian"
        case .graphite: return "macOS Graphite"
        case .twitchMidnight: return "Twitch Midnight"
        case .paperLight: return "Paper Light"
        }
    }

    private static let obsidianPalette = ThemePalette(
        id: .obsidian,
        isDark: true,
        windowBackground: RGBColor(hex: "#0D0E11"),
        surfaceBackground: RGBColor(hex: "#13151A"),
        elevatedSurface: RGBColor(hex: "#1B1E25"),
        chatBackground: RGBColor(hex: "#0F1014"),
        alternatingRow: RGBColor(hex: "#14161C"),
        hoverRow: RGBColor(hex: "#1C1F28"),
        border: RGBColor(hex: "#262A34"),
        primaryText: RGBColor(hex: "#ECEEF2"),
        secondaryText: RGBColor(hex: "#949BA8"),
        timestampText: RGBColor(hex: "#616878"),
        accent: RGBColor(hex: "#9147FF"),
        link: RGBColor(hex: "#60A5FA"),
        mentionBackground: RGBColor(hex: "#9147FF", alpha: 0.22),
        firstMessageBackground: RGBColor(hex: "#10B981", alpha: 0.16),
        subBackground: RGBColor(hex: "#8B5CF6", alpha: 0.20),
        announcementBackground: RGBColor(hex: "#3B82F6", alpha: 0.18),
        deletedText: RGBColor(hex: "#585E6C")
    )

    private static let graphitePalette = ThemePalette(
        id: .graphite,
        isDark: true,
        windowBackground: RGBColor(hex: "#1C1C1E"),
        surfaceBackground: RGBColor(hex: "#242426"),
        elevatedSurface: RGBColor(hex: "#2C2C2E"),
        chatBackground: RGBColor(hex: "#1E1E20"),
        alternatingRow: RGBColor(hex: "#232326"),
        hoverRow: RGBColor(hex: "#2E2E32"),
        border: RGBColor(hex: "#38383C"),
        primaryText: RGBColor(hex: "#F2F2F7"),
        secondaryText: RGBColor(hex: "#AEAEB2"),
        timestampText: RGBColor(hex: "#7C7C82"),
        accent: RGBColor(hex: "#A855F7"),
        link: RGBColor(hex: "#64D2FF"),
        mentionBackground: RGBColor(hex: "#FF375F", alpha: 0.20),
        firstMessageBackground: RGBColor(hex: "#30D158", alpha: 0.16),
        subBackground: RGBColor(hex: "#BF5AF2", alpha: 0.18),
        announcementBackground: RGBColor(hex: "#0A84FF", alpha: 0.18),
        deletedText: RGBColor(hex: "#68686E")
    )

    private static let twitchMidnightPalette = ThemePalette(
        id: .twitchMidnight,
        isDark: true,
        windowBackground: RGBColor(hex: "#0E0E10"),
        surfaceBackground: RGBColor(hex: "#18181B"),
        elevatedSurface: RGBColor(hex: "#1F1F23"),
        chatBackground: RGBColor(hex: "#141418"),
        alternatingRow: RGBColor(hex: "#19191F"),
        hoverRow: RGBColor(hex: "#23232B"),
        border: RGBColor(hex: "#2C2C35"),
        primaryText: RGBColor(hex: "#EFEFF1"),
        secondaryText: RGBColor(hex: "#ADADB8"),
        timestampText: RGBColor(hex: "#72727F"),
        accent: RGBColor(hex: "#9147FF"),
        link: RGBColor(hex: "#BF94FF"),
        mentionBackground: RGBColor(hex: "#9147FF", alpha: 0.24),
        firstMessageBackground: RGBColor(hex: "#00C7AC", alpha: 0.16),
        subBackground: RGBColor(hex: "#9147FF", alpha: 0.22),
        announcementBackground: RGBColor(hex: "#38BDF8", alpha: 0.18),
        deletedText: RGBColor(hex: "#636370")
    )

    private static let paperLightPalette = ThemePalette(
        id: .paperLight,
        isDark: false,
        windowBackground: RGBColor(hex: "#F5F5F7"),
        surfaceBackground: RGBColor(hex: "#FFFFFF"),
        elevatedSurface: RGBColor(hex: "#EFEFF4"),
        chatBackground: RGBColor(hex: "#FFFFFF"),
        alternatingRow: RGBColor(hex: "#F8F8FA"),
        hoverRow: RGBColor(hex: "#F0F0F5"),
        border: RGBColor(hex: "#E2E2E8"),
        primaryText: RGBColor(hex: "#1C1C1E"),
        secondaryText: RGBColor(hex: "#636366"),
        timestampText: RGBColor(hex: "#8E8E93"),
        accent: RGBColor(hex: "#772CE8"),
        link: RGBColor(hex: "#0066CC"),
        mentionBackground: RGBColor(hex: "#772CE8", alpha: 0.12),
        firstMessageBackground: RGBColor(hex: "#10B981", alpha: 0.13),
        subBackground: RGBColor(hex: "#772CE8", alpha: 0.12),
        announcementBackground: RGBColor(hex: "#007AFF", alpha: 0.12),
        deletedText: RGBColor(hex: "#AEAEB2")
    )

    public var palette: ThemePalette {
        switch self {
        case .obsidian: return Self.obsidianPalette
        case .graphite: return Self.graphitePalette
        case .twitchMidnight: return Self.twitchMidnightPalette
        case .paperLight: return Self.paperLightPalette
        }
    }
}

public struct ThemePalette: Sendable, Equatable {
    public let id: ThemeID
    public let isDark: Bool
    public let windowBackground: RGBColor
    public let surfaceBackground: RGBColor
    public let elevatedSurface: RGBColor
    public let chatBackground: RGBColor
    public let alternatingRow: RGBColor
    public let hoverRow: RGBColor
    public let border: RGBColor
    public let primaryText: RGBColor
    public let secondaryText: RGBColor
    public let timestampText: RGBColor
    public let accent: RGBColor
    public let link: RGBColor
    public let mentionBackground: RGBColor
    public let firstMessageBackground: RGBColor
    public let subBackground: RGBColor
    public let announcementBackground: RGBColor
    public let deletedText: RGBColor
}

public enum ChatDensity: String, Codable, CaseIterable, Identifiable, Sendable {
    case compact
    case cozy
    case relaxed

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .cozy: return "Cozy"
        case .relaxed: return "Relaxed"
        }
    }

    public var verticalPadding: CGFloat {
        switch self {
        case .compact: return 2.5
        case .cozy: return 4.5
        case .relaxed: return 7.0
        }
    }

    public var lineSpacing: CGFloat {
        switch self {
        case .compact: return 1.5
        case .cozy: return 2.5
        case .relaxed: return 4.0
        }
    }
}

public enum ChatFontStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case rounded
    case monospace

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .system: return "SF Pro"
        case .rounded: return "SF Rounded"
        case .monospace: return "SF Mono"
        }
    }
}
