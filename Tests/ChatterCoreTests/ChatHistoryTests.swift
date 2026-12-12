import XCTest
@testable import ChatterCore

final class ChatHistoryTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatterHistoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testChronologicalMergeWithExactAndFuzzyDeduplication() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Existing live messages already in feed
        let live1 = ChatMessage(
            id: "uuid-live-2",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(10),
            username: "alice",
            displayName: "Alice",
            badges: [BadgeReference(setID: "moderator", version: "1")],
            rawText: "hello chat",
            segments: [.text("hello chat")],
            flags: [.moderator]
        )
        let localEcho = ChatMessage(
            id: "local-echo-1",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(15.2),
            username: "bob",
            displayName: "Bob",
            rawText: "PogU",
            segments: [.text("PogU")],
            flags: []
        )

        // Remote backfill arriving slightly later:
        // - hist0: older message (before live1)
        // - dupLive1: exact same UUID as live1, marked historical + deleted (deletion state must merge!)
        // - dupEcho: server UUID copy of Bob's localEcho 0.8s later (must fuzzy-deduplicate!)
        // - gapMsg: message between live1 and localEcho (must slot cleanly into the gap!)
        let hist0 = ChatMessage(
            id: "uuid-hist-0",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(2),
            username: "charlie",
            rawText: "first historical",
            segments: [.text("first historical")],
            flags: [.historical]
        )
        let dupLive1 = ChatMessage(
            id: "uuid-live-2",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(10),
            username: "alice",
            rawText: "hello chat",
            segments: [.text("hello chat")],
            flags: [.historical, .deleted],
            deletionReason: "deleted"
        )
        let gapMsg = ChatMessage(
            id: "uuid-gap-1",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(12),
            username: "dana",
            rawText: "missed during gap",
            segments: [.text("missed during gap")],
            flags: [.historical]
        )
        let dupEcho = ChatMessage(
            id: "uuid-server-bob",
            channel: "xqc",
            timestamp: t0.addingTimeInterval(16.0),
            username: "bob",
            rawText: "PogU",
            segments: [.text("PogU")],
            flags: [.historical]
        )

        let (merged, stats) = ChatHistoryMerger.merge(
            existing: [live1, localEcho],
            incoming: [hist0, dupLive1, gapMsg, dupEcho],
            insertLiveBoundarySeparator: true,
            channelName: "xqc"
        )

        XCTAssertEqual(stats.newlyAddedCount, 2)
        XCTAssertEqual(stats.duplicatesSkipped, 2)

        // Expected order: hist0 (t+2), [Live chat resumed divider], live1 (t+10), gapMsg (t+12), localEcho (t+15.2)
        XCTAssertEqual(merged.count, 5)
        XCTAssertEqual(merged[0].id, "uuid-hist-0")
        XCTAssertTrue(ChatHistoryMerger.isHistoryDivider(merged[1]))
        XCTAssertEqual(merged[2].id, "uuid-live-2")
        // Verify live1 preserved BOTH its live non-historical status AND the merged deleted flag!
        XCTAssertFalse(merged[2].flags.contains(.historical))
        XCTAssertTrue(merged[2].flags.contains(.deleted))
        XCTAssertEqual(merged[2].deletionReason, "deleted")
        XCTAssertEqual(merged[3].id, "uuid-gap-1")
        XCTAssertEqual(merged[4].username, "bob")
        XCTAssertFalse(merged[4].flags.contains(.historical))
    }

    func testPersistLoadAndArchiveMergeAcrossDays() async throws {
        let store = ChatHistoryStore(rootDirectory: tempDir)
        let day1 = Date(timeIntervalSince1970: 1_700_000_000)
        let day2 = day1.addingTimeInterval(86_400)

        let m1 = ChatMessage(id: "m1", channel: "shroud", timestamp: day1, username: "u1", rawText: "day one", segments: [.text("day one")])
        let m2 = ChatMessage(id: "m2", channel: "shroud", timestamp: day2, username: "u2", rawText: "day two", segments: [.text("day two")])
        await store.enqueuePersist([m1, m2])
        await store.flushNow()

        // Re-merge overlapping message + brand new message into persistent archive
        let m1Dup = ChatMessage(id: "m1", channel: "shroud", timestamp: day1, username: "u1", rawText: "day one", segments: [.text("day one")], flags: [.historical])
        let m3 = ChatMessage(id: "m3", channel: "shroud", timestamp: day1.addingTimeInterval(60), username: "u3", rawText: "merged into day one", segments: [.text("merged into day one")], flags: [.historical])

        let mergeStats = await store.mergeIntoPersistentArchive(channel: "shroud", messages: [m1Dup, m3])
        XCTAssertEqual(mergeStats.newlyAddedCount, 1)
        XCTAssertEqual(mergeStats.duplicatesSkipped, 1)

        let loaded = await store.loadRecentMessages(channel: "shroud", limit: 10)
        XCTAssertEqual(loaded.map(\.id), ["m1", "m3", "m2"])
        XCTAssertTrue(loaded.allSatisfy { $0.flags.contains(.historical) })

        let summaries = await store.listChannelSummaries()
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0].channel, "shroud")
        XCTAssertEqual(summaries[0].days.count, 2)
    }

    func testImportChatterinoLogAndExportRoundTrip() async throws {
        let store = ChatHistoryStore(rootDirectory: tempDir)
        let chatterinoLog = """
        [2026-12-11 10:00:01] Alice: Hello from Chatterino!
        [2026-12-11 10:00:05] Bob: Merging works seamlessly https://swift.org
        @badges=moderator/1;color=#22C55E;display-name=ModC;id=irc-99;tmi-sent-ts=1796983210000 :modc!m@h PRIVMSG #lirik :Raw IRCv3 line too!
        """
        let importURL = tempDir.appendingPathComponent("chatterino_export.log")
        try chatterinoLog.write(to: importURL, atomically: true, encoding: .utf8)

        let parsed = try await store.parseImportedFile(url: importURL, targetChannel: "lirik")
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].displayName, "Alice")
        XCTAssertEqual(parsed[1].hasLinks, true)
        XCTAssertEqual(parsed[2].id, "irc-99")
        XCTAssertTrue(parsed[2].flags.contains(.moderator))

        // Export to lossless JSONL & readable TXT and re-import JSONL
        let jsonlOut = tempDir.appendingPathComponent("lirik_out.jsonl")
        let txtOut = tempDir.appendingPathComponent("lirik_out.txt")
        try await store.exportMessages(parsed, to: jsonlOut, format: .jsonl)
        try await store.exportMessages(parsed, to: txtOut, format: .plainText)

        let reimported = try await store.parseImportedFile(url: jsonlOut, targetChannel: "lirik")
        XCTAssertEqual(reimported.count, 3)
        let txtContent = try String(contentsOf: txtOut, encoding: .utf8)
        XCTAssertTrue(txtContent.contains("Alice: Hello from Chatterino!"))
        XCTAssertTrue(txtContent.contains("ModC: Raw IRCv3 line too!"))
    }
}
