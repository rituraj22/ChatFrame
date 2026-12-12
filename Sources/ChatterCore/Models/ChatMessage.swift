import Foundation

public struct ReplyInfo: Hashable, Sendable, Codable {
    public let parentMessageID: String
    public let parentUserLogin: String
    public let parentDisplayName: String
    public let parentMessageBody: String

    public init(
        parentMessageID: String,
        parentUserLogin: String,
        parentDisplayName: String,
        parentMessageBody: String
    ) {
        self.parentMessageID = parentMessageID
        self.parentUserLogin = parentUserLogin
        self.parentDisplayName = parentDisplayName
        self.parentMessageBody = parentMessageBody
    }
}

public struct MessageFlags: OptionSet, Hashable, Sendable, Codable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let action = MessageFlags(rawValue: 1 << 0)              // /me
    public static let highlighted = MessageFlags(rawValue: 1 << 1)         // Channel point highlight
    public static let firstMessage = MessageFlags(rawValue: 1 << 2)        // First-time chatter
    public static let system = MessageFlags(rawValue: 1 << 3)              // System / notice
    public static let subscription = MessageFlags(rawValue: 1 << 4)        // Sub / resub / gift
    public static let announcement = MessageFlags(rawValue: 1 << 5)        // /announce
    public static let raid = MessageFlags(rawValue: 1 << 6)                // Incoming raid
    public static let deleted = MessageFlags(rawValue: 1 << 7)             // Deleted / timed out
    public static let moderator = MessageFlags(rawValue: 1 << 8)
    public static let broadcaster = MessageFlags(rawValue: 1 << 9)
    public static let vip = MessageFlags(rawValue: 1 << 10)
    public static let subscriber = MessageFlags(rawValue: 1 << 11)
    public static let mention = MessageFlags(rawValue: 1 << 12)            // Matches user highlight / @mention
    public static let historical = MessageFlags(rawValue: 1 << 13)         // Recent history / replay
    public static let highlightSound = MessageFlags(rawValue: 1 << 15)     // Should trigger highlight sound
}

public enum MessageSegment: Hashable, Sendable, Codable {
    case text(String)
    case emote(Emote, overlays: [Emote])
    case mention(String) // includes leading @
    case link(url: URL, display: String)
    case cheer(prefix: String, bits: Int)
}

public struct ChatMessage: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let channel: String
    public let timestamp: Date
    public let userID: String
    public let username: String
    public let displayName: String
    public let userColor: RGBColor
    public let badges: [BadgeReference]
    public let rawText: String
    public var segments: [MessageSegment]
    public var flags: MessageFlags
    public let reply: ReplyInfo?
    public let systemBanner: String?
    public let highlightColor: RGBColor?
    public let bits: Int
    public var deletionReason: String?

    public init(
        id: String = UUID().uuidString,
        channel: String,
        timestamp: Date = Date(),
        userID: String = "",
        username: String,
        displayName: String? = nil,
        userColor: RGBColor? = nil,
        badges: [BadgeReference] = [],
        rawText: String,
        segments: [MessageSegment],
        flags: MessageFlags = [],
        reply: ReplyInfo? = nil,
        systemBanner: String? = nil,
        highlightColor: RGBColor? = nil,
        bits: Int = 0,
        deletionReason: String? = nil
    ) {
        self.id = id
        self.channel = channel.lowercased()
        self.timestamp = timestamp
        self.userID = userID
        self.username = username.lowercased()
        self.displayName = displayName ?? username
        self.userColor = userColor ?? RGBColor.defaultTwitchColor(for: username)
        self.badges = badges
        self.rawText = rawText
        self.segments = segments
        self.flags = flags
        self.reply = reply
        self.systemBanner = systemBanner
        self.highlightColor = highlightColor
        self.bits = bits
        self.deletionReason = deletionReason
    }

    public static func system(
        channel: String,
        text: String,
        timestamp: Date = Date()
    ) -> ChatMessage {
        ChatMessage(
            channel: channel,
            timestamp: timestamp,
            username: "",
            displayName: "",
            userColor: RGBColor(hex: "#949BA8"),
            rawText: text,
            segments: [.text(text)],
            flags: [.system]
        )
    }

    public var isSystemOnly: Bool {
        flags.contains(.system) && username.isEmpty
    }

    public var hasLinks: Bool {
        segments.contains {
            if case .link = $0 { return true }
            return false
        }
    }
}
