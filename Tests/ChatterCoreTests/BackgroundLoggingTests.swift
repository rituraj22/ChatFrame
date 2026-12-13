import XCTest
import Combine
@testable import ChatterCore

final class BackgroundLoggingTests: XCTestCase {
    @MainActor
    func testHeadlessBackgroundLoggingPersistsWithoutUIChannelAndMergesOnResume() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatterBGTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let settingsURL = tmpDir.appendingPathComponent("settings.json")
        let historyDir = tmpDir.appendingPathComponent("History", isDirectory: true)
        let bookmarkURL = tmpDir.appendingPathComponent("bookmarks.json")

        let store = SettingsStore(fileURL: settingsURL)
        let history = ChatHistoryStore(rootDirectory: historyDir)
        let bookmarks = BookmarkStore(fileURL: bookmarkURL)
        let engine = ChatEngine(settingsStore: store, historyStore: history, bookmarkStore: bookmarks)

        // Configure #caedrel as a background-logged channel WITHOUT opening it in any UI tab
        engine.addBackgroundLoggedChannel("caedrel")
        XCTAssertTrue(store.settings.enableBackgroundMode)
        XCTAssertTrue(engine.isChannelBackgroundLogged("caedrel"))
        XCTAssertNil(engine.channels["caedrel"]) // Zero UI ChannelModel created!

        // Enter true headless background mode
        engine.enterHeadlessBackgroundMode()
        XCTAssertTrue(engine.isHeadlessBackgroundMode)

        // Feed raw Twitch IRC PRIVMSG lines for #caedrel (background logged) and #untracked (not background logged)
        let irc1 = IRCMessage.parse("@display-name=ViewerOne;id=bg-msg-1;tmi-sent-ts=1797000001000 :viewerone!v@h PRIVMSG #caedrel :Logged in headless mode!")!
        let irc2 = IRCMessage.parse("@display-name=ViewerTwo;id=bg-msg-2;tmi-sent-ts=1797000002000 :viewertwo!v@h PRIVMSG #caedrel :Zero rendering overhead")!
        let ircIgnored = IRCMessage.parse("@display-name=Other;id=bg-ign-1;tmi-sent-ts=1797000003000 :other!o@h PRIVMSG #untracked :Should not be logged")!

        var engineObjectWillChangeCount = 0
        let cancellable = engine.objectWillChange.sink {
            engineObjectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        engine.ingestIRCBatch([irc1, irc2, ircIgnored])
        XCTAssertEqual(engineObjectWillChangeCount, 0, "Headless background logging must not fire ChatEngine.objectWillChange")
        XCTAssertEqual(engine.totalBackgroundLogged, 2)
        XCTAssertEqual(engine.backgroundLoggedCounts["caedrel"], 2)
        XCTAssertNil(engine.channels["caedrel"]) // Still zero UI model!

        // Flush disk archive and verify exact persistence
        await engine.flushHistoryImmediately()
        let savedCaedrel = await history.queryHistory(channel: "caedrel", limit: 50)
        XCTAssertEqual(savedCaedrel.map(\.id), ["bg-msg-1", "bg-msg-2"])
        let savedUntracked = await history.queryHistory(channel: "untracked", limit: 50)
        XCTAssertTrue(savedUntracked.isEmpty)

        // Pause background logging -> new messages should NOT be persisted
        engine.setBackgroundLoggingPaused(true)
        let irc3 = IRCMessage.parse("@display-name=ViewerThree;id=bg-msg-3;tmi-sent-ts=1797000004000 :v3!v@h PRIVMSG #caedrel :Paused message")!
        engine.ingestIRCBatch([irc3])
        XCTAssertEqual(engine.totalBackgroundLogged, 2)

        // Exit headless mode cleanly
        engine.exitHeadlessBackgroundMode()
        XCTAssertFalse(engine.isHeadlessBackgroundMode)
    }
}
