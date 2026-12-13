import XCTest
@testable import ChatterCore

final class MessageParserTests: XCTestCase {
    func testTwitchAndZeroWidthEmotes() {
        let base7TV = Emote(
            id: "e1",
            code: "catJAM",
            provider: .sevenTV,
            imageURL: URL(string: "https://cdn.7tv.app/emote/e1/2x.webp")!,
            isAnimated: true,
            isZeroWidth: false
        )
        let zw7TV = Emote(
            id: "e2",
            code: "RainTime",
            provider: .sevenTV,
            imageURL: URL(string: "https://cdn.7tv.app/emote/e2/2x.webp")!,
            isAnimated: true,
            isZeroWidth: true
        )
        let snap = ChannelEmoteSnapshot(globalEmotes: ["catJAM": base7TV, "RainTime": zw7TV])
        let segments = MessageParser.tokenize(
            text: "vibes catJAM RainTime @alice https://twitch.tv/xqc",
            twitchEmoteRanges: [],
            emotes: snap
        )

        XCTAssertEqual(segments.count, 6)
        if case .text(let t) = segments[0] {
            XCTAssertEqual(t, "vibes ")
        } else { XCTFail("Expected leading text") }

        if case .emote(let base, let overlays) = segments[1] {
            XCTAssertEqual(base.code, "catJAM")
            XCTAssertEqual(overlays.map(\.code), ["RainTime"])
        } else { XCTFail("Expected catJAM with RainTime zero-width overlay") }

        if case .text(let sp1) = segments[2] {
            XCTAssertEqual(sp1, " ")
        } else { XCTFail("Expected space after emote") }

        if case .mention(let m) = segments[3] {
            XCTAssertEqual(m, "@alice")
        } else { XCTFail("Expected @alice mention, got \(segments[3])") }

        if case .text(let sp2) = segments[4] {
            XCTAssertEqual(sp2, " ")
        } else { XCTFail("Expected space before link") }

        if case .link(let url, _) = segments[5] {
            XCTAssertEqual(url.absoluteString, "https://twitch.tv/xqc")
        } else { XCTFail("Expected link segment, got \(segments[5])") }
    }

    func testTwitchNativeEmoteOffsets() {
        let ranges = MessageParser.parseTwitchEmoteTag("25:6-10")
        let segments = MessageParser.tokenize(text: "hello Kappa world", twitchEmoteRanges: ranges)
        XCTAssertEqual(segments.count, 3)
        if case .emote(let emote, _) = segments[1] {
            XCTAssertEqual(emote.id, "25")
            XCTAssertEqual(emote.code, "Kappa")
            XCTAssertEqual(emote.provider, .twitch)
        } else {
            XCTFail("Expected Twitch Kappa emote at index 1")
        }
    }

    func testPRIVMSGActionAndReplyAndIgnore() {
        let raw = "@badges=vip/1;color=#FF0000;display-name=Alice;id=m1;reply-parent-msg-id=p0;reply-parent-display-name=Bob;reply-parent-msg-body=hey\\sthere :alice!a@h PRIVMSG #demo :\u{01}ACTION waves\u{01}"
        let irc = IRCMessage.parse(raw)!
        let parsed = MessageParser.parsePRIVMSG(irc, context: MessageParser.Context(selfUsername: "bob"))
        XCTAssertNotNil(parsed)
        XCTAssertTrue(parsed!.flags.contains(.action))
        XCTAssertTrue(parsed!.flags.contains(.vip))
        XCTAssertEqual(parsed?.rawText, "waves")
        XCTAssertEqual(parsed?.reply?.parentDisplayName, "Bob")
        XCTAssertEqual(parsed?.reply?.parentMessageBody, "hey there")

        // Ignored user returns nil
        let ignored = MessageParser.parsePRIVMSG(irc, context: MessageParser.Context(ignoredUsers: ["alice"]))
        XCTAssertNil(ignored)
    }

    func testChatCommandParser() {
        XCTAssertEqual(ChatCommandParser.parse(input: "PogU"), .sendText("PogU"))
        XCTAssertEqual(ChatCommandParser.parse(input: "/join xqc"), .joinChannel("xqc"))
        XCTAssertEqual(ChatCommandParser.parse(input: "/user @Alice"), .openUserCard("alice"))
        XCTAssertEqual(ChatCommandParser.parse(input: "/clearlocal"), .clearLocalChat)
        XCTAssertEqual(ChatCommandParser.parse(input: "/me waves"), .sendText("/me waves"))
    }

    @MainActor
    func testDeletedMessagePreservationOnClearMsgAndClearChat() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ChatterDeletedTest-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = SettingsStore(fileURL: tmp)
        let engine = ChatEngine(settingsStore: store)
        let model = engine.ensureChannel(name: "testchan", kind: .twitch)

        // 1. Live PRIVMSG followed by CLEARMSG in the same batch marks message deleted (never vanishes!)
        let raw1 = "@id=msg-1;display-name=Alice :alice!alice@alice.tmi.twitch.tv PRIVMSG #testchan :oops message"
        let raw2 = "@login=alice;target-msg-id=msg-1 :tmi.twitch.tv CLEARMSG #testchan :oops message"
        let raw3 = "@login=bob;target-msg-id=msg-unseen :tmi.twitch.tv CLEARMSG #testchan :deleted before join"
        let batch = [raw1, raw2, raw3].compactMap(IRCMessage.parse)
        engine.ingestIRCBatch(batch)

        // Wait 30ms for 16ms coalesced flush
        try await Task.sleep(nanoseconds: 40_000_000)

        let msgs = Array(model.messages)
        let m1 = msgs.first(where: { $0.id == "msg-1" })
        XCTAssertNotNil(m1)
        XCTAssertTrue(m1?.flags.contains(.deleted) == true)
        XCTAssertEqual(m1?.deletionReason, "deleted")

        // Unbuffered CLEARMSG is still synthesized as a deleted message!
        let m2 = msgs.first(where: { $0.id == "msg-unseen" })
        XCTAssertNotNil(m2)
        XCTAssertTrue(m2?.flags.contains(.deleted) == true)
        XCTAssertEqual(m2?.rawText, "deleted before join")

        // 2. CLEARCHAT timeout marks user's messages with timeout duration
        let raw4 = "@id=msg-3;display-name=Charlie :charlie!c@c.tmi.twitch.tv PRIVMSG #testchan :spam"
        let raw5 = "@ban-duration=600 :tmi.twitch.tv CLEARCHAT #testchan :charlie"
        engine.ingestIRCBatch([raw4, raw5].compactMap(IRCMessage.parse))
        try await Task.sleep(nanoseconds: 40_000_000)

        let m3 = Array(model.messages).first(where: { $0.id == "msg-3" })
        XCTAssertTrue(m3?.flags.contains(.deleted) == true)
        XCTAssertEqual(m3?.deletionReason, "timed out (600s)")
    }

    func testEmoteLRUCacheRetainsTouchedVisibleEmotesAndEvictsLRU() {
        let cache = EmoteMediaLRUCache(maxCount: 70, maxBytes: 1024 * 1024)

        func makeMedia() -> DecodedEmoteMedia {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(
                data: nil, width: 16, height: 16,
                bitsPerComponent: 8, bytesPerRow: 64,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            let cg = ctx.makeImage()!
            return DecodedEmoteMedia(frames: [DecodedFrame(image: cg, duration: 0.1)])
        }

        // Fill 70 entries
        for i in 0..<70 {
            cache.set(makeMedia(), forKey: "emote_\(i)")
        }

        // Touch emote_0 ("visible on screen") so it becomes MRU
        XCTAssertNotNil(cache.get("emote_0"))

        // Insert 10 brand new emotes -> should evict emote_1..emote_10, NEVER emote_0!
        for i in 70..<80 {
            cache.set(makeMedia(), forKey: "emote_\(i)")
        }

        XCTAssertNotNil(cache.get("emote_0"), "Visible touched emote must never be evicted")
        XCTAssertNil(cache.get("emote_1"), "True least-recently-used off-screen emote should be evicted")
        XCTAssertNotNil(cache.get("emote_79"), "Newest emote must remain cached")
        XCTAssertEqual(cache.stats().cachedCount, 70)
    }

    func testChannelEmotesRankAboveGlobalsAndParseIVRTwitchChannelEmotes() {
        let json = """
        {
          "subProducts": [
            {
              "tier": "1000",
              "emotes": [
                {"id": "emotesv2_abc1", "code": "raeWiggle", "assetType": "ANIMATED"},
                {"id": "emotesv2_abc2", "code": "raeCool", "assetType": "STATIC"}
              ]
            }
          ],
          "bitEmotes": [],
          "localEmotes": [
            {"id": "emotesv2_loc1", "code": "raeWave", "assetType": "STATIC"}
          ]
        }
        """.data(using: .utf8)!

        let parsed = EmoteManager.parseIVRTwitchChannelEmotes(data: json)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertTrue(parsed.allSatisfy { !$0.isGlobal && $0.provider == .twitch })
        XCTAssertTrue(parsed.first(where: { $0.code == "raeWiggle" })?.isAnimated == true)

        let globalEmote = Emote(
            id: "g1", code: "AAA_Global", provider: .sevenTV,
            imageURL: URL(string: "https://example.com/g1.webp")!, isGlobal: true
        )
        let ch7tv = Emote(
            id: "c1", code: "zzz_channel", provider: .sevenTV,
            imageURL: URL(string: "https://example.com/c1.webp")!, isGlobal: false
        )

        let snap = ChannelEmoteSnapshot(
            globalEmotes: [globalEmote.code: globalEmote],
            channelEmotes: [ch7tv.code: ch7tv],
            twitchGlobalEmotes: [:],
            twitchChannelEmotes: Dictionary(uniqueKeysWithValues: parsed.map { ($0.code, $0) })
        )

        // Channel emotes MUST come before global emotes even when alphabetically later (zzz_channel / rae* before AAA_Global)
        XCTAssertEqual(snap.pickerChannelEmotes.count, 4)
        XCTAssertEqual(snap.pickerGlobalEmotes.map(\.code), ["AAA_Global"])
        XCTAssertEqual(snap.allEmotes.last?.code, "AAA_Global")
        XCTAssertEqual(snap.allEmotes.prefix(4).allSatisfy { !$0.isGlobal }, true)

        // Autocomplete must also rank channel emotes ahead of global matches
        let raeMatches = snap.matchingEmotes(query: "rae")
        XCTAssertEqual(raeMatches.map(\.code), ["raeCool", "raeWave", "raeWiggle"])
    }

    func testChannelEmoteSnapshotLookupAllResolvesTwitchAndThirdPartyPriority() {
        let url = URL(string: "https://example.com/e.png")!
        let twitchGlobal = Emote(id: "tg1", code: "Kappa", provider: .twitch, imageURL: url, isGlobal: true)
        let thirdPartyGlobal = Emote(id: "g1", code: "KEKW", provider: .sevenTV, imageURL: url, isGlobal: true)
        let thirdPartyChannel = Emote(id: "c1", code: "KEKW", provider: .sevenTV, imageURL: url, isGlobal: false)
        let twitchChannel = Emote(id: "tc1", code: "subHype", provider: .twitch, imageURL: url, isGlobal: false)

        let snap = ChannelEmoteSnapshot(
            globalEmotes: ["KEKW": thirdPartyGlobal],
            channelEmotes: ["KEKW": thirdPartyChannel],
            twitchGlobalEmotes: ["Kappa": twitchGlobal],
            twitchChannelEmotes: ["subHype": twitchChannel]
        )

        XCTAssertEqual(snap.lookupAll("Kappa")?.id, "tg1")
        XCTAssertEqual(snap.lookupAll("subHype")?.id, "tc1")
        XCTAssertEqual(snap.lookupAll("KEKW")?.id, "c1")
        XCTAssertNil(snap.lookupAll("kappa")) // case-sensitive
        XCTAssertNil(snap.lookupAll("unknownWord"))
    }

    func testEmoteFallbackMediaURLsAndStatusClassification() {
        let stv3x = URL(string: "https://cdn.7tv.app/emote/abc123/3x.webp")!
        XCTAssertEqual(
            EmoteManager.fallbackMediaURLs(for: stv3x).map(\.absoluteString),
            [
                "https://cdn.7tv.app/emote/abc123/3x.webp",
                "https://cdn.7tv.app/emote/abc123/2x.webp",
                "https://cdn.7tv.app/emote/abc123/1x.webp"
            ]
        )

        let stv4x = URL(string: "https://cdn.7tv.app/emote/abc123/4x.webp")!
        XCTAssertEqual(
            EmoteManager.fallbackMediaURLs(for: stv4x).map(\.absoluteString),
            [
                "https://cdn.7tv.app/emote/abc123/4x.webp",
                "https://cdn.7tv.app/emote/abc123/3x.webp",
                "https://cdn.7tv.app/emote/abc123/2x.webp",
                "https://cdn.7tv.app/emote/abc123/1x.webp"
            ]
        )

        let twitch3 = URL(string: "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/3.0")!
        XCTAssertEqual(
            EmoteManager.fallbackMediaURLs(for: twitch3).map(\.absoluteString),
            [
                "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/3.0",
                "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/2.0",
                "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/1.0"
            ]
        )

        let other = URL(string: "https://cdn.frankerfacez.com/emote/12345/2")!
        XCTAssertEqual(EmoteManager.fallbackMediaURLs(for: other), [other])

        XCTAssertTrue(EmoteManager.isPermanentMissingHTTPStatus(404))
        XCTAssertTrue(EmoteManager.isPermanentMissingHTTPStatus(410))
        XCTAssertFalse(EmoteManager.isPermanentMissingHTTPStatus(429))
        XCTAssertTrue(EmoteManager.isTransientHTTPStatus(408))
        XCTAssertTrue(EmoteManager.isTransientHTTPStatus(429))
        XCTAssertTrue(EmoteManager.isTransientHTTPStatus(503))
        XCTAssertFalse(EmoteManager.isTransientHTTPStatus(404))
    }

    func testDiskCatalogCacheHydratesChannelAndGlobalEmotes() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("chatframe-catalog-cache-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        struct TestCatalog: Codable {
            let version: Int
            let updatedAt: Date
            let thirdPartyEmotes: [Emote]
            let twitchEmotes: [Emote]
            let badges: [ChatBadge]
        }

        let ww = Emote(
            id: "01JC9QSC8NX9ZZX7EG1QH5DA9T",
            code: "WW",
            provider: .sevenTV,
            imageURL: URL(string: "https://cdn.7tv.app/emote/01JC9QSC8NX9ZZX7EG1QH5DA9T/2x.webp")!,
            isAnimated: true,
            isGlobal: false
        )
        let badURL = Emote(
            id: "evil",
            code: "EVIL",
            provider: .sevenTV,
            imageURL: URL(string: "file:///etc/passwd")!,
            isGlobal: false
        )
        let subBadge = ChatBadge(
            setID: "subscriber",
            version: "0",
            title: "Subscriber",
            imageURL: URL(string: "https://static-cdn.jtvnw.net/badges/v1/abc/2")!
        )

        let channelPayload = TestCatalog(
            version: 1,
            updatedAt: Date(),
            thirdPartyEmotes: [ww, badURL],
            twitchEmotes: [],
            badges: [subBadge]
        )
        let encoded = try JSONEncoder().encode(channelPayload)
        try encoded.write(to: tempDir.appendingPathComponent("channel_xqc.json"))

        let manager = EmoteManager(catalogCacheDirectory: tempDir)
        XCTAssertTrue(manager.hydrateChannelCatalogFromDiskIfNeeded(channel: "xqc"))
        let snap = manager.snapshot(for: "xqc")
        XCTAssertEqual(snap.channelEmotes["WW"]?.id, "01JC9QSC8NX9ZZX7EG1QH5DA9T")
        XCTAssertNil(snap.channelEmotes["EVIL"]) // Non-HTTP(S) URLs rejected
        XCTAssertEqual(manager.badge(for: BadgeReference(setID: "subscriber", version: "0"), channel: "xqc")?.title, "Subscriber")

        // Path traversal channel names must never hydrate
        XCTAssertFalse(manager.hydrateChannelCatalogFromDiskIfNeeded(channel: "../xqc"))
    }
}
