import Foundation

/// Fetches Twitch channel metadata (roomID, live status, viewer count, category, title)
/// and user profile info for User Cards via public IVR API (no OAuth client secret required).
public actor ChannelMetadataService {
    public static let shared = ChannelMetadataService()

    private let session: URLSession
    private var profileCache: [String: (UserProfileInfo, Date)] = [:]
    private var relationshipCache: [String: (UserChannelRelationship, Date)] = [:]
    private static let maxCacheEntries = 256
    private static let maxResponseBytes = 2 * 1024 * 1024

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    public func fetchStreamInfo(channel: String) async -> StreamInfo? {
        guard let clean = TwitchChannel.validLogin(channel),
              let first = await fetchIVRUserObject(login: clean) else {
            return nil
        }

        var info = StreamInfo()
        info.userID = first["id"] as? String ?? ""
        info.displayName = first["displayName"] as? String ?? clean
        if let logo = first["logo"] as? String {
            info.avatarURL = SafeURL.httpsURL(from: logo)
        }

        if let stream = first["stream"] as? [String: Any] {
            info.isLive = true
            info.title = stream["title"] as? String ?? ""
            info.viewerCount = stream["viewersCount"] as? Int ?? 0
            if let game = stream["game"] as? [String: Any] {
                info.category = game["displayName"] as? String ?? ""
            }
            if let created = stream["createdAt"] as? String {
                info.startedAt = ISO8601DateParser.parse(created)
            }
        } else {
            info.isLive = false
        }

        return info
    }

    public func fetchUserProfile(login: String) async -> UserProfileInfo? {
        guard let clean = TwitchChannel.validLogin(login) else { return nil }

        let now = Date()
        if let cached = profileCache[clean], now.timeIntervalSince(cached.1) < 300 {
            return cached.0
        }

        guard let first = await fetchIVRUserObject(login: clean) else {
            return nil
        }

        let id = first["id"] as? String ?? ""
        let displayName = first["displayName"] as? String ?? clean
        let avatarURL = (first["logo"] as? String).flatMap(SafeURL.httpsURL(from:))
        let bio = first["bio"] as? String
        let createdAt = (first["createdAt"] as? String).flatMap(ISO8601DateParser.parse)
        let followers = first["followers"] as? Int
        let roles = first["roles"] as? [String: Any]
        let isPartner = roles?["isPartner"] as? Bool ?? false
        let isAffiliate = roles?["isAffiliate"] as? Bool ?? false
        let isStaff = roles?["isStaff"] as? Bool ?? false
        let chatColor = (first["chatColor"] as? String).map { RGBColor(hex: $0) }

        let profile = UserProfileInfo(
            login: clean,
            displayName: displayName,
            userID: id,
            avatarURL: avatarURL,
            bio: bio,
            createdAt: createdAt,
            followersCount: followers,
            isPartner: isPartner,
            isAffiliate: isAffiliate,
            isStaff: isStaff,
            chatColor: chatColor
        )
        if profileCache.count >= Self.maxCacheEntries {
            profileCache = profileCache.filter { now.timeIntervalSince($0.value.1) < 300 }
            if profileCache.count >= Self.maxCacheEntries {
                profileCache.removeAll(keepingCapacity: true)
            }
        }
        profileCache[clean] = (profile, now)
        return profile
    }

    /// Fetches real follow date, follow age, subscription tier, cumulative months, streak, gift giver,
    /// and renewal dates via public IVR subage endpoint (`https://api.ivr.fi/v2/twitch/subage/{user}/{channel}`).
    public func fetchUserChannelRelationship(username: String, channel: String) async -> UserChannelRelationship? {
        guard let cleanUser = TwitchChannel.validLogin(username),
              let cleanChannel = TwitchChannel.validLogin(channel) else {
            return nil
        }

        let now = Date()
        let cacheKey = "\(cleanUser):\(cleanChannel)"
        if let cached = relationshipCache[cacheKey], now.timeIntervalSince(cached.1) < 180 {
            return cached.0
        }

        guard let encUser = SafeURL.encodePathSegment(cleanUser),
              let encChan = SafeURL.encodePathSegment(cleanChannel),
              let url = URL(string: "https://api.ivr.fi/v2/twitch/subage/\(encUser)/\(encChan)") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.setValue("ChatFrame-macOS/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes,
                  let parsed = Self.parseSubageJSON(data: data, username: cleanUser, channel: cleanChannel) else {
                return nil
            }
            if relationshipCache.count >= Self.maxCacheEntries {
                relationshipCache = relationshipCache.filter { now.timeIntervalSince($0.value.1) < 180 }
                if relationshipCache.count >= Self.maxCacheEntries {
                    relationshipCache.removeAll(keepingCapacity: true)
                }
            }
            relationshipCache[cacheKey] = (parsed, now)
            return parsed
        } catch {
            return nil
        }
    }

    private func fetchIVRUserObject(login: String) async -> [String: Any]? {
        var comps = URLComponents(string: "https://api.ivr.fi/v2/twitch/user")
        comps?.queryItems = [URLQueryItem(name: "login", value: login)]
        guard let url = comps?.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("ChatFrame-macOS/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes,
                  let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let first = array.first else {
                return nil
            }
            return first
        } catch {
            return nil
        }
    }

    /// Pure parser for IVR v2 subage JSON (public for unit testing).
    public static func parseSubageJSON(data: Data, username: String, channel: String) -> UserChannelRelationship? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func parseISO(_ raw: Any?) -> Date? {
            guard let s = raw as? String, !s.isEmpty else { return nil }
            return ISO8601DateParser.parse(s)
        }

        let followedAt = parseISO(root["followedAt"])
        let founder = (root["founderBadge"] as? [String: Any]) != nil

        let meta = root["meta"] as? [String: Any]
        let subType = meta?["type"] as? String
        let subTier = meta?["tier"] as? String
        let subEndsAt = parseISO(meta?["endsAt"])
        let subStartsAt = parseISO(meta?["renewsAt"]) ?? parseISO(meta?["startsAt"])
        let giftMeta = meta?["giftMeta"] as? [String: Any]
        let gifter = (giftMeta?["gifter"] as? [String: Any])?["displayName"] as? String

        let cumulative = root["cumulative"] as? [String: Any]
        let cumulativeMonths = cumulative?["months"] as? Int
        let streak = root["streak"] as? [String: Any]
        let streakMonths = streak?["months"] as? Int

        let isSubscribed = (meta != nil && (subType != nil || subTier != nil))

        return UserChannelRelationship(
            username: username,
            channel: channel,
            followedAt: followedAt,
            isSubscribed: isSubscribed,
            subTier: subTier,
            subType: subType,
            cumulativeMonths: cumulativeMonths,
            streakMonths: streakMonths,
            subEndsAt: subEndsAt,
            subStartsAt: subStartsAt,
            giftGiverDisplayName: gifter,
            isFounder: founder
        )
    }
}
