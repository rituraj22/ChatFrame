import Foundation

/// High-precision, deterministic multi-token + alias + acronym matcher for the Command Palette (⌘K).
///
/// Design rules:
/// - Never matches scattered character subsequences across unrelated words (eliminates noise like
///   "sand" matching "Stop Background Logging" or "dark" matching "Saved Bookmarks").
/// - Never matches arbitrary mid-word substrings inside prose subtitles.
/// - 1-character queries only match prefixes of title, title words, or primary keywords.
/// - 2-character queries match prefixes of title, title words, primary keywords, or keyword words.
/// - 3+ character queries additionally match substrings inside primary keywords (e.g. partial
///   Twitch channel logins like "drel" -> "caedrel") and exact word-initial acronyms (e.g. "aot" ->
///   "Always on Top").
/// - Multi-word queries require EVERY token to match (strict AND).
public enum CommandPaletteMatcher {
    /// Returns a positive relevance score if `query` matches the item, or `nil` to filter it out.
    /// Higher scores rank first.
    public static func score(
        query: String,
        title: String,
        subtitle: String = "",
        primaryKeywords: [String] = [],
        keywords: [String] = [],
        allowPrimarySubstring: Bool = false
    ) -> Int? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return 0 }

        let titleLower = title.lowercased()
        let primaryLower = primaryKeywords.map { $0.lowercased() }
        let keywordsLower = keywords.map { $0.lowercased() }

        let titleWords = splitWords(titleLower)
        let primaryWords = primaryLower.flatMap(splitWords)
        let keywordWords = keywordsLower.flatMap(splitWords)

        let tokens = q.split(whereSeparator: \.isWhitespace).map(String.init)
        if tokens.count >= 2 {
            // Exact phrase match against full title or primary/secondary keyword phrase first
            if titleLower == q || primaryLower.contains(q) {
                return 200
            }
            if keywordsLower.contains(q) {
                return 140
            }
            if titleLower.hasPrefix(q) {
                return 165
            }

            // Strict AND across every token
            var total = 0
            for token in tokens {
                guard let tokenScore = scoreSingleToken(
                    token,
                    titleLower: titleLower,
                    titleWords: titleWords,
                    primaryLower: primaryLower,
                    primaryWords: primaryWords,
                    keywordsLower: keywordsLower,
                    keywordWords: keywordWords,
                    allowPrimarySubstring: allowPrimarySubstring
                ) else {
                    return nil
                }
                total += tokenScore
            }
            return 60 + min(110, total / tokens.count)
        }

        // Single-token query
        return scoreSingleQuery(
            q,
            titleLower: titleLower,
            titleWords: titleWords,
            primaryLower: primaryLower,
            primaryWords: primaryWords,
            keywordsLower: keywordsLower,
            keywordWords: keywordWords,
            allowPrimarySubstring: allowPrimarySubstring
        )
    }

    private static func scoreSingleQuery(
        _ q: String,
        titleLower: String,
        titleWords: [String],
        primaryLower: [String],
        primaryWords: [String],
        keywordsLower: [String],
        keywordWords: [String],
        allowPrimarySubstring: Bool
    ) -> Int? {
        // 1. Exact full match against title or primary keyword (e.g. "sand" -> Theme: Sand)
        if titleLower == q || primaryLower.contains(q) {
            return 200
        }

        // 2. Prefix match on primary keyword (e.g. "san" -> Theme: Sand, "caed" -> caedrel)
        if primaryLower.contains(where: { $0.hasPrefix(q) }) || primaryWords.contains(where: { $0.hasPrefix(q) }) {
            return 170
        }

        // 3. Prefix match on full title
        if titleLower.hasPrefix(q) {
            return 155
        }

        // 4. Exact match on a word in title (e.g. "sand" in "Theme: Sand")
        if titleWords.contains(q) {
            return 145
        }

        // 5. Word-prefix match in title (e.g. "grap" -> "Theme: Graphite", "book" -> "Saved Bookmarks")
        if titleWords.contains(where: { $0.hasPrefix(q) }) {
            return 125
        }

        // For 1-character queries, stop here so typing a single letter aggressively filters the list
        // instead of matching almost every command via secondary keywords.
        guard q.count >= 2 else { return nil }

        // 6. Exact match on secondary keyword or keyword word (e.g. "sepia" -> Sand, "zebra" -> Striping)
        if keywordsLower.contains(q) {
            return 120
        }
        if keywordWords.contains(q) {
            return 110
        }

        // 7. Word-prefix match in secondary keywords (e.g. "stri" -> striping, "tim" -> timestamps)
        if keywordWords.contains(where: { $0.hasPrefix(q) }) {
            return 95
        }

        // 8. For 3+ char queries, allow substring match inside primaryKeywords when opted-in
        //    (e.g. Twitch channel logins like "drel" -> "caedrel") and exact word-initial acronyms
        //    (e.g. "aot" -> "Always on Top").
        if q.count >= 3 {
            if allowPrimarySubstring, primaryLower.contains(where: { $0.contains(q) }) {
                return 80
            }
            if matchesWordInitialAcronym(q, words: titleWords) {
                return 70
            }
        }

        return nil
    }

    private static func scoreSingleToken(
        _ token: String,
        titleLower: String,
        titleWords: [String],
        primaryLower: [String],
        primaryWords: [String],
        keywordsLower: [String],
        keywordWords: [String],
        allowPrimarySubstring: Bool
    ) -> Int? {
        if primaryLower.contains(token) || primaryWords.contains(token) { return 105 }
        if titleWords.contains(token) { return 95 }
        if primaryLower.contains(where: { $0.hasPrefix(token) }) || primaryWords.contains(where: { $0.hasPrefix(token) }) { return 85 }
        if titleWords.contains(where: { $0.hasPrefix(token) }) { return 78 }
        if keywordsLower.contains(token) || keywordWords.contains(token) { return 72 }
        if token.count >= 2 && keywordWords.contains(where: { $0.hasPrefix(token) }) { return 60 }
        if allowPrimarySubstring && token.count >= 3 && primaryLower.contains(where: { $0.contains(token) }) { return 50 }
        return nil
    }

    private static func splitWords(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// True when `query` matches consecutive word initials inside `words` (e.g. "aot" in ["float", "window", "always", "on", "top"]).
    private static func matchesWordInitialAcronym(_ query: String, words: [String]) -> Bool {
        let chars = Array(query)
        guard chars.count >= 2, words.count >= chars.count else { return false }
        let initials = words.compactMap { $0.first }
        guard initials.count >= chars.count else { return false }
        for start in 0...(initials.count - chars.count) {
            var matched = true
            for offset in 0..<chars.count {
                if initials[start + offset] != chars[offset] {
                    matched = false
                    break
                }
            }
            if matched { return true }
        }
        return false
    }
}
