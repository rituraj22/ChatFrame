import Foundation

/// High-speed tokenizer that converts raw Twitch IRC messages into structured `ChatMessage` values
/// with resolved Twitch/7TV/BTTV/FFZ emotes, 7TV zero-width overlays, links, mentions, badges, replies, and highlights.
public struct MessageParser: Sendable {
    public struct Context: Sendable {
        public let selfUsername: String?
        public let highlightRules: [HighlightRule]
        public let ignoredUsers: Set<String>
        public let blockedWords: [String]
        public let emotes: ChannelEmoteSnapshot

        public init(
            selfUsername: String? = nil,
            highlightRules: [HighlightRule] = [],
            ignoredUsers: Set<String> = [],
            blockedWords: [String] = [],
            emotes: ChannelEmoteSnapshot = ChannelEmoteSnapshot()
        ) {
            self.selfUsername = selfUsername?.lowercased()
            self.highlightRules = highlightRules
            self.ignoredUsers = ignoredUsers
            self.blockedWords = blockedWords
            self.emotes = emotes
        }
    }

    public static func parsePRIVMSG(_ irc: IRCMessage, context: Context) -> ChatMessage? {
        guard let channel = irc.channel, var text = irc.trailingText else { return nil }

        let username = (irc.nick ?? irc.tags["display-name"] ?? "unknown").lowercased()
        if context.ignoredUsers.contains(username) {
            return nil
        }

        // Check blocked words
        if !context.blockedWords.isEmpty {
            for blocked in context.blockedWords where !blocked.isEmpty {
                if text.range(of: blocked, options: .caseInsensitive) != nil {
                    return nil
                }
            }
        }

        var flags: MessageFlags = []

        // Detect /me CTCP ACTION (\u{01}ACTION ...\u{01})
        if text.hasPrefix("\u{01}ACTION ") && text.hasSuffix("\u{01}") {
            flags.insert(.action)
            text = String(text.dropFirst(8).dropLast(1))
        }

        let displayName = nonEmpty(irc.tags["display-name"]) ?? username
        let userID = irc.tags["user-id"] ?? ""
        let msgID = nonEmpty(irc.tags["id"]) ?? UUID().uuidString

        let timestamp: Date
        if let tmiStr = irc.tags["tmi-sent-ts"], let ms = Double(tmiStr) {
            timestamp = Date(timeIntervalSince1970: ms / 1000.0)
        } else {
            timestamp = Date()
        }

        let userColor: RGBColor
        if let colorHex = nonEmpty(irc.tags["color"]) {
            userColor = RGBColor(hex: colorHex)
        } else {
            userColor = RGBColor.defaultTwitchColor(for: username)
        }

        let badges = parseBadges(irc.tags["badges"])
        for badge in badges {
            switch badge.setID {
            case "broadcaster": flags.insert(.broadcaster)
            case "moderator": flags.insert(.moderator)
            case "vip": flags.insert(.vip)
            case "subscriber", "founder": flags.insert(.subscriber)
            default: break
            }
        }

        if irc.tags["mod"] == "1" { flags.insert(.moderator) }
        if irc.tags["subscriber"] == "1" { flags.insert(.subscriber) }
        if irc.tags["first-msg"] == "1" { flags.insert(.firstMessage) }
        if irc.tags["msg-id"] == "highlighted-message" { flags.insert(.highlighted) }

        let bits = Int(irc.tags["bits"] ?? "0") ?? 0

        let reply: ReplyInfo?
        if let parentID = nonEmpty(irc.tags["reply-parent-msg-id"]) {
            reply = ReplyInfo(
                parentMessageID: parentID,
                parentUserLogin: irc.tags["reply-parent-user-login"] ?? "",
                parentDisplayName: nonEmpty(irc.tags["reply-parent-display-name"]) ?? (irc.tags["reply-parent-user-login"] ?? "user"),
                parentMessageBody: irc.tags["reply-parent-msg-body"] ?? ""
            )
        } else {
            reply = nil
        }

        let twitchEmoteRanges = parseTwitchEmoteTag(irc.tags["emotes"])
        let segments = tokenize(text: text, twitchEmoteRanges: twitchEmoteRanges, emotes: context.emotes)

        // Check self mention & custom highlight rules
        var highlightColor: RGBColor?
        if let selfUser = context.selfUsername, !selfUser.isEmpty, username != selfUser {
            if matchesWordBoundary(selfUser, in: text) {
                flags.insert(.mention)
                flags.insert(.highlightSound)
            }
        }
        for rule in context.highlightRules where rule.matches(username: username, text: text) {
            if rule.showInMentions {
                flags.insert(.mention)
            } else {
                flags.insert(.highlighted)
            }
            if rule.playSound {
                flags.insert(.highlightSound)
            }
            if highlightColor == nil {
                highlightColor = rule.color
            }
        }

        return ChatMessage(
            id: msgID,
            channel: channel,
            timestamp: timestamp,
            userID: userID,
            username: username,
            displayName: displayName,
            userColor: userColor,
            badges: badges,
            rawText: text,
            segments: segments,
            flags: flags,
            reply: reply,
            highlightColor: highlightColor,
            bits: bits
        )
    }

    public static func parseUSERNOTICE(_ irc: IRCMessage, context: Context) -> ChatMessage? {
        guard let channel = irc.channel else { return nil }
        let msgID = nonEmpty(irc.tags["id"]) ?? UUID().uuidString
        let noticeKind = irc.tags["msg-id"] ?? ""
        let systemMsg = nonEmpty(irc.tags["system-msg"])
        let trailing = irc.trailingText ?? ""
        let username = (irc.tags["login"] ?? irc.nick ?? "").lowercased()
        if !username.isEmpty && context.ignoredUsers.contains(username) {
            return nil
        }
        if !trailing.isEmpty && !context.blockedWords.isEmpty {
            for blocked in context.blockedWords where !blocked.isEmpty {
                if trailing.range(of: blocked, options: .caseInsensitive) != nil {
                    return nil
                }
            }
        }
        let displayName = nonEmpty(irc.tags["display-name"]) ?? username

        let timestamp: Date
        if let tmiStr = irc.tags["tmi-sent-ts"], let ms = Double(tmiStr) {
            timestamp = Date(timeIntervalSince1970: ms / 1000.0)
        } else {
            timestamp = Date()
        }

        var flags: MessageFlags = []
        switch noticeKind {
        case "sub", "resub", "subgift", "submysterygift", "giftpaidupgrade", "rewardgift", "anongiftpaidupgrade", "primepaidupgrade":
            flags.insert(.subscription)
        case "announcement":
            flags.insert(.announcement)
        case "raid":
            flags.insert(.raid)
        default:
            flags.insert(.system)
        }

        let badges = parseBadges(irc.tags["badges"])
        let userColor = nonEmpty(irc.tags["color"]).map { RGBColor(hex: $0) }
            ?? RGBColor.defaultTwitchColor(for: username.isEmpty ? channel : username)

        let twitchEmoteRanges = parseTwitchEmoteTag(irc.tags["emotes"])
        let segments = trailing.isEmpty
            ? []
            : tokenize(text: trailing, twitchEmoteRanges: twitchEmoteRanges, emotes: context.emotes)

        var highlightColor: RGBColor?
        if !trailing.isEmpty {
            if let selfUser = context.selfUsername, !selfUser.isEmpty, username != selfUser,
               matchesWordBoundary(selfUser, in: trailing) {
                flags.insert(.mention)
                flags.insert(.highlightSound)
            }
            for rule in context.highlightRules where rule.matches(username: username, text: trailing) {
                if rule.showInMentions { flags.insert(.mention) }
                if rule.playSound { flags.insert(.highlightSound) }
                if highlightColor == nil { highlightColor = rule.color }
            }
        }

        return ChatMessage(
            id: msgID,
            channel: channel,
            timestamp: timestamp,
            userID: irc.tags["user-id"] ?? "",
            username: username,
            displayName: displayName,
            userColor: userColor,
            badges: badges,
            rawText: trailing.isEmpty ? (systemMsg ?? "") : trailing,
            segments: segments,
            flags: flags,
            systemBanner: systemMsg,
            highlightColor: highlightColor
        )
    }

    // MARK: - Fast Tokenizer

    public struct TwitchEmoteOccurrence: Sendable {
        public let emoteID: String
        public let start: Int // Unicode scalar / character index in IRC message
        public let end: Int   // inclusive
    }

    /// Parses Twitch `emotes` tag: `25:0-4,12-16/1902:6-10`
    public static func parseTwitchEmoteTag(_ raw: String?) -> [TwitchEmoteOccurrence] {
        guard let raw, !raw.isEmpty else { return [] }
        var occurrences: [TwitchEmoteOccurrence] = []

        for group in raw.split(separator: "/") {
            guard let colon = group.firstIndex(of: ":") else { continue }
            let emoteID = String(group[..<colon])
            let rangesPart = group[group.index(after: colon)...]
            for rangeToken in rangesPart.split(separator: ",") {
                guard let dash = rangeToken.firstIndex(of: "-") else { continue }
                if let start = Int(rangeToken[..<dash]),
                   let end = Int(rangeToken[rangeToken.index(after: dash)...]),
                   start <= end {
                    occurrences.append(TwitchEmoteOccurrence(emoteID: emoteID, start: start, end: end))
                }
            }
        }
        occurrences.sort { $0.start < $1.start }
        return occurrences
    }

    public static func parseBadges(_ raw: String?) -> [BadgeReference] {
        guard let raw, !raw.isEmpty else { return [] }
        var badges: [BadgeReference] = []
        for item in raw.split(separator: ",") {
            if let slash = item.firstIndex(of: "/") {
                let setID = String(item[..<slash])
                let version = String(item[item.index(after: slash)...])
                badges.append(BadgeReference(setID: setID, version: version))
            }
        }
        return badges
    }

    /// Tokenizes a chat body into Text, Emote (with zero-width overlays), Mention, and Link segments.
    public static func tokenize(
        text: String,
        twitchEmoteRanges: [TwitchEmoteOccurrence] = [],
        emotes: ChannelEmoteSnapshot = ChannelEmoteSnapshot()
    ) -> [MessageSegment] {
        guard !text.isEmpty else { return [] }

        // Build a fast lookup map from start scalar offset -> TwitchEmoteOccurrence
        let scalars = Array(text.unicodeScalars)
        var result: [MessageSegment] = []
        result.reserveCapacity(8)

        var textBuffer = ""
        var pos = 0
        var twitchIdx = 0

        func flushTextBuffer() {
            if !textBuffer.isEmpty {
                result.append(.text(textBuffer))
                textBuffer.removeAll(keepingCapacity: true)
            }
        }

        func appendEmote(_ emote: Emote) {
            if emote.isZeroWidth {
                // Attach onto the immediately preceding emote (ignoring a single separating space)
                if textBuffer.trimmingCharacters(in: .whitespaces).isEmpty,
                   let lastIdx = result.indices.last,
                   case .emote(let base, var overlays) = result[lastIdx] {
                    textBuffer.removeAll(keepingCapacity: true)
                    overlays.append(emote)
                    result[lastIdx] = .emote(base, overlays: overlays)
                    return
                }
            }
            flushTextBuffer()
            result.append(.emote(emote, overlays: []))
        }

        while pos < scalars.count {
            // Advance twitchIdx past stale occurrences
            while twitchIdx < twitchEmoteRanges.count && twitchEmoteRanges[twitchIdx].start < pos {
                twitchIdx += 1
            }

            // 1. Check if a Twitch native emote starts at this exact offset
            if twitchIdx < twitchEmoteRanges.count && twitchEmoteRanges[twitchIdx].start == pos {
                let occ = twitchEmoteRanges[twitchIdx]
                let endPos = min(occ.end, scalars.count - 1)
                if endPos >= pos {
                    let code = String(String.UnicodeScalarView(scalars[pos...endPos]))
                    if let emote = EmoteManager.twitchEmote(id: occ.emoteID, code: code) {
                        appendEmote(emote)
                    } else {
                        textBuffer.append(code)
                    }
                    pos = endPos + 1
                    twitchIdx += 1
                    continue
                }
            }

            // 2. Preserve whitespace directly into textBuffer
            if scalars[pos].properties.isWhitespace {
                textBuffer.unicodeScalars.append(scalars[pos])
                pos += 1
                continue
            }

            // 3. Scan next non-whitespace word (stopping before any upcoming Twitch emote start)
            let wordStart = pos
            let nextTwitchStart = twitchIdx < twitchEmoteRanges.count ? twitchEmoteRanges[twitchIdx].start : scalars.count
            while pos < scalars.count && pos < nextTwitchStart && !scalars[pos].properties.isWhitespace {
                pos += 1
            }
            let word = String(String.UnicodeScalarView(scalars[wordStart..<pos]))

            // 4. Third-party emote check (7TV / BTTV / FFZ)
            if let emote = emotes.lookup(word) {
                appendEmote(emote)
                continue
            }

            // 5. Link detection
            if let (linkURL, displayWord, trailingPunct) = detectURL(in: word) {
                flushTextBuffer()
                result.append(.link(url: linkURL, display: displayWord))
                if !trailingPunct.isEmpty {
                    textBuffer.append(trailingPunct)
                }
                continue
            }

            // 6. @mention detection
            if word.hasPrefix("@") && word.count >= 2 {
                let trimmedMention = word.trimmingCharacters(in: Self.mentionTrimChars)
                if trimmedMention.count >= 2 {
                    flushTextBuffer()
                    result.append(.mention(trimmedMention))
                    let remainder = String(word.dropFirst(trimmedMention.count))
                    if !remainder.isEmpty {
                        textBuffer.append(remainder)
                    }
                    continue
                }
            }

            // 7. Plain text
            textBuffer.append(word)
        }

        flushTextBuffer()
        return result
    }

    private static let mentionTrimChars = CharacterSet(charactersIn: ",.!?:;")
    private static let urlTrailingPunct = CharacterSet(charactersIn: ".,!?;:\"'")

    private static func detectURL(in word: String) -> (url: URL, display: String, trailing: String)? {
        guard word.count >= 8 else { return nil }
        // Fast ASCII prefix check without allocating a lowercased copy on every word
        let isHTTPS = word.prefix(8).caseInsensitiveCompare("https://") == .orderedSame
        let isHTTP = !isHTTPS && word.prefix(7).caseInsensitiveCompare("http://") == .orderedSame
        let isWWW = !isHTTPS && !isHTTP && word.prefix(4).caseInsensitiveCompare("www.") == .orderedSame
        guard isHTTPS || isHTTP || isWWW else { return nil }

        // Trim trailing sentence punctuation while preserving balanced parentheses (e.g. Wikipedia URLs)
        var cleaned = word
        while let last = cleaned.last {
            if let scalar = last.unicodeScalars.first, cleaned.unicodeScalars.count > 1, Self.urlTrailingPunct.contains(scalar) {
                cleaned.removeLast()
            } else if last == ")" {
                let openCount = cleaned.filter { $0 == "(" }.count
                let closeCount = cleaned.filter { $0 == ")" }.count
                if closeCount > openCount {
                    cleaned.removeLast()
                } else {
                    break
                }
            } else {
                break
            }
        }
        guard !cleaned.isEmpty else { return nil }
        let trailing = String(word.dropFirst(cleaned.count))

        let candidateString = isWWW ? "https://\(cleaned)" : cleaned
        guard let url = URL(string: candidateString),
              SafeURL.isHTTPOrHTTPS(url),
              url.user == nil, url.password == nil,
              let host = url.host,
              host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else {
            return nil
        }
        return (url, cleaned, trailing)
    }

    private static func isUsernameWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || ch == "_"
    }

    private static func matchesWordBoundary(_ word: String, in text: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: word, options: .caseInsensitive, range: searchRange) {
            let beforeOK = range.lowerBound == text.startIndex || !isUsernameWordChar(text[text.index(before: range.lowerBound)])
            let afterOK = range.upperBound == text.endIndex || !isUsernameWordChar(text[range.upperBound])
            if beforeOK && afterOK {
                return true
            }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }

    @inline(__always)
    private static func nonEmpty(_ str: String?) -> String? {
        guard let str, !str.isEmpty else { return nil }
        return str
    }
}
