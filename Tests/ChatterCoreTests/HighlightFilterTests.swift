import XCTest
@testable import ChatterCore

final class HighlightFilterTests: XCTestCase {
    func testHighlightRules() {
        let rule = HighlightRule(pattern: "tournament", isRegex: false, isCaseSensitive: false)
        XCTAssertTrue(rule.matches(username: "alice", text: "When is the TOURNAMENT?"))
        XCTAssertFalse(rule.matches(username: "alice", text: "hello world"))

        let regexRule = HighlightRule(pattern: "^!drop\\s+\\d+$", isRegex: true)
        XCTAssertTrue(regexRule.matches(username: "alice", text: "!drop 42"))
        XCTAssertFalse(regexRule.matches(username: "alice", text: "drop 42"))
    }

    func testFilterQueryTokens() {
        let modMsg = ChatMessage(
            channel: "demo",
            username: "mod_a",
            rawText: "Check https://swift.org for docs",
            segments: [.text("Check "), .link(url: URL(string: "https://swift.org")!, display: "https://swift.org")],
            flags: [.moderator]
        )
        let normalMsg = ChatMessage(
            channel: "demo",
            username: "viewer_b",
            rawText: "spam spam",
            segments: [.text("spam spam")],
            flags: []
        )

        let query = MessageFilterQuery("is:mod has:link -spam")
        XCTAssertTrue(query.matches(modMsg))
        XCTAssertFalse(query.matches(normalMsg))

        let authorQuery = MessageFilterQuery("author:viewer_b")
        XCTAssertFalse(authorQuery.matches(modMsg))
        XCTAssertTrue(authorQuery.matches(normalMsg))
    }

    func testSplitTreeOperations() {
        let leaf1 = SplitLeaf(channel: "xqc")
        let leaf2 = SplitLeaf(channel: "shroud")
        let root: SplitNode = .leaf(leaf1)

        let split = root.splitting(leafID: leaf1.id, axis: .horizontal, newLeaf: leaf2)
        XCTAssertEqual(split.allLeaves.count, 2)
        XCTAssertEqual(split.allLeaves.map(\.channel), ["xqc", "shroud"])

        let collapsed = split.removing(leafID: leaf1.id)
        XCTAssertEqual(collapsed?.allLeaves.count, 1)
        XCTAssertEqual(collapsed?.allLeaves.first?.channel, "shroud")
    }
}
