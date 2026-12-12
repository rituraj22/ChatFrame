import Foundation
import Combine

/// A saved chat moment / message bookmark (e.g. funny quote, link, clip, or stream highlight).
public struct BookmarkedMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: String // message ID
    public let channel: String
    public let username: String
    public let displayName: String
    public let userColor: RGBColor
    public let text: String
    public let messageTimestamp: Date
    public let bookmarkedAt: Date
    public var note: String

    public init(from message: ChatMessage, note: String = "") {
        self.id = message.id
        self.channel = message.channel
        self.username = message.username
        self.displayName = message.displayName
        self.userColor = message.userColor
        self.text = message.rawText
        self.messageTimestamp = message.timestamp
        self.bookmarkedAt = Date()
        self.note = note
    }
}

/// Persistent JSON store for bookmarked stream moments & messages.
@MainActor
public final class BookmarkStore: ObservableObject {
    public static let didChangeNotification = Notification.Name("com.chatter.bookmarksDidChange")

    @Published public private(set) var bookmarks: [BookmarkedMessage] = []
    private var bookmarkedIDs: Set<String> = []

    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        return enc
    }()

    private let fileURL: URL

    /// On-disk location (`~/Library/Application Support/ChatFrame/bookmarks.json`).
    public var storageURL: URL { fileURL }

    public init(fileURL: URL? = nil) {
        if let fileURL {
            AppSupportPaths.ensureParentDirectory(for: fileURL)
            self.fileURL = fileURL
        } else {
            self.fileURL = AppSupportPaths.chatterDirectory().appendingPathComponent("bookmarks.json")
        }

        if let data = try? Data(contentsOf: self.fileURL) {
            if let decoded = try? JSONDecoder().decode([BookmarkedMessage].self, from: data) {
                self.bookmarks = decoded
                self.bookmarkedIDs = Set(decoded.map(\.id))
            } else {
                let backup = self.fileURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: self.fileURL, to: backup)
            }
        }
    }

    public func isBookmarked(_ messageID: String) -> Bool {
        bookmarkedIDs.contains(messageID)
    }

    @discardableResult
    public func toggle(_ message: ChatMessage) -> Bool {
        if let idx = bookmarks.firstIndex(where: { $0.id == message.id }) {
            bookmarks.remove(at: idx)
            bookmarkedIDs.remove(message.id)
            persist()
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            return false
        } else {
            bookmarks.insert(BookmarkedMessage(from: message), at: 0)
            bookmarkedIDs.insert(message.id)
            if bookmarks.count > 500 {
                for dropped in bookmarks[500...] {
                    bookmarkedIDs.remove(dropped.id)
                }
                bookmarks.removeSubrange(500...)
            }
            persist()
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            return true
        }
    }

    public func remove(id: String) {
        guard bookmarkedIDs.remove(id) != nil else { return }
        bookmarks.removeAll { $0.id == id }
        persist()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    public func clearAll() {
        guard !bookmarks.isEmpty else { return }
        bookmarks.removeAll()
        bookmarkedIDs.removeAll()
        persist()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    private func persist() {
        if let data = try? Self.encoder.encode(bookmarks) {
            AppSupportPaths.ensureParentDirectory(for: fileURL)
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
