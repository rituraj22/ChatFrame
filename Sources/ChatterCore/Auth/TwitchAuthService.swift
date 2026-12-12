import Foundation

/// Authentication mechanism used for a saved Twitch account.
public enum TwitchAuthMethod: String, Codable, Hashable, Sendable {
    case anonymous
    case deviceCode
    case manualToken
}

/// Complete OAuth token bundle stored encrypted in macOS Keychain (non-interactive, no password prompts).
public struct TwitchTokenBundle: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var clientID: String?
    public var expiresAt: Date?
    public var scopes: [String]

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        clientID: String? = nil,
        expiresAt: Date? = nil,
        scopes: [String] = []
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.clientID = clientID
        self.expiresAt = expiresAt
        self.scopes = scopes
    }

    public var canAutoRefresh: Bool {
        effectiveCanAutoRefresh(fallbackClientID: nil)
    }

    public func effectiveClientID(fallback: String?) -> String? {
        if let cid = clientID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty {
            return cid
        }
        if let fb = fallback?.trimmingCharacters(in: .whitespacesAndNewlines), !fb.isEmpty {
            return fb
        }
        return nil
    }

    public func effectiveCanAutoRefresh(fallbackClientID: String?) -> Bool {
        guard let refreshToken, !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return effectiveClientID(fallback: fallbackClientID) != nil
    }

    public func needsRefresh(within leadTime: TimeInterval = 30 * 60, now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= leadTime
    }
}

/// Active Device Code Flow session returned by `POST https://id.twitch.tv/oauth2/device`.
public struct TwitchDeviceAuthSession: Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: URL
    public let expiresIn: Int
    public let interval: Int
    public let createdAt: Date

    public init(
        deviceCode: String,
        userCode: String,
        verificationURI: URL,
        expiresIn: Int,
        interval: Int,
        createdAt: Date = Date()
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURI = verificationURI
        self.expiresIn = expiresIn
        self.interval = interval
        self.createdAt = createdAt
    }

    public var isExpired: Bool {
        Date().timeIntervalSince(createdAt) >= TimeInterval(expiresIn)
    }
}

/// OAuth token payload returned by Twitch's `/oauth2/token` endpoint.
public struct TwitchTokenResponse: Equatable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresIn: Int?
    public let scopes: [String]
    public let receivedAt: Date

    public init(accessToken: String, refreshToken: String?, expiresIn: Int?, scopes: [String], receivedAt: Date = Date()) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.scopes = scopes
        self.receivedAt = receivedAt
    }

    public var expiresAt: Date? {
        expiresIn.map { receivedAt.addingTimeInterval(TimeInterval($0)) }
    }
}

/// Result of a single poll against `POST https://id.twitch.tv/oauth2/token` during Device Code Flow.
public enum TwitchDevicePollResult: Equatable, Sendable {
    case pending
    case slowDown
    case authorized(TwitchTokenResponse)
    case expired
    case denied
    case failed(String)
}

/// Validated token metadata returned by `GET https://id.twitch.tv/oauth2/validate`.
public struct TwitchTokenValidation: Equatable, Sendable {
    public let clientID: String
    public let login: String
    public let userID: String
    public let scopes: [String]
    public let expiresIn: Int
    public let validatedAt: Date

    public init(clientID: String, login: String, userID: String, scopes: [String], expiresIn: Int, validatedAt: Date = Date()) {
        self.clientID = clientID
        self.login = login
        self.userID = userID
        self.scopes = scopes
        self.expiresIn = expiresIn
        self.validatedAt = validatedAt
    }

    public var expiresAt: Date {
        validatedAt.addingTimeInterval(TimeInterval(expiresIn))
    }
}

/// Live followed stream returned by official Helix `GET /helix/streams/followed`.
public struct FollowedLiveStream: Identifiable, Hashable, Sendable {
    public let id: String
    public let userID: String
    public let login: String
    public let displayName: String
    public let gameName: String
    public let title: String
    public let viewerCount: Int
    public let startedAt: Date?

    public init(
        id: String,
        userID: String,
        login: String,
        displayName: String,
        gameName: String,
        title: String,
        viewerCount: Int,
        startedAt: Date?
    ) {
        self.id = id
        self.userID = userID
        self.login = login.lowercased()
        self.displayName = displayName
        self.gameName = gameName
        self.title = title
        self.viewerCount = viewerCount
        self.startedAt = startedAt
    }

    public var formattedViewers: String {
        ViewerCountFormatter.format(viewerCount)
    }
}

public enum TwitchAuthError: LocalizedError, Sendable {
    case invalidClientID
    case invalidToken
    case unauthorized
    case networkError(String)
    case decodingError(String)
    case serverError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .invalidClientID:
            return "Enter a valid Twitch Public Client ID."
        case .invalidToken:
            return "Twitch rejected this token. Check that it is valid and not expired."
        case .unauthorized:
            return "Twitch session expired. Please sign in again."
        case .networkError(let msg):
            return "Network error: \(msg)"
        case .decodingError(let msg):
            return "Unexpected response from Twitch: \(msg)"
        case .serverError(let code, let msg):
            return "Twitch returned HTTP \(code): \(msg)"
        }
    }
}

/// Official Twitch OAuth (Public Device Code Flow + Token Validation + Refresh) and Helix API client.
/// Runs 100% natively via URLSession — zero external CLI, zero backend server, zero Client Secret!
public actor TwitchAuthService {
    public static let shared = TwitchAuthService()

    /// ChatFrame's built-in Twitch Public Client ID (Device Code Flow — no Client Secret).
    public static let defaultClientID = "8v2mnglgyncoqd1czbdnk35hoal19i"

    public static let defaultScopes: [String] = [
        "chat:read",
        "chat:edit",
        "user:read:follows"
    ]

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil
            config.httpCookieStorage = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - 1. Device Code Flow (Public Client — No Client Secret!)

    public func startDeviceAuth(
        clientID: String,
        scopes: [String] = TwitchAuthService.defaultScopes
    ) async throws -> TwitchDeviceAuthSession {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw TwitchAuthError.invalidClientID }

        var req = URLRequest(url: URL(string: "https://id.twitch.tv/oauth2/device")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode([
            ("client_id", cleanID),
            ("scopes", scopes.joined(separator: " "))
        ])

        let (data, response) = try await perform(req)
        guard let http = response as? HTTPURLResponse else {
            throw TwitchAuthError.networkError("No HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = extractErrorMessage(from: data)
            if http.statusCode == 400 && errMsg.lowercased().contains("missing client secret") {
                throw TwitchAuthError.serverError(
                    400,
                    "This Client ID is set to Confidential on Twitch. Switch it to Public in dev.twitch.tv/console/apps, or clear the custom Client ID to use ChatFrame's built-in sign-in."
                )
            }
            throw TwitchAuthError.serverError(http.statusCode, errMsg)
        }
        guard let parsed = Self.parseDeviceCodeJSON(data: data) else {
            throw TwitchAuthError.decodingError("Missing device_code or verification_uri")
        }
        return parsed
    }

    public func pollDeviceToken(
        clientID: String,
        deviceCode: String
    ) async throws -> TwitchDevicePollResult {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw TwitchAuthError.invalidClientID }

        var req = URLRequest(url: URL(string: "https://id.twitch.tv/oauth2/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode([
            ("client_id", cleanID),
            ("device_code", deviceCode),
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code")
        ])

        let (data, response) = try await perform(req)
        guard let http = response as? HTTPURLResponse else {
            throw TwitchAuthError.networkError("No HTTP response")
        }

        if (200...299).contains(http.statusCode) {
            guard let token = Self.parseTokenResponseJSON(data: data) else {
                return .failed("Invalid token response from Twitch")
            }
            return .authorized(token)
        }

        let rawMsg = extractErrorMessage(from: data)
        let msg = rawMsg.lowercased()
        if msg.contains("authorization_pending") {
            return .pending
        } else if msg.contains("slow_down") {
            return .slowDown
        } else if msg.contains("expired_token") || msg.contains("invalid device code") {
            return .expired
        } else if msg.contains("access_denied") {
            return .denied
        }
        return .failed(rawMsg)
    }

    // MARK: - 2. Token Refresh (Public DCF Client — Omits client_secret!)

    public func refreshAccessToken(
        clientID: String,
        refreshToken: String
    ) async throws -> TwitchTokenResponse {
        let cleanID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRefresh = refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, !cleanRefresh.isEmpty else {
            throw TwitchAuthError.unauthorized
        }

        var req = URLRequest(url: URL(string: "https://id.twitch.tv/oauth2/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Public DCF clients MUST omit client_secret when refreshing!
        req.httpBody = formEncode([
            ("client_id", cleanID),
            ("grant_type", "refresh_token"),
            ("refresh_token", cleanRefresh)
        ])

        let (data, response) = try await perform(req)
        guard let http = response as? HTTPURLResponse else {
            throw TwitchAuthError.networkError("No HTTP response")
        }
        if http.statusCode == 401 {
            throw TwitchAuthError.unauthorized
        }
        if http.statusCode == 400 {
            let errMsg = extractErrorMessage(from: data)
            let lower = errMsg.lowercased()
            if lower.contains("invalid refresh token") || lower.contains("invalid_grant") {
                throw TwitchAuthError.unauthorized
            }
            if lower.contains("missing client secret") {
                throw TwitchAuthError.serverError(
                    400,
                    "This account's Client ID is Confidential on Twitch (e.g. from Twitch Token Generator) and cannot auto-refresh without a server secret. Sign in again using \"Sign in with Twitch\" for automatic refresh."
                )
            }
            throw TwitchAuthError.serverError(400, errMsg)
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = extractErrorMessage(from: data)
            if http.statusCode == 400 && errMsg.lowercased().contains("missing client secret") {
                throw TwitchAuthError.serverError(
                    400,
                    "This Client ID is set to Confidential on Twitch. Switch it to Public in dev.twitch.tv/console/apps, or clear the custom Client ID to use ChatFrame's built-in sign-in."
                )
            }
            throw TwitchAuthError.serverError(http.statusCode, errMsg)
        }
        guard let parsed = Self.parseTokenResponseJSON(data: data) else {
            throw TwitchAuthError.decodingError("Invalid refresh response")
        }
        return parsed
    }

    // MARK: - 3. Token Validation (`GET https://id.twitch.tv/oauth2/validate`)

    public func validateToken(_ rawAccessToken: String) async throws -> TwitchTokenValidation {
        var clean = sanitizeHeaderValue(rawAccessToken)
        if clean.lowercased().hasPrefix("oauth:") {
            clean = String(clean.dropFirst(6))
        }
        guard !clean.isEmpty else { throw TwitchAuthError.invalidToken }

        var req = URLRequest(url: URL(string: "https://id.twitch.tv/oauth2/validate")!)
        req.httpMethod = "GET"
        req.setValue("OAuth \(clean)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await perform(req)
        guard let http = response as? HTTPURLResponse else {
            throw TwitchAuthError.networkError("No HTTP response")
        }
        if http.statusCode == 401 {
            throw TwitchAuthError.invalidToken
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = extractErrorMessage(from: data)
            if http.statusCode == 400 && errMsg.lowercased().contains("missing client secret") {
                throw TwitchAuthError.serverError(
                    400,
                    "This Client ID is set to Confidential on Twitch. Switch it to Public in dev.twitch.tv/console/apps, or clear the custom Client ID to use ChatFrame's built-in sign-in."
                )
            }
            throw TwitchAuthError.serverError(http.statusCode, errMsg)
        }
        guard let parsed = Self.parseValidationJSON(data: data) else {
            throw TwitchAuthError.decodingError("Missing login or client_id in validate response")
        }
        return parsed
    }

    // MARK: - 4. Official Helix API: Followed Live Streams & Batched Live Streams

    public func fetchFollowedLiveStreams(
        userID: String,
        accessToken: String,
        clientID: String,
        first: Int = 50
    ) async throws -> [FollowedLiveStream] {
        let cleanToken = sanitizeHeaderValue(accessToken)
        let cleanCID = sanitizeHeaderValue(clientID)
        guard !userID.isEmpty, !cleanToken.isEmpty, !cleanCID.isEmpty else { return [] }
        var comps = URLComponents(string: "https://api.twitch.tv/helix/streams/followed")!
        comps.queryItems = [
            URLQueryItem(name: "user_id", value: userID),
            URLQueryItem(name: "first", value: "\(min(100, max(1, first)))")
        ]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        req.setValue(cleanCID, forHTTPHeaderField: "Client-Id")

        let (data, response) = try await perform(req)
        guard let http = response as? HTTPURLResponse else {
            throw TwitchAuthError.networkError("No HTTP response")
        }
        if http.statusCode == 401 {
            throw TwitchAuthError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = extractErrorMessage(from: data)
            if http.statusCode == 400 && errMsg.lowercased().contains("missing client secret") {
                throw TwitchAuthError.serverError(
                    400,
                    "This Client ID is set to Confidential on Twitch. Switch it to Public in dev.twitch.tv/console/apps, or clear the custom Client ID to use ChatFrame's built-in sign-in."
                )
            }
            throw TwitchAuthError.serverError(http.statusCode, errMsg)
        }
        return Self.parseFollowedStreamsJSON(data: data)
    }

    /// Checks when the signed-in user followed a specific broadcaster via official Helix
    /// `GET /helix/channels/followed?user_id=...&broadcaster_id=...` (requires `user:read:follows`).
    public func fetchUserFollowDate(
        userID: String,
        broadcasterID: String,
        accessToken: String,
        clientID: String
    ) async -> Date? {
        let cleanToken = sanitizeHeaderValue(accessToken)
        let cleanCID = sanitizeHeaderValue(clientID)
        guard !userID.isEmpty, !broadcasterID.isEmpty, !cleanToken.isEmpty, !cleanCID.isEmpty else { return nil }
        var comps = URLComponents(string: "https://api.twitch.tv/helix/channels/followed")!
        comps.queryItems = [
            URLQueryItem(name: "user_id", value: userID),
            URLQueryItem(name: "broadcaster_id", value: broadcasterID)
        ]
        guard let url = comps.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
        req.setValue(cleanCID, forHTTPHeaderField: "Client-Id")

        guard let (data, response) = try? await perform(req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return Self.parseUserFollowDateJSON(data: data)
    }

    /// Fetches official live stream metadata in batches of up to 100 channels per Helix API request.
    public func fetchLiveStreams(
        logins: [String],
        accessToken: String,
        clientID: String
    ) async throws -> [String: StreamInfo] {
        let cleanToken = sanitizeHeaderValue(accessToken)
        let cleanCID = sanitizeHeaderValue(clientID)
        let cleaned = Array(Set(logins.compactMap { TwitchChannel.validLogin($0) })).sorted()
        guard !cleaned.isEmpty, !cleanToken.isEmpty, !cleanCID.isEmpty else { return [:] }

        var result: [String: StreamInfo] = [:]
        var offset = 0
        while offset < cleaned.count {
            let chunk = Array(cleaned[offset..<min(offset + 100, cleaned.count)])
            offset += chunk.count

            var comps = URLComponents(string: "https://api.twitch.tv/helix/streams")!
            comps.queryItems = chunk.map { URLQueryItem(name: "user_login", value: $0) }
            guard let url = comps.url else { continue }

            var req = URLRequest(url: url)
            req.setValue("Bearer \(cleanToken)", forHTTPHeaderField: "Authorization")
            req.setValue(cleanCID, forHTTPHeaderField: "Client-Id")

            let (data, response) = try await perform(req)
            guard let http = response as? HTTPURLResponse else {
                throw TwitchAuthError.networkError("No HTTP response")
            }
            if http.statusCode == 401 {
                throw TwitchAuthError.unauthorized
            }
            guard (200...299).contains(http.statusCode) else {
                throw TwitchAuthError.serverError(http.statusCode, extractErrorMessage(from: data))
            }

            let liveList = Self.parseFollowedStreamsJSON(data: data)
            for s in liveList {
                var info = StreamInfo()
                info.isLive = true
                info.title = s.title
                info.category = s.gameName
                info.viewerCount = s.viewerCount
                info.startedAt = s.startedAt
                info.displayName = s.displayName
                info.userID = s.userID
                result[s.login] = info
            }
        }
        return result
    }

    // MARK: - Pure Static JSON Parsers (Unit-Testable)

    public static func parseDeviceCodeJSON(data: Data) -> TwitchDeviceAuthSession? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deviceCode = obj["device_code"] as? String, !deviceCode.isEmpty,
              let userCode = obj["user_code"] as? String, !userCode.isEmpty,
              let uriStr = obj["verification_uri"] as? String,
              let uri = URL(string: uriStr),
              SafeURL.isTwitchAuthURL(uri) else {
            return nil
        }
        let expiresIn = obj["expires_in"] as? Int ?? 1800
        let interval = max(2, obj["interval"] as? Int ?? 5)
        return TwitchDeviceAuthSession(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURI: uri,
            expiresIn: expiresIn,
            interval: interval
        )
    }

    public static func parseTokenResponseJSON(data: Data) -> TwitchTokenResponse? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = obj["access_token"] as? String, !accessToken.isEmpty else {
            return nil
        }
        let refreshToken = obj["refresh_token"] as? String
        let expiresIn = obj["expires_in"] as? Int
        let scopes = obj["scope"] as? [String] ?? []
        return TwitchTokenResponse(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresIn: expiresIn,
            scopes: scopes
        )
    }

    public static func parseValidationJSON(data: Data) -> TwitchTokenValidation? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let clientID = obj["client_id"] as? String, !clientID.isEmpty,
              let login = obj["login"] as? String, !login.isEmpty,
              let userID = obj["user_id"] as? String, !userID.isEmpty else {
            return nil
        }
        let scopes = obj["scopes"] as? [String] ?? []
        let expiresIn = obj["expires_in"] as? Int ?? 3600
        return TwitchTokenValidation(
            clientID: clientID,
            login: login.lowercased(),
            userID: userID,
            scopes: scopes,
            expiresIn: expiresIn
        )
    }

    public static func parseUserFollowDateJSON(data: Data) -> Date? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["data"] as? [[String: Any]],
              let first = items.first,
              let followedStr = first["followed_at"] as? String else {
            return nil
        }
        return ISO8601DateParser.parse(followedStr)
    }

    public static func parseFollowedStreamsJSON(data: Data) -> [FollowedLiveStream] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["data"] as? [[String: Any]] else {
            return []
        }

        var results: [FollowedLiveStream] = []
        results.reserveCapacity(items.count)
        for item in items {
            guard let login = item["user_login"] as? String, !login.isEmpty else { continue }
            let id = item["id"] as? String ?? login
            let userID = item["user_id"] as? String ?? ""
            let displayName = item["user_name"] as? String ?? login
            let gameName = item["game_name"] as? String ?? ""
            let title = item["title"] as? String ?? ""
            let viewers = item["viewer_count"] as? Int ?? 0
            let startedAt = (item["started_at"] as? String).flatMap { ISO8601DateParser.parse($0) }
            results.append(FollowedLiveStream(
                id: id,
                userID: userID,
                login: login,
                displayName: displayName,
                gameName: gameName,
                title: title,
                viewerCount: viewers,
                startedAt: startedAt
            ))
        }
        return results
    }

    // MARK: - Helpers

    private static let formAllowedCharacters: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    private func sanitizeHeaderValue(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw urlError
        } catch {
            throw TwitchAuthError.networkError(error.localizedDescription)
        }
    }

    private func formEncode(_ pairs: [(String, String)]) -> Data? {
        let joined = pairs.map { key, val in
            let ek = key.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? key
            let ev = val.addingPercentEncoding(withAllowedCharacters: Self.formAllowedCharacters) ?? val
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        return joined.data(using: .utf8)
    }

    private func extractErrorMessage(from data: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let msg = obj["message"] as? String, !msg.isEmpty { return String(msg.prefix(256)) }
            if let err = obj["error"] as? String, !err.isEmpty { return String(err.prefix(256)) }
        }
        let raw = String(data: data.prefix(512), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown error"
        return String(raw.prefix(256))
    }
}
