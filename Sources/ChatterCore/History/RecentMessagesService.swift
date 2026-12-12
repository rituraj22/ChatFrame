import Foundation

/// Fetches historical Twitch IRC messages from `recent-messages.robotty.de` (same industry-standard
/// public service used by Chatterino) for initial channel join backfill AND reconnect gap recovery.
public actor RecentMessagesService {
    public static let shared = RecentMessagesService()

    private let session: URLSession
    private let baseURL = "https://recent-messages.robotty.de/api/v2/recent-messages"
    private static let maxResponseBytes = 4 * 1024 * 1024

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: config)
        }
    }

    /// Fetches up to `limit` recent IRC messages for `channel`.
    /// Optionally pass `after` (timestamp) to fetch ONLY messages missed during a disconnect gap,
    /// or `before` (timestamp) to paginate older history!
    public func fetchRecentIRC(
        channel: String,
        limit: Int = 200,
        after: Date? = nil,
        before: Date? = nil
    ) async -> [IRCMessage] {
        guard let clean = TwitchChannel.validLogin(channel),
              let encoded = SafeURL.encodePathSegment(clean) else {
            return []
        }

        let clampedLimit = max(1, min(800, limit))
        var components = URLComponents(string: "\(baseURL)/\(encoded)")
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "limit", value: "\(clampedLimit)")
        ]
        if let after {
            let ms = Int64(after.timeIntervalSince1970 * 1000.0)
            queryItems.append(URLQueryItem(name: "after", value: "\(ms)"))
        }
        if let before {
            let ms = Int64(before.timeIntervalSince1970 * 1000.0)
            queryItems.append(URLQueryItem(name: "before", value: "\(ms)"))
        }
        components?.queryItems = queryItems

        guard let url = components?.url else { return [] }
        var req = URLRequest(url: url)
        req.setValue("ChatFrame-macOS/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawLines = root["messages"] as? [String] else {
                return []
            }
            return rawLines.prefix(clampedLimit).compactMap { line -> IRCMessage? in
                guard let msg = IRCMessage.parse(line) else { return nil }
                // Reject spoofed messages belonging to a different channel.
                if let msgChannel = msg.channel, msgChannel != clean { return nil }
                return msg
            }
        } catch {
            return []
        }
    }
}
