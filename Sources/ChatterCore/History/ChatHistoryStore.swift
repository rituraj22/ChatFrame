import Foundation

/// Metadata summary for a single channel's local persisted history archive.
public struct ChannelHistorySummary: Identifiable, Hashable, Sendable {
    public let channel: String
    public let days: [String] // YYYY-MM-DD sorted descending (newest first)
    public let totalBytes: UInt64

    public var id: String { channel }

    public var formattedSize: String {
        let kb = Double(totalBytes) / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB", kb / 1024.0)
        }
        return String(format: "%.0f KB", max(1, kb))
    }
}

public enum HistoryExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jsonl = "ChatFrame Archive (.jsonl)"
    case plainText = "Readable Log (.txt)"
    public var id: String { rawValue }
    public var fileExtension: String {
        switch self {
        case .jsonl: return "jsonl"
        case .plainText: return "txt"
        }
    }
}

/// High-performance asynchronous persistent local chat history store.
/// Uses daily sharded NDJSON files (`~/Library/Application Support/ChatFrame/History/<channel>/YYYY-MM-DD.jsonl`)
/// with coalesced background batch writes so live chat ingestion NEVER touches disk on the main thread.
public actor ChatHistoryStore {
    public static let shared = ChatHistoryStore()

    public nonisolated let rootDirectory: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let dayFormatter: DateFormatter
    private let exportFormatter: DateFormatter

    private static let maxImportFileBytes: UInt64 = 50 * 1024 * 1024 // 50 MB cap

    public enum ImportError: LocalizedError, Sendable {
        case fileTooLarge(maxMB: Int)
        case unreadableFile

        public var errorDescription: String? {
            switch self {
            case .fileTooLarge(let maxMB):
                return "Import file exceeds the \(maxMB) MB safety limit."
            case .unreadableFile:
                return "Could not read file as UTF-8 text or JSON."
            }
        }
    }

    // Coalesced write queue per channel + day
    private var pendingWrites: [String: [ChatMessage]] = [:] // "channel/YYYY-MM-DD" -> [ChatMessage]
    private var flushTask: Task<Void, Never>?

    public init(rootDirectory: URL? = nil) {
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            self.rootDirectory = AppSupportPaths.chatterDirectory().appendingPathComponent("History", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.rootDirectory, withIntermediateDirectories: true)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .millisecondsSince1970
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .millisecondsSince1970
        self.decoder = dec

        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        self.dayFormatter = df

        let ef = DateFormatter()
        ef.dateFormat = "yyyy-MM-dd HH:mm:ss"
        ef.locale = Locale(identifier: "en_US_POSIX")
        self.exportFormatter = ef
    }

    // MARK: - Buffered Asynchronous Persistence

    /// Enqueues messages for persistent disk storage (non-blocking, batched every 1.5s).
    public func enqueuePersist(_ messages: [ChatMessage]) {
        guard !messages.isEmpty else { return }
        for msg in messages {
            // Skip transient system banners & dividers
            if msg.isSystemOnly || ChatHistoryMerger.isHistoryDivider(msg) { continue }
            guard !msg.channel.isEmpty, msg.channel != "/mentions" else { continue }
            let day = dayFormatter.string(from: msg.timestamp)
            let bucketKey = "\(sanitizePathComponent(msg.channel))/\(day)"
            pendingWrites[bucketKey, default: []].append(msg)
        }
        scheduleFlush()
    }

    /// Flushes all pending writes immediately (e.g. on app termination or before export).
    public func flushNow() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingWrites.isEmpty else { return }

        let snapshot = pendingWrites
        pendingWrites.removeAll(keepingCapacity: true)

        for (bucketKey, msgs) in snapshot {
            let parts = bucketKey.split(separator: "/")
            guard parts.count == 2 else { continue }
            let channelDir = rootDirectory.appendingPathComponent(String(parts[0]), isDirectory: true)
            let fileURL = channelDir.appendingPathComponent("\(parts[1]).jsonl")
            appendMessages(msgs, to: fileURL, directory: channelDir)
        }
    }

    /// Merges a batch of historical/imported messages into their corresponding daily `.jsonl` files,
    /// deduplicating and maintaining chronological order on disk!
    public func mergeIntoPersistentArchive(channel: String, messages: [ChatMessage]) -> HistoryMergeStats {
        flushNow()
        let cleanChannel = sanitizePathComponent(channel)
        let channelDir = rootDirectory.appendingPathComponent(cleanChannel, isDirectory: true)
        try? FileManager.default.createDirectory(at: channelDir, withIntermediateDirectories: true)

        // Group incoming messages by calendar day
        var byDay: [String: [ChatMessage]] = [:]
        for msg in messages where !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) {
            let day = dayFormatter.string(from: msg.timestamp)
            byDay[day, default: []].append(msg)
        }

        var totalNew = 0
        var totalDupes = 0
        var totalResult = 0

        for (day, dayIncoming) in byDay {
            let fileURL = channelDir.appendingPathComponent("\(day).jsonl")
            let existing = readJSONLFile(at: fileURL)
            let (merged, stats) = ChatHistoryMerger.merge(existing: existing, incoming: dayIncoming)
            writeJSONLFile(merged, to: fileURL, directory: channelDir)
            totalNew += stats.newlyAddedCount
            totalDupes += stats.duplicatesSkipped
            totalResult += stats.totalResultCount
        }

        return HistoryMergeStats(
            totalResultCount: totalResult,
            newlyAddedCount: totalNew,
            duplicatesSkipped: totalDupes
        )
    }

    // MARK: - Fast Loading & Search

    /// Loads the most recent `limit` persisted messages for a channel (scans newest daily files first).
    public func loadRecentMessages(channel: String, limit: Int = 250) -> [ChatMessage] {
        flushNow()
        let cleanChannel = sanitizePathComponent(channel)
        let files = dailyFiles(for: cleanChannel) // newest day first
        guard !files.isEmpty else { return [] }

        var collected: [ChatMessage] = []
        collected.reserveCapacity(min(limit, 500))
        var uniqueIDs = Set<String>()

        for file in files {
            let dayMsgs = readJSONLFile(at: file)
            if dayMsgs.isEmpty { continue }
            collected.append(contentsOf: dayMsgs)
            for m in dayMsgs where !m.id.isEmpty {
                uniqueIDs.insert(m.id)
            }
            if uniqueIDs.count >= limit {
                break
            }
        }

        // Mark all loaded-from-disk messages as `.historical` and deduplicate cleanly
        let marked = collected.map { msg -> ChatMessage in
            var copy = msg
            copy.flags.insert(.historical)
            return copy
        }
        let (deduped, _) = ChatHistoryMerger.merge(existing: [], incoming: marked, maxCapacity: limit)
        return deduped
    }

    /// Loads saved messages across optional channel, date, user, and search filters.
    public func queryHistory(
        channel: String?, // nil = search merged history across ALL channels!
        day: String? = nil, // nil = all days
        filterQuery: MessageFilterQuery = MessageFilterQuery(""),
        username: String? = nil,
        before: Date? = nil,
        limit: Int = 1000
    ) -> [ChatMessage] {
        flushNow()
        let targetChannels: [String]
        if let channel, !channel.isEmpty {
            targetChannels = [sanitizePathComponent(channel)]
        } else {
            targetChannels = listSavedChannelNames()
        }

        // Strictly validate optional day parameter (`YYYY-MM-DD`) to prevent path traversal.
        if let day, !isValidDayKey(day) {
            return []
        }

        let targetUser = username?.lowercased()
        let perChannelCap = targetChannels.count > 1 ? max(limit / targetChannels.count, min(limit, 250)) : limit
        var results: [ChatMessage] = []
        results.reserveCapacity(min(limit, 512))

        for ch in targetChannels {
            let files: [URL]
            if let day {
                let single = rootDirectory.appendingPathComponent(ch, isDirectory: true).appendingPathComponent("\(day).jsonl")
                files = FileManager.default.fileExists(atPath: single.path) ? [single] : []
            } else {
                files = dailyFiles(for: ch) // newest first
            }

            var channelHits = 0
            for file in files {
                let msgs = readJSONLFile(at: file)
                for msg in msgs.reversed() {
                    if let before, msg.timestamp >= before { continue }
                    if let targetUser, msg.username != targetUser { continue }
                    if !filterQuery.matches(msg) { continue }
                    results.append(msg)
                    channelHits += 1
                    if channelHits >= perChannelCap { break }
                }
                if channelHits >= perChannelCap { break }
            }
        }

        // Deduplicate & sort chronologically ascending, retaining the newest `limit` matches across channels.
        let (merged, _) = ChatHistoryMerger.merge(existing: [], incoming: results, maxCapacity: limit)
        return merged
    }

    /// Lists all channels that have local history stored on disk with day lists and byte sizes.
    public func listChannelSummaries() -> [ChannelHistorySummary] {
        flushNow()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }

        var summaries: [ChannelHistorySummary] = []
        for dir in entries {
            let isDir = (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            let channel = dir.lastPathComponent
            let files = dailyFiles(for: channel, prefetchSize: true)
            guard !files.isEmpty else { continue }

            var totalBytes: UInt64 = 0
            var days: [String] = []
            days.reserveCapacity(files.count)
            for f in files {
                days.append(f.deletingPathExtension().lastPathComponent)
                if let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) {
                    totalBytes += UInt64(max(0, size))
                }
            }
            summaries.append(ChannelHistorySummary(channel: channel, days: days, totalBytes: totalBytes))
        }
        return summaries.sorted { $0.channel < $1.channel }
    }

    /// Prunes daily log files older than `retentionDays` (0 = unlimited).
    public func pruneOldLogs(retentionDays: Int) {
        guard retentionDays > 0 else { return }
        flushNow()
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) ?? Date()
        let cutoffDay = dayFormatter.string(from: cutoff)

        for ch in listSavedChannelNames() {
            let files = dailyFiles(for: ch)
            var remaining = files.count
            for file in files {
                let day = file.deletingPathExtension().lastPathComponent
                if isValidDayKey(day) && day < cutoffDay {
                    try? FileManager.default.removeItem(at: file)
                    remaining -= 1
                }
            }
            if remaining <= 0 {
                let dir = rootDirectory.appendingPathComponent(ch, isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    /// Deletes all saved local history for a channel (or all channels if `channel == nil`).
    public func clearHistory(channel: String?) {
        flushNow()
        let fm = FileManager.default
        if let channel {
            let trimmed = TwitchChannel.normalize(channel)
            guard !trimmed.isEmpty else { return }
            let dir = rootDirectory.appendingPathComponent(sanitizePathComponent(trimmed), isDirectory: true)
            try? fm.removeItem(at: dir)
        } else {
            if let entries = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
                for entry in entries {
                    try? fm.removeItem(at: entry)
                }
            }
        }
    }

    // MARK: - Import & Export (Chatter JSONL, Chatterino Text Logs, Generic Twitch Logs)

    /// Parses an imported file (`.jsonl`, Chatterino `.log`/`.txt`, or JSON array) into `ChatMessage` values.
    public func parseImportedFile(
        url: URL,
        targetChannel: String,
        emotes: ChannelEmoteSnapshot = ChannelEmoteSnapshot()
    ) throws -> [ChatMessage] {
        if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let size = values.fileSize, UInt64(max(0, size)) > Self.maxImportFileBytes {
            throw ImportError.fileTooLarge(maxMB: Int(Self.maxImportFileBytes / (1024 * 1024)))
        }
        let data = try Data(contentsOf: url)
        guard UInt64(data.count) <= Self.maxImportFileBytes else {
            throw ImportError.fileTooLarge(maxMB: Int(Self.maxImportFileBytes / (1024 * 1024)))
        }

        let cleanChannel = TwitchChannel.normalize(targetChannel)
        let ext = url.pathExtension.lowercased()

        // 1. Try JSONL (ChatFrame lossless archive) directly from raw bytes (handles U+2028/U+2029 safely)
        if ext == "jsonl" || ext == "ndjson" || data.first == UInt8(ascii: "{") {
            let parsed = decodeJSONLData(data, overrideChannel: cleanChannel)
            if !parsed.isEmpty {
                return parsed
            }
        }

        // 2. Try JSON array of ChatMessage
        if ext == "json", let array = try? decoder.decode([ChatMessage].self, from: data) {
            return array.map { rewriteChannel($0, to: cleanChannel, markHistorical: true) }
        }

        guard let content = String(data: data, encoding: .utf8) else {
            throw ImportError.unreadableFile
        }

        // 3. Parse Chatterino / plain-text chat logs or raw IRCv3 lines
        return parseTextOrIRCLog(content: content, channel: cleanChannel, emotes: emotes)
    }

    /// Exports messages to disk in either lossless `.jsonl` or human-readable `.txt` format.
    public func exportMessages(_ messages: [ChatMessage], to url: URL, format: HistoryExportFormat) throws {
        let (sorted, _) = ChatHistoryMerger.merge(existing: [], incoming: messages)
        switch format {
        case .jsonl:
            let filtered = sorted.filter { !ChatHistoryMerger.isHistoryDivider($0) }
            let out = encodeJSONL(filtered)
            try out.write(to: url, options: .atomic)

        case .plainText:
            var lines: [String] = []
            lines.reserveCapacity(sorted.count)
            for msg in sorted where !ChatHistoryMerger.isHistoryDivider(msg) {
                let ts = exportFormatter.string(from: msg.timestamp)
                if msg.isSystemOnly {
                    lines.append("[\(ts)] * \(msg.rawText)")
                } else {
                    lines.append("[\(ts)] \(msg.displayName): \(msg.rawText)")
                }
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - Private Helpers

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000) // 1.5s write coalescing
            guard !Task.isCancelled else { return }
            self.flushNow()
        }
    }

    private func listSavedChannelNames() -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.compactMap { url in
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return isDir ? url.lastPathComponent : nil
        }
    }

    private func dailyFiles(for channel: String, prefetchSize: Bool = false) -> [URL] {
        let dir = rootDirectory.appendingPathComponent(channel, isDirectory: true)
        let keys: [URLResourceKey]? = prefetchSize ? [.fileSizeKey] : nil
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return []
        }
        return files
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent } // newest date first
    }

    private func encodeJSONL(_ messages: [ChatMessage]) -> Data {
        var out = Data()
        out.reserveCapacity(messages.count * 256)
        for msg in messages {
            if let line = try? encoder.encode(msg) {
                out.append(line)
                out.append(0x0A)
            }
        }
        return out
    }

    private func appendMessages(_ messages: [ChatMessage], to fileURL: URL, directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let chunk = encodeJSONL(messages)
        guard !chunk.isEmpty else { return }

        if FileManager.default.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: chunk)
        } else {
            try? chunk.write(to: fileURL, options: .atomic)
        }
    }

    private func writeJSONLFile(_ messages: [ChatMessage], to fileURL: URL, directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let out = encodeJSONL(messages)
        try? out.write(to: fileURL, options: .atomic)
    }

    private func readJSONLFile(at url: URL) -> [ChatMessage] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return decodeJSONLData(data, overrideChannel: nil)
    }

    /// Splits raw NDJSON bytes strictly on ASCII LF (`0x0A`), preventing `U+2028`/`U+2029` line-splitting
    /// data loss, single-byte UTF-8 EOF corruption, and redundant `Data -> String -> Data` conversions.
    private func decodeJSONLData(_ data: Data, overrideChannel: String?) -> [ChatMessage] {
        guard !data.isEmpty else { return [] }
        var result: [ChatMessage] = []
        var lineStart = data.startIndex
        let end = data.endIndex
        while lineStart < end {
            let lineEnd = data[lineStart..<end].firstIndex(of: 0x0A) ?? end
            var contentEnd = lineEnd
            if contentEnd > lineStart && data[data.index(before: contentEnd)] == 0x0D {
                contentEnd = data.index(before: contentEnd)
            }
            if contentEnd > lineStart {
                let slice = data[lineStart..<contentEnd]
                if let msg = try? decoder.decode(ChatMessage.self, from: slice) {
                    if let overrideChannel {
                        result.append(rewriteChannel(msg, to: overrideChannel, markHistorical: true))
                    } else {
                        result.append(msg)
                    }
                }
            }
            lineStart = lineEnd < end ? data.index(after: lineEnd) : end
        }
        return result
    }

    private func parseTextOrIRCLog(content: String, channel: String, emotes: ChannelEmoteSnapshot) -> [ChatMessage] {
        let todayPrefix = dayFormatter.string(from: Date())
        let ctx = MessageParser.Context(emotes: emotes)
        var parsed: [ChatMessage] = []

        content.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }

            // Case 1: Raw IRCv3 line
            if line.hasPrefix("@") || line.contains(" PRIVMSG #") || line.contains(" USERNOTICE #") {
                if let irc = IRCMessage.parse(line) {
                    if irc.command == "PRIVMSG", let msg = MessageParser.parsePRIVMSG(irc, context: ctx) {
                        parsed.append(self.rewriteChannel(msg, to: channel, markHistorical: true))
                        return
                    } else if irc.command == "USERNOTICE", let msg = MessageParser.parseUSERNOTICE(irc, context: ctx) {
                        parsed.append(self.rewriteChannel(msg, to: channel, markHistorical: true))
                        return
                    }
                }
            }

            // Case 2: Chatterino / standard `[timestamp] user: body`
            if line.hasPrefix("["), let closeBracket = line.firstIndex(of: "]") {
                let tsStr = String(line[line.index(after: line.startIndex)..<closeBracket])
                let remainder = String(line[line.index(after: closeBracket)...]).trimmingCharacters(in: .whitespaces)

                let date: Date
                if let d = self.exportFormatter.date(from: tsStr) {
                    date = d
                } else if let d = self.exportFormatter.date(from: "\(todayPrefix) \(tsStr)") {
                    date = d
                } else if let d = self.exportFormatter.date(from: "\(todayPrefix) \(tsStr):00") {
                    date = d
                } else {
                    date = Date()
                }

                if let colonIdx = remainder.firstIndex(of: ":") {
                    let userPart = String(remainder[..<colonIdx]).trimmingCharacters(in: .whitespaces)
                    let bodyPart = String(remainder[remainder.index(after: colonIdx)...]).trimmingCharacters(in: .whitespaces)
                    if !userPart.isEmpty && !userPart.contains(" ") && !bodyPart.isEmpty {
                        let segments = MessageParser.tokenize(text: bodyPart, emotes: emotes)
                        let hash = Self.stableTextHash(bodyPart)
                        parsed.append(ChatMessage(
                            id: "import-\(Int64(date.timeIntervalSince1970 * 1000))-\(userPart.lowercased())-\(hash)",
                            channel: channel,
                            timestamp: date,
                            username: userPart.lowercased(),
                            displayName: userPart,
                            rawText: bodyPart,
                            segments: segments,
                            flags: [.historical]
                        ))
                    }
                }
            }
        }
        return parsed
    }

    private static func stableTextHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    private func isValidDayKey(_ day: String) -> Bool {
        let bytes = Array(day.utf8)
        guard bytes.count == 10,
              bytes[4] == UInt8(ascii: "-"),
              bytes[7] == UInt8(ascii: "-") else {
            return false
        }
        for (idx, b) in bytes.enumerated() where idx != 4 && idx != 7 {
            if b < UInt8(ascii: "0") || b > UInt8(ascii: "9") { return false }
        }
        return true
    }

    private func rewriteChannel(_ msg: ChatMessage, to channel: String, markHistorical: Bool) -> ChatMessage {
        var flags = msg.flags
        if markHistorical { flags.insert(.historical) }
        return ChatMessage(
            id: msg.id,
            channel: channel,
            timestamp: msg.timestamp,
            userID: msg.userID,
            username: msg.username,
            displayName: msg.displayName,
            userColor: msg.userColor,
            badges: msg.badges,
            rawText: msg.rawText,
            segments: msg.segments,
            flags: flags,
            reply: msg.reply,
            systemBanner: msg.systemBanner,
            highlightColor: msg.highlightColor,
            bits: msg.bits,
            deletionReason: msg.deletionReason
        )
    }

    private func sanitizePathComponent(_ raw: String) -> String {
        let lower = TwitchChannel.normalize(raw)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned.prefix(64))
        return str.isEmpty ? "unknown" : str
    }
}
