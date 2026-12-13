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
        return 0.2126 * srgbToLinear(r) + 0.7152 * srgbToLinear(g) + 0.0722 * srgbToLinear(b)
    }

    public func contrastRatio(against other: RGBColor) -> Double {
        let l1 = max(self.relativeLuminance, other.relativeLuminance)
        let l2 = min(self.relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// Adjusts a Twitch username color in perceptual OKLCH space so it has crisp,
    /// uniform brightness contrast against the theme background without shifting hue
    /// or washing saturated colors into chalky pastels.
    public func adjustedForReadability(on background: RGBColor, minContrast: Double? = nil) -> RGBColor {
        let bgIsDark = background.relativeLuminance < 0.35
        let target = minContrast ?? (bgIsDark ? 6.0 : 5.5)

        if self.contrastRatio(against: background) >= target {
            return self
        }

        let (l0, c0, h) = rgbToOKLCH(r: r, g: g, b: b)

        // Binary search perceptual lightness L upward on dark backgrounds or downward on light backgrounds.
        var lo = bgIsDark ? l0 : 0.05
        var hi = bgIsDark ? 0.98 : l0
        var best = self

        for _ in 0..<15 {
            let mid = (lo + hi) * 0.5
            let candidate = oklchToGamutRGB(l: mid, chroma: c0, hue: h, a: a)
            if candidate.contrastRatio(against: background) >= target {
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

        if best.contrastRatio(against: background) < target {
            return oklchToGamutRGB(l: bgIsDark ? 0.90 : 0.22, chroma: min(c0, 0.08), hue: h, a: a)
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

@inline(__always)
private func srgbToLinear(_ c: Double) -> Double {
    c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
}

@inline(__always)
private func linearToSRGB(_ c: Double) -> Double {
    let clamped = max(0.0, min(1.0, c))
    return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
}

/// Converts sRGB to perceptual OKLCH (Björn Ottosson's OKLab cylindrical form).
private func rgbToOKLCH(r: Double, g: Double, b: Double) -> (l: Double, c: Double, h: Double) {
    let lr = srgbToLinear(r)
    let lg = srgbToLinear(g)
    let lb = srgbToLinear(b)

    let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
    let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
    let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)

    let L = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
    let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
    let bLab = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    return (L, hypot(a, bLab), atan2(bLab, a))
}

@inline(__always)
private func oklchToLinearRGB(l: Double, c: Double, h: Double) -> (Double, Double, Double) {
    let a = c * cos(h)
    let b = c * sin(h)
    let l_ = l + 0.3963377774 * a + 0.2158037573 * b
    let m_ = l - 0.1055613458 * a - 0.0638541728 * b
    let s_ = l - 0.0894841775 * a - 1.2914855480 * b

    let l3 = l_ * l_ * l_
    let m3 = m_ * m_ * m_
    let s3 = s_ * s_ * s_

    return (
        +4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
        -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
        -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
    )
}

/// Converts OKLCH to in-gamut sRGB by reducing chroma along constant perceptual L & H when needed.
private func oklchToGamutRGB(l: Double, chroma: Double, hue: Double, a: Double) -> RGBColor {
    @inline(__always)
    func inGamut(_ r: Double, _ g: Double, _ b: Double) -> Bool {
        r >= -1e-5 && r <= 1.00001 && g >= -1e-5 && g <= 1.00001 && b >= -1e-5 && b <= 1.00001
    }

    let direct = oklchToLinearRGB(l: l, c: chroma, h: hue)
    if inGamut(direct.0, direct.1, direct.2) {
        return RGBColor(
            r: linearToSRGB(direct.0),
            g: linearToSRGB(direct.1),
            b: linearToSRGB(direct.2),
            a: a
        )
    }

    var lo = 0.0
    var hi = chroma
    var best = oklchToLinearRGB(l: l, c: 0.0, h: hue)
    for _ in 0..<12 {
        let mid = (lo + hi) * 0.5
        let cand = oklchToLinearRGB(l: l, c: mid, h: hue)
        if inGamut(cand.0, cand.1, cand.2) {
            best = cand
            lo = mid
        } else {
            hi = mid
        }
    }
    return RGBColor(
        r: linearToSRGB(best.0),
        g: linearToSRGB(best.1),
        b: linearToSRGB(best.2),
        a: a
    )
}

public enum ThemeID: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark
    case graphite
    case ocean
    case forest
    case light
    case sand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: return "Dark"
        case .graphite: return "Graphite"
        case .ocean: return "Ocean"
        case .forest: return "Forest"
        case .light: return "Light"
        case .sand: return "Sand"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ThemeID(rawValue: raw) ?? .dark
    }

    /// True near-black dark with signature Twitch violet accent.
    private static let darkPalette = ThemePalette(
        id: .dark,
        isDark: true,
        windowBackground: RGBColor(hex: "#0C0D10"),
        surfaceBackground: RGBColor(hex: "#13151A"),
        elevatedSurface: RGBColor(hex: "#1B1E25"),
        chatBackground: RGBColor(hex: "#0E0F13"),
        alternatingRow: RGBColor(hex: "#14161D"),
        hoverRow: RGBColor(hex: "#1C1F28"),
        border: RGBColor(hex: "#262A34"),
        primaryText: RGBColor(hex: "#F4F6FA"),
        secondaryText: RGBColor(hex: "#A6AEBC"),
        timestampText: RGBColor(hex: "#7F8799"),
        accent: RGBColor(hex: "#9B5CFF"),
        link: RGBColor(hex: "#6DB2FF"),
        mentionBackground: RGBColor(hex: "#9147FF", alpha: 0.22),
        firstMessageBackground: RGBColor(hex: "#10B981", alpha: 0.16),
        subBackground: RGBColor(hex: "#8B5CF6", alpha: 0.20),
        announcementBackground: RGBColor(hex: "#3B82F6", alpha: 0.18),
        deletedText: RGBColor(hex: "#72798A")
    )

    /// Native macOS soft charcoal with crisp Apple electric-blue accent.
    private static let graphitePalette = ThemePalette(
        id: .graphite,
        isDark: true,
        windowBackground: RGBColor(hex: "#1A1A1D"),
        surfaceBackground: RGBColor(hex: "#232326"),
        elevatedSurface: RGBColor(hex: "#2C2C30"),
        chatBackground: RGBColor(hex: "#1C1C1F"),
        alternatingRow: RGBColor(hex: "#232327"),
        hoverRow: RGBColor(hex: "#2E2E33"),
        border: RGBColor(hex: "#38383D"),
        primaryText: RGBColor(hex: "#F7F7FC"),
        secondaryText: RGBColor(hex: "#B8B8C0"),
        timestampText: RGBColor(hex: "#91919B"),
        accent: RGBColor(hex: "#2B95FF"),
        link: RGBColor(hex: "#70D6FF"),
        mentionBackground: RGBColor(hex: "#0A84FF", alpha: 0.22),
        firstMessageBackground: RGBColor(hex: "#30D158", alpha: 0.16),
        subBackground: RGBColor(hex: "#BF5AF2", alpha: 0.18),
        announcementBackground: RGBColor(hex: "#64D2FF", alpha: 0.16),
        deletedText: RGBColor(hex: "#80808A")
    )

    /// Deep twilight abyssal navy with luminous electric-cyan accent.
    private static let oceanPalette = ThemePalette(
        id: .ocean,
        isDark: true,
        windowBackground: RGBColor(hex: "#08101C"),
        surfaceBackground: RGBColor(hex: "#0E1A2B"),
        elevatedSurface: RGBColor(hex: "#172740"),
        chatBackground: RGBColor(hex: "#0B1422"),
        alternatingRow: RGBColor(hex: "#111E33"),
        hoverRow: RGBColor(hex: "#192B47"),
        border: RGBColor(hex: "#233A5C"),
        primaryText: RGBColor(hex: "#EEF5FF"),
        secondaryText: RGBColor(hex: "#A2BBD9"),
        timestampText: RGBColor(hex: "#7796BC"),
        accent: RGBColor(hex: "#38DCF5"),
        link: RGBColor(hex: "#52C7FF"),
        mentionBackground: RGBColor(hex: "#22D3EE", alpha: 0.20),
        firstMessageBackground: RGBColor(hex: "#2DD4BF", alpha: 0.17),
        subBackground: RGBColor(hex: "#6366F1", alpha: 0.22),
        announcementBackground: RGBColor(hex: "#38BDF8", alpha: 0.20),
        deletedText: RGBColor(hex: "#6985A8")
    )

    /// Deep botanical pine-evergreen dark with vibrant emerald accent.
    private static let forestPalette = ThemePalette(
        id: .forest,
        isDark: true,
        windowBackground: RGBColor(hex: "#09120E"),
        surfaceBackground: RGBColor(hex: "#0F1D17"),
        elevatedSurface: RGBColor(hex: "#182C23"),
        chatBackground: RGBColor(hex: "#0C1611"),
        alternatingRow: RGBColor(hex: "#12211A"),
        hoverRow: RGBColor(hex: "#1A3026"),
        border: RGBColor(hex: "#244034"),
        primaryText: RGBColor(hex: "#EFF8F2"),
        secondaryText: RGBColor(hex: "#A4C4B2"),
        timestampText: RGBColor(hex: "#789D88"),
        accent: RGBColor(hex: "#3EE0A5"),
        link: RGBColor(hex: "#6BEEDB"),
        mentionBackground: RGBColor(hex: "#34D399", alpha: 0.20),
        firstMessageBackground: RGBColor(hex: "#A3E635", alpha: 0.16),
        subBackground: RGBColor(hex: "#14B8A6", alpha: 0.20),
        announcementBackground: RGBColor(hex: "#38BDF8", alpha: 0.17),
        deletedText: RGBColor(hex: "#6B8C79")
    )

    /// Crisp Apple daylight white with royal violet accent.
    private static let lightPalette = ThemePalette(
        id: .light,
        isDark: false,
        windowBackground: RGBColor(hex: "#F5F5F7"),
        surfaceBackground: RGBColor(hex: "#FFFFFF"),
        elevatedSurface: RGBColor(hex: "#EFEFF4"),
        chatBackground: RGBColor(hex: "#FFFFFF"),
        alternatingRow: RGBColor(hex: "#F5F5F8"),
        hoverRow: RGBColor(hex: "#EEEEF4"),
        border: RGBColor(hex: "#E2E2E8"),
        primaryText: RGBColor(hex: "#121215"),
        secondaryText: RGBColor(hex: "#4A4A50"),
        timestampText: RGBColor(hex: "#686870"),
        accent: RGBColor(hex: "#6D28D9"),
        link: RGBColor(hex: "#005BC4"),
        mentionBackground: RGBColor(hex: "#7C3AED", alpha: 0.12),
        firstMessageBackground: RGBColor(hex: "#10B981", alpha: 0.13),
        subBackground: RGBColor(hex: "#7C3AED", alpha: 0.12),
        announcementBackground: RGBColor(hex: "#007AFF", alpha: 0.12),
        deletedText: RGBColor(hex: "#7B7B84")
    )

    /// Warm sunlit parchment cream with terracotta amber accent (zero harsh white glare).
    private static let sandPalette = ThemePalette(
        id: .sand,
        isDark: false,
        windowBackground: RGBColor(hex: "#EFE8DC"),
        surfaceBackground: RGBColor(hex: "#F7F2E8"),
        elevatedSurface: RGBColor(hex: "#E8DFCF"),
        chatBackground: RGBColor(hex: "#FBF8F1"),
        alternatingRow: RGBColor(hex: "#F3EDE2"),
        hoverRow: RGBColor(hex: "#EAE1D2"),
        border: RGBColor(hex: "#DCD2C0"),
        primaryText: RGBColor(hex: "#1F1913"),
        secondaryText: RGBColor(hex: "#554A3E"),
        timestampText: RGBColor(hex: "#6F6253"),
        accent: RGBColor(hex: "#C85D1B"),
        link: RGBColor(hex: "#165E8E"),
        mentionBackground: RGBColor(hex: "#D96B27", alpha: 0.14),
        firstMessageBackground: RGBColor(hex: "#2D936C", alpha: 0.14),
        subBackground: RGBColor(hex: "#B85D19", alpha: 0.13),
        announcementBackground: RGBColor(hex: "#2B7A9E", alpha: 0.13),
        deletedText: RGBColor(hex: "#847767")
    )

    public var palette: ThemePalette {
        switch self {
        case .dark: return Self.darkPalette
        case .graphite: return Self.graphitePalette
        case .ocean: return Self.oceanPalette
        case .forest: return Self.forestPalette
        case .light: return Self.lightPalette
        case .sand: return Self.sandPalette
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
        case .compact: return 1.5
        case .cozy: return 3.0
        case .relaxed: return 5.0
        }
    }

    public var lineSpacing: CGFloat {
        switch self {
        case .compact: return 1.0
        case .cozy: return 1.5
        case .relaxed: return 3.0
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
