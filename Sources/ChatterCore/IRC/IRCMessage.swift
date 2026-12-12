import Foundation

/// High-performance IRCv3 message parser.
/// Handles Twitch IRCv3 tags (`@key=val;key2=val2`), tag unescaping (`\s`, `\:`, `\\`, `\r`, `\n`),
/// prefix (`:nick!user@host`), command, and trailing parameters.
public struct IRCMessage: Hashable, Sendable {
    public let tags: [String: String]
    public let prefix: String?
    public let command: String
    public let params: [String]

    public init(tags: [String: String] = [:], prefix: String? = nil, command: String, params: [String] = []) {
        self.tags = tags
        self.prefix = prefix
        self.command = command
        self.params = params
    }

    /// Extracts nick from prefix like `username!username@username.tmi.twitch.tv`.
    public var nick: String? {
        guard let prefix, !prefix.isEmpty else { return nil }
        if let bang = prefix.firstIndex(of: "!") {
            let n = prefix[..<bang]
            return n.isEmpty ? nil : String(n)
        }
        return prefix.contains(".") ? nil : prefix
    }

    /// Channel name without leading `#` (for PRIVMSG, USERNOTICE, ROOMSTATE, CLEARCHAT, CLEARMSG, etc.).
    public var channel: String? {
        guard let first = params.first, first.hasPrefix("#") else { return nil }
        let name = String(first.dropFirst()).lowercased()
        return name.isEmpty ? nil : name
    }

    /// Trailing text payload (second or final parameter for channel messages).
    public var trailingText: String? {
        params.count >= 2 ? params.last : nil
    }

    /// Parses a single IRC line (without `\r\n`). Returns nil for empty/malformed lines.
    public static func parse(_ rawLine: String) -> IRCMessage? {
        let utf8 = rawLine.utf8
        var trimStart = utf8.startIndex
        var trimEnd = utf8.endIndex
        while trimStart < trimEnd && (utf8[trimStart] == 0x0D || utf8[trimStart] == 0x0A) {
            utf8.formIndex(after: &trimStart)
        }
        while trimEnd > trimStart {
            let prev = utf8.index(before: trimEnd)
            if utf8[prev] == 0x0D || utf8[prev] == 0x0A {
                trimEnd = prev
            } else {
                break
            }
        }
        let slice = rawLine[trimStart..<trimEnd]
        guard !slice.isEmpty else { return nil }

        var idx = slice.startIndex
        let end = slice.endIndex
        var tags: [String: String] = [:]
        var prefix: String?

        // 1. Optional IRCv3 tags starting with '@'
        if idx < end && slice[idx] == "@" {
            idx = slice.index(after: idx)
            let tagEnd = slice[idx..<end].firstIndex(of: " ") ?? end
            let tagSlice = slice[idx..<tagEnd]
            if !tagSlice.isEmpty {
                tags.reserveCapacity(16)
                var partStart = tagSlice.startIndex
                while partStart < tagSlice.endIndex {
                    let nextSemi = tagSlice[partStart..<tagSlice.endIndex].firstIndex(of: ";") ?? tagSlice.endIndex
                    let kv = tagSlice[partStart..<nextSemi]
                    if let eq = kv.firstIndex(of: "=") {
                        let keySlice = kv[..<eq]
                        if !keySlice.isEmpty {
                            let vRaw = kv[kv.index(after: eq)..<kv.endIndex]
                            tags[String(keySlice)] = unescapeTagValue(vRaw)
                        }
                    } else if !kv.isEmpty {
                        tags[String(kv)] = ""
                    }
                    partStart = nextSemi < tagSlice.endIndex ? tagSlice.index(after: nextSemi) : tagSlice.endIndex
                }
            }
            idx = tagEnd
            skipSpaces(in: slice, idx: &idx, end: end)
        }

        // 2. Optional prefix starting with ':'
        if idx < end && slice[idx] == ":" {
            idx = slice.index(after: idx)
            let prefixEnd = slice[idx..<end].firstIndex(of: " ") ?? end
            if idx < prefixEnd {
                prefix = String(slice[idx..<prefixEnd])
            }
            idx = prefixEnd
            skipSpaces(in: slice, idx: &idx, end: end)
        }

        // 3. Command
        guard idx < end else { return nil }
        let cmdEnd = slice[idx..<end].firstIndex(of: " ") ?? end
        let command = String(slice[idx..<cmdEnd]).uppercased()
        idx = cmdEnd
        skipSpaces(in: slice, idx: &idx, end: end)

        // 4. Parameters
        var params: [String] = []
        while idx < end {
            if slice[idx] == ":" {
                idx = slice.index(after: idx)
                params.append(String(slice[idx..<end]))
                break
            } else {
                let paramEnd = slice[idx..<end].firstIndex(of: " ") ?? end
                params.append(String(slice[idx..<paramEnd]))
                idx = paramEnd
                skipSpaces(in: slice, idx: &idx, end: end)
            }
        }

        return IRCMessage(tags: tags, prefix: prefix, command: command, params: params)
    }

    /// Parses a multi-line WebSocket payload (Twitch batches multiple IRC lines in one frame separated strictly by `\r\n` or `\n`).
    /// Scans raw UTF-8 bytes so `\r\n` is split cleanly while Unicode line/paragraph separators (U+2028/U+2029/U+0085)
    /// are NEVER treated as IRC frame delimiters (preventing IRC frame smuggling).
    public static func parseBatch(_ payload: String) -> [IRCMessage] {
        var result: [IRCMessage] = []
        let utf8 = payload.utf8
        var lineStart = utf8.startIndex
        let end = utf8.endIndex
        while lineStart < end {
            var lineEnd = lineStart
            while lineEnd < end && utf8[lineEnd] != 0x0A {
                utf8.formIndex(after: &lineEnd)
            }
            var contentEnd = lineEnd
            if contentEnd > lineStart {
                let prev = utf8.index(before: contentEnd)
                if utf8[prev] == 0x0D {
                    contentEnd = prev
                }
            }
            if contentEnd > lineStart,
               let msg = IRCMessage.parse(String(payload[lineStart..<contentEnd])) {
                result.append(msg)
            }
            lineStart = lineEnd < end ? utf8.index(after: lineEnd) : end
        }
        return result
    }

    @inline(__always)
    private static func skipSpaces(in str: Substring, idx: inout Substring.Index, end: Substring.Index) {
        while idx < end && str[idx] == " " {
            idx = str.index(after: idx)
        }
    }

    /// Unescapes IRCv3 message-tags values per spec (`\:` -> `;`, `\s` -> ` `, `\\` -> `\`, `\r` -> CR, `\n` -> LF).
    public static func unescapeTagValue(_ raw: Substring) -> String {
        guard raw.contains("\\") else { return String(raw) }
        var out = ""
        out.reserveCapacity(raw.count)
        var i = raw.startIndex
        while i < raw.endIndex {
            let ch = raw[i]
            if ch == "\\" {
                let next = raw.index(after: i)
                if next < raw.endIndex {
                    switch raw[next] {
                    case ":": out.append(";")
                    case "s": out.append(" ")
                    case "\\": out.append("\\")
                    case "r": out.append("\r")
                    case "n": out.append("\n")
                    default: out.append(raw[next])
                    }
                    i = raw.index(after: next)
                    continue
                } else {
                    // Per IRCv3 message-tags spec, a lone trailing backslash is dropped.
                    break
                }
            }
            out.append(ch)
            i = raw.index(after: i)
        }
        return out
    }
}
