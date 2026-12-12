import Foundation
import os

public struct EmoteComboState: Hashable, Sendable {
    public let code: String
    public let count: Int
    public let updatedAt: Date

    public init(code: String, count: Int, updatedAt: Date = Date()) {
        self.code = code
        self.count = count
        self.updatedAt = updatedAt
    }
}

public struct ChannelPulseSnapshot: Hashable, Sendable {
    /// 20-point normalized message-rate history (newest last) for rendering a crisp micro-sparkline.
    public let velocityBins: [Double]
    public let currentRatePerSec: Double
    public let isHypeSpike: Bool
    public let topTrendingEmotes: [(code: String, count: Int)]
    public let activeCombo: EmoteComboState?

    public static func == (lhs: ChannelPulseSnapshot, rhs: ChannelPulseSnapshot) -> Bool {
        lhs.velocityBins == rhs.velocityBins
            && lhs.currentRatePerSec == rhs.currentRatePerSec
            && lhs.isHypeSpike == rhs.isHypeSpike
            && lhs.activeCombo == rhs.activeCombo
            && lhs.topTrendingEmotes.count == rhs.topTrendingEmotes.count
            && zip(lhs.topTrendingEmotes, rhs.topTrendingEmotes).allSatisfy { $0.code == $1.code && $0.count == $1.count }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(velocityBins)
        hasher.combine(currentRatePerSec)
        hasher.combine(isHypeSpike)
        hasher.combine(activeCombo)
        for item in topTrendingEmotes {
            hasher.combine(item.code)
            hasher.combine(item.count)
        }
    }

    public static let quiet = ChannelPulseSnapshot(
        velocityBins: Array(repeating: 0, count: 20),
        currentRatePerSec: 0,
        isHypeSpike: false,
        topTrendingEmotes: [],
        activeCombo: nil
    )
}

/// Instant, zero-latency local summary of messages missed while chat was paused.
public struct CatchUpDigest: Sendable, Equatable {
    public let totalMissed: Int
    public let topEmotes: [String]
    public let notableMessages: [ChatMessage] // mentions, broadcaster/mod messages, subs, links
    public let uniqueChatters: Int

    public static func analyze(_ messages: [ChatMessage]) -> CatchUpDigest {
        guard !messages.isEmpty else {
            return CatchUpDigest(totalMissed: 0, topEmotes: [], notableMessages: [], uniqueChatters: 0)
        }

        var emoteCounts: [String: Int] = [:]
        var chatters = Set<String>()
        var notable: [ChatMessage] = []
        var chatMessageCount = 0

        for msg in messages where !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) {
            chatMessageCount += 1
            if !msg.username.isEmpty {
                chatters.insert(msg.username)
            }
            for seg in msg.segments {
                if case .emote(let e, let overlays) = seg {
                    emoteCounts[e.code, default: 0] += 1
                    for ov in overlays {
                        emoteCounts[ov.code, default: 0] += 1
                    }
                }
            }
            let isNotable = msg.flags.contains(.mention)
                || msg.flags.contains(.broadcaster)
                || msg.flags.contains(.moderator)
                || msg.flags.contains(.subscription)
                || msg.flags.contains(.announcement)
                || msg.hasLinks
            if isNotable {
                notable.append(msg)
            }
        }

        let topEmotes = emoteCounts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(4)
            .map(\.key)

        return CatchUpDigest(
            totalMissed: chatMessageCount,
            topEmotes: topEmotes,
            notableMessages: Array(notable.suffix(12)),
            uniqueChatters: chatters.count
        )
    }
}

/// Lightweight per-channel real-time velocity, hype-spike, trending emote, and emote-combo detector.
public final class ChannelPulseTracker: Sendable {
    private struct TimedEmote {
        let code: String
        let timestamp: TimeInterval
    }

    private struct State {
        var messageTimestamps: [TimeInterval] = []
        var recentEmotes: [TimedEmote] = []
        var streakEmoteCode: String? = nil
        var streakCount: Int = 0
        var streakUpdatedAt: TimeInterval = 0
    }

    private let binCount = 20 // 20 x 1s buckets
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func record(_ batch: [ChatMessage], now: TimeInterval = Date().timeIntervalSince1970) {
        lock.withLock { state in
            for msg in batch {
                guard !msg.isSystemOnly && !msg.flags.contains(.historical) && !ChatHistoryMerger.isHistoryDivider(msg) else {
                    continue
                }
                state.messageTimestamps.append(now)

                // Collect unique emotes in this message without allocating a Set for 0-1 emote messages
                var firstEmoteInMsg: String? = nil
                var seenInMsg: Set<String>? = nil
                for seg in msg.segments {
                    if case .emote(let e, let overlays) = seg {
                        func recordCode(_ code: String) {
                            if firstEmoteInMsg == nil {
                                firstEmoteInMsg = code
                                state.recentEmotes.append(TimedEmote(code: code, timestamp: now))
                            } else if code != firstEmoteInMsg {
                                if seenInMsg == nil {
                                    seenInMsg = [firstEmoteInMsg!]
                                }
                                if seenInMsg!.insert(code).inserted {
                                    state.recentEmotes.append(TimedEmote(code: code, timestamp: now))
                                }
                            }
                        }
                        recordCode(e.code)
                        for ov in overlays {
                            recordCode(ov.code)
                        }
                    }
                }

                // Consecutive emote combo detection
                if let code = firstEmoteInMsg {
                    if code == state.streakEmoteCode && (now - state.streakUpdatedAt) <= 6.0 {
                        state.streakCount += 1
                        state.streakUpdatedAt = now
                    } else {
                        state.streakEmoteCode = code
                        state.streakCount = 1
                        state.streakUpdatedAt = now
                    }
                } else {
                    // Non-emote message breaks combo
                    state.streakEmoteCode = nil
                    state.streakCount = 0
                }
            }
            Self.prune(&state, binCount: binCount, now: now)
        }
    }

    public func snapshot(now: TimeInterval = Date().timeIntervalSince1970) -> ChannelPulseSnapshot {
        lock.withLock { state in
            Self.prune(&state, binCount: binCount, now: now)

            var bins = Array(repeating: 0.0, count: binCount)
            for ts in state.messageTimestamps {
                let age = Int(floor(now - ts))
                if age >= 0 && age < binCount {
                    bins[binCount - 1 - age] += 1.0
                }
            }

            // Current 3-second average rate vs preceding baseline
            let recent3 = (bins[binCount - 1] + bins[binCount - 2] + bins[binCount - 3]) / 3.0
            let baselineSlice = bins[0..<(binCount - 3)]
            let baselineAvg = baselineSlice.reduce(0, +) / Double(max(1, baselineSlice.count))

            let isHype = recent3 >= 4.0 && (recent3 >= max(3.0, baselineAvg * 1.9) || recent3 >= 15.0)

            var counts: [String: Int] = [:]
            for item in state.recentEmotes where (now - item.timestamp) <= 15.0 {
                counts[item.code, default: 0] += 1
            }
            let top = counts
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(3)
                .map { (code: $0.key, count: $0.value) }

            let combo: EmoteComboState?
            if let code = state.streakEmoteCode, state.streakCount >= 3, (now - state.streakUpdatedAt) <= 5.0 {
                combo = EmoteComboState(code: code, count: state.streakCount, updatedAt: Date(timeIntervalSince1970: state.streakUpdatedAt))
            } else {
                combo = nil
            }

            return ChannelPulseSnapshot(
                velocityBins: bins,
                currentRatePerSec: recent3,
                isHypeSpike: isHype,
                topTrendingEmotes: top,
                activeCombo: combo
            )
        }
    }

    private static func prune(_ state: inout State, binCount: Int, now: TimeInterval) {
        let cutoff = now - Double(binCount + 2)
        if let firstValid = state.messageTimestamps.firstIndex(where: { $0 >= cutoff }) {
            if firstValid > 0 { state.messageTimestamps.removeFirst(firstValid) }
        } else {
            state.messageTimestamps.removeAll(keepingCapacity: true)
        }

        let emoteCutoff = now - 16.0
        if let firstValid = state.recentEmotes.firstIndex(where: { $0.timestamp >= emoteCutoff }) {
            if firstValid > 0 { state.recentEmotes.removeFirst(firstValid) }
        } else {
            state.recentEmotes.removeAll(keepingCapacity: true)
        }
    }
}
