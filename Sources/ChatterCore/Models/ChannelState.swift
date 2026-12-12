import Foundation

public enum ChannelKind: String, Codable, Hashable, Sendable {
    case twitch
    case mentions
}

public struct RoomState: Hashable, Sendable, Codable {
    public var roomID: String = ""
    public var emoteOnly: Bool = false
    public var followersOnlyMinutes: Int = -1 // -1 = disabled, 0 = all followers, >0 = minutes
    public var r9k: Bool = false
    public var slowSeconds: Int = 0
    public var subsOnly: Bool = false

    public init() {}

    public var activeModeBadges: [String] {
        var modes: [String] = []
        if slowSeconds > 0 { modes.append("Slow \(slowSeconds)s") }
        if subsOnly { modes.append("Sub-Only") }
        if emoteOnly { modes.append("Emote-Only") }
        if followersOnlyMinutes >= 0 {
            if followersOnlyMinutes == 0 {
                modes.append("Followers")
            } else if followersOnlyMinutes >= 1440 && followersOnlyMinutes % 1440 == 0 {
                modes.append("Followers \(followersOnlyMinutes / 1440)d")
            } else if followersOnlyMinutes >= 60 && followersOnlyMinutes % 60 == 0 {
                modes.append("Followers \(followersOnlyMinutes / 60)h")
            } else {
                modes.append("Followers \(followersOnlyMinutes)m")
            }
        }
        if r9k { modes.append("Unique") }
        return modes
    }
}

public struct StreamInfo: Hashable, Sendable, Codable {
    public var isLive: Bool = false
    public var title: String = ""
    public var category: String = ""
    public var viewerCount: Int = 0
    public var startedAt: Date?
    public var avatarURL: URL?
    public var displayName: String = ""
    public var userID: String = ""

    public init() {}

    public var formattedViewers: String {
        ViewerCountFormatter.format(viewerCount)
    }
}

public struct UserProfileInfo: Hashable, Sendable, Codable {
    public let login: String
    public let displayName: String
    public let userID: String
    public let avatarURL: URL?
    public let bio: String?
    public let createdAt: Date?
    public let followersCount: Int?
    public let isPartner: Bool
    public let isAffiliate: Bool
    public let isStaff: Bool
    public let chatColor: RGBColor?

    public init(
        login: String,
        displayName: String,
        userID: String = "",
        avatarURL: URL? = nil,
        bio: String? = nil,
        createdAt: Date? = nil,
        followersCount: Int? = nil,
        isPartner: Bool = false,
        isAffiliate: Bool = false,
        isStaff: Bool = false,
        chatColor: RGBColor? = nil
    ) {
        self.login = login
        self.displayName = displayName
        self.userID = userID
        self.avatarURL = avatarURL
        self.bio = bio
        self.createdAt = createdAt
        self.followersCount = followersCount
        self.isPartner = isPartner
        self.isAffiliate = isAffiliate
        self.isStaff = isStaff
        self.chatColor = chatColor
    }
}

public struct UserChannelRelationship: Hashable, Sendable, Codable {
    public let username: String
    public let channel: String
    public let followedAt: Date?
    public let isSubscribed: Bool
    public let subTier: String?          // "1", "2", "3"
    public let subType: String?          // "prime", "paid", "gift"
    public let cumulativeMonths: Int?
    public let streakMonths: Int?
    public let subEndsAt: Date?
    public let subStartsAt: Date?
    public let giftGiverDisplayName: String?
    public let isFounder: Bool

    public init(
        username: String,
        channel: String,
        followedAt: Date? = nil,
        isSubscribed: Bool = false,
        subTier: String? = nil,
        subType: String? = nil,
        cumulativeMonths: Int? = nil,
        streakMonths: Int? = nil,
        subEndsAt: Date? = nil,
        subStartsAt: Date? = nil,
        giftGiverDisplayName: String? = nil,
        isFounder: Bool = false
    ) {
        self.username = username
        self.channel = channel
        self.followedAt = followedAt
        self.isSubscribed = isSubscribed
        self.subTier = subTier
        self.subType = subType
        self.cumulativeMonths = cumulativeMonths
        self.streakMonths = streakMonths
        self.subEndsAt = subEndsAt
        self.subStartsAt = subStartsAt
        self.giftGiverDisplayName = giftGiverDisplayName
        self.isFounder = isFounder
    }

    public static func formatRelativeAge(since date: Date, now: Date = Date()) -> String {
        guard now > date else { return "<1m" }
        let interval = now.timeIntervalSince(date)
        if interval < 60 { return "<1m" }
        if interval < 3600 { return "\(Int(interval / 60))m" }
        if interval < 86_400 { return "\(Int(interval / 3600))h" }
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date, to: now)
        let y = comps.year ?? 0
        let m = comps.month ?? 0
        let d = comps.day ?? 0
        if y > 0 {
            return m > 0 ? "\(y)y \(m)m" : "\(y)y"
        }
        if m > 0 {
            return d > 0 ? "\(m)m \(d)d" : "\(m)m"
        }
        return "\(max(1, d))d"
    }
}

public enum ConnectionStatus: String, Sendable, Equatable {
    case disconnected = "Disconnected"
    case connecting = "Connecting…"
    case connected = "Connected"
    case reconnecting = "Reconnecting…"
}
