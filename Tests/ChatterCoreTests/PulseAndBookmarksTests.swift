import XCTest
@testable import ChatterCore

final class PulseAndBookmarksTests: XCTestCase {
    func testHypeSpikeAndEmoteComboDetection() {
        let tracker = ChannelPulseTracker()
        let kekw = Emote(id: "k1", code: "KEKW", provider: .bttv, imageURL: URL(string: "https://cdn.betterttv.net/emote/k1/2x.webp")!)
        let t0: TimeInterval = 1_700_000_000

        // Quiet baseline (1 msg/sec)
        for s in 0..<10 {
            let msg = ChatMessage(channel: "xqc", username: "u\(s)", rawText: "hi", segments: [.text("hi")])
            tracker.record([msg], now: t0 + Double(s))
        }
        let calm = tracker.snapshot(now: t0 + 10)
        XCTAssertFalse(calm.isHypeSpike)
        XCTAssertNil(calm.activeCombo)

        // Sudden burst of 18 messages in 2 seconds with KEKW emote combo
        var burst: [ChatMessage] = []
        for i in 0..<18 {
            burst.append(ChatMessage(
                channel: "xqc",
                username: "chatter\(i)",
                rawText: "KEKW",
                segments: [.emote(kekw, overlays: [])]
            ))
        }
        tracker.record(burst, now: t0 + 11.5)

        let hype = tracker.snapshot(now: t0 + 12.0)
        XCTAssertTrue(hype.isHypeSpike)
        XCTAssertEqual(hype.activeCombo?.code, "KEKW")
        XCTAssertEqual(hype.activeCombo?.count, 18)
        XCTAssertEqual(hype.topTrendingEmotes.first?.code, "KEKW")
    }

    func testCatchUpDigestAnalysis() {
        let pog = Emote(id: "p1", code: "PogU", provider: .bttv, imageURL: URL(string: "https://cdn.betterttv.net/emote/p1/2x.webp")!)
        let msgs = [
            ChatMessage(channel: "xqc", username: "a", rawText: "PogU", segments: [.emote(pog, overlays: [])]),
            ChatMessage(channel: "xqc", username: "b", rawText: "PogU", segments: [.emote(pog, overlays: [])]),
            ChatMessage(channel: "xqc", username: "mod1", rawText: "Check https://swift.org", segments: [.text("Check "), .link(url: URL(string: "https://swift.org")!, display: "https://swift.org")], flags: [.moderator]),
            ChatMessage(channel: "xqc", username: "c", rawText: "@you hello", segments: [.mention("@you"), .text(" hello")], flags: [.mention])
        ]
        let digest = CatchUpDigest.analyze(msgs)
        XCTAssertEqual(digest.totalMissed, 4)
        XCTAssertEqual(digest.uniqueChatters, 4)
        XCTAssertEqual(digest.topEmotes.first, "PogU")
        XCTAssertEqual(digest.notableMessages.count, 2)
    }

    @MainActor
    func testBookmarkStorePersistence() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bookmarks-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let store = BookmarkStore(fileURL: tmp)
        let msg = ChatMessage(id: "bm-1", channel: "xqc", username: "alice", displayName: "Alice", rawText: "Legendary moment!", segments: [.text("Legendary moment!")])

        XCTAssertTrue(store.toggle(msg))
        XCTAssertTrue(store.isBookmarked("bm-1"))

        // Reload from disk
        let reloaded = BookmarkStore(fileURL: tmp)
        XCTAssertEqual(reloaded.storageURL, tmp)
        XCTAssertEqual(reloaded.bookmarks.count, 1)
        XCTAssertTrue(reloaded.isBookmarked("bm-1"))
        XCTAssertEqual(reloaded.bookmarks[0].text, "Legendary moment!")

        // Toggle off
        XCTAssertFalse(reloaded.toggle(msg))
        XCTAssertFalse(reloaded.isBookmarked("bm-1"))
        XCTAssertTrue(reloaded.bookmarks.isEmpty)
    }
}
