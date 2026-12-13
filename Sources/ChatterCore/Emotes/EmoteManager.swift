import Foundation
import CryptoKit
import os

/// Snapshot of resolved emotes for O(1) lock-free lookup during message parsing and picker/autocomplete display.
public struct ChannelEmoteSnapshot: Sendable {
    /// Third-party global emotes (7TV, BTTV, FFZ) matched on chat text.
    public let globalEmotes: [String: Emote]
    /// Third-party channel emotes (7TV, BTTV, FFZ) matched on chat text.
    public let channelEmotes: [String: Emote]
    /// Official Twitch global emotes (for Emote Picker & `:autocomplete`).
    public let twitchGlobalEmotes: [String: Emote]
    /// Official Twitch channel emotes — sub/follower/bit tiers (for Emote Picker & `:autocomplete`).
    public let twitchChannelEmotes: [String: Emote]

    public init(
        globalEmotes: [String: Emote] = [:],
        channelEmotes: [String: Emote] = [:],
        twitchGlobalEmotes: [String: Emote] = [:],
        twitchChannelEmotes: [String: Emote] = [:]
    ) {
        self.globalEmotes = globalEmotes
        self.channelEmotes = channelEmotes
        self.twitchGlobalEmotes = twitchGlobalEmotes
        self.twitchChannelEmotes = twitchChannelEmotes
    }

    @inline(__always)
    public func lookup(_ code: String) -> Emote? {
        channelEmotes[code] ?? globalEmotes[code]
    }

    /// Resolves an emote across Twitch channel/global and 7TV/BTTV/FFZ channel/global sets
    /// for inline previewing in the chat composer.
    @inline(__always)
    public func lookupAll(_ code: String) -> Emote? {
        twitchChannelEmotes[code]
            ?? channelEmotes[code]
            ?? globalEmotes[code]
            ?? twitchGlobalEmotes[code]
    }

    /// All channel-specific emotes (Twitch channel + 7TV/BTTV/FFZ channel), sorted cleanly for display at the top of the picker.
    public var pickerChannelEmotes: [Emote] {
        var seen = Set<String>()
        var twitchList: [Emote] = []
        var thirdPartyList: [Emote] = []
        twitchList.reserveCapacity(twitchChannelEmotes.count)
        thirdPartyList.reserveCapacity(channelEmotes.count)

        for emote in twitchChannelEmotes.values {
            if seen.insert(emote.code).inserted {
                twitchList.append(emote)
            }
        }
        for emote in channelEmotes.values {
            if seen.insert(emote.code).inserted {
                thirdPartyList.append(emote)
            }
        }
        twitchList.sort { $0.code.localizedCaseInsensitiveCompare($1.code) == .orderedAscending }
        thirdPartyList.sort { $0.code.localizedCaseInsensitiveCompare($1.code) == .orderedAscending }
        return twitchList + thirdPartyList
    }

    /// All global emotes (7TV/BTTV/FFZ global + Twitch global), excluding codes overridden by channel emotes.
    public var pickerGlobalEmotes: [Emote] {
        var seen = Set<String>(twitchChannelEmotes.keys)
        for code in channelEmotes.keys { seen.insert(code) }

        var list: [Emote] = []
        list.reserveCapacity(globalEmotes.count + twitchGlobalEmotes.count)
        for emote in globalEmotes.values {
            if seen.insert(emote.code).inserted {
                list.append(emote)
            }
        }
        for emote in twitchGlobalEmotes.values {
            if seen.insert(emote.code).inserted {
                list.append(emote)
            }
        }
        return list.sorted { $0.code.localizedCaseInsensitiveCompare($1.code) == .orderedAscending }
    }

    /// Channel-specific emotes first, followed by global emotes.
    public var allEmotes: [Emote] {
        pickerChannelEmotes + pickerGlobalEmotes
    }

    /// Fast autocomplete search: filters before sorting, ranking channel-specific matches ahead of global matches!
    public func matchingEmotes(query: String, limit: Int = 10) -> [Emote] {
        let q = query.lowercased()
        guard !q.isEmpty else { return Array(allEmotes.prefix(limit)) }

        var seen = Set<String>()
        var channelPrefix: [Emote] = []
        var globalPrefix: [Emote] = []
        var channelContains: [Emote] = []
        var globalContains: [Emote] = []

        func scan(_ dict: [String: Emote], isChannel: Bool) {
            for emote in dict.values {
                let lower = emote.code.lowercased()
                guard lower.contains(q), seen.insert(emote.code).inserted else { continue }
                if lower.hasPrefix(q) {
                    if isChannel { channelPrefix.append(emote) } else { globalPrefix.append(emote) }
                } else {
                    if isChannel { channelContains.append(emote) } else { globalContains.append(emote) }
                }
            }
        }
        scan(twitchChannelEmotes, isChannel: true)
        scan(channelEmotes, isChannel: true)
        scan(globalEmotes, isChannel: false)
        scan(twitchGlobalEmotes, isChannel: false)

        let prefixSort: (Emote, Emote) -> Bool = {
            $0.code.count < $1.code.count || ($0.code.count == $1.code.count && $0.code.localizedCaseInsensitiveCompare($1.code) == .orderedAscending)
        }
        let alphaSort: (Emote, Emote) -> Bool = {
            $0.code.localizedCaseInsensitiveCompare($1.code) == .orderedAscending
        }

        channelPrefix.sort(by: prefixSort)
        if channelPrefix.count >= limit { return Array(channelPrefix.prefix(limit)) }
        globalPrefix.sort(by: prefixSort)
        let allPrefix = channelPrefix + globalPrefix
        if allPrefix.count >= limit { return Array(allPrefix.prefix(limit)) }
        channelContains.sort(by: alphaSort)
        globalContains.sort(by: alphaSort)
        return Array((allPrefix + channelContains + globalContains).prefix(limit))
    }
}

public struct EmoteCacheStats: Sendable {
    public let hits: Int
    public let misses: Int
    public let cachedCount: Int

    public var hitRate: Double {
        let total = hits + misses
        return total > 0 ? Double(hits) / Double(total) : 1.0
    }
}

/// Deterministic O(1) thread-safe LRU cache for decoded emote & badge media.
/// Unlike NSCache (which non-deterministically evicts visible items under memory activity and triggers
/// infinite reload/flicker loops), this strictly evicts ONLY the least-recently-used off-screen entries
/// once the explicit count or byte budget is exceeded.
final class EmoteMediaLRUCache: @unchecked Sendable {
    private final class Node {
        let key: String
        var value: DecodedEmoteMedia
        var cost: Int
        var lastAccessedAt: CFAbsoluteTime
        var prev: Node?
        var next: Node?

        init(key: String, value: DecodedEmoteMedia, cost: Int, now: CFAbsoluteTime) {
            self.key = key
            self.value = value
            self.cost = cost
            self.lastAccessedAt = now
        }
    }

    private struct State {
        var map: [String: Node] = [:]
        var head: Node? // Most recently used
        var tail: Node? // Least recently used
        var totalBytes: Int = 0
        var hits: Int = 0
        var misses: Int = 0
    }

    private let maxCount: Int
    private let maxBytes: Int
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(maxCount: Int = 2400, maxBytes: Int = 96 * 1024 * 1024) {
        self.maxCount = maxCount
        self.maxBytes = maxBytes
    }

    func get(_ key: String) -> DecodedEmoteMedia? {
        let now = CFAbsoluteTimeGetCurrent()
        return lock.withLock { state in
            guard let node = state.map[key] else { return nil }
            state.hits += 1
            node.lastAccessedAt = now
            moveToHead(node, state: &state)
            return node.value
        }
    }

    func recordMiss() {
        lock.withLock { $0.misses += 1 }
    }

    func set(_ value: DecodedEmoteMedia, forKey key: String) {
        let cost = value.estimatedMemoryBytes
        let now = CFAbsoluteTimeGetCurrent()
        lock.withLock { state in
            if let existing = state.map[key] {
                state.totalBytes -= existing.cost
                existing.value = value
                existing.cost = cost
                existing.lastAccessedAt = now
                state.totalBytes += cost
                moveToHead(existing, state: &state)
            } else {
                let node = Node(key: key, value: value, cost: cost, now: now)
                state.map[key] = node
                state.totalBytes += cost
                insertAtHead(node, state: &state)
            }

            // Evict strictly least-recently-used entries until within count and byte budgets
            while state.map.count > 16 && (state.map.count > maxCount || state.totalBytes > maxBytes) {
                guard let oldest = state.tail else { break }
                removeNode(oldest, state: &state)
                state.map.removeValue(forKey: oldest.key)
                state.totalBytes -= oldest.cost
            }
        }
    }

    /// Evicts decoded frames for emotes untouched for more than `maxIdleSeconds` (Chatterino-style
    /// idle expiration). Raw WebP/GIF files remain on disk in `MediaCache` for instant re-decode if needed.
    @discardableResult
    func evictIdleEntries(olderThan maxIdleSeconds: TimeInterval) -> Int {
        let cutoff = CFAbsoluteTimeGetCurrent() - maxIdleSeconds
        return lock.withLock { state in
            var evicted = 0
            while state.map.count > 16, let oldest = state.tail, oldest.lastAccessedAt < cutoff {
                removeNode(oldest, state: &state)
                state.map.removeValue(forKey: oldest.key)
                state.totalBytes -= oldest.cost
                evicted += 1
            }
            return evicted
        }
    }

    /// Releases all decoded RAM frames (used when entering headless background logging mode).
    func removeAll() {
        lock.withLock { state in
            state.map.removeAll(keepingCapacity: false)
            state.head = nil
            state.tail = nil
            state.totalBytes = 0
        }
    }

    func stats() -> EmoteCacheStats {
        lock.withLock { s in
            EmoteCacheStats(hits: s.hits, misses: s.misses, cachedCount: s.map.count)
        }
    }

    private func insertAtHead(_ node: Node, state: inout State) {
        node.prev = nil
        node.next = state.head
        state.head?.prev = node
        state.head = node
        if state.tail == nil {
            state.tail = node
        }
    }

    private func removeNode(_ node: Node, state: inout State) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            state.head = next
        }
        if let next {
            next.prev = prev
        } else {
            state.tail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveToHead(_ node: Node, state: inout State) {
        guard state.head !== node else { return }
        removeNode(node, state: &state)
        insertAtHead(node, state: &state)
    }
}

/// Scheduling priority for emote & badge downloads and decoding.
/// Higher tiers always preempt lower tiers; within chat tiers, newest visible emotes load first (LIFO).
public enum EmoteMediaPriority: Int, Comparable, Sendable {
    case background = 0
    case normal = 1
    case visible = 2
    case userInitiated = 3

    public static func < (lhs: EmoteMediaPriority, rhs: EmoteMediaPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var urlTaskPriority: Float {
        switch self {
        case .background: return URLSessionTask.lowPriority
        case .normal: return URLSessionTask.defaultPriority
        case .visible: return 0.75
        case .userInitiated: return URLSessionTask.highPriority
        }
    }
}

/// Priority-aware cooperative concurrency limiter with reserved express lane for user-initiated clicks.
private actor AsyncConcurrencyLimiter {
    private struct Waiter {
        let key: String
        var priority: EmoteMediaPriority
        var sequence: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private let maxNormal: Int
    private let expressReserve: Int
    private var activeCount: Int = 0
    private var nextSequence: UInt64 = 0
    private var waiters: [Waiter] = []

    init(limit: Int, expressReserve: Int = 1) {
        self.maxNormal = max(1, limit)
        self.expressReserve = max(0, expressReserve)
    }

    func acquire(key: String, priority: EmoteMediaPriority) async {
        let limit = priority >= .userInitiated ? (maxNormal + expressReserve) : maxNormal
        if activeCount < limit {
            activeCount += 1
            return
        }
        nextSequence &+= 1
        let seq = nextSequence
        await withCheckedContinuation { cont in
            waiters.append(Waiter(key: key, priority: priority, sequence: seq, continuation: cont))
        }
    }

    func promote(key: String, to priority: EmoteMediaPriority) {
        var didPromote = false
        for i in waiters.indices where waiters[i].key == key {
            if priority > waiters[i].priority {
                nextSequence &+= 1
                waiters[i].priority = priority
                waiters[i].sequence = nextSequence
                didPromote = true
            }
        }
        if didPromote {
            wakeEligibleWaiters()
        }
    }

    func release() {
        activeCount = max(0, activeCount - 1)
        wakeEligibleWaiters()
    }

    private func wakeEligibleWaiters() {
        while !waiters.isEmpty {
            let requireExpressOnly = activeCount >= maxNormal
            if requireExpressOnly && activeCount >= (maxNormal + expressReserve) {
                break
            }
            var bestIndex: Int?
            for i in waiters.indices {
                let w = waiters[i]
                if requireExpressOnly && w.priority < .userInitiated {
                    continue
                }
                guard let currentBest = bestIndex else {
                    bestIndex = i
                    continue
                }
                let best = waiters[currentBest]
                // Higher priority always wins; within the same tier, newest (highest sequence) wins (LIFO).
                if w.priority > best.priority || (w.priority == best.priority && w.sequence > best.sequence) {
                    bestIndex = i
                }
            }
            guard let chosen = bestIndex else { break }
            let waiter = waiters.remove(at: chosen)
            activeCount += 1
            waiter.continuation.resume()
        }
    }
}

/// Priority-aware per-host network download limiter with reserved express lanes for clicked emotes
/// and LIFO scheduling within chat tiers so currently visible emotes in fast chats always load first.
private actor PerHostConcurrencyLimiter {
    private struct Waiter {
        let key: String
        var priority: EmoteMediaPriority
        var sequence: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private let maxPerHost: Int
    private let expressReserve: Int
    private var activeCounts: [String: Int] = [:]
    private var waitersByHost: [String: [Waiter]] = [:]
    private var nextSequence: UInt64 = 0

    init(maxPerHost: Int, expressReserve: Int = 2) {
        self.maxPerHost = max(1, maxPerHost)
        self.expressReserve = max(0, expressReserve)
    }

    func acquire(host: String, key: String, priority: EmoteMediaPriority) async {
        let hostKey = host.lowercased()
        let limit = priority >= .userInitiated ? (maxPerHost + expressReserve) : maxPerHost
        let current = activeCounts[hostKey] ?? 0
        if current < limit {
            activeCounts[hostKey] = current + 1
            return
        }
        nextSequence &+= 1
        let seq = nextSequence
        await withCheckedContinuation { cont in
            waitersByHost[hostKey, default: []].append(
                Waiter(key: key, priority: priority, sequence: seq, continuation: cont)
            )
        }
    }

    func promote(key: String, to priority: EmoteMediaPriority) {
        let hosts = Array(waitersByHost.keys)
        for hostKey in hosts {
            guard var queue = waitersByHost[hostKey] else { continue }
            var didPromote = false
            for i in queue.indices where queue[i].key == key {
                if priority > queue[i].priority {
                    nextSequence &+= 1
                    queue[i].priority = priority
                    queue[i].sequence = nextSequence
                    didPromote = true
                }
            }
            if didPromote {
                waitersByHost[hostKey] = queue
                wakeEligibleWaiters(for: hostKey)
            }
        }
    }

    func release(host: String) {
        let hostKey = host.lowercased()
        let nextCount = max(0, (activeCounts[hostKey] ?? 1) - 1)
        if nextCount == 0 {
            activeCounts.removeValue(forKey: hostKey)
        } else {
            activeCounts[hostKey] = nextCount
        }
        wakeEligibleWaiters(for: hostKey)
    }

    private func wakeEligibleWaiters(for hostKey: String) {
        while var queue = waitersByHost[hostKey], !queue.isEmpty {
            let active = activeCounts[hostKey] ?? 0
            let requireExpressOnly = active >= maxPerHost
            if requireExpressOnly && active >= (maxPerHost + expressReserve) {
                break
            }
            var bestIndex: Int?
            for i in queue.indices {
                let w = queue[i]
                if requireExpressOnly && w.priority < .userInitiated {
                    continue
                }
                guard let currentBest = bestIndex else {
                    bestIndex = i
                    continue
                }
                let best = queue[currentBest]
                if w.priority > best.priority || (w.priority == best.priority && w.sequence > best.sequence) {
                    bestIndex = i
                }
            }
            guard let chosen = bestIndex else { break }
            let waiter = queue.remove(at: chosen)
            if queue.isEmpty {
                waitersByHost.removeValue(forKey: hostKey)
            } else {
                waitersByHost[hostKey] = queue
            }
            activeCounts[hostKey] = active + 1
            waiter.continuation.resume()
        }
    }
}

/// Manages fetching, caching, and decoding of Twitch, 7TV, BTTV, FFZ emotes and Twitch badges.
public final class EmoteManager: @unchecked Sendable {
    public static let shared = EmoteManager()

    private let catalogSession: URLSession
    private let mediaSessions: [URLSession]
    private let expressMediaSession: URLSession
    private let sessionRoundRobin = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let mediaCache = EmoteMediaLRUCache(maxCount: 2400, maxBytes: 96 * 1024 * 1024)
    private let stateQueue = DispatchQueue(label: "com.chatter.emotemanager.state", attributes: .concurrent)

    private let mediaCacheDirectory: URL?
    private let mediaDiskQueue = DispatchQueue(
        label: "xyz.rituraj.chatframe.emote.mediadisk",
        qos: .utility
    )
    private let mediaDiskWriteCounter = OSAllocatedUnfairLock<Int>(initialState: 0)

    private var globalEmotes: [String: Emote] = [:]
    private var channelEmotes: [String: [String: Emote]] = [:] // channelLogin -> [code: Emote]
    private var twitchGlobalEmotes: [String: Emote] = [:]
    private var twitchChannelEmotes: [String: [String: Emote]] = [:]
    private var globalBadges: [String: ChatBadge] = [:]        // "setID/version" -> ChatBadge
    private var channelBadges: [String: [String: ChatBadge]] = [:]

    private enum CatalogSource: Hashable, CaseIterable {
        case sevenTV, bttv, ffz, twitch, badges
    }

    private struct PersistedCatalog: Codable, Sendable {
        let version: Int
        let updatedAt: Date
        let thirdPartyEmotes: [Emote]
        let twitchEmotes: [Emote]
        let badges: [ChatBadge]
    }

    private var loadedChannelSources: [String: Set<CatalogSource>] = [:]
    private var inFlightChannelTasks: [String: Task<Bool, Never>] = [:]
    private var loadedGlobalSources: Set<CatalogSource> = []
    private var inFlightGlobalsTask: Task<Void, Never>?
    private var hydratedGlobals = false
    private var hydratedChannels: Set<String> = []
    private let catalogCacheDirectory: URL?
    private let catalogDiskQueue = DispatchQueue(
        label: "xyz.rituraj.chatframe.emote.catalogdisk",
        qos: .utility
    )

    private var inFlightMedia: [String: [(@Sendable (DecodedEmoteMedia?) -> Void)]] = [:]
    private var inFlightPriorities: [String: EmoteMediaPriority] = [:]
    /// Concrete struct wrapper prevents Swift's generic `inout` reabstraction thunk accumulation
    /// when storing a function type directly as `OSAllocatedUnfairLock<State>`'s `State`.
    private struct MediaLoadedCallbackState: Sendable {
        var handler: (@Sendable (String) -> Void)?
    }

    /// Negative cache for failed/404 CDN assets so we never hammer retries or flicker on broken URLs.
    private var failedMediaUntil: [String: Date] = [:]
    private let callbackLock = OSAllocatedUnfairLock(initialState: MediaLoadedCallbackState())
    private let fetchLimiter = PerHostConcurrencyLimiter(maxPerHost: 16, expressReserve: 2)
    private let decodeLimiter = AsyncConcurrencyLimiter(limit: 4, expressReserve: 1)
    private let decodeQueue = DispatchQueue(
        label: "xyz.rituraj.chatframe.emote.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static let maxJSONBytes = 16 * 1024 * 1024
    private static let maxMediaBytes = 12 * 1024 * 1024
    private static let maxDiskCatalogBytes = 8 * 1024 * 1024
    private static let diskCatalogVersion = 1
    private static let diskCatalogMaxAge: TimeInterval = 14 * 24 * 3600
    private static let maxDiskCatalogFiles = 100
    private static let maxDiskMediaFiles = 8000
    private static let maxDiskMediaBytes: Int64 = 220 * 1024 * 1024
    private static let largeAnimated7TV2xThresholdBytes = 300_000
    private static let mediaSessionPoolSize = 4
    private static let transientFailureCooldown: TimeInterval = 15
    private static let permanentFailureCooldown: TimeInterval = 300

    public var onMediaLoaded: (@Sendable (String) -> Void)? {
        get { callbackLock.withLock { $0.handler } }
        set { callbackLock.withLock { $0.handler = newValue } }
    }

    public init(catalogCacheDirectory: URL? = nil, mediaCacheDirectory: URL? = nil) {
        let catalogConfig = URLSessionConfiguration.default
        catalogConfig.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 24 * 1024 * 1024)
        catalogConfig.requestCachePolicy = .useProtocolCachePolicy
        catalogConfig.httpMaximumConnectionsPerHost = 10
        catalogConfig.timeoutIntervalForRequest = 20
        catalogConfig.timeoutIntervalForResource = 45
        self.catalogSession = URLSession(configuration: catalogConfig)

        // Pool of independent HTTP/2 sessions prevents single-TCP-connection head-of-line blocking
        // when downloading bursts of animated 7TV emotes (empirically 4.3x faster p50 on cdn.7tv.app).
        // Flat-file DiskMediaCache replaces URLCache here, avoiding SQLite contention and saving ~32 MB RAM.
        func makeMediaSession(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) -> URLSession {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.urlCache = nil
            cfg.httpCookieStorage = nil
            cfg.httpShouldSetCookies = false
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            cfg.httpMaximumConnectionsPerHost = 6
            cfg.timeoutIntervalForRequest = requestTimeout
            cfg.timeoutIntervalForResource = resourceTimeout
            return URLSession(configuration: cfg)
        }
        self.mediaSessions = (0..<Self.mediaSessionPoolSize).map { _ in
            makeMediaSession(requestTimeout: 15, resourceTimeout: 30)
        }
        // Dedicated uncongested TCP/HTTP2 session reserved exclusively for user-clicked emotes (Emote Inspector).
        self.expressMediaSession = makeMediaSession(requestTimeout: 12, resourceTimeout: 25)

        let defaultBaseCache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("xyz.rituraj.chatframe", isDirectory: true)
        if let catalogCacheDirectory {
            self.catalogCacheDirectory = catalogCacheDirectory
        } else {
            self.catalogCacheDirectory = defaultBaseCache?.appendingPathComponent("CatalogCache", isDirectory: true)
        }
        if let mediaCacheDirectory {
            self.mediaCacheDirectory = mediaCacheDirectory
        } else if let catalogCacheDirectory {
            self.mediaCacheDirectory = catalogCacheDirectory.deletingLastPathComponent().appendingPathComponent("MediaCache", isDirectory: true)
        } else {
            self.mediaCacheDirectory = defaultBaseCache?.appendingPathComponent("MediaCache", isDirectory: true)
        }
    }

    // MARK: - Stale-While-Revalidate Disk Catalog Cache

    /// Synchronously hydrates cached global 7TV/BTTV/FFZ/Twitch emotes and badges from disk so
    /// startup renders emotes immediately at T=0ms while fresh catalogs revalidate in the background.
    @discardableResult
    public func hydrateGlobalsFromDiskIfNeeded() -> Bool {
        let shouldRead: Bool = stateQueue.sync(flags: .barrier) {
            if self.hydratedGlobals || !self.loadedGlobalSources.isEmpty { return false }
            self.hydratedGlobals = true
            return true
        }
        guard shouldRead,
              let fileURL = diskCatalogFileURL(forGlobal: true),
              let cached = readPersistedCatalog(from: fileURL) else {
            return false
        }
        return stateQueue.sync(flags: .barrier) {
            // Only populate sources that haven't already finished fresh network loads.
            var applied = false
            if !self.loadedGlobalSources.contains(.ffz) {
                for emote in cached.thirdPartyEmotes where emote.provider == .ffz {
                    if self.globalEmotes[emote.code] == nil {
                        self.globalEmotes[emote.code] = emote
                        applied = true
                    }
                }
            }
            if !self.loadedGlobalSources.contains(.bttv) {
                for emote in cached.thirdPartyEmotes where emote.provider == .bttv {
                    if self.globalEmotes[emote.code]?.provider != .sevenTV {
                        self.globalEmotes[emote.code] = emote
                        applied = true
                    }
                }
            }
            if !self.loadedGlobalSources.contains(.sevenTV) {
                for emote in cached.thirdPartyEmotes where emote.provider == .sevenTV {
                    self.globalEmotes[emote.code] = emote
                    applied = true
                }
            }
            if !self.loadedGlobalSources.contains(.twitch) {
                for emote in cached.twitchEmotes {
                    self.twitchGlobalEmotes[emote.code] = emote
                    applied = true
                }
            }
            if !self.loadedGlobalSources.contains(.badges) {
                for badge in cached.badges {
                    self.globalBadges[badge.id] = badge
                    applied = true
                }
            }
            return applied
        }
    }

    /// Synchronously hydrates a channel's cached 7TV/BTTV/FFZ/Twitch emotes and badges from disk
    /// before roomID discovery or slow 7TV API responses finish, eliminating cold-start emote pop-in.
    @discardableResult
    public func hydrateChannelCatalogFromDiskIfNeeded(channel: String) -> Bool {
        guard let key = TwitchChannel.validLogin(channel) else { return false }
        let shouldRead: Bool = stateQueue.sync(flags: .barrier) {
            if self.hydratedChannels.contains(key) { return false }
            self.hydratedChannels.insert(key)
            return true
        }
        guard shouldRead,
              let fileURL = diskCatalogFileURL(forChannel: key),
              let cached = readPersistedCatalog(from: fileURL) else {
            return false
        }
        return stateQueue.sync(flags: .barrier) {
            let prefix = "\(key):"
            let loadedSources = self.loadedChannelSources.first(where: { $0.key.hasPrefix(prefix) })?.value ?? []
            var applied = false
            var dict = self.channelEmotes[key] ?? [:]
            if !loadedSources.contains(.ffz) {
                for emote in cached.thirdPartyEmotes where emote.provider == .ffz {
                    if dict[emote.code] == nil {
                        dict[emote.code] = emote
                        applied = true
                    }
                }
            }
            if !loadedSources.contains(.bttv) {
                for emote in cached.thirdPartyEmotes where emote.provider == .bttv {
                    if dict[emote.code]?.provider != .sevenTV {
                        dict[emote.code] = emote
                        applied = true
                    }
                }
            }
            if !loadedSources.contains(.sevenTV) {
                for emote in cached.thirdPartyEmotes where emote.provider == .sevenTV {
                    dict[emote.code] = emote
                    applied = true
                }
            }
            if !dict.isEmpty {
                self.channelEmotes[key] = dict
            }
            if !loadedSources.contains(.twitch) && !cached.twitchEmotes.isEmpty {
                var tDict = self.twitchChannelEmotes[key] ?? [:]
                for emote in cached.twitchEmotes {
                    tDict[emote.code] = emote
                    applied = true
                }
                self.twitchChannelEmotes[key] = tDict
            }
            if !loadedSources.contains(.badges) && !cached.badges.isEmpty {
                var bDict = self.channelBadges[key] ?? [:]
                for badge in cached.badges {
                    bDict[badge.id] = badge
                    applied = true
                }
                self.channelBadges[key] = bDict
            }
            return applied
        }
    }

    private func diskCatalogFileURL(forGlobal: Bool) -> URL? {
        guard forGlobal, let dir = catalogCacheDirectory else { return nil }
        return dir.appendingPathComponent("global.json", isDirectory: false)
    }

    private func diskCatalogFileURL(forChannel login: String) -> URL? {
        guard let clean = TwitchChannel.validLogin(login),
              let dir = catalogCacheDirectory else { return nil }
        return dir.appendingPathComponent("channel_\(clean).json", isDirectory: false)
    }

    private func readPersistedCatalog(from fileURL: URL) -> PersistedCatalog? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int,
              size > 0 && size <= Self.maxDiskCatalogBytes,
              let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(PersistedCatalog.self, from: data),
              decoded.version == Self.diskCatalogVersion,
              Date().timeIntervalSince(decoded.updatedAt) <= Self.diskCatalogMaxAge else {
            return nil
        }
        let validThirdParty = decoded.thirdPartyEmotes.filter { SafeURL.isHTTPOrHTTPS($0.imageURL) }
        let validTwitch = decoded.twitchEmotes.filter { SafeURL.isHTTPOrHTTPS($0.imageURL) }
        let validBadges = decoded.badges.filter { SafeURL.isHTTPOrHTTPS($0.imageURL) }
        return PersistedCatalog(
            version: decoded.version,
            updatedAt: decoded.updatedAt,
            thirdPartyEmotes: validThirdParty,
            twitchEmotes: validTwitch,
            badges: validBadges
        )
    }

    private func persistCatalogAsync(_ catalog: PersistedCatalog, to fileURL: URL?) {
        guard let fileURL, let dir = catalogCacheDirectory else { return }
        catalogDiskQueue.async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let encoded = try JSONEncoder().encode(catalog)
                guard encoded.count <= Self.maxDiskCatalogBytes else { return }
                try encoded.write(to: fileURL, options: .atomic)
                Self.pruneCatalogCacheIfNeeded(in: dir)
            } catch {
                // Best-effort cache persistence; ignore disk errors.
            }
        }
    }

    private static func pruneCatalogCacheIfNeeded(in dir: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let channelFiles = files.filter { $0.lastPathComponent.hasPrefix("channel_") && $0.pathExtension == "json" }
        guard channelFiles.count > maxDiskCatalogFiles else { return }
        let sorted = channelFiles.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for stale in sorted.prefix(channelFiles.count - maxDiskCatalogFiles) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    // MARK: - Synchronous Fast Lookups (Thread-safe concurrent reads)

    public func snapshot(for channel: String) -> ChannelEmoteSnapshot {
        let key = channel.lowercased()
        return stateQueue.sync {
            ChannelEmoteSnapshot(
                globalEmotes: globalEmotes,
                channelEmotes: channelEmotes[key] ?? [:],
                twitchGlobalEmotes: twitchGlobalEmotes,
                twitchChannelEmotes: twitchChannelEmotes[key] ?? [:]
            )
        }
    }

    public func badge(for ref: BadgeReference, channel: String) -> ChatBadge? {
        let key = channel.lowercased()
        return stateQueue.sync {
            channelBadges[key]?[ref.key] ?? globalBadges[ref.key]
        }
    }

    public func cachedMedia(forKey key: String) -> DecodedEmoteMedia? {
        mediaCache.get(key)
    }

    public func cacheStats() -> EmoteCacheStats {
        mediaCache.stats()
    }

    /// Releases decoded RAM frames for emotes unused for more than `maxIdleSeconds` (default 10 minutes).
    @discardableResult
    public func evictIdleMedia(olderThan maxIdleSeconds: TimeInterval = 600) -> Int {
        mediaCache.evictIdleEntries(olderThan: maxIdleSeconds)
    }

    /// Releases all decoded emote CGImage frames from RAM while preserving disk `MediaCache` & `CatalogCache`.
    public func clearDecodedMediaCache() {
        mediaCache.removeAll()
    }

    /// Requests decoded media for an emote or badge URL. Returns immediately if cached, or fetches & decodes asynchronously.
    /// Pass `priority: .userInitiated` (e.g. from Emote Inspector) to jump ahead of background/chat queues via reserved express lanes.
    /// Pass `forceRetry: true` to bypass any negative-failure cooldown and re-fetch immediately.
    public func loadMedia(
        key: String,
        url: URL,
        maxPixelSize: Int = 72,
        priority: EmoteMediaPriority = .normal,
        forceRetry: Bool = false,
        completion: (@Sendable (DecodedEmoteMedia?) -> Void)? = nil
    ) {
        guard SafeURL.isHTTPOrHTTPS(url) else {
            completion?(nil)
            return
        }
        if let existing = mediaCache.get(key) {
            completion?(existing)
            return
        }

        var shouldStartFetch = false
        var shouldPromoteInFlight = false
        var bypassDiskCache = false
        var isNegativelyCached = false
        var hitDuringLock: DecodedEmoteMedia?
        let now = Date()
        stateQueue.sync(flags: .barrier) {
            // Re-check cache inside barrier to avoid TOCTOU double-fetches.
            if let existing = self.mediaCache.get(key) {
                hitDuringLock = existing
                return
            }
            if forceRetry {
                if self.failedMediaUntil.removeValue(forKey: key) != nil {
                    bypassDiskCache = true
                }
            } else if let expiry = self.failedMediaUntil[key] {
                if expiry > now {
                    isNegativelyCached = true
                    return
                } else {
                    self.failedMediaUntil.removeValue(forKey: key)
                }
            }
            if self.inFlightMedia[key] != nil {
                if let completion {
                    self.inFlightMedia[key]?.append(completion)
                }
                let existingPriority = self.inFlightPriorities[key] ?? .normal
                if priority > existingPriority {
                    self.inFlightPriorities[key] = priority
                    shouldPromoteInFlight = true
                }
            } else {
                self.inFlightMedia[key] = completion.map { [$0] } ?? []
                self.inFlightPriorities[key] = priority
                shouldStartFetch = true
            }
        }

        if let hitDuringLock {
            completion?(hitDuringLock)
            return
        }
        if isNegativelyCached {
            completion?(nil)
            return
        }
        if shouldPromoteInFlight {
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                await self.fetchLimiter.promote(key: key, to: priority)
                await self.decodeLimiter.promote(key: key, to: priority)
            }
            return
        }

        guard shouldStartFetch else { return }
        mediaCache.recordMiss()

        let taskPriority: TaskPriority = priority >= .visible ? .userInitiated : .utility
        Task.detached(priority: taskPriority) { [weak self] in
            guard let self else { return }
            let outcome = await self.fetchAndDecodeMedia(
                key: key,
                primaryURL: url,
                maxPixelSize: maxPixelSize,
                priority: priority,
                ignoreLocalCache: bypassDiskCache
            )
            let decoded = outcome.media

            if let decoded {
                self.mediaCache.set(decoded, forKey: key)
            }

            var callbacks: [(@Sendable (DecodedEmoteMedia?) -> Void)] = []
            self.stateQueue.sync(flags: .barrier) {
                callbacks = self.inFlightMedia.removeValue(forKey: key) ?? []
                self.inFlightPriorities.removeValue(forKey: key)
                if decoded == nil {
                    if self.failedMediaUntil.count > 1024 {
                        let cutoff = Date()
                        self.failedMediaUntil = self.failedMediaUntil.filter { $0.value > cutoff }
                    }
                    let ttl = outcome.isPermanentFailure ? Self.permanentFailureCooldown : Self.transientFailureCooldown
                    self.failedMediaUntil[key] = Date().addingTimeInterval(ttl)
                } else {
                    self.failedMediaUntil.removeValue(forKey: key)
                }
            }

            for cb in callbacks {
                cb(decoded)
            }
            if decoded != nil {
                let handler = self.callbackLock.withLock { $0.handler }
                handler?(key)
            }
        }
    }

    private struct MediaFetchOutcome: Sendable {
        let media: DecodedEmoteMedia?
        let isPermanentFailure: Bool
    }

    /// Generates resolution fallback URLs for known emote CDN patterns (`4x/3x → 2x → 1x` and Twitch `3.0 → 2.0 → 1.0`).
    public static func fallbackMediaURLs(for url: URL) -> [URL] {
        var candidates: [URL] = [url]
        let raw = url.absoluteString

        func appendCandidate(_ str: String) {
            guard str != raw,
                  let next = URL(string: str),
                  SafeURL.isHTTPOrHTTPS(next),
                  !candidates.contains(next) else { return }
            candidates.append(next)
        }

        // 7TV & BTTV resolution ladder (e.g. 4x.webp -> 3x.webp -> 2x.webp -> 1x.webp, and gif equivalents)
        let webpLadder = ["/4x.webp", "/3x.webp", "/2x.webp", "/1x.webp"]
        if let idx = webpLadder.firstIndex(where: { raw.hasSuffix($0) }) {
            let prefix = String(raw.dropLast(webpLadder[idx].count))
            for step in webpLadder[(idx + 1)...] {
                appendCandidate(prefix + step)
            }
        }

        let gifLadder = ["/4x.gif", "/3x.gif", "/2x.gif", "/1x.gif"]
        if let idx = gifLadder.firstIndex(where: { raw.hasSuffix($0) }) {
            let prefix = String(raw.dropLast(gifLadder[idx].count))
            for step in gifLadder[(idx + 1)...] {
                appendCandidate(prefix + step)
            }
        }

        // Twitch CDN v2 ladder (/3.0 -> /2.0 -> /1.0)
        let twitchLadder = ["/3.0", "/2.0", "/1.0"]
        if let idx = twitchLadder.firstIndex(where: { raw.hasSuffix($0) }) {
            let prefix = String(raw.dropLast(twitchLadder[idx].count))
            for step in twitchLadder[(idx + 1)...] {
                appendCandidate(prefix + step)
            }
        }

        return candidates
    }

    public static func isPermanentMissingHTTPStatus(_ statusCode: Int) -> Bool {
        statusCode == 404 || statusCode == 410
    }

    public static func isTransientHTTPStatus(_ statusCode: Int) -> Bool {
        statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
    }

    private func currentPriority(forKey key: String, fallback: EmoteMediaPriority) -> EmoteMediaPriority {
        stateQueue.sync { inFlightPriorities[key] ?? fallback }
    }

    private func fetchAndDecodeMedia(
        key: String,
        primaryURL: URL,
        maxPixelSize: Int,
        priority: EmoteMediaPriority,
        ignoreLocalCache: Bool
    ) async -> MediaFetchOutcome {
        let candidates = Self.fallbackMediaURLs(for: primaryURL)
        var sawTransientFailure = false
        var sawPermanentFailure = false

        for candidateURL in candidates {
            // Fast path: flat-file disk cache (Chatterino2 pattern) bypasses network limiters & SQLite completely!
            if !ignoreLocalCache,
               let cachedData = readDiskCachedMedia(for: candidateURL) {
                let effectivePriority = currentPriority(forKey: key, fallback: priority)
                if let decoded = await decodeOffCooperativePool(
                    key: key,
                    data: cachedData,
                    maxPixelSize: maxPixelSize,
                    priority: effectivePriority
                ) {
                    return MediaFetchOutcome(media: decoded, isPermanentFailure: false)
                }
            }

            let maxTransientRetries = 2
            var attempt = 0

            while attempt <= maxTransientRetries {
                if attempt > 0 {
                    // Short exponential backoff with jitter (250-400ms, then 650-950ms) without holding a host slot.
                    let baseMs: UInt64 = attempt == 1 ? 250 : 650
                    let jitterMs = UInt64.random(in: 0...150)
                    try? await Task.sleep(nanoseconds: (baseMs + jitterMs) * 1_000_000)
                }

                let effectivePriority = currentPriority(forKey: key, fallback: priority)
                let fetchResult = await performBoundedFetch(
                    key: key,
                    url: candidateURL,
                    priority: effectivePriority,
                    ignoreLocalCache: ignoreLocalCache || attempt > 0
                )

                switch fetchResult {
                case .data(let data):
                    let decodePriority = currentPriority(forKey: key, fallback: effectivePriority)
                    if let decoded = await decodeOffCooperativePool(
                        key: key,
                        data: data,
                        maxPixelSize: maxPixelSize,
                        priority: decodePriority
                    ) {
                        writeDiskCachedMediaAsync(data, for: candidateURL)
                        return MediaFetchOutcome(media: decoded, isPermanentFailure: false)
                    }
                    // Asset downloaded cleanly but failed to decode; try next resolution fallback if any.
                    sawPermanentFailure = true
                    break
                case .permanentMissing:
                    sawPermanentFailure = true
                    break
                case .transientFailure:
                    sawTransientFailure = true
                    attempt += 1
                    continue
                case .otherFailure:
                    break
                }
                // Break out of retry loop to advance to the next fallback candidate URL.
                break
            }
        }

        return MediaFetchOutcome(
            media: nil,
            isPermanentFailure: sawPermanentFailure && !sawTransientFailure
        )
    }

    private enum FetchAttemptResult: Sendable {
        case data(Data)
        case permanentMissing
        case transientFailure
        case otherFailure
    }

    // MARK: - Flat-File Disk Media Cache (Chatterino2-style lock-free SHA256 cache)

    private func diskMediaFileURL(for url: URL) -> URL? {
        guard let dir = mediaCacheDirectory else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(hex, isDirectory: false)
    }

    private func readDiskCachedMedia(for url: URL) -> Data? {
        guard let fileURL = diskMediaFileURL(for: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int,
              size > 0 && size <= Self.maxMediaBytes,
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return data
    }

    private func writeDiskCachedMediaAsync(_ data: Data, for url: URL) {
        guard !data.isEmpty,
              data.count <= Self.maxMediaBytes,
              let fileURL = diskMediaFileURL(for: url),
              let dir = mediaCacheDirectory else { return }
        let shouldPrune: Bool = mediaDiskWriteCounter.withLock { count in
            count &+= 1
            return (count % 128) == 0
        }
        mediaDiskQueue.async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
                if shouldPrune {
                    Self.pruneMediaCacheIfNeeded(in: dir)
                }
            } catch {
                // Best-effort disk cache; ignore I/O errors.
            }
        }
    }

    private static func pruneMediaCacheIfNeeded(in dir: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var totalBytes: Int64 = 0
        var entries: [(url: URL, date: Date, size: Int64)] = []
        entries.reserveCapacity(urls.count)
        for u in urls {
            guard let vals = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { continue }
            let sz = Int64(vals.fileSize ?? 0)
            totalBytes += sz
            entries.append((u, vals.contentModificationDate ?? .distantPast, sz))
        }
        guard entries.count > maxDiskMediaFiles || totalBytes > maxDiskMediaBytes else { return }
        entries.sort { $0.date < $1.date }
        var remainingCount = entries.count
        var remainingBytes = totalBytes
        for item in entries {
            if remainingCount <= (maxDiskMediaFiles * 3) / 4 && remainingBytes <= (maxDiskMediaBytes * 3) / 4 {
                break
            }
            try? FileManager.default.removeItem(at: item.url)
            remainingCount -= 1
            remainingBytes -= item.size
        }
    }

    private func selectMediaSession(for priority: EmoteMediaPriority) -> URLSession {
        if priority >= .userInitiated {
            return expressMediaSession
        }
        let idx: Int = sessionRoundRobin.withLock { counter in
            let next = counter
            counter &+= 1
            return Int(next % UInt64(mediaSessions.count))
        }
        return mediaSessions[idx]
    }

    private func performURLRequest(
        _ req: URLRequest,
        using targetSession: URLSession,
        taskPriority: Float
    ) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { cont in
            let task = targetSession.dataTask(with: req) { data, response, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let data, let response {
                    cont.resume(returning: (data, response))
                } else {
                    cont.resume(throwing: URLError(.badServerResponse))
                }
            }
            task.priority = taskPriority
            task.resume()
        }
    }

    private func performBoundedFetch(
        key: String,
        url: URL,
        priority: EmoteMediaPriority,
        ignoreLocalCache: Bool
    ) async -> FetchAttemptResult {
        let host = url.host ?? "default"
        await fetchLimiter.acquire(host: host, key: key, priority: priority)

        let activePriority = currentPriority(forKey: key, fallback: priority)
        let targetSession = selectMediaSession(for: activePriority)
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.assumesHTTP3Capable = false

        let result: FetchAttemptResult
        do {
            let (data, response) = try await performURLRequest(
                req,
                using: targetSession,
                taskPriority: activePriority.urlTaskPriority
            )
            guard let http = response as? HTTPURLResponse else {
                result = .transientFailure
                await fetchLimiter.release(host: host)
                return result
            }
            if (200..<300).contains(http.statusCode) {
                result = data.count <= Self.maxMediaBytes ? .data(data) : .otherFailure
            } else if Self.isPermanentMissingHTTPStatus(http.statusCode) {
                result = .permanentMissing
            } else if Self.isTransientHTTPStatus(http.statusCode) {
                result = .transientFailure
            } else {
                result = .otherFailure
            }
        } catch {
            result = .transientFailure
        }

        await fetchLimiter.release(host: host)
        return result
    }

    /// Runs synchronous ImageIO decoding on a dedicated concurrent DispatchQueue capped by `decodeLimiter`
    /// so Swift's cooperative thread pool is never blocked by heavy WebP/GIF frame decoding.
    private func decodeOffCooperativePool(
        key: String,
        data: Data,
        maxPixelSize: Int,
        priority: EmoteMediaPriority
    ) async -> DecodedEmoteMedia? {
        await decodeLimiter.acquire(key: key, priority: priority)
        let decoded: DecodedEmoteMedia? = await withCheckedContinuation { cont in
            let qos: DispatchQoS = priority >= .visible ? .userInitiated : .utility
            decodeQueue.async(qos: qos) {
                let result = AnimatedImageDecoder.decode(data: data, maxPixelSize: maxPixelSize)
                cont.resume(returning: result)
            }
        }
        await decodeLimiter.release()
        return decoded
    }

    /// Creates a Twitch emote object from an IRCv3 emote ID, returning `nil` for invalid/untrusted IDs.
    public static func twitchEmote(id: String, code: String) -> Emote? {
        guard TwitchChannel.isValidEmoteID(id),
              let encodedID = SafeURL.encodePathSegment(id),
              let url = URL(string: "https://static-cdn.jtvnw.net/emoticons/v2/\(encodedID)/default/dark/2.0") else {
            return nil
        }
        let hiRes = URL(string: "https://static-cdn.jtvnw.net/emoticons/v2/\(encodedID)/default/dark/3.0")
        return Emote(
            id: id,
            code: code,
            provider: .twitch,
            imageURL: url,
            highResURL: hiRes,
            isAnimated: false,
            isZeroWidth: false,
            isGlobal: true
        )
    }

    // MARK: - Global Emote & Badge Loading

    public func loadGlobalsIfNeeded() async {
        // Coalesce concurrent callers onto a single in-flight Task and track per-provider completion
        // so a transient 7TV timeout is never permanently masked by BTTV/FFZ succeeding.
        let taskToAwait: Task<Void, Never>? = stateQueue.sync(flags: .barrier) { () -> Task<Void, Never>? in
            let allSources = Set(CatalogSource.allCases)
            if self.loadedGlobalSources == allSources { return nil }
            if let existing = self.inFlightGlobalsTask { return existing }
            let missing = allSources.subtracting(self.loadedGlobalSources)
            let task = Task { [weak self] in
                guard let self else { return }
                async let sevenTV: (emotes: [Emote], done: Bool) = missing.contains(.sevenTV) ? self.fetch7TVGlobalEmotes() : ([], false)
                async let bttv: (emotes: [Emote], done: Bool) = missing.contains(.bttv) ? self.fetchBTTVGlobalEmotes() : ([], false)
                async let ffz: (emotes: [Emote], done: Bool) = missing.contains(.ffz) ? self.fetchFFZGlobalEmotes() : ([], false)
                async let twitchGlobal: (emotes: [Emote], done: Bool) = missing.contains(.twitch) ? self.fetchIVRTwitchGlobalEmotes() : ([], false)
                async let badges: (badges: [String: ChatBadge], done: Bool) = missing.contains(.badges) ? self.fetchIVRGlobalBadges() : ([:], false)

                let (stvRes, bttvRes, ffzRes, twitchRes, badgeRes) = await (sevenTV, bttv, ffz, twitchGlobal, badges)

                let catalogToPersist: PersistedCatalog? = self.stateQueue.sync(flags: .barrier) {
                    // Replace stale entries for providers that just finished fresh fetches,
                    // while keeping disk-hydrated entries for any provider that failed transiently.
                    if ffzRes.done {
                        self.globalEmotes = self.globalEmotes.filter { $0.value.provider != .ffz }
                    }
                    if bttvRes.done {
                        self.globalEmotes = self.globalEmotes.filter { $0.value.provider != .bttv }
                    }
                    if stvRes.done {
                        self.globalEmotes = self.globalEmotes.filter { $0.value.provider != .sevenTV }
                    }

                    // Precedence: 7TV > BTTV > FFZ (standard Chatterino feel)
                    for emote in ffzRes.emotes where self.globalEmotes[emote.code]?.provider != .sevenTV && self.globalEmotes[emote.code]?.provider != .bttv {
                        self.globalEmotes[emote.code] = emote
                    }
                    for emote in bttvRes.emotes where self.globalEmotes[emote.code]?.provider != .sevenTV {
                        self.globalEmotes[emote.code] = emote
                    }
                    for emote in stvRes.emotes { self.globalEmotes[emote.code] = emote }
                    if twitchRes.done {
                        self.twitchGlobalEmotes.removeAll(keepingCapacity: true)
                        for emote in twitchRes.emotes { self.twitchGlobalEmotes[emote.code] = emote }
                    }
                    if badgeRes.done {
                        self.globalBadges.removeAll(keepingCapacity: true)
                        for (k, v) in badgeRes.badges { self.globalBadges[k] = v }
                    }

                    if stvRes.done { self.loadedGlobalSources.insert(.sevenTV) }
                    if bttvRes.done { self.loadedGlobalSources.insert(.bttv) }
                    if ffzRes.done { self.loadedGlobalSources.insert(.ffz) }
                    if twitchRes.done { self.loadedGlobalSources.insert(.twitch) }
                    if badgeRes.done { self.loadedGlobalSources.insert(.badges) }
                    self.inFlightGlobalsTask = nil

                    let anyDone = stvRes.done || bttvRes.done || ffzRes.done || twitchRes.done || badgeRes.done
                    guard anyDone else { return nil }
                    return PersistedCatalog(
                        version: Self.diskCatalogVersion,
                        updatedAt: Date(),
                        thirdPartyEmotes: Array(self.globalEmotes.values),
                        twitchEmotes: Array(self.twitchGlobalEmotes.values),
                        badges: Array(self.globalBadges.values)
                    )
                }
                if let catalogToPersist {
                    self.persistCatalogAsync(catalogToPersist, to: self.diskCatalogFileURL(forGlobal: true))
                }
            }
            self.inFlightGlobalsTask = task
            return task
        }
        await taskToAwait?.value
    }

    /// Loads channel-specific Twitch, 7TV, BTTV, FFZ emotes and Twitch channel badges using roomID.
    /// Returns `true` if all providers completed (200 or permanent 404); `false` if any provider had a transient failure and should be retried.
    @discardableResult
    public func loadChannelResources(channel: String, roomID: String) async -> Bool {
        let key = TwitchChannel.normalize(channel)
        guard !key.isEmpty, TwitchChannel.isValidRoomID(roomID) else { return true }
        let loadKey = "\(key):\(roomID)"

        let taskToAwait: Task<Bool, Never>? = stateQueue.sync(flags: .barrier) { () -> Task<Bool, Never>? in
            let allSources = Set(CatalogSource.allCases)
            let alreadyLoaded = self.loadedChannelSources[loadKey] ?? []
            if alreadyLoaded == allSources { return nil }
            if let existing = self.inFlightChannelTasks[loadKey] { return existing }
            let missing = allSources.subtracting(alreadyLoaded)
            let task = Task { [weak self] () -> Bool in
                guard let self else { return true }
                async let sevenTV: (emotes: [Emote], done: Bool) = missing.contains(.sevenTV) ? self.fetch7TVChannelEmotes(roomID: roomID) : ([], false)
                async let bttv: (emotes: [Emote], done: Bool) = missing.contains(.bttv) ? self.fetchBTTVChannelEmotes(roomID: roomID) : ([], false)
                async let ffz: (emotes: [Emote], done: Bool) = missing.contains(.ffz) ? self.fetchFFZChannelEmotes(roomID: roomID) : ([], false)
                async let twitchCh: (emotes: [Emote], done: Bool) = missing.contains(.twitch) ? self.fetchIVRTwitchChannelEmotes(channel: key) : ([], false)
                async let badges: (badges: [String: ChatBadge], done: Bool) = missing.contains(.badges) ? self.fetchIVRChannelBadges(roomID: roomID) : ([:], false)

                let (stvRes, bttvRes, ffzRes, twitchRes, badgeRes) = await (sevenTV, bttv, ffz, twitchCh, badges)

                let (allDone, catalogToPersist): (Bool, PersistedCatalog?) = self.stateQueue.sync(flags: .barrier) {
                    var dict = self.channelEmotes[key] ?? [:]
                    if ffzRes.done {
                        dict = dict.filter { $0.value.provider != .ffz }
                    }
                    if bttvRes.done {
                        dict = dict.filter { $0.value.provider != .bttv }
                    }
                    if stvRes.done {
                        dict = dict.filter { $0.value.provider != .sevenTV }
                    }

                    for emote in ffzRes.emotes where dict[emote.code]?.provider != .sevenTV && dict[emote.code]?.provider != .bttv {
                        dict[emote.code] = emote
                    }
                    for emote in bttvRes.emotes where dict[emote.code]?.provider != .sevenTV {
                        dict[emote.code] = emote
                    }
                    for emote in stvRes.emotes { dict[emote.code] = emote }
                    self.channelEmotes[key] = dict

                    if twitchRes.done {
                        var tDict: [String: Emote] = [:]
                        for emote in twitchRes.emotes { tDict[emote.code] = emote }
                        self.twitchChannelEmotes[key] = tDict
                    }

                    if badgeRes.done {
                        var chBadges: [String: ChatBadge] = [:]
                        for (bk, bv) in badgeRes.badges { chBadges[bk] = bv }
                        self.channelBadges[key] = chBadges
                    }

                    var completed = self.loadedChannelSources[loadKey] ?? []
                    if stvRes.done { completed.insert(.sevenTV) }
                    if bttvRes.done { completed.insert(.bttv) }
                    if ffzRes.done { completed.insert(.ffz) }
                    if twitchRes.done { completed.insert(.twitch) }
                    if badgeRes.done { completed.insert(.badges) }
                    self.loadedChannelSources[loadKey] = completed
                    self.inFlightChannelTasks.removeValue(forKey: loadKey)

                    let anyDone = stvRes.done || bttvRes.done || ffzRes.done || twitchRes.done || badgeRes.done
                    let persisted: PersistedCatalog? = anyDone ? PersistedCatalog(
                        version: Self.diskCatalogVersion,
                        updatedAt: Date(),
                        thirdPartyEmotes: Array(dict.values),
                        twitchEmotes: Array((self.twitchChannelEmotes[key] ?? [:]).values),
                        badges: Array((self.channelBadges[key] ?? [:]).values)
                    ) : nil
                    return (completed == allSources, persisted)
                }
                if let catalogToPersist {
                    self.persistCatalogAsync(catalogToPersist, to: self.diskCatalogFileURL(forChannel: key))
                }
                return allDone
            }
            self.inFlightChannelTasks[loadKey] = task
            return task
        }
        return await taskToAwait?.value ?? true
    }

    // MARK: - 7TV v3 API

    private func fetch7TVGlobalEmotes() async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://7tv.io/v3/emote-sets/global") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            return (parse7TVEmoteSet(data: data, isGlobal: true), true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func fetch7TVChannelEmotes(roomID: String) async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://7tv.io/v3/users/twitch/\(roomID)") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let emoteSet = root["emote_set"] as? [String: Any],
                  let emotesArray = emoteSet["emotes"] as? [[String: Any]] else {
                return ([], true)
            }
            return (parse7TVEmoteList(emotesArray, isGlobal: false), true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func parse7TVEmoteSet(data: Data, isGlobal: Bool) -> [Emote] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let emotesArray = root["emotes"] as? [[String: Any]] else {
            return []
        }
        return parse7TVEmoteList(emotesArray, isGlobal: isGlobal)
    }

    private func parse7TVEmoteList(_ items: [[String: Any]], isGlobal: Bool) -> [Emote] {
        var result: [Emote] = []
        result.reserveCapacity(items.count)

        for item in items {
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String else { continue }
            let flags = item["flags"] as? Int ?? 0
            let dataObj = item["data"] as? [String: Any]
            let dataFlags = dataObj?["flags"] as? Int ?? 0
            let isZeroWidth = ((flags | dataFlags) & 256) != 0
            let isAnimated = dataObj?["animated"] as? Bool ?? false

            var aspectRatio = 1.0
            var hostURL = "https://cdn.7tv.app/emote/\(id)"
            var fileName = "2x.webp"
            var hiFileName: String? = nil

            if let host = dataObj?["host"] as? [String: Any],
               let rawHostURL = host["url"] as? String {
                hostURL = rawHostURL.hasPrefix("//") ? "https:\(rawHostURL)" : rawHostURL
                if let files = host["files"] as? [[String: Any]] {
                    let webpFiles = files.filter {
                        ($0["format"] as? String)?.uppercased() == "WEBP"
                            || (($0["name"] as? String)?.hasSuffix(".webp") == true)
                    }
                    let candidates = webpFiles.isEmpty ? files : webpFiles
                    let file2x = candidates.first { ($0["name"] as? String) == "2x.webp" }
                        ?? files.first { ($0["name"] as? String) == "2x.gif" }
                    let file1x = candidates.first { ($0["name"] as? String) == "1x.webp" }
                        ?? files.first { ($0["name"] as? String) == "1x.gif" }

                    // For giant multi-hundred-frame animated emotes (e.g. 800KB+ at 2x), prefer 1x.webp
                    // in the 25pt chat line while keeping 3x/2x for the Emote Inspector popover.
                    let chosen: [String: Any]?
                    if isAnimated,
                       let f2 = file2x,
                       let f1 = file1x,
                       let size2 = f2["size"] as? Int,
                       size2 > Self.largeAnimated7TV2xThresholdBytes,
                       let size1 = f1["size"] as? Int,
                       size1 > 0 && size1 < size2 {
                        chosen = f1
                    } else {
                        chosen = file2x ?? file1x ?? candidates.first
                    }

                    if let chosen, let chosenName = chosen["name"] as? String {
                        fileName = chosenName
                        let w = chosen["width"] as? Double ?? 28
                        let h = chosen["height"] as? Double ?? 28
                        if h > 0 { aspectRatio = w / h }
                    }
                    let hiChoice = candidates.first { ($0["name"] as? String) == "3x.webp" }
                        ?? candidates.first { ($0["name"] as? String) == "4x.webp" }
                        ?? file2x
                        ?? files.first { ($0["name"] as? String) == "3x.gif" }
                    hiFileName = (hiChoice?["name"] as? String) ?? fileName
                }
            }

            guard let url = SafeURL.httpsURL(from: "\(hostURL)/\(fileName)") else { continue }
            let hiURL = SafeURL.httpsURL(from: "\(hostURL)/\(hiFileName ?? fileName)")

            result.append(Emote(
                id: id,
                code: name,
                provider: .sevenTV,
                imageURL: url,
                highResURL: hiURL,
                isAnimated: isAnimated,
                isZeroWidth: isZeroWidth,
                isGlobal: isGlobal,
                aspectRatio: aspectRatio
            ))
        }
        return result
    }

    // MARK: - BTTV v3 API

    private func fetchBTTVGlobalEmotes() async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://api.betterttv.net/3/cached/emotes/global") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return ([], true) }
            return (parseBTTVList(items, isGlobal: true), true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func fetchBTTVChannelEmotes(roomID: String) async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://api.betterttv.net/3/cached/users/twitch/\(roomID)") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], true) }
            var emotes: [Emote] = []
            if let channel = root["channelEmotes"] as? [[String: Any]] {
                emotes.append(contentsOf: parseBTTVList(channel, isGlobal: false))
            }
            if let shared = root["sharedEmotes"] as? [[String: Any]] {
                emotes.append(contentsOf: parseBTTVList(shared, isGlobal: false))
            }
            return (emotes, true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func parseBTTVList(_ items: [[String: Any]], isGlobal: Bool) -> [Emote] {
        var result: [Emote] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let id = item["id"] as? String,
                  TwitchChannel.isValidEmoteID(id),
                  let code = item["code"] as? String else { continue }
            let animated = item["animated"] as? Bool ?? ((item["imageType"] as? String) == "gif")
            guard let encodedID = SafeURL.encodePathSegment(id),
                  let url = URL(string: "https://cdn.betterttv.net/emote/\(encodedID)/2x.webp"),
                  let hiURL = URL(string: "https://cdn.betterttv.net/emote/\(encodedID)/3x.webp") else { continue }
            result.append(Emote(
                id: id,
                code: code,
                provider: .bttv,
                imageURL: url,
                highResURL: hiURL,
                isAnimated: animated,
                isZeroWidth: false,
                isGlobal: isGlobal
            ))
        }
        return result
    }

    // MARK: - FFZ v1 API

    private func fetchFFZGlobalEmotes() async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://api.frankerfacez.com/v1/set/global") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let defaultSets = root["default_sets"] as? [Int],
                  let sets = root["sets"] as? [String: Any] else {
                return ([], true)
            }
            var emotes: [Emote] = []
            for setID in defaultSets {
                if let setObj = sets["\(setID)"] as? [String: Any],
                   let emoticons = setObj["emoticons"] as? [[String: Any]] {
                    emotes.append(contentsOf: parseFFZList(emoticons, isGlobal: true))
                }
            }
            return (emotes, true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func fetchFFZChannelEmotes(roomID: String) async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://api.frankerfacez.com/v1/room/id/\(roomID)") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sets = root["sets"] as? [String: Any] else {
                return ([], true)
            }
            var emotes: [Emote] = []
            for (_, value) in sets {
                if let setObj = value as? [String: Any],
                   let emoticons = setObj["emoticons"] as? [[String: Any]] {
                    emotes.append(contentsOf: parseFFZList(emoticons, isGlobal: false))
                }
            }
            return (emotes, true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func parseFFZList(_ items: [[String: Any]], isGlobal: Bool) -> [Emote] {
        var result: [Emote] = []
        for item in items {
            guard let idNum = item["id"] as? Int,
                  let name = item["name"] as? String else { continue }
            let animatedURLs = item["animated"] as? [String: String]
            let isAnimated = animatedURLs?.isEmpty == false
            let urls = (isAnimated ? animatedURLs : nil) ?? (item["urls"] as? [String: String]) ?? [:]
            guard let rawURL = urls["2"] ?? urls["4"] ?? urls["1"],
                  let url = SafeURL.httpsURL(from: rawURL) else { continue }
            let w = item["width"] as? Double ?? 28
            let h = item["height"] as? Double ?? 28
            let ratio = h > 0 ? w / h : 1.0
            result.append(Emote(
                id: "\(idNum)",
                code: name,
                provider: .ffz,
                imageURL: url,
                isAnimated: isAnimated,
                isZeroWidth: false,
                isGlobal: isGlobal,
                aspectRatio: ratio
            ))
        }
        return result
    }

    // MARK: - IVR Twitch Channel & Global Emotes API

    private func fetchIVRTwitchChannelEmotes(channel: String) async -> (emotes: [Emote], done: Bool) {
        guard let clean = TwitchChannel.validLogin(channel),
              let encoded = SafeURL.encodePathSegment(clean),
              let url = URL(string: "https://api.ivr.fi/v2/twitch/emotes/channel/\(encoded)") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            return (Self.parseIVRTwitchChannelEmotes(data: data), true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    private func fetchIVRTwitchGlobalEmotes() async -> (emotes: [Emote], done: Bool) {
        guard let url = URL(string: "https://api.ivr.fi/v2/twitch/emotes/sets?set_id=0") else { return ([], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            return (Self.parseIVRTwitchEmoteSets(data: data, isGlobal: true), true)
        case .notFound:
            return ([], true)
        case .transientFailure:
            return ([], false)
        }
    }

    public static func parseIVRTwitchChannelEmotes(data: Data) -> [Emote] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var rawItems: [[String: Any]] = []
        if let local = root["localEmotes"] as? [[String: Any]] {
            rawItems.append(contentsOf: local)
        }
        if let subProducts = root["subProducts"] as? [[String: Any]] {
            for prod in subProducts {
                if let emotes = prod["emotes"] as? [[String: Any]] {
                    rawItems.append(contentsOf: emotes)
                }
            }
        }
        if let bits = root["bitEmotes"] as? [[String: Any]] {
            rawItems.append(contentsOf: bits)
        }
        return parseIVRTwitchEmoteArray(rawItems, isGlobal: false)
    }

    public static func parseIVRTwitchEmoteSets(data: Data, isGlobal: Bool) -> [Emote] {
        guard let sets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        var rawItems: [[String: Any]] = []
        for setObj in sets {
            if let list = setObj["emoteList"] as? [[String: Any]] {
                rawItems.append(contentsOf: list)
            }
        }
        return parseIVRTwitchEmoteArray(rawItems, isGlobal: isGlobal)
    }

    private static func parseIVRTwitchEmoteArray(_ items: [[String: Any]], isGlobal: Bool) -> [Emote] {
        var seen = Set<String>()
        var result: [Emote] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let id = item["id"] as? String,
                  TwitchChannel.isValidEmoteID(id),
                  let code = item["code"] as? String,
                  seen.insert(code).inserted,
                  let encodedID = SafeURL.encodePathSegment(id),
                  let url = URL(string: "https://static-cdn.jtvnw.net/emoticons/v2/\(encodedID)/default/dark/2.0") else {
                continue
            }
            let hiURL = URL(string: "https://static-cdn.jtvnw.net/emoticons/v2/\(encodedID)/default/dark/3.0")
            let assetType = (item["assetType"] as? String)?.uppercased() ?? ""
            let isAnimated = (assetType == "ANIMATED")
            result.append(Emote(
                id: id,
                code: code,
                provider: .twitch,
                imageURL: url,
                highResURL: hiURL,
                isAnimated: isAnimated,
                isZeroWidth: false,
                isGlobal: isGlobal
            ))
        }
        return result
    }

    // MARK: - IVR Twitch Badges API

    private func fetchIVRGlobalBadges() async -> (badges: [String: ChatBadge], done: Bool) {
        guard let url = URL(string: "https://api.ivr.fi/v2/twitch/badges/global") else { return ([:], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            return (parseIVRBadges(data: data), true)
        case .notFound:
            return ([:], true)
        case .transientFailure:
            return ([:], false)
        }
    }

    private func fetchIVRChannelBadges(roomID: String) async -> (badges: [String: ChatBadge], done: Bool) {
        guard let url = URL(string: "https://api.ivr.fi/v2/twitch/badges/channel?id=\(roomID)") else { return ([:], true) }
        switch await fetchJSONData(url) {
        case .data(let data):
            return (parseIVRBadges(data: data), true)
        case .notFound:
            return ([:], true)
        case .transientFailure:
            return ([:], false)
        }
    }

    private func parseIVRBadges(data: Data) -> [String: ChatBadge] {
        guard let sets = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return [:]
        }
        var dict: [String: ChatBadge] = [:]
        for set in sets {
            guard let setID = set["set_id"] as? String,
                  let versions = set["versions"] as? [[String: Any]] else { continue }
            for v in versions {
                guard let versionID = v["id"] as? String,
                      let imgStr = (v["image_url_2x"] as? String) ?? (v["image_url_1x"] as? String),
                      let imgURL = SafeURL.httpsURL(from: imgStr) else { continue }
                let title = (v["title"] as? String) ?? setID
                let badge = ChatBadge(setID: setID, version: versionID, title: title, imageURL: imgURL)
                dict[badge.id] = badge
            }
        }
        return dict
    }

    private enum JSONFetchResult: Sendable {
        case data(Data)
        case notFound
        case transientFailure
    }

    private func fetchJSONData(_ url: URL) async -> JSONFetchResult {
        let maxRetries = 2
        for attempt in 0...maxRetries {
            if attempt > 0 {
                let baseMs: UInt64 = attempt == 1 ? 450 : 1200
                let jitterMs = UInt64.random(in: 0...250)
                try? await Task.sleep(nanoseconds: (baseMs + jitterMs) * 1_000_000)
            }
            var req = URLRequest(url: url)
            // Always respect HTTP caching headers for dynamic emote/badge catalog JSON rather than serving stale cache forever.
            req.cachePolicy = attempt == 0 ? .useProtocolCachePolicy : .reloadIgnoringLocalCacheData
            req.timeoutInterval = 25
            req.assumesHTTP3Capable = false
            req.setValue("ChatFrame-macOS/1.0", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await catalogSession.data(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                if (200..<300).contains(http.statusCode), data.count <= Self.maxJSONBytes {
                    return .data(data)
                }
                if Self.isPermanentMissingHTTPStatus(http.statusCode) {
                    return .notFound
                }
                if !Self.isTransientHTTPStatus(http.statusCode) {
                    return .transientFailure
                }
            } catch {
                continue
            }
        }
        return .transientFailure
    }
}
