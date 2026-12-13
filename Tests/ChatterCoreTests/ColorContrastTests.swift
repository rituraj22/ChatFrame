import XCTest
@testable import ChatterCore

final class ColorContrastTests: XCTestCase {
    func testAllSixThemesMeetContrastAndAdjustUsernames() {
        XCTAssertEqual(ThemeID.allCases.count, 6)

        let sampleUserColors = [
            "#000000", "#FFFFFF", "#FF0000", "#0000FF", "#008000",
            "#B22222", "#8A2BE2", "#2E8B57", "#DAA520", "#1E90FF",
            "#FF69B4", "#00FF7F", "#141499", "#F5FF33", "#5F9EA0"
        ].map { ChatterCore.RGBColor(hex: $0) }

        for theme in ThemeID.allCases {
            let p = theme.palette
            let backgrounds = [p.chatBackground, p.alternatingRow]

            for bg in backgrounds {
                // Primary text meets high contrast (>= 10.0) on both base and alternating rows
                XCTAssertGreaterThanOrEqual(
                    p.primaryText.contrastRatio(against: bg),
                    10.0,
                    "Theme \(theme.displayName) primaryText contrast too low"
                )
                // Secondary text meets >= 5.5
                XCTAssertGreaterThanOrEqual(
                    p.secondaryText.contrastRatio(against: bg),
                    5.5,
                    "Theme \(theme.displayName) secondaryText contrast too low"
                )
                // Timestamps meet WCAG AA (>= 4.5)
                XCTAssertGreaterThanOrEqual(
                    p.timestampText.contrastRatio(against: bg),
                    4.5,
                    "Theme \(theme.displayName) timestampText contrast too low"
                )

                let expectedMin = p.isDark ? 6.0 : 5.5
                for rawColor in sampleUserColors {
                    let adjusted = rawColor.adjustedForReadability(on: bg)
                    XCTAssertGreaterThanOrEqual(
                        adjusted.contrastRatio(against: bg),
                        expectedMin - 0.05,
                        "Theme \(theme.displayName) adjusted username contrast too low"
                    )
                }
            }
        }
    }
}
