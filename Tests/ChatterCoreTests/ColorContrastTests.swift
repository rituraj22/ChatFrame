import XCTest
@testable import ChatterCore

final class ColorContrastTests: XCTestCase {
    func testDarkColorLiftedOnDarkTheme() {
        let darkBg = ThemeID.obsidian.palette.chatBackground
        let hardToReadNavy = RGBColor(hex: "#141499")
        XCTAssertLessThan(hardToReadNavy.contrastRatio(against: darkBg), 2.5)

        let adjusted = hardToReadNavy.adjustedForReadability(on: darkBg, minContrast: 4.5)
        XCTAssertGreaterThanOrEqual(adjusted.contrastRatio(against: darkBg), 4.5)
    }

    func testLightColorDarkenedOnLightTheme() {
        let lightBg = ThemeID.paperLight.palette.chatBackground
        let brightYellow = RGBColor(hex: "#F5FF33")
        XCTAssertLessThan(brightYellow.contrastRatio(against: lightBg), 1.5)

        let adjusted = brightYellow.adjustedForReadability(on: lightBg, minContrast: 4.5)
        XCTAssertGreaterThanOrEqual(adjusted.contrastRatio(against: lightBg), 4.5)
    }
}
