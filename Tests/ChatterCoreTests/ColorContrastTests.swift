import XCTest
@testable import ChatterCore

final class ColorContrastTests: XCTestCase {
    func testAllSixThemesMeetContrastAndAdjustUsernames() {
        XCTAssertEqual(ThemeID.allCases.count, 6)
        for theme in ThemeID.allCases {
            let p = theme.palette
            // Primary text meets WCAG AAA (>= 7.0) across all 6 themes
            XCTAssertGreaterThanOrEqual(
                p.primaryText.contrastRatio(against: p.chatBackground),
                7.0,
                "Theme \(theme.displayName) primaryText contrast too low"
            )
            // Hard-to-read username colors lift on dark themes and darken on light themes
            let hardColor = p.isDark ? RGBColor(hex: "#141499") : RGBColor(hex: "#F5FF33")
            XCTAssertLessThan(hardColor.contrastRatio(against: p.chatBackground), 2.5)

            let adjusted = hardColor.adjustedForReadability(on: p.chatBackground, minContrast: 4.5)
            XCTAssertGreaterThanOrEqual(
                adjusted.contrastRatio(against: p.chatBackground),
                4.5,
                "Theme \(theme.displayName) adjusted username contrast too low"
            )
        }
    }
}
