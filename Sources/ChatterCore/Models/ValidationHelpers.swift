import Foundation

/// Centralized Twitch identifier normalization & validation helpers to prevent
/// IRC command injection, URL path/query injection, and inconsistent channel keys.
public enum TwitchChannel {
    /// Normalizes a Twitch channel or special `/mentions` identifier (trims whitespace,
    /// strips leading `#` characters, lowercases).
    public static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasPrefix("#") {
            s.removeFirst()
        }
        return s
    }

    /// Returns a validated Twitch login (`[a-z0-9_]`, 1...50 chars) or `nil` if invalid.
    public static func validLogin(_ raw: String) -> String? {
        let s = normalize(raw)
        guard !s.isEmpty, s.count <= 50, isASCIIIdentifier(s) else { return nil }
        return s
    }

    /// Normalizes a user-entered channel token (allowing `/mentions` or a valid Twitch login).
    public static func validChannelOrMentions(_ raw: String) -> String? {
        let s = normalize(raw)
        if s == "/mentions" || s == "mentions" {
            return "/mentions"
        }
        return validLogin(s)
    }

    /// Parses comma- or whitespace-separated channel names into deduplicated normalized entries.
    public static func parseChannelList(_ raw: String, allowMentions: Bool = true) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for token in raw.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            let candidate = allowMentions
                ? validChannelOrMentions(String(token))
                : validLogin(String(token))
            if let ch = candidate, seen.insert(ch).inserted {
                result.append(ch)
            }
        }
        return result
    }

    /// Sanitizes a Twitch username for slash commands or profile lookups (strips leading `@`, `[a-z0-9_]`).
    public static func sanitizeUsername(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasPrefix("@") {
            s.removeFirst()
        }
        return String(s.unicodeScalars.filter { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || // a-z
            (scalar.value >= 48 && scalar.value <= 57)  || // 0-9
            scalar.value == 95                             // _
        })
    }

    /// Validates a Twitch numeric room/user ID.
    public static func isValidRoomID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.count <= 32 && raw.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// Validates a Twitch/third-party emote ID safe for CDN URL path interpolation.
    public static func isValidEmoteID(_ raw: String) -> Bool {
        !raw.isEmpty && raw.count <= 128 && raw.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)  || // 0-9
            (scalar.value >= 65 && scalar.value <= 90)  || // A-Z
            (scalar.value >= 97 && scalar.value <= 122) || // a-z
            scalar.value == 95 || scalar.value == 45       // _ -
        }
    }

    /// Validates a single IRCv3 tag value (e.g., `reply-parent-msg-id`) has no control/delimiter chars.
    public static func isValidIRCTagValue(_ raw: String) -> Bool {
        !raw.isEmpty && raw.count <= 128 && raw.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value < 0x7F && scalar != ";"
        }
    }

    private static func isASCIIIdentifier(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 97 && scalar.value <= 122) || // a-z
            (scalar.value >= 48 && scalar.value <= 57)  || // 0-9
            scalar.value == 95                             // _
        }
    }
}

/// URL validation & safe construction helpers.
public enum SafeURL {
    private static let strictPathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    /// True iff URL uses `http` or `https` and has a non-empty host.
    public static func isHTTPOrHTTPS(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    /// True iff URL uses `https` and has a non-empty host.
    public static func isHTTPS(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    /// Parses an `https://` URL (supporting protocol-relative `//host/...` CDN strings).
    public static func httpsURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasPrefix("//") ? "https:\(trimmed)" : trimmed
        guard let url = URL(string: normalized), isHTTPS(url) else { return nil }
        return url
    }

    /// True iff URL is an HTTPS Twitch domain without userinfo (used for OAuth `verification_uri`).
    public static func isTwitchAuthURL(_ url: URL) -> Bool {
        guard isHTTPS(url),
              url.user == nil,
              url.password == nil,
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "twitch.tv" || host.hasSuffix(".twitch.tv")
    }

    /// Safely encodes a single URL path segment (disallowing `/`, `?`, `#`, `;`, `..`).
    public static func encodePathSegment(_ segment: String) -> String? {
        let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
        return trimmed.addingPercentEncoding(withAllowedCharacters: strictPathSegmentAllowed)
    }

    /// Safely constructs `https://twitch.tv/<login>` for a username or channel.
    public static func twitchProfileURL(for rawName: String) -> URL? {
        let clean = TwitchChannel.sanitizeUsername(TwitchChannel.normalize(rawName))
        guard !clean.isEmpty, let encoded = encodePathSegment(clean) else { return nil }
        return URL(string: "https://twitch.tv/\(encoded)")
    }
}

/// Shared compact viewer/follower count formatter (`1.2K`, `3.4M`, avoiding `1000.0K`).
public enum ViewerCountFormatter {
    public static func format(_ count: Int) -> String {
        if count >= 999_950 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

/// Fast, allocation-light ISO-8601 timestamp parser (thread-safe value types).
public enum ISO8601DateParser {
    private static let withFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let standard = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func parse(_ string: String) -> Date? {
        if let date = try? withFractional.parse(string) {
            return date
        }
        return try? standard.parse(string)
    }
}

/// Shared Application Support directory helper without force-unwraps.
public enum AppSupportPaths {
    public static func chatterDirectory() -> URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base.appendingPathComponent("ChatFrame", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func ensureParentDirectory(for fileURL: URL) {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
