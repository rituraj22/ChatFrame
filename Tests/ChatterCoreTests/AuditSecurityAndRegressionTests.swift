import XCTest
import Combine
@testable import ChatterCore

final class AuditSecurityAndRegressionTests: XCTestCase {
    func testIRCBatchDoesNotSplitOnUnicodeLineSeparators() {
        let payload = ":alice!alice@alice.tmi.twitch.tv PRIVMSG #test :hello\u{2028}PRIVMSG #test :injected\u{2029}world\r\n"
        let messages = IRCMessage.parseBatch(payload)
        XCTAssertEqual(messages.count, 1)
        XCTAssertEqual(messages.first?.command, "PRIVMSG")
        XCTAssertTrue(messages.first?.trailingText?.contains("\u{2028}") == true)
        XCTAssertTrue(messages.first?.trailingText?.contains("\u{2029}") == true)
    }

    func testIRCLoneTrailingBackslashAndServerPrefix() {
        // Per IRCv3 message-tags spec, a lone trailing backslash is dropped
        XCTAssertEqual(IRCMessage.unescapeTagValue("abc\\"), "abc")
        XCTAssertEqual(IRCMessage.unescapeTagValue("a\\sb"), "a b")

        let serverMsg = IRCMessage.parse(":tmi.twitch.tv 001 justinfan123 :Welcome")
        XCTAssertNil(serverMsg?.nick)
        XCTAssertEqual(serverMsg?.command, "001")
    }

    func testSafeURLRejectsSpoofedTwitchAuthURLs() {
        XCTAssertTrue(SafeURL.isTwitchAuthURL(URL(string: "https://www.twitch.tv/activate")!))
        XCTAssertTrue(SafeURL.isTwitchAuthURL(URL(string: "https://id.twitch.tv/oauth2/device")!))
        XCTAssertFalse(SafeURL.isTwitchAuthURL(URL(string: "http://www.twitch.tv/activate")!))
        XCTAssertFalse(SafeURL.isTwitchAuthURL(URL(string: "https://twitch.tv.evil.com/activate")!))
        XCTAssertFalse(SafeURL.isTwitchAuthURL(URL(string: "https://evil-twitch.tv/activate")!))
        XCTAssertFalse(SafeURL.isTwitchAuthURL(URL(string: "file:///etc/passwd")!))
        XCTAssertFalse(SafeURL.isTwitchAuthURL(URL(string: "https://user:pass@www.twitch.tv/activate")!))

        let maliciousJSON = """
        {
          "device_code": "abc",
          "user_code": "ABCD-1234",
          "verification_uri": "https://twitch.tv.evil.com/phish",
          "expires_in": 1800,
          "interval": 5
        }
        """.data(using: .utf8)!
        XCTAssertNil(TwitchAuthService.parseDeviceCodeJSON(data: maliciousJSON))
    }

    func testChatHistoryStoreRejectsPathTraversalAndPreservesUnicodeSeparators() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatter-audit-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ChatHistoryStore(rootDirectory: tempDir)
        let raw = "line1\u{2028}line2\u{2029}line3"
        let msg = ChatMessage(
            id: "msg-unicode-1",
            channel: "testchan",
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            username: "alice",
            displayName: "Alice",
            rawText: raw,
            segments: [.text(raw)]
        )
        await store.enqueuePersist([msg])
        await store.flushNow()

        let reloaded = await store.loadRecentMessages(channel: "testchan", limit: 10)
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.rawText, raw)

        // Path traversal in `day` must never read outside the channel directory
        let traversalResults = await store.queryHistory(channel: "testchan", day: "../../etc/passwd", limit: 10)
        XCTAssertTrue(traversalResults.isEmpty)
    }

    func testHighlightRegexReDoSValidationAndEmptyAuthorFilter() {
        XCTAssertNotNil(HighlightRule.validateRegex("(a+)+$"))
        XCTAssertNotNil(HighlightRule.validateRegex("([a-z]+)*"))
        XCTAssertNotNil(HighlightRule.validateRegex(String(repeating: "a", count: 300)))
        XCTAssertNil(HighlightRule.validateRegex("\\bgg\\s+wp\\b"))

        let query = MessageFilterQuery("author:")
        let msg = ChatMessage(channel: "test", username: "author", displayName: "author", rawText: "hello", segments: [.text("hello")])
        XCTAssertTrue(query.isEmpty)
        XCTAssertTrue(query.matches(msg))

        let specific = MessageFilterQuery("author:alice")
        XCTAssertFalse(specific.matches(msg))
    }

    func testMessageParserURLHardeningAndWordBoundaryMentions() {
        let ctx = MessageParser.Context(selfUsername: "sam")

        let phishingIRC = IRCMessage.parse("@id=1;display-name=Bob :bob!bob@bob.tmi.twitch.tv PRIVMSG #test :check https://www.twitch.tv@evil.com and https:// and https://en.wikipedia.org/wiki/Swift_(programming_language)")!
        let phishingMsg = MessageParser.parsePRIVMSG(phishingIRC, context: ctx)!
        let links = phishingMsg.segments.compactMap { seg -> String? in
            if case .link(let url, _) = seg { return url.absoluteString }
            return nil
        }
        XCTAssertEqual(links, ["https://en.wikipedia.org/wiki/Swift_(programming_language)"])

        let mentionIRC = IRCMessage.parse("@id=2;display-name=Bob :bob!bob@bob.tmi.twitch.tv PRIVMSG #test :sample text for @sam!")!
        let mentionMsg = MessageParser.parsePRIVMSG(mentionIRC, context: ctx)!
        XCTAssertTrue(mentionMsg.flags.contains(.mention))
    }

    func testEmoteManagerTwitchEmoteRejectsInvalidIDs() {
        XCTAssertNil(EmoteManager.twitchEmote(id: "", code: "Bad"))
        XCTAssertNil(EmoteManager.twitchEmote(id: "../../etc/passwd", code: "Bad"))
        XCTAssertNil(EmoteManager.twitchEmote(id: "id with space", code: "Bad"))
        XCTAssertNotNil(EmoteManager.twitchEmote(id: "emotesv2_abc123", code: "Good"))
    }

    func testHistoryMergerPreservesDistinctRealIDsAndUpgradesLocalEcho() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let real1 = ChatMessage(id: "uuid-1111", channel: "ch", timestamp: now, username: "alice", displayName: "Alice", rawText: "KEKW", segments: [.text("KEKW")])
        let real2 = ChatMessage(id: "uuid-2222", channel: "ch", timestamp: now.addingTimeInterval(0.5), username: "alice", displayName: "Alice", rawText: "KEKW", segments: [.text("KEKW")])
        let distinctResult = ChatHistoryMerger.merge(existing: [real1], incoming: [real2], maxCapacity: 100)
        XCTAssertEqual(distinctResult.messages.count, 2)

        let echo = ChatMessage(id: "local-echo-123", channel: "ch", timestamp: now, username: "me", displayName: "me", rawText: "hello", segments: [.text("hello")], flags: [])
        let server = ChatMessage(id: "server-uuid-999", channel: "ch", timestamp: now.addingTimeInterval(0.3), username: "me", displayName: "Me", rawText: "hello", segments: [.text("hello")], flags: [.historical])
        let upgraded = ChatHistoryMerger.merge(existing: [echo], incoming: [server], maxCapacity: 100)
        XCTAssertEqual(upgraded.messages.count, 1)
        XCTAssertEqual(upgraded.messages.first?.id, "server-uuid-999")
        XCTAssertFalse(upgraded.messages.first?.flags.contains(.historical) ?? true)
    }

    func testEmoteManagerOnMediaLoadedDoesNotAccumulateReabstractionThunks() {
        let manager = EmoteManager()
        final class Counter: @unchecked Sendable { var value = 0 }
        let counter = Counter()
        manager.onMediaLoaded = { _ in
            counter.value += 1
        }
        // Previously, reading OSAllocatedUnfairLock<((String) -> Void)?> wrapped the stored closure
        // in 2 more reabstraction thunks per read, overflowing the stack around ~6,700 reads.
        for _ in 0..<25_000 {
            _ = manager.onMediaLoaded
        }
        manager.onMediaLoaded?("test:key")
        XCTAssertEqual(counter.value, 1)
    }

    func testSplitNodeInsertingIntoHorizontalChainPreservesOuterRatios() {
        let a = SplitLeaf(channel: "a")
        let b = SplitLeaf(channel: "b")
        let c = SplitLeaf(channel: "c")
        let d = SplitLeaf(channel: "d")
        let e = SplitLeaf(channel: "e")
        let tree = SplitNode.branch(
            id: UUID(),
            axis: .horizontal,
            ratio: 0.25,
            first: .leaf(a),
            second: .branch(
                id: UUID(),
                axis: .vertical,
                ratio: 0.5,
                first: .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: .leaf(b), second: .leaf(c)),
                second: .branch(id: UUID(), axis: .horizontal, ratio: 0.5, first: .leaf(d), second: .leaf(e))
            )
        )
        let updated = tree.movingToHorizontalSeam(
            sourceLeafID: e.id,
            beforeLeafID: c.id,
            horizontalDepth: 1
        )
        if case .branch(_, .horizontal, let outerRatio, _, _) = updated {
            XCTAssertEqual(outerRatio, 0.25, accuracy: 0.001)
        } else {
            XCTFail("Expected outer horizontal branch to be preserved")
        }
    }

    func testKeychainLoadMissingAccountIsNonInteractiveAndReturnsNil() {
        let missing = "chatframe_nonexistent_\(UUID().uuidString.lowercased())"
        XCTAssertNil(KeychainStore.loadTokenBundle(forAccount: missing))
        XCTAssertNil(KeychainStore.loadToken(forAccount: missing))
    }

    @MainActor
    func testChannelModelLiveAppendBypassesObjectWillChangeAndNotifiesMessageUpdates() {
        let model = ChannelModel(channel: "xqc", kind: .twitch)
        var swiftUIInvalidations = 0
        var directRevisions: [UInt64] = []

        let c1 = model.objectWillChange.sink { _ in swiftUIInvalidations += 1 }
        let c2 = model.messageUpdates.sink { rev in directRevisions.append(rev) }
        defer { c1.cancel(); c2.cancel() }

        let msg = ChatMessage(
            id: "m1",
            channel: "xqc",
            timestamp: Date(),
            username: "alice",
            displayName: "Alice",
            rawText: "hello chat",
            segments: [.text("hello chat")]
        )
        // Focused live append must deliver directly to AppKit without firing SwiftUI objectWillChange
        model.appendBatch([msg], isFocused: true)
        XCTAssertEqual(swiftUIInvalidations, 0)
        XCTAssertEqual(directRevisions, [1])
        XCTAssertEqual(model.lastDelta.revision, 1)
        XCTAssertEqual(model.lastDelta.insertedAtEnd, 1)

        // Deletion updates must also bypass SwiftUI objectWillChange while firing messageUpdates
        _ = model.markMessageDeleted(messageID: "m1")
        XCTAssertEqual(swiftUIInvalidations, 0)
        XCTAssertEqual(directRevisions, [1, 2])
    }
}
