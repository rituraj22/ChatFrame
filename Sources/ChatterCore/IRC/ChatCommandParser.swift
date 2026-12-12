import Foundation

public enum ChatCommandAction: Equatable, Sendable {
    case sendText(String)
    case clearLocalChat
    case joinChannel(String)
    case openUserCard(String)
    case localInfo(String)
}

/// Parses slash commands entered in the chat composer, including Chatterino's duplicate-message bypass.
public struct ChatCommandParser: Sendable {
    /// Invisible Unicode tag character used by Chatterino to bypass Twitch's 30s identical-message filter.
    public static let duplicateBypassSuffix = " \u{E0000}"

    public static func parse(
        input: String,
        lastSentMessage: String?,
        allowDuplicateBypass: Bool
    ) -> ChatCommandAction {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .localInfo("") }

        if trimmed.hasPrefix("/") {
            let parts = trimmed.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            let cmd = parts.first.map { String($0).lowercased() } ?? ""

            switch cmd {
            case "/clearlocal", "/cls":
                return .clearLocalChat
            case "/join", "/j":
                if parts.count >= 2, let ch = TwitchChannel.validLogin(String(parts[1])) {
                    return .joinChannel(ch)
                }
                return .localInfo("Usage: /join <channel>")
            case "/user", "/u", "/whois":
                if parts.count >= 2 {
                    let user = TwitchChannel.sanitizeUsername(String(parts[1]))
                    if !user.isEmpty { return .openUserCard(user) }
                }
                return .localInfo("Usage: /user <username>")
            case "/help":
                return .localInfo("Commands: /join <channel>, /user <username>, /me <message>, /clearlocal")
            case "/me":
                // Twitch IRC still supports /me via PRIVMSG
                return .sendText(applyDuplicateBypass(trimmed, lastSent: lastSentMessage, enabled: allowDuplicateBypass))
            default:
                // Forward other slash text directly
                return .sendText(trimmed)
            }
        }

        let finalText = applyDuplicateBypass(trimmed, lastSent: lastSentMessage, enabled: allowDuplicateBypass)
        return .sendText(finalText)
    }

    public static func applyDuplicateBypass(_ text: String, lastSent: String?, enabled: Bool) -> String {
        guard enabled, let lastSent else { return text }
        let normalizedNew = text.replacingOccurrences(of: duplicateBypassSuffix, with: "")
        let normalizedLast = lastSent.replacingOccurrences(of: duplicateBypassSuffix, with: "")
        if normalizedNew == normalizedLast {
            if lastSent.hasSuffix(duplicateBypassSuffix) {
                return normalizedNew
            } else if normalizedNew.count + duplicateBypassSuffix.count <= 500 {
                return normalizedNew + duplicateBypassSuffix
            }
        }
        return text
    }
}
