import XCTest
@testable import ChatterCore

final class CommandPaletteMatcherTests: XCTestCase {
    func testThemeDirectNamesMatchExactlyAndFilterOutUnrelatedCommands() {
        for theme in ThemeID.allCases {
            let score = CommandPaletteMatcher.score(
                query: theme.displayName.lowercased(),
                title: "Theme: \(theme.displayName)",
                subtitle: "Switch color theme to \(theme.displayName)",
                primaryKeywords: [theme.displayName, theme.rawValue],
                keywords: ["theme"]
            )
            XCTAssertEqual(score, 200, "Expected exact score 200 for theme '\(theme.displayName)'")
        }

        // Regression: "sand" must NEVER match unrelated commands via scattered subsequence
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "sand",
            title: "Stop Background Logging caedrel",
            subtitle: "Save caedrel chat logs even when window is hidden",
            keywords: ["background", "bg", "log", "archive", "record"]
        ))
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "sand",
            title: "Show Live Channels Sidebar",
            subtitle: "Collapsible channel rail & layout switcher",
            primaryKeywords: ["sidebar"],
            keywords: ["channels", "rail", "panel"]
        ))

        // Regression: "dark" must NEVER match "Saved Bookmarks" via scattered subsequence
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "dark",
            title: "Saved Bookmarks & Moments (0)",
            subtitle: "Browse bookmarked chat messages & stream moments",
            primaryKeywords: ["bookmarks", "bookmark"],
            keywords: ["saved", "moments", "stars"]
        ))

        // Regression: "sa" must NEVER match prose substrings like "message" in subtitles
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "sa",
            title: "Show Timestamps",
            subtitle: "Show or hide message timestamps in chat",
            primaryKeywords: ["timestamps", "time"],
            keywords: ["clock", "ts"]
        ))

        // Regression: "light" must NEVER match "Highlights" or "Open Settings"
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "light",
            title: "Highlights & Filters Settings",
            subtitle: "Keyword highlights, ignored users, and blocked words",
            primaryKeywords: ["highlights", "filters"],
            keywords: ["ignore", "block", "keywords"]
        ))
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "light",
            title: "Open Settings",
            subtitle: "Appearance, behavior, history, accounts, highlights",
            primaryKeywords: ["settings", "preferences"],
            keywords: ["config"]
        ))
    }

    func testSingleCharacterQueriesFilterAggressively() {
        // "s" should match Theme: Sand (primaryKeyword starts with "s")
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "s",
            title: "Theme: Sand",
            subtitle: "Switch color theme to Sand",
            primaryKeywords: ["Sand", "sand"],
            keywords: ["theme", "warm"]
        ))
        // "s" must NOT match Theme: Ocean just because its subtitle starts with "Switch"
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "s",
            title: "Theme: Ocean",
            subtitle: "Switch color theme to Ocean",
            primaryKeywords: ["Ocean", "ocean"],
            keywords: ["theme", "navy", "blue"]
        ))
        // "s" must NOT match Bookmark Latest Message just because it has secondary keyword "save"
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "s",
            title: "Bookmark Latest Message",
            subtitle: "Save the most recent message in focused split",
            keywords: ["bookmark", "save", "moment"]
        ))
    }

    func testMultiWordSynonymsPartialChannelAndAcronymsMatch() {
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "sand theme",
            title: "Theme: Sand",
            subtitle: "Switch color theme to Sand",
            primaryKeywords: ["Sand", "sand"],
            keywords: ["theme", "warm"]
        ))
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "zebra rows",
            title: "Hide Alternating Row Striping",
            subtitle: "Toggle subtle alternating shading on chat rows",
            primaryKeywords: ["striping", "zebra", "alternating"],
            keywords: ["rows", "checker", "checkbox"]
        ))
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "bigger font",
            title: "Increase Font Size",
            subtitle: "Current size: 14.5 pt",
            keywords: ["font", "size", "bigger", "larger"]
        ))
        // Partial Twitch channel login substring inside primaryKeywords (opted-in for channels/tabs)
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "drel",
            title: "Live: Caedrel",
            subtitle: "League of Legends · 42K viewers",
            primaryKeywords: ["caedrel", "Caedrel"],
            keywords: ["live", "stream"],
            allowPrimarySubstring: true
        ))
        // Word-initial acronym
        XCTAssertNotNil(CommandPaletteMatcher.score(
            query: "aot",
            title: "Float Window Always on Top",
            subtitle: "Keep ChatFrame floating over videos",
            primaryKeywords: ["float", "ontop"],
            keywords: ["pin", "overlay"]
        ))
        // Strict AND for multi-word queries
        XCTAssertNil(CommandPaletteMatcher.score(
            query: "sand ocean",
            title: "Theme: Sand",
            subtitle: "Switch color theme to Sand",
            primaryKeywords: ["Sand", "sand"],
            keywords: ["theme", "warm"]
        ))
    }
}
