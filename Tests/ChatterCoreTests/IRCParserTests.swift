import XCTest
@testable import ChatterCore

final class IRCParserTests: XCTestCase {
    func testParseFullTwitchPRIVMSG() {
        let raw = "@badge-info=subscriber/24;badges=moderator/1,subscriber/24;color=#1E90FF;display-name=ModKestrel;emotes=25:0-4,12-16;first-msg=1;id=abc-123;mod=1;room-id=999;tmi-sent-ts=1700000000000;user-id=42 :modkestrel!modkestrel@modkestrel.tmi.twitch.tv PRIVMSG #xqc :Kappa hello Kappa"
        let msg = IRCMessage.parse(raw)
        XCTAssertNotNil(msg)
        XCTAssertEqual(msg?.command, "PRIVMSG")
        XCTAssertEqual(msg?.nick, "modkestrel")
        XCTAssertEqual(msg?.channel, "xqc")
        XCTAssertEqual(msg?.trailingText, "Kappa hello Kappa")
        XCTAssertEqual(msg?.tags["display-name"], "ModKestrel")
        XCTAssertEqual(msg?.tags["color"], "#1E90FF")
        XCTAssertEqual(msg?.tags["emotes"], "25:0-4,12-16")
        XCTAssertEqual(msg?.tags["first-msg"], "1")
    }

    func testIRCv3TagUnescaping() {
        let raw = "@system-msg=Alice\\ssubscribed\\sat\\sTier\\s1\\:\\s12\\smonths\\\\yay;msg-id=resub :tmi.twitch.tv USERNOTICE #lirik :PogChamp"
        let msg = IRCMessage.parse(raw)
        XCTAssertNotNil(msg)
        XCTAssertEqual(msg?.tags["system-msg"], "Alice subscribed at Tier 1; 12 months\\yay")
        XCTAssertEqual(msg?.trailingText, "PogChamp")
    }

    func testBatchParsing() {
        let batch = "PING :tmi.twitch.tv\r\n:user!u@h PRIVMSG #shroud :hi\r\n:user2!u2@h PRIVMSG #shroud :yo\r\n"
        let parsed = IRCMessage.parseBatch(batch)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].command, "PING")
        XCTAssertEqual(parsed[1].trailingText, "hi")
        XCTAssertEqual(parsed[2].trailingText, "yo")
    }
}
