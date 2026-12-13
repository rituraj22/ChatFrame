import Foundation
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
        var prev: Node?
        var next: Node?

        init(key: String, value: DecodedEmoteMedia, cost: Int) {
            self.key = key
            self.value = value
            self.cost = cost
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

    init(maxCount: Int = 2400, maxBytes: Int = 140 * 1024 * 1024) {
        self.maxCount = maxCount
        self.maxBytes = maxBytes
    }

    func get(_ key: String) -> DecodedEmoteMedia? {
        lock.withLock { state in
            guard let node = state.map[key] else { return nil }
            state.hits += 1
            moveToHead(node, state: &state)
            return node.value
        }
    }

    func recordMiss() {
        lock.withLock { $0.misses += 1 }
    }

    func set(_ value: DecodedEmoteMedia, forKey key: String) {
        let cost = value.estimatedMemoryBytes
        lock.withLock { state in
            if let existing = state.map[key] {
                state.totalBytes -= existing.cost
                existing.value = value
                existing.cost = cost
                state.totalBytes += cost
                moveToHead(existing, state: &state)
            } else {
                let node = Node(key: key, value: value, cost: cost)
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

/// Cooperative concurrency limiter with zero thread blocking.
private actor AsyncConcurrencyLimiter {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.available = max(1, limit)
    }

    func acquire() async {
        if available > 0 {
            available -= 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            available += 1
        }
    }
}

/// Bounds concurrent in-flight network downloads per CDN host (e.g. cdn.7tv.app, static-cdn.jtvnw.net)
/// so burst channel joins and emote picker scrolls never saturate connections or trip 429s/timeouts.
private actor PerHostConcurrencyLimiter {
    private let maxPerHost: Int
    private var activeCounts: [String: Int] = [:]
    private var waitersByHost: [String: [CheckedContinuation<Void, Never>]] = [:]

    init(maxPerHost: Int) {
        self.maxPerHost = max(1, maxPerHost)
    }

    func acquire(host: String) async {
        let key = host.lowercased()
        let current = activeCounts[key] ?? 0
        if current < maxPerHost {
            activeCounts[key] = current + 1
            return
        }
        await withCheckedContinuation { cont in
            waitersByHost[key, default: []].append(cont)
        }
    }

    func release(host: String) {
        let key = host.lowercased()
        if var queue = waitersByHost[key], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                waitersByHost.removeValue(forKey: key)
            } else {
                waitersByHost[key] = queue
            }
            next.resume()
        } else {
            let current = activeCounts[key] ?? 0
            if current <= 1 {
                activeCounts.removeValue(forKey: key)
            } else {
                activeCounts[key] = current - 1
            }
        }
    }
}

/// Manages fetching, caching, and decoding of Twitch, 7TV, BTTV, FFZ emotes and Twitch badges.
public final class EmoteManager: @unchecked Sendable {
    public static let shared = EmoteManager()

    private let session: URLSession
    private let mediaCache = EmoteMediaLRUCache(maxCount: 2400, maxBytes: 140 * 1024 * 1024)
    private let stateQueue = DispatchQueue(label: "com.chatter.emotemanager.state", attributes: .concurrent)

    private var globalEmotes: [String: Emote] = [:]
    private var channelEmotes: [String: [String: Emote]] = [:] // channelLogin -> [code: Emote]
    private var twitchGlobalEmotes: [String: Emote] = [:]
    private var twitchChannelEmotes: [String: [String: Emote]] = [:]
    private var globalBadges: [String: ChatBadge] = [:]        // "setID/version" -> ChatBadge
    private var channelBadges: [String: [String: ChatBadge]] = [:]

    private enum CatalogSource: Hashable, CaseIterable {
        case sevenTV, bttv, ffz, twitch, badges
    }

    private var loadedChannelSources: [String: Set<CatalogSource>] = [:]
    private var inFlightChannelTasks: [String: Task<Bool, Never>] = [:]
    private var loadedGlobalSources: Set<CatalogSource> = []
    private var inFlightGlobalsTask: Task<Void, Never>?

    private var inFlightMedia: [String: [(@Sendable (DecodedEmoteMedia?) -> Void)]] = [:]
    /// Concrete struct wrapper prevents Swift's generic `inout` reabstraction thunk accumulation
    /// when storing a function type directly as `OSAllocatedUnfairLock<State>`'s `State`.
    private struct MediaLoadedCallbackState: Sendable {
        var handler: (@Sendable (String) -> Void)?
    }

    /// Negative cache for failed/404 CDN assets so we never hammer retries or flicker on broken URLs.
    private var failedMediaUntil: [String: Date] = [:]
    private let callbackLock = OSAllocatedUnfairLock(initialState: MediaLoadedCallbackState())
    private let fetchLimiter = PerHostConcurrencyLimiter(maxPerHost: 10)
    private let decodeLimiter = AsyncConcurrencyLimiter(limit: 3)
    private let decodeQueue = DispatchQueue(
        label: "xyz.rituraj.chatframe.emote.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static let maxJSONBytes = 16 * 1024 * 1024
    private static let maxMediaBytes = 12 * 1024 * 1024
    private static let transientFailureCooldown: TimeInterval = 15
    private static let permanentFailureCooldown: TimeInterval = 300

    public var onMediaLoaded: (@Sendable (String) -> Void)? {
        get { callbackLock.withLock { $0.handler } }
        set { callbackLock.withLock { $0.handler = newValue } }
    }

    public init() {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 128 * 1024 * 1024)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.httpMaximumConnectionsPerHost = 10
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 45
        self.session = URLSession(configuration: config)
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

    /// Requests decoded media for an emote or badge URL. Returns immediately if cached, or fetches & decodes asynchronously.
    /// Pass `forceRetry: true` (e.g. from Emote Inspector) to bypass any negative-failure cooldown and re-fetch immediately.
    public func loadMedia(
        key: String,
        url: URL,
        maxPixelSize: Int = 72,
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
                self.failedMediaUntil.removeValue(forKey: key)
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
            } else {
                self.inFlightMedia[key] = completion.map { [$0] } ?? []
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

        guard shouldStartFetch else { return }
        mediaCache.recordMiss()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let outcome = await self.fetchAndDecodeMedia(primaryURL: url, maxPixelSize: maxPixelSize, ignoreLocalCache: forceRetry)
            let decoded = outcome.media

            if let decoded {
                self.mediaCache.set(decoded, forKey: key)
            }

            var callbacks: [(@Sendable (DecodedEmoteMedia?) -> Void)] = []
            self.stateQueue.sync(flags: .barrier) {
                callbacks = self.inFlightMedia.removeValue(forKey: key) ?? []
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

    private func fetchAndDecodeMedia(primaryURL: URL, maxPixelSize: Int, ignoreLocalCache: Bool) async -> MediaFetchOutcome {
        let candidates = Self.fallbackMediaURLs(for: primaryURL)
        var sawTransientFailure = false
        var sawPermanentFailure = false

        for candidateURL in candidates {
            let maxTransientRetries = 2
            var attempt = 0

            while attempt <= maxTransientRetries {
                if attempt > 0 {
                    // Short exponential backoff with jitter (250-400ms, then 650-950ms) without holding a host slot.
                    let baseMs: UInt64 = attempt == 1 ? 250 : 650
                    let jitterMs = UInt64.random(in: 0...150)
                    try? await Task.sleep(nanoseconds: (baseMs + jitterMs) * 1_000_000)
                }

                let fetchResult = await performBoundedFetch(
                    url: candidateURL,
                    ignoreLocalCache: ignoreLocalCache || attempt > 0
                )

                switch fetchResult {
                case .data(let data):
                    if let decoded = await decodeOffCooperativePool(data: data, maxPixelSize: maxPixelSize) {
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

    private func performBoundedFetch(url: URL, ignoreLocalCache: Bool) async -> FetchAttemptResult {
        let host = url.host ?? "default"
        await fetchLimiter.acquire(host: host)

        var req = URLRequest(url: url)
        req.cachePolicy = ignoreLocalCache ? .reloadIgnoringLocalCacheData : .returnCacheDataElseLoad

        let result: FetchAttemptResult
        do {
            let (data, response) = try await session.data(for: req)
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
    private func decodeOffCooperativePool(data: Data, maxPixelSize: Int) async -> DecodedEmoteMedia? {
        await decodeLimiter.acquire()
        let decoded: DecodedEmoteMedia? = await withCheckedContinuation { cont in
            decodeQueue.async {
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

                self.stateQueue.sync(flags: .barrier) {
                    // Precedence: 7TV > BTTV > FFZ (standard Chatterino feel)
                    for emote in ffzRes.emotes where self.globalEmotes[emote.code]?.provider != .sevenTV && self.globalEmotes[emote.code]?.provider != .bttv {
                        self.globalEmotes[emote.code] = emote
                    }
                    for emote in bttvRes.emotes where self.globalEmotes[emote.code]?.provider != .sevenTV {
                        self.globalEmotes[emote.code] = emote
                    }
                    for emote in stvRes.emotes { self.globalEmotes[emote.code] = emote }
                    for emote in twitchRes.emotes { self.twitchGlobalEmotes[emote.code] = emote }
                    for (k, v) in badgeRes.badges { self.globalBadges[k] = v }

                    if stvRes.done { self.loadedGlobalSources.insert(.sevenTV) }
                    if bttvRes.done { self.loadedGlobalSources.insert(.bttv) }
                    if ffzRes.done { self.loadedGlobalSources.insert(.ffz) }
                    if twitchRes.done { self.loadedGlobalSources.insert(.twitch) }
                    if badgeRes.done { self.loadedGlobalSources.insert(.badges) }
                    self.inFlightGlobalsTask = nil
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

                return self.stateQueue.sync(flags: .barrier) {
                    var dict = self.channelEmotes[key] ?? [:]
                    for emote in ffzRes.emotes where dict[emote.code]?.provider != .sevenTV && dict[emote.code]?.provider != .bttv {
                        dict[emote.code] = emote
                    }
                    for emote in bttvRes.emotes where dict[emote.code]?.provider != .sevenTV {
                        dict[emote.code] = emote
                    }
                    for emote in stvRes.emotes { dict[emote.code] = emote }
                    self.channelEmotes[key] = dict

                    if !twitchRes.emotes.isEmpty {
                        var tDict = self.twitchChannelEmotes[key] ?? [:]
                        for emote in twitchRes.emotes { tDict[emote.code] = emote }
                        self.twitchChannelEmotes[key] = tDict
                    }

                    if !badgeRes.badges.isEmpty {
                        var chBadges = self.channelBadges[key] ?? [:]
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
                    return completed == allSources
                }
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
                    let webp2x = files.first { ($0["name"] as? String) == "2x.webp" }
                        ?? files.first { ($0["name"] as? String) == "2x.gif" }
                        ?? files.first { ($0["name"] as? String) == "1x.webp" }
                        ?? files.first
                    if let chosen = webp2x, let chosenName = chosen["name"] as? String {
                        fileName = chosenName
                        let w = chosen["width"] as? Double ?? 28
                        let h = chosen["height"] as? Double ?? 28
                        if h > 0 { aspectRatio = w / h }
                    }
                    let hiChoice = files.first { ($0["name"] as? String) == "3x.webp" }
                        ?? files.first { ($0["name"] as? String) == "4x.webp" }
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
            req.setValue("ChatFrame-macOS/1.0", forHTTPHeaderField: "User-Agent")
            req.setValue("gzip, deflate, br", forHTTPHeaderField: "Accept-Encoding")
            do {
                let (data, response) = try await session.data(for: req)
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
