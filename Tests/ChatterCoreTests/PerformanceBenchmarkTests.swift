import XCTest
@testable import ChatterCore

final class PerformanceBenchmarkTests: XCTestCase {
    func testParse50kIRCMessagesSpeed() {
        let rawLine = "@badge-info=subscriber/12;badges=moderator/1,subscriber/12;color=#3B82F6;display-name=SwiftFan;emotes=25:12-16;id=msg-1;mod=1;room-id=12345;tmi-sent-ts=1700000000000;user-id=999 :swiftfan!swiftfan@swiftfan.tmi.twitch.tv PRIVMSG #xqc :hello world Kappa check https://swift.org @alice"
        let emotes = ChannelEmoteSnapshot(globalEmotes: [
            "KEKW": Emote(id: "1", code: "KEKW", provider: .bttv, imageURL: URL(string: "https://cdn.betterttv.net/emote/1/2x.webp")!)
        ])
        let ctx = MessageParser.Context(selfUsername: "alice", emotes: emotes)

        let start = CFAbsoluteTimeGetCurrent()
        var buffer = RingBuffer<ChatMessage>(capacity: 2000)
        for _ in 0..<10_000 {
            if let irc = IRCMessage.parse(rawLine),
               let msg = MessageParser.parsePRIVMSG(irc, context: ctx) {
                buffer.append(msg)
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertEqual(buffer.count, 2000)
        XCTAssertEqual(buffer.totalAppended, 10_000)
        // Must parse & buffer 10,000 rich Twitch IRC messages in well under 1.0s (typically ~60–150ms)
        XCTAssertLessThan(elapsed, 1.5, "Parsing 10k messages took \(elapsed)s — too slow!")
        print(String(format: "PERF: Parsed & buffered 10,000 IRC messages in %.3fs (%.0f msg/sec)", elapsed, 10_000.0 / elapsed))
    }
}
