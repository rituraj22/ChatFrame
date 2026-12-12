import Foundation
import os

private enum HighlightRegexCache {
    struct Key: Hashable {
        let pattern: String
        let caseSensitive: Bool
    }

    private static let lock = OSAllocatedUnfairLock(initialState: [Key: NSRegularExpression]())
    private static let maxPatternLength = 256
    private static let maxEntries = 128

    /// Basic static heuristic to reject catastrophic nested-quantifier ReDoS patterns.
    static func isSafePattern(_ pattern: String) -> Bool {
        guard !pattern.isEmpty, pattern.count <= maxPatternLength else { return false }
        // Reject obvious nested quantifiers like `(a+)+`, `(a*)*`, `(a+)*`, `(a{2,})+`
        var groupHasQuantifier: [Bool] = []
        var escaped = false
        var inCharClass = false
        var prevClosedGroupHadQuantifier = false
        for ch in pattern {
            if escaped {
                escaped = false
                prevClosedGroupHadQuantifier = false
                continue
            }
            if ch == "\\" {
                escaped = true
                prevClosedGroupHadQuantifier = false
                continue
            }
            if inCharClass {
                if ch == "]" { inCharClass = false }
                continue
            }
            if ch == "[" {
                inCharClass = true
                prevClosedGroupHadQuantifier = false
                continue
            }
            if ch == "(" {
                groupHasQuantifier.append(false)
                prevClosedGroupHadQuantifier = false
            } else if ch == ")" {
                let hadQ = groupHasQuantifier.popLast() ?? false
                prevClosedGroupHadQuantifier = hadQ
                if hadQ, !groupHasQuantifier.isEmpty {
                    groupHasQuantifier[groupHasQuantifier.count - 1] = true
                }
            } else if ch == "+" || ch == "*" || ch == "{" {
                if prevClosedGroupHadQuantifier {
                    return false
                }
                if !groupHasQuantifier.isEmpty {
                    groupHasQuantifier[groupHasQuantifier.count - 1] = true
                }
                prevClosedGroupHadQuantifier = false
            } else {
                prevClosedGroupHadQuantifier = false
            }
        }
        return true
    }

    static func compiled(pattern: String, caseSensitive: Bool) -> NSRegularExpression? {
        guard isSafePattern(pattern) else { return nil }
        let key = Key(pattern: pattern, caseSensitive: caseSensitive)
        if let existing = lock.withLock({ $0[key] }) {
            return existing
        }
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        lock.withLock { cache in
            if cache.count >= maxEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = regex
        }
        return regex
    }
}

public struct HighlightRule: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var pattern: String
    public var isRegex: Bool
    public var isCaseSensitive: Bool
    public var matchUsernameOnly: Bool
    public var color: RGBColor
    public var playSound: Bool
    public var showInMentions: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        pattern: String,
        isRegex: Bool = false,
        isCaseSensitive: Bool = false,
        matchUsernameOnly: Bool = false,
        color: RGBColor = RGBColor(hex: "#9147FF", alpha: 0.24),
        playSound: Bool = false,
        showInMentions: Bool = true,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.pattern = pattern
        self.isRegex = isRegex
        self.isCaseSensitive = isCaseSensitive
        self.matchUsernameOnly = matchUsernameOnly
        self.color = color
        self.playSound = playSound
        self.showInMentions = showInMentions
        self.isEnabled = isEnabled
    }

    /// Validates a user-entered regex pattern for syntax and ReDoS safety.
    /// Returns `nil` when valid, or an error message suitable for inline display.
    public static func validateRegex(_ pattern: String) -> String? {
        guard !pattern.isEmpty else { return "Pattern cannot be empty." }
        guard pattern.count <= 256 else { return "Regex pattern is too long (max 256 characters)." }
        guard HighlightRegexCache.isSafePattern(pattern) else {
            return "Nested quantifiers (e.g. (a+)+) are blocked to prevent slowdowns."
        }
        do {
            _ = try NSRegularExpression(pattern: pattern, options: [])
            return nil
        } catch {
            return "Invalid regex: \(error.localizedDescription)"
        }
    }

    public func matches(username: String, text: String) -> Bool {
        guard isEnabled, !pattern.isEmpty else { return false }
        let target = matchUsernameOnly ? username : text

        if isRegex {
            guard let regex = HighlightRegexCache.compiled(pattern: pattern, caseSensitive: isCaseSensitive) else {
                return false
            }
            let capped = target.count > 1000 ? String(target.prefix(1000)) : target
            let range = NSRange(capped.startIndex..<capped.endIndex, in: capped)
            return regex.firstMatch(in: capped, options: [], range: range) != nil
        }

        if matchUsernameOnly {
            return isCaseSensitive ? (username == pattern) : (username.caseInsensitiveCompare(pattern) == .orderedSame)
        }

        if isCaseSensitive {
            return target.contains(pattern)
        }
        return target.range(of: pattern, options: .caseInsensitive) != nil
    }
}

/// Fast Chatterino-inspired message filter parser.
/// Supports: `author:name`, `is:mod`, `is:sub`, `is:vip`, `is:broadcaster`, `is:first`, `is:highlight`,
/// `has:link`, `has:emote`, `-word` (negation), and plain keyword search.
public struct MessageFilterQuery: Hashable, Sendable {
    public let tokens: [FilterToken]

    public enum FilterToken: Hashable, Sendable {
        case text(String, negated: Bool)
        case author(String, negated: Bool)
        case flag(MessageFlagFilter, negated: Bool)
        case hasLink(negated: Bool)
        case hasEmote(negated: Bool)
    }

    public enum MessageFlagFilter: String, Hashable, Sendable {
        case mod, sub, vip, broadcaster, first, highlight, mention, system
    }

    public init(_ rawQuery: String) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            self.tokens = []
            return
        }

        var parsed: [FilterToken] = []
        for rawPart in trimmed.split(whereSeparator: { $0.isWhitespace }) {
            var part = String(rawPart)
            var negated = false
            if part.hasPrefix("-") && part.count > 1 {
                negated = true
                part.removeFirst()
            }
            let lower = part.lowercased()
            if let colonIdx = lower.firstIndex(of: ":"),
               lower[..<colonIdx] == "author" || lower[..<colonIdx] == "from" || lower[..<colonIdx] == "user" {
                let value = String(lower[lower.index(after: colonIdx)...])
                if !value.isEmpty {
                    parsed.append(.author(value, negated: negated))
                }
            } else if lower.hasPrefix("is:") {
                let value = String(lower.dropFirst(3))
                if let flag = MessageFlagFilter(rawValue: value) {
                    parsed.append(.flag(flag, negated: negated))
                } else {
                    parsed.append(.text(part, negated: negated))
                }
            } else if lower == "has:link" || lower == "has:links" {
                parsed.append(.hasLink(negated: negated))
            } else if lower == "has:emote" || lower == "has:emotes" {
                parsed.append(.hasEmote(negated: negated))
            } else {
                parsed.append(.text(part, negated: negated))
            }
        }
        self.tokens = parsed
    }

    public var isEmpty: Bool { tokens.isEmpty }

    public func matches(_ message: ChatMessage) -> Bool {
        if tokens.isEmpty { return true }
        for token in tokens {
            let result: Bool
            let negated: Bool
            switch token {
            case .text(let needle, let neg):
                negated = neg
                result = message.rawText.range(of: needle, options: .caseInsensitive) != nil
                    || message.displayName.range(of: needle, options: .caseInsensitive) != nil
            case .author(let name, let neg):
                negated = neg
                result = message.username == name || message.displayName.lowercased() == name
            case .flag(let flag, let neg):
                negated = neg
                switch flag {
                case .mod: result = message.flags.contains(.moderator)
                case .sub: result = message.flags.contains(.subscriber) || message.flags.contains(.subscription)
                case .vip: result = message.flags.contains(.vip)
                case .broadcaster: result = message.flags.contains(.broadcaster)
                case .first: result = message.flags.contains(.firstMessage)
                case .highlight: result = message.flags.contains(.highlighted) || message.flags.contains(.mention)
                case .mention: result = message.flags.contains(.mention)
                case .system: result = message.flags.contains(.system)
                }
            case .hasLink(let neg):
                negated = neg
                result = message.hasLinks
            case .hasEmote(let neg):
                negated = neg
                result = message.segments.contains {
                    if case .emote = $0 { return true }
                    return false
                }
            }
            if negated ? result : !result {
                return false
            }
        }
        return true
    }
}
