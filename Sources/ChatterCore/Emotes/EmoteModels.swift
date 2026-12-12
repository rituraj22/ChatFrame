import Foundation

public enum EmoteProvider: String, Codable, Hashable, Sendable, CaseIterable {
    case twitch = "Twitch"
    case sevenTV = "7TV"
    case bttv = "BTTV"
    case ffz = "FFZ"

    public var shortTag: String {
        switch self {
        case .twitch: return "TTV"
        case .sevenTV: return "7TV"
        case .bttv: return "BTTV"
        case .ffz: return "FFZ"
        }
    }
}

public struct Emote: Hashable, Identifiable, Sendable, Codable {
    public let id: String
    public let code: String
    public let provider: EmoteProvider
    public let imageURL: URL
    public let highResURL: URL?
    public let isAnimated: Bool
    public let isZeroWidth: Bool
    public let isGlobal: Bool
    public let aspectRatio: Double // width / height

    public init(
        id: String,
        code: String,
        provider: EmoteProvider,
        imageURL: URL,
        highResURL: URL? = nil,
        isAnimated: Bool = false,
        isZeroWidth: Bool = false,
        isGlobal: Bool = true,
        aspectRatio: Double = 1.0
    ) {
        self.id = id
        self.code = code
        self.provider = provider
        self.imageURL = imageURL
        self.highResURL = highResURL
        self.isAnimated = isAnimated
        self.isZeroWidth = isZeroWidth
        self.isGlobal = isGlobal
        self.aspectRatio = max(0.3, min(4.0, aspectRatio))
    }

    /// Unique cache key across all providers.
    public var cacheKey: String {
        "\(provider.rawValue):\(id)"
    }

    /// Canonical webpage (or direct high-res image for Twitch) for inspecting this emote in a browser.
    public var webPageURL: URL {
        let encodedID = SafeURL.encodePathSegment(id)
        switch provider {
        case .sevenTV:
            return encodedID.flatMap { URL(string: "https://7tv.app/emotes/\($0)") } ?? highResURL ?? imageURL
        case .bttv:
            return encodedID.flatMap { URL(string: "https://betterttv.com/emotes/\($0)") } ?? highResURL ?? imageURL
        case .ffz:
            return encodedID.flatMap { URL(string: "https://www.frankerfacez.com/emoticon/\($0)") } ?? highResURL ?? imageURL
        case .twitch:
            return highResURL ?? imageURL
        }
    }
}

public struct ChatBadge: Hashable, Identifiable, Sendable, Codable {
    public let setID: String
    public let version: String
    public let title: String
    public let imageURL: URL

    public var id: String { "\(setID)/\(version)" }

    public init(setID: String, version: String, title: String, imageURL: URL) {
        self.setID = setID
        self.version = version
        self.title = title
        self.imageURL = imageURL
    }
}

public struct BadgeReference: Hashable, Sendable, Codable {
    public let setID: String
    public let version: String

    public var key: String { "\(setID)/\(version)" }

    public init(setID: String, version: String) {
        self.setID = setID
        self.version = version
    }
}
