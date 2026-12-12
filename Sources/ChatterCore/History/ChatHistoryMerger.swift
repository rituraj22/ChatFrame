import Foundation

public struct HistoryMergeStats: Sendable, Equatable {
    public let totalResultCount: Int
    public let newlyAddedCount: Int
    public let duplicatesSkipped: Int

    public init(totalResultCount: Int, newlyAddedCount: Int, duplicatesSkipped: Int) {
        self.totalResultCount = totalResultCount
        self.newlyAddedCount = newlyAddedCount
        self.duplicatesSkipped = duplicatesSkipped
    }
}

/// Pure, deterministic, high-performance chat history merger & deduplicator.
/// Merges local disk logs, remote recent-messages backfills, reconnect gap fills,
/// external Chatterino/JSONL imports, and live IRC messages in exact chronological order
/// while preserving richer metadata and deletion states.
public enum ChatHistoryMerger {

    /// Secondary fingerprint for deduplicating messages that lack a Twitch server UUID
    /// (e.g. locally echoed sent messages vs server-returned recent-messages, or Chatterino plain-text imports).
    private struct FuzzyKey: Hashable {
        let channel: String
        let username: String
        let normalizedText: String
        let timeBucket: Int64 // 3-second bucket
    }

    @inline(__always)
    private static func isSyntheticID(_ id: String) -> Bool {
        id.isEmpty || id.hasPrefix("local-") || id.hasPrefix("import-")
    }

    @inline(__always)
    private static func normalizedBody(_ rawText: String) -> String {
        rawText
            .replacingOccurrences(of: ChatCommandParser.duplicateBypassSuffix, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Merges `existing` messages with `incoming` messages into a deduplicated, chronologically sorted array,
    /// capped to `maxCapacity` (keeping the newest messages).
    public static func merge(
        existing: [ChatMessage],
        incoming: [ChatMessage],
        maxCapacity: Int? = nil,
        insertLiveBoundarySeparator: Bool = false,
        channelName: String? = nil
    ) -> (messages: [ChatMessage], stats: HistoryMergeStats) {
        if incoming.isEmpty {
            let trimmed: [ChatMessage]
            if let cap = maxCapacity, existing.count > cap {
                trimmed = Array(existing.suffix(cap))
            } else {
                trimmed = existing
            }
            return (
                trimmed,
                HistoryMergeStats(totalResultCount: trimmed.count, newlyAddedCount: 0, duplicatesSkipped: 0)
            )
        }

        // Strip any old auto-generated history boundary dividers before re-merging cleanly
        let cleanExisting = existing.filter { !isHistoryDivider($0) }
        let cleanIncoming = incoming.filter { !isHistoryDivider($0) }

        var byID: [String: Int] = [:]
        byID.reserveCapacity(cleanExisting.count + cleanIncoming.count)
        var byFuzzy: [FuzzyKey: [Int]] = [:]
        byFuzzy.reserveCapacity(cleanExisting.count + cleanIncoming.count)

        var merged: [ChatMessage] = []
        merged.reserveCapacity(cleanExisting.count + cleanIncoming.count)
        var existingIndices = Set<Int>()

        @inline(__always)
        func register(_ msg: ChatMessage, normText: String?, at index: Int) {
            if !msg.id.isEmpty {
                byID[msg.id] = index
            }
            if !msg.username.isEmpty {
                let bucket = Int64(floor(msg.timestamp.timeIntervalSince1970 / 3.0))
                let text = normText ?? normalizedBody(msg.rawText)
                let key = FuzzyKey(channel: msg.channel, username: msg.username, normalizedText: text, timeBucket: bucket)
                byFuzzy[key, default: []].append(index)
            }
        }

        // 1. Seed with existing messages
        for msg in cleanExisting {
            if !msg.id.isEmpty, let existingIdx = byID[msg.id] {
                merged[existingIdx] = combineDuplicate(existing: merged[existingIdx], incoming: msg)
                continue
            }
            let idx = merged.count
            merged.append(msg)
            existingIndices.insert(idx)
            register(msg, normText: nil, at: idx)
        }

        // 2. Merge incoming messages with primary ID + secondary fuzzy deduplication
        var newlyAddedIDs = Set<String>()
        var newlyAddedFallbackCount = 0
        var duplicatesSkipped = 0

        for msg in cleanIncoming {
            // Primary exact ID match
            if !msg.id.isEmpty, let existingIdx = byID[msg.id] {
                merged[existingIdx] = combineDuplicate(existing: merged[existingIdx], incoming: msg)
                duplicatesSkipped += 1
                continue
            }

            // Secondary fuzzy match (handles local echo vs server UUID, or text log import vs JSONL).
            // Never collapse two messages that both carry distinct real server UUIDs.
            var normText: String? = nil
            var matchedFuzzyIdx: Int? = nil
            if !msg.username.isEmpty {
                let text = normalizedBody(msg.rawText)
                normText = text
                let bucket = Int64(floor(msg.timestamp.timeIntervalSince1970 / 3.0))
                let incomingSynthetic = isSyntheticID(msg.id)
                outer: for b in (bucket - 1)...(bucket + 1) {
                    let key = FuzzyKey(channel: msg.channel, username: msg.username, normalizedText: text, timeBucket: b)
                    guard let candidates = byFuzzy[key] else { continue }
                    for idx in candidates {
                        let candidate = merged[idx]
                        // Skip if both messages have distinct real Twitch server UUIDs.
                        if !incomingSynthetic && !isSyntheticID(candidate.id) {
                            continue
                        }
                        if abs(candidate.timestamp.timeIntervalSince(msg.timestamp)) <= 2.5 {
                            matchedFuzzyIdx = idx
                            break outer
                        }
                    }
                }
            }

            if let idx = matchedFuzzyIdx {
                merged[idx] = combineDuplicate(existing: merged[idx], incoming: msg)
                if !msg.id.isEmpty {
                    byID[msg.id] = idx
                }
                duplicatesSkipped += 1
                continue
            }

            let idx = merged.count
            merged.append(msg)
            register(msg, normText: normText, at: idx)
            if !msg.id.isEmpty {
                newlyAddedIDs.insert(msg.id)
            } else {
                newlyAddedFallbackCount += 1
            }
        }

        // 3. Stable chronological sort by timestamp (and ID tie-breaker for determinism)
        merged.sort { lhs, rhs in
            if lhs.timestamp != rhs.timestamp {
                return lhs.timestamp < rhs.timestamp
            }
            // Keep historical messages before live messages if same millisecond
            let lhsHist = lhs.flags.contains(.historical)
            let rhsHist = rhs.flags.contains(.historical)
            if lhsHist != rhsHist {
                return lhsHist
            }
            return lhs.id < rhs.id
        }

        // 4. Optional clean visual separator between historical backfill and live session messages
        if insertLiveBoundarySeparator, let ch = channelName {
            if let firstLiveIdx = merged.firstIndex(where: { !$0.flags.contains(.historical) && !$0.isSystemOnly }),
               firstLiveIdx > 0,
               merged[..<firstLiveIdx].contains(where: { $0.flags.contains(.historical) }) {
                let dividerTs = merged[firstLiveIdx].timestamp.addingTimeInterval(-0.001)
                let divider = makeHistoryDivider(channel: ch, timestamp: dividerTs, label: "Live chat resumed")
                merged.insert(divider, at: firstLiveIdx)
            }
        }

        // 5. Respect optional capacity cap (retain newest messages)
        let retainedNewCount: Int
        if let cap = maxCapacity, merged.count > cap {
            merged = Array(merged.suffix(cap))
            retainedNewCount = merged.reduce(0) { acc, m in
                acc + (!m.id.isEmpty && newlyAddedIDs.contains(m.id) ? 1 : 0)
            } + newlyAddedFallbackCount
        } else {
            retainedNewCount = newlyAddedIDs.count + newlyAddedFallbackCount
        }

        let stats = HistoryMergeStats(
            totalResultCount: merged.count,
            newlyAddedCount: retainedNewCount,
            duplicatesSkipped: duplicatesSkipped
        )
        return (merged, stats)
    }

    /// Combines two duplicate representations of the same chat message, preserving the richer metadata
    /// (live non-historical state, deletion flags, badges, reply context, segments, server UUID).
    private static func combineDuplicate(existing: ChatMessage, incoming: ChatMessage) -> ChatMessage {
        let primary: ChatMessage
        let secondary: ChatMessage

        let existingSynthetic = isSyntheticID(existing.id)
        let incomingSynthetic = isSyntheticID(incoming.id)
        let existingLive = !existing.flags.contains(.historical)
        let incomingLive = !incoming.flags.contains(.historical)

        // Authoritative server copy beats synthetic local echo / text import for ID, badges, color, and segments.
        if existingSynthetic && !incomingSynthetic {
            primary = incoming
            secondary = existing
        } else if incomingSynthetic && !existingSynthetic {
            primary = existing
            secondary = incoming
        } else if existingLive && !incomingLive {
            primary = existing
            secondary = incoming
        } else if incomingLive && !existingLive {
            primary = incoming
            secondary = existing
        } else if incoming.badges.count > existing.badges.count || incoming.segments.count > existing.segments.count {
            primary = incoming
            secondary = existing
        } else {
            primary = existing
            secondary = incoming
        }

        // Union metadata flags from both copies, then clear `.historical` if EITHER copy was observed live.
        var mergedFlags = primary.flags.union(secondary.flags)
        if existingLive || incomingLive {
            mergedFlags.remove(.historical)
        }

        let deletionReason = primary.deletionReason ?? secondary.deletionReason
        let reply = primary.reply ?? secondary.reply
        let badges = secondary.badges.count > primary.badges.count ? secondary.badges : primary.badges
        let userID = primary.userID.isEmpty ? secondary.userID : primary.userID
        let segments = secondary.segments.count > primary.segments.count ? secondary.segments : primary.segments
        let systemBanner = primary.systemBanner ?? secondary.systemBanner
        let highlightColor = primary.highlightColor ?? secondary.highlightColor

        return ChatMessage(
            id: primary.id,
            channel: primary.channel,
            timestamp: primary.timestamp,
            userID: userID,
            username: primary.username,
            displayName: primary.displayName,
            userColor: primary.userColor,
            badges: badges,
            rawText: primary.rawText,
            segments: segments,
            flags: mergedFlags,
            reply: reply,
            systemBanner: systemBanner,
            highlightColor: highlightColor,
            bits: max(primary.bits, secondary.bits),
            deletionReason: deletionReason
        )
    }

    public static let dividerIDPrefix = "chatter-history-divider-"

    public static func isHistoryDivider(_ msg: ChatMessage) -> Bool {
        msg.id.hasPrefix(dividerIDPrefix)
    }

    public static func makeHistoryDivider(channel: String, timestamp: Date, label: String) -> ChatMessage {
        ChatMessage(
            id: "\(dividerIDPrefix)\(Int64(timestamp.timeIntervalSince1970 * 1000))",
            channel: channel,
            timestamp: timestamp,
            username: "",
            displayName: "",
            userColor: RGBColor(hex: "#949BA8"),
            rawText: "────────  \(label)  ────────",
            segments: [.text("────────  \(label)  ────────")],
            flags: [.system]
        )
    }
}
