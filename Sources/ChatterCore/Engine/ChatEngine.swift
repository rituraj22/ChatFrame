import Foundation
import Combine
#if canImport(AppKit)
import AppKit
#endif

/// Isolated 1Hz telemetry object so PerformanceHUDView updates never re-render chat splits or tabs.
@MainActor
public final class EngineMetrics: ObservableObject {
    @Published public var messagesPerSecond: Double = 0
    @Published public var totalBufferedMessages: Int = 0
    public init() {}
}

/// Isolated 1Hz chat pulse store so Hype/Combo badge updates never rebuild `ChatSplitView.body`.
@MainActor
public final class ChannelPulseStore: ObservableObject {
    @Published public var snapshot: ChannelPulseSnapshot = .quiet
    public var isPopoverOpen: Bool = false
    public init() {}
}

/// Isolated background-logging counters so headless IRC disk writes never fire
/// `ChatEngine.objectWillChange` into mounted hidden windows.
@MainActor
public final class BackgroundLoggingStats: ObservableObject {
    @Published public var loggedCounts: [String: Int] = [:]
    @Published public var totalLogged: Int = 0
    public init() {}
}

/// Describes the exact delta from the latest ChannelModel mutation for O(delta) incremental NSTableView updates.
public struct ChannelUpdateDelta: Sendable, Equatable {
    public let revision: UInt64
    public let evictedFromStart: Int
    public let insertedAtEnd: Int
    public let requiresFullReload: Bool
    public let modifiedRows: [Int]

    public static let empty = ChannelUpdateDelta(revision: 0, evictedFromStart: 0, insertedAtEnd: 0, requiresFullReload: false, modifiedRows: [])
}

/// Observable state for a single chat channel (messages ring buffer, room state, live stream metadata, unread counts).
@MainActor
public final class ChannelModel: ObservableObject, Identifiable {
    public let id: String // normalized channel name ("xqc", "demo", "/mentions")
    public let kind: ChannelKind

    public private(set) var messages: RingBuffer<ChatMessage>
    /// Monotonic revision & delta bumped whenever messages append/modify/clear — delivered directly
    /// to AppKit chat feeds via `messageUpdates` so live chat ticks never trigger SwiftUI body rebuilds.
    public private(set) var revision: UInt64 = 0
    public let messageUpdates = PassthroughSubject<UInt64, Never>()
    public private(set) var lastDelta: ChannelUpdateDelta = .empty
    @Published public var roomState: RoomState = RoomState()
    @Published public var streamInfo: StreamInfo = StreamInfo()
    @Published public var unreadCount: Int = 0
    @Published public var mentionCount: Int = 0
    @Published public var isJoined: Bool = false
    @Published public var isSyncingHistory: Bool = false
    /// Isolated 1Hz pulse state (observed strictly by the header pulse badge, never `ChatSplitView`).
    public let pulseStore = ChannelPulseStore()
    public var pulse: ChannelPulseSnapshot { pulseStore.snapshot }

    private let pulseTracker = ChannelPulseTracker()

    /// Tracks oldest & newest real chat timestamps for pagination and reconnect gap backfill.
    public private(set) var oldestMessageTimestamp: Date? = nil
    public private(set) var newestLiveMessageTimestamp: Date? = nil

    /// Recent chatters for instant `@` tab completion (ordered by recency).
    public private(set) var recentChatters: [String] = []
    private var recentChatterLogins: [String] = [] // parallel array to evict exact login for localized displayNames
    private var recentChatterSet: Set<String> = []
    private let maxRecentChatters = 300

    /// Bounded per-user recent message cache for instant User Card inspection.
    private var userMessageHistory: [String: [ChatMessage]] = [:]
    private var userHistoryOrder: [String] = []
    private let maxTrackedUsers = 500

    public init(channel: String, kind: ChannelKind, capacity: Int = 2000) {
        self.id = channel.lowercased()
        self.kind = kind
        self.messages = RingBuffer<ChatMessage>(capacity: capacity)
    }

    private func commitMessageDelta(
        evictedFromStart: Int = 0,
        insertedAtEnd: Int = 0,
        requiresFullReload: Bool = false,
        modifiedRows: [Int] = []
    ) {
        revision &+= 1
        lastDelta = ChannelUpdateDelta(
            revision: revision,
            evictedFromStart: evictedFromStart,
            insertedAtEnd: insertedAtEnd,
            requiresFullReload: requiresFullReload,
            modifiedRows: modifiedRows
        )
        messageUpdates.send(revision)
    }

    public func appendBatch(_ batch: [ChatMessage], isFocused: Bool) {
        guard !batch.isEmpty else { return }
        let (evicted, added) = messages.append(contentsOf: batch)
        pulseTracker.record(batch)

        var addedUnread = 0
        var addedMentions = 0
        for msg in batch {
            if !msg.username.isEmpty {
                trackChatter(msg.displayName, username: msg.username, message: msg)
            }
            if !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) {
                if oldestMessageTimestamp == nil || msg.timestamp < oldestMessageTimestamp! {
                    oldestMessageTimestamp = msg.timestamp
                }
                if !msg.flags.contains(.historical) {
                    if newestLiveMessageTimestamp == nil || msg.timestamp > newestLiveMessageTimestamp! {
                        newestLiveMessageTimestamp = msg.timestamp
                    }
                }
            }
            if !isFocused && !msg.isSystemOnly {
                addedUnread += 1
                if msg.flags.contains(.mention) {
                    addedMentions += 1
                }
            }
        }
        if addedUnread > 0 { unreadCount += addedUnread }
        if addedMentions > 0 { mentionCount += addedMentions }
        let fullReload = added >= messages.capacity
        commitMessageDelta(
            evictedFromStart: evicted,
            insertedAtEnd: added,
            requiresFullReload: fullReload
        )
    }

    @discardableResult
    public func markUserTimedOut(username: String, durationSeconds: Int?) -> Int {
        let lower = username.lowercased()
        let reason = durationSeconds.map { "timed out (\($0)s)" } ?? "banned"
        let modified = messages.mutateMatching({ $0.username == lower && !$0.flags.contains(.deleted) }) { msg in
            msg.flags.insert(.deleted)
            msg.deletionReason = reason
        }
        if var hist = userMessageHistory[lower] {
            for i in hist.indices where !hist[i].flags.contains(.deleted) {
                hist[i].flags.insert(.deleted)
                hist[i].deletionReason = reason
            }
            userMessageHistory[lower] = hist
        }
        if !modified.isEmpty {
            commitMessageDelta(modifiedRows: modified)
        }
        return modified.count
    }

    @discardableResult
    public func markMessageDeleted(messageID: String) -> Int {
        var affectedUser: String?
        let modified = messages.mutateMatching({ $0.id == messageID }) { msg in
            msg.flags.insert(.deleted)
            msg.deletionReason = "deleted"
            affectedUser = msg.username
        }
        if let user = affectedUser, var hist = userMessageHistory[user] {
            for i in hist.indices where hist[i].id == messageID {
                hist[i].flags.insert(.deleted)
                hist[i].deletionReason = "deleted"
            }
            userMessageHistory[user] = hist
        }
        if !modified.isEmpty {
            commitMessageDelta(modifiedRows: modified)
        }
        return modified.count
    }

    public func clearMessages() {
        messages.removeAll()
        oldestMessageTimestamp = nil
        newestLiveMessageTimestamp = nil
        commitMessageDelta(requiresFullReload: true)
    }

    /// Re-tokenizes buffered messages once channel 7TV/BTTV/FFZ emotes finish loading so
    /// historical & early messages automatically show third-party emotes without refetching.
    public func retokenizeEmotes(using emotes: ChannelEmoteSnapshot) {
        guard !emotes.channelEmotes.isEmpty || !emotes.globalEmotes.isEmpty else { return }
        let modified = messages.mutateWhereChanged { msg in
            guard !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) else { return false }
            // Preserve any Twitch native emotes already parsed from IRC tags while adding 7TV/BTTV/FFZ emotes
            // and attaching 7TV zero-width overlays onto immediately preceding emotes (including Twitch emotes!).
            var changed = false
            var newSegments: [MessageSegment] = []
            newSegments.reserveCapacity(msg.segments.count + 2)
            for seg in msg.segments {
                switch seg {
                case .text(let str):
                    let sub = MessageParser.tokenize(text: str, emotes: emotes)
                    if sub.contains(where: { if case .emote = $0 { return true }; return false }) {
                        changed = true
                        for subSeg in sub {
                            if case .emote(let overlayEmote, let nested) = subSeg,
                               overlayEmote.isZeroWidth,
                               nested.isEmpty {
                                // Attach onto preceding emote if only whitespace separates them
                                if let lastIdx = newSegments.indices.last,
                                   case .text(let ws) = newSegments[lastIdx],
                                   ws.trimmingCharacters(in: .whitespaces).isEmpty,
                                   lastIdx > 0,
                                   case .emote(let base, var overlays) = newSegments[lastIdx - 1] {
                                    newSegments.removeLast()
                                    overlays.append(overlayEmote)
                                    newSegments[lastIdx - 1] = .emote(base, overlays: overlays)
                                    continue
                                } else if let lastIdx = newSegments.indices.last,
                                          case .emote(let base, var overlays) = newSegments[lastIdx] {
                                    overlays.append(overlayEmote)
                                    newSegments[lastIdx] = .emote(base, overlays: overlays)
                                    continue
                                }
                            }
                            newSegments.append(subSeg)
                        }
                    } else {
                        newSegments.append(seg)
                    }
                default:
                    newSegments.append(seg)
                }
            }
            if changed {
                msg.segments = newSegments
                // Update per-user cache too so User Card immediately shows newly resolved emotes!
                if var hist = self.userMessageHistory[msg.username],
                   let uIdx = hist.firstIndex(where: { $0.id == msg.id }) {
                    hist[uIdx] = msg
                    self.userMessageHistory[msg.username] = hist
                }
            }
            return changed
        }
        if !modified.isEmpty {
            commitMessageDelta(modifiedRows: modified)
        }
    }

    /// Chronologically merges historical messages (local logs, remote recent-messages, reconnect gaps,
    /// or imported archives) into the live ring buffer with exact + fuzzy deduplication.
    @discardableResult
    public func mergeHistoricalMessages(
        _ incoming: [ChatMessage],
        showBoundaryDivider: Bool
    ) -> HistoryMergeStats {
        guard !incoming.isEmpty else {
            return HistoryMergeStats(totalResultCount: messages.count, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        let currentArray = Array(messages)
        let (merged, stats) = ChatHistoryMerger.merge(
            existing: currentArray,
            incoming: incoming,
            maxCapacity: messages.capacity,
            insertLiveBoundarySeparator: showBoundaryDivider,
            channelName: id
        )

        guard stats.newlyAddedCount > 0 || merged.count != currentArray.count else {
            return stats
        }

        var nextBuffer = RingBuffer<ChatMessage>(capacity: messages.capacity)
        nextBuffer.append(contentsOf: merged)
        self.messages = nextBuffer

        // Refresh timestamp bounds & chatter history cleanly
        oldestMessageTimestamp = nil
        for msg in merged where !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) {
            if oldestMessageTimestamp == nil || msg.timestamp < oldestMessageTimestamp! {
                oldestMessageTimestamp = msg.timestamp
            }
            if !msg.username.isEmpty {
                trackChatter(msg.displayName, username: msg.username, message: msg)
            }
        }

        commitMessageDelta(requiresFullReload: true)
        return stats
    }

    public func clearUnread() {
        if unreadCount != 0 { unreadCount = 0 }
        if mentionCount != 0 { mentionCount = 0 }
    }

    public func resizeBuffer(to capacity: Int) {
        guard capacity != messages.capacity else { return }
        messages = messages.resized(to: capacity)
        commitMessageDelta(requiresFullReload: true)
    }

    public func messagesForUser(_ username: String) -> [ChatMessage] {
        userMessageHistory[username.lowercased()] ?? []
    }

    /// Computes a fast 1Hz pulse update into `pulseStore` (never publishing on `ChannelModel.objectWillChange`).
    public func refreshPulse(force: Bool = false) {
        let next = pulseTracker.snapshot()
        let current = pulseStore.snapshot
        let nextVisible = next.isHypeSpike || next.activeCombo != nil
        let currentVisible = current.isHypeSpike || current.activeCombo != nil

        // When the pulse pill & popover are both hidden and chat stays quiet, skip publishing completely.
        if !force && !pulseStore.isPopoverOpen && !nextVisible && !currentVisible {
            return
        }

        if force
            || next.isHypeSpike != current.isHypeSpike
            || next.activeCombo != current.activeCombo
            || next.topTrendingEmotes.count != current.topTrendingEmotes.count
            || !zip(next.topTrendingEmotes, current.topTrendingEmotes).allSatisfy({ $0.code == $1.code && $0.count == $1.count })
            || abs(next.currentRatePerSec - current.currentRatePerSec) >= 0.5
            || next.velocityBins != current.velocityBins {
            pulseStore.snapshot = next
        }
    }

    /// Computes an instant local Catch-Up Digest for the latest `count` messages (for paused chat!).
    public func catchUpDigest(forLast count: Int) -> CatchUpDigest {
        guard count > 0, !messages.isEmpty else {
            return CatchUpDigest.analyze([])
        }
        let take = min(count, messages.count)
        let start = messages.count - take
        var slice: [ChatMessage] = []
        slice.reserveCapacity(take)
        for i in start..<messages.count {
            slice.append(messages[i])
        }
        return CatchUpDigest.analyze(slice)
    }

    private func trackChatter(_ displayName: String, username: String, message: ChatMessage) {
        var hist = userMessageHistory[username] ?? []
        let isNewUser = hist.isEmpty && userMessageHistory[username] == nil
        if let existingIdx = hist.firstIndex(where: { $0.id == message.id }) {
            hist[existingIdx] = message
        } else {
            hist.append(message)
            if hist.count > 40 {
                hist.removeFirst(hist.count - 40)
            }
        }
        userMessageHistory[username] = hist
        if isNewUser {
            userHistoryOrder.append(username)
            if userHistoryOrder.count > maxTrackedUsers {
                let evicted = userHistoryOrder.removeFirst()
                userMessageHistory.removeValue(forKey: evicted)
            }
        }

        if !recentChatterSet.contains(username) {
            recentChatterSet.insert(username)
            recentChatters.insert(displayName, at: 0)
            recentChatterLogins.insert(username, at: 0)
            if recentChatters.count > maxRecentChatters {
                recentChatters.removeLast()
                let removedLogin = recentChatterLogins.removeLast()
                recentChatterSet.remove(removedLogin)
            }
        }
    }
}

/// Central chat engine managing IRC WebSocket, on-demand 16ms UI batch flushing, emotes, mentions,
/// splits/tabs coordination, live stream metadata, and demo/stress testing.
@MainActor
public final class ChatEngine: ObservableObject {
    public let settingsStore: SettingsStore
    public let emoteManager: EmoteManager
    public let metadataService: ChannelMetadataService
    public let historyStore: ChatHistoryStore
    public let recentMessagesService: RecentMessagesService
    public let bookmarkStore: BookmarkStore
    public let authService: TwitchAuthService
    public let metrics = EngineMetrics()
    private let ircClient: TwitchIRCClient

    private var hasAuthenticatedOnce = false
    private var backfilledChannels: Set<String> = []

    @Published public private(set) var connectionStatus: ConnectionStatus = .disconnected
    @Published public private(set) var channels: [String: ChannelModel] = [:]
    @Published public private(set) var followedLiveStreams: [FollowedLiveStream] = []
    @Published public private(set) var activeDeviceAuthSession: TwitchDeviceAuthSession? = nil
    @Published public private(set) var deviceAuthStatusMessage: String? = nil
    @Published public private(set) var deviceAuthError: String? = nil
    @Published public private(set) var isAuthenticating: Bool = false
    @Published public private(set) var isRefreshingToken: Bool = false
    @Published public private(set) var lastTokenRefreshError: String? = nil
    @Published public var focusedLeafID: UUID?
    @Published public var composerFocusNonce: Int = 0
    private var lastFocusedLeafByTabID: [UUID: UUID] = [:]
    @Published public var zoomedLeafID: UUID? = nil // Temporarily maximizes a single split pane (⌘⇧↵)
    @Published public var isZenMode: Bool = false   // Pure frameless focus mode (⌘⇧Z)
    @Published public private(set) var isHeadlessBackgroundMode: Bool = false
    public let backgroundStats = BackgroundLoggingStats()
    public var backgroundLoggedCounts: [String: Int] { backgroundStats.loggedCounts }
    public var totalBackgroundLogged: Int { backgroundStats.totalLogged }
    @Published public var replyingTo: [UUID: ChatMessage] = [:] // leafID -> message being replied to
    @Published public var requestedUserCard: (leafID: UUID, username: String)? = nil
    @Published public var toastMessage: String? = nil
    @Published public var toastActionLabel: String? = nil
    public var toastAction: (() -> Void)? = nil

    private var toastClearWorkItem: DispatchWorkItem?

    // Pending high-throughput batch queue (coalesced on-demand at 16ms so CPU is ~0% when idle!)
    private var pendingMessages: [String: [ChatMessage]] = [:]
    private var pendingMentions: [ChatMessage] = []
    private var flushScheduled = false
    private var metricsTimer: Timer?
    private var metadataTimer: Timer?
    private var authRefreshTimer: Timer?
    private var deviceAuthTask: Task<Void, Never>?
    /// Callback invoked when a channel with "Notify When Live" enabled transitions from offline -> live.
    public var onChannelWentLive: ((String, StreamInfo) -> Void)?
    /// Callback invoked when the user enables live notifications (so the app can request macOS notification permission).
    public var onRequestLiveNotificationPermission: (() -> Void)?

    private var lastKnownLiveStatus: [String: Bool] = [:]
    private var inFlightTokenRefreshTask: Task<Bool, Never>?
    private var lastTokenValidationAt: Date? = nil
    private var authGeneration: UInt64 = 0
    private var messagesInCurrentSecond: Int = 0
    private var lastHighlightSoundTime: Date = .distantPast

    private var started = false

    public init(
        settingsStore: SettingsStore,
        emoteManager: EmoteManager = .shared,
        metadataService: ChannelMetadataService = .shared,
        historyStore: ChatHistoryStore = .shared,
        recentMessagesService: RecentMessagesService = .shared,
        bookmarkStore: BookmarkStore? = nil,
        authService: TwitchAuthService = .shared
    ) {
        self.settingsStore = settingsStore
        self.emoteManager = emoteManager
        self.metadataService = metadataService
        self.historyStore = historyStore
        self.recentMessagesService = recentMessagesService
        self.bookmarkStore = bookmarkStore ?? BookmarkStore()
        self.authService = authService

        let activeAcc = settingsStore.activeAccount
        let token = activeAcc.isAnonymous ? nil : KeychainStore.loadToken(forAccount: activeAcc.username)
        self.ircClient = TwitchIRCClient(account: activeAcc, oauthToken: token)

        // Ensure /mentions channel always exists
        _ = ensureChannel(name: "/mentions", kind: .mentions)
    }

    deinit {
        metricsTimer?.invalidate()
        metadataTimer?.invalidate()
        authRefreshTimer?.invalidate()
        deviceAuthTask?.cancel()
        inFlightTokenRefreshTask?.cancel()
        toastClearWorkItem?.cancel()
    }

    public func start() {
        guard !started else { return }
        started = true

        // 1. Hydrate cached global emotes & badges from disk synchronously so T=0ms messages
        // already resolve emotes while live network revalidation runs in the background.
        emoteManager.hydrateGlobalsFromDiskIfNeeded()

        // 1b. Setup IRC event bridge — refresh an expired/expiring OAuth token FIRST so IRC
        // never connects with a stale token and triggers a double-refresh race on startup!
        Task { [weak self] in
            guard let self else { return }
            await self.ircClient.setEventHandler { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.handleIRCEvent(event)
                }
            }
            let acc = self.settingsStore.activeAccount
            if !acc.isAnonymous {
                let needsEarlyRefresh = acc.tokenExpiresAt == nil || (acc.tokenExpiresAt?.timeIntervalSinceNow ?? 0) <= 30 * 60
                if needsEarlyRefresh {
                    _ = await self.refreshActiveAccountToken(force: false)
                }
                let latestAcc = self.settingsStore.activeAccount
                let refreshedToken = latestAcc.isAnonymous ? nil : KeychainStore.loadToken(forAccount: latestAcc.username)
                await self.ircClient.updateCredentials(account: latestAcc, oauthToken: refreshedToken)
            }
            await self.ircClient.connect()
            await self.ensureValidActiveSessionOnStartup()
        }

        // 2. Load global emotes & badges asynchronously (7TV, BTTV, FFZ, Twitch Badges),
        // then re-tokenize any channels that already received history/messages before globals arrived.
        Task { [weak self] in
            guard let self else { return }
            await self.emoteManager.loadGlobalsIfNeeded()
            for (ch, model) in self.channels where model.kind == .twitch {
                model.retokenizeEmotes(using: self.emoteManager.snapshot(for: ch))
            }
            NotificationCenter.default.post(name: Notification.Name("com.chatter.emoteMediaLoaded"), object: nil)
        }

        // 2b. Prune expired local logs in background per retention setting
        let retention = settingsStore.settings.historyRetentionDays
        Task {
            await historyStore.pruneOldLogs(retentionDays: retention)
        }

        // 3. Join all channels present in workspace tabs
        syncJoinedChannelsWithWorkspace()

        // 4. Focus first leaf in active tab
        if let activeTab = activeTab, let firstLeaf = activeTab.root.allLeaves.first {
            setFocusedLeaf(firstLeaf.id, inTab: activeTab.id, focusComposer: true)
        }

        // 5-7. Start periodic UI & auth timers
        startUITimers()
        authRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2 * 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = Task { [weak self] in
                    _ = await self?.refreshActiveAccountToken(force: false)
                }
            }
        }
        authRefreshTimer?.tolerance = 15.0
    }

    private func startUITimers() {
        if metricsTimer == nil {
            metricsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateMetrics()
                }
            }
        }
        if metadataTimer == nil {
            metadataTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshAllStreamMetadata()
                    self?.emoteManager.evictIdleMedia(olderThan: 600)
                }
            }
        }
    }

    private func stopUITimers(keepMetadataForNotifications: Bool = false) {
        metricsTimer?.invalidate()
        metricsTimer = nil
        if !keepMetadataForNotifications {
            metadataTimer?.invalidate()
            metadataTimer = nil
        }
    }

    public func stop() {
        started = false
        stopUITimers()
        authRefreshTimer?.invalidate()
        authRefreshTimer = nil
        deviceAuthTask?.cancel()
        deviceAuthTask = nil
        inFlightTokenRefreshTask?.cancel()
        inFlightTokenRefreshTask = nil
        toastClearWorkItem?.cancel()
        toastClearWorkItem = nil
        flushPendingBatches()
        let history = historyStore
        let irc = ircClient
        Task {
            await history.flushNow()
            await irc.disconnect()
        }
    }

    public func flushHistoryImmediately() async {
        await historyStore.flushNow()
    }

    // MARK: - Workspace & Channel Management

    public var activeTab: WorkspaceTab? {
        if let id = settingsStore.settings.activeTabID,
           let tab = settingsStore.settings.tabs.first(where: { $0.id == id }) {
            return tab
        }
        return settingsStore.settings.tabs.first
    }

    public func ensureChannel(name: String, kind: ChannelKind) -> ChannelModel {
        let key = name.lowercased()
        if let existing = channels[key] {
            return existing
        }
        let model = ChannelModel(
            channel: key,
            kind: kind,
            capacity: settingsStore.settings.maxMessagesPerChannel
        )
        channels[key] = model

        if kind == .mentions {
            model.isJoined = true
            model.appendBatch([
                .system(channel: key, text: "Mentions & Highlights across all your open channels appear here.")
            ], isFocused: true)
        } else {
            model.appendBatch([
                .system(channel: key, text: "Connecting to \(key)…")
            ], isFocused: true)
            // Hydrate cached channel 7TV/BTTV/FFZ/Twitch emotes & badges from disk immediately
            // so history backfill and early IRC messages render emotes before 7TV API responds.
            emoteManager.hydrateChannelCatalogFromDiskIfNeeded(channel: key)
            let needsJoin = activelyJoinedIRCChannels.insert(key).inserted
            Task { [weak self] in
                guard let self else { return }
                if needsJoin {
                    await self.ircClient.join(channel: key)
                }
                // Run channel metadata/emote loading concurrently with history backfill so a slow
                // 7TV catalog response never blocks initial chat messages from appearing.
                async let metaTask: Void = self.loadMetadataAndEmotes(for: key)
                async let histTask: Void = self.loadInitialHistory(for: key)
                _ = await (metaTask, histTask)
            }
        }
        return model
    }

    public func openChannelInNewTab(_ rawChannel: String) {
        let leaf = SplitLeaf(channel: rawChannel)
        let tab = WorkspaceTab(root: .leaf(leaf))
        settingsStore.settings.tabs.append(tab)
        settingsStore.settings.activeTabID = tab.id
        setFocusedLeaf(leaf.id, inTab: tab.id, focusComposer: true)
        recordRecentChannel(leaf.channel, kind: leaf.kind)
        _ = ensureChannel(name: leaf.channel, kind: leaf.kind)
        syncJoinedChannelsWithWorkspace()
    }

    public func splitFocusedPane(axis: SplitAxis, channel: String) {
        guard let tabIndex = activeTabIndex else {
            openChannelInNewTab(channel)
            return
        }
        let targetLeafID = focusedLeafID ?? settingsStore.settings.tabs[tabIndex].root.allLeaves.first?.id
        guard let leafID = targetLeafID else { return }

        let snapshot = captureWorkspaceSnapshot()
        let newLeaf = SplitLeaf(channel: channel)
        settingsStore.settings.tabs[tabIndex].root = settingsStore.settings.tabs[tabIndex].root.splitting(
            leafID: leafID,
            axis: axis,
            newLeaf: newLeaf
        )
        setFocusedLeaf(newLeaf.id, inTab: settingsStore.settings.tabs[tabIndex].id, focusComposer: true)
        recordRecentChannel(newLeaf.channel, kind: newLeaf.kind)
        _ = ensureChannel(name: newLeaf.channel, kind: newLeaf.kind)
        syncJoinedChannelsWithWorkspace()
        showUndoToast("Split pane", restoring: snapshot)
    }

    public func closeSplit(leafID: UUID, inTab tabID: UUID) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let closingTitle = settingsStore.settings.tabs[idx].root.leaf(withID: leafID)?.displayTitle ?? "pane"
        if let updated = settingsStore.settings.tabs[idx].root.removing(leafID: leafID) {
            let snapshot = captureWorkspaceSnapshot()
            settingsStore.settings.tabs[idx].root = updated
            if lastFocusedLeafByTabID[tabID] == leafID {
                lastFocusedLeafByTabID[tabID] = updated.allLeaves.first?.id
            }
            if focusedLeafID == leafID {
                setFocusedLeaf(updated.allLeaves.first?.id, inTab: tabID, focusComposer: true)
            }
            if zoomedLeafID == leafID {
                zoomedLeafID = nil
            }
            syncJoinedChannelsWithWorkspace()
            showUndoToast("Closed \(closingTitle)", restoring: snapshot)
        } else {
            closeTab(id: tabID)
        }
    }

    public func closeTab(id: UUID, force: Bool = false) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == id }) else { return }
        if settingsStore.settings.tabs[idx].isPinned && !force {
            showToast("Unpin tab first to close it")
            return
        }
        let snapshot = captureWorkspaceSnapshot()
        let closedTitle = settingsStore.settings.tabs[idx].displayTitle
        settingsStore.settings.tabs.remove(at: idx)
        lastFocusedLeafByTabID.removeValue(forKey: id)
        zoomedLeafID = nil
        if settingsStore.settings.activeTabID == id {
            if settingsStore.settings.tabs.isEmpty {
                settingsStore.settings.activeTabID = nil
                focusedLeafID = nil
            } else {
                let nextIdx = min(idx, settingsStore.settings.tabs.count - 1)
                let nextTab = settingsStore.settings.tabs[nextIdx]
                settingsStore.settings.activeTabID = nextTab.id
                setFocusedLeaf(resolvedFocusedLeaf(for: nextTab), inTab: nextTab.id, focusComposer: true)
            }
        }
        syncJoinedChannelsWithWorkspace()
        showUndoToast("Closed \(closedTitle)", restoring: snapshot)
    }

    public func closeOtherTabs(keepingID id: UUID) {
        let beforeCount = settingsStore.settings.tabs.count
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs.removeAll { $0.id != id && !$0.isPinned }
        let removedCount = beforeCount - settingsStore.settings.tabs.count
        guard removedCount > 0 else { return }
        zoomedLeafID = nil
        if let kept = settingsStore.settings.tabs.first(where: { $0.id == id }) {
            settingsStore.settings.activeTabID = kept.id
            setFocusedLeaf(resolvedFocusedLeaf(for: kept), inTab: kept.id, focusComposer: true)
        }
        syncJoinedChannelsWithWorkspace()
        showUndoToast(removedCount == 1 ? "Closed 1 tab" : "Closed \(removedCount) tabs", restoring: snapshot)
    }

    public func renameTab(id: UUID, title: String) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextTitle: String? = cleaned.isEmpty ? nil : cleaned
        guard settingsStore.settings.tabs[idx].customTitle != nextTitle else { return }
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs[idx].customTitle = nextTitle
        showUndoToast(nextTitle == nil ? "Reset tab name" : "Renamed tab", restoring: snapshot)
    }

    public func togglePinTab(id: UUID) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == id }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs[idx].isPinned.toggle()
        let isPinned = settingsStore.settings.tabs[idx].isPinned
        // Keep pinned tabs grouped neatly at the start of the tab strip
        let pinned = settingsStore.settings.tabs.filter(\.isPinned)
        let unpinned = settingsStore.settings.tabs.filter { !$0.isPinned }
        settingsStore.settings.tabs = pinned + unpinned
        showUndoToast(isPinned ? "Pinned tab" : "Unpinned tab", restoring: snapshot)
    }

    public func duplicateTab(id: UUID) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == id }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        let copy = settingsStore.settings.tabs[idx].duplicated()
        settingsStore.settings.tabs.insert(copy, at: min(idx + 1, settingsStore.settings.tabs.count))
        settingsStore.settings.activeTabID = copy.id
        setFocusedLeaf(copy.root.allLeaves.first?.id, inTab: copy.id, focusComposer: true)
        syncJoinedChannelsWithWorkspace()
        showUndoToast("Duplicated tab", restoring: snapshot)
    }

    public func moveTab(fromID: UUID, toID: UUID) {
        guard fromID != toID,
              let fromIdx = settingsStore.settings.tabs.firstIndex(where: { $0.id == fromID }),
              let toIdx = settingsStore.settings.tabs.firstIndex(where: { $0.id == toID }) else { return }
        // Keep pinned/unpinned groups coherent when dragging
        if settingsStore.settings.tabs[fromIdx].isPinned != settingsStore.settings.tabs[toIdx].isPinned {
            return
        }
        let snapshot = captureWorkspaceSnapshot()
        let moved = settingsStore.settings.tabs.remove(at: fromIdx)
        settingsStore.settings.tabs.insert(moved, at: toIdx)
        showUndoToast("Reordered tabs", restoring: snapshot)
    }

    /// Moves the active tab left (`direction < 0`) or right (`direction > 0`) by one slot within its pinned/regular zone.
    public func moveActiveTab(direction: Int) {
        guard let active = activeTab,
              let currentIdx = settingsStore.settings.tabs.firstIndex(where: { $0.id == active.id }) else { return }
        let step = direction >= 0 ? 1 : -1
        let targetIdx = currentIdx + step
        guard targetIdx >= 0, targetIdx < settingsStore.settings.tabs.count else { return }
        let target = settingsStore.settings.tabs[targetIdx]
        guard target.isPinned == active.isPinned else { return }
        moveTab(fromID: active.id, toID: target.id)
    }

    public func selectTab(id: UUID) {
        guard let tab = settingsStore.settings.tabs.first(where: { $0.id == id }) else { return }
        settingsStore.settings.activeTabID = tab.id
        zoomedLeafID = nil
        let leaves = tab.root.allLeaves
        setFocusedLeaf(resolvedFocusedLeaf(for: tab), inTab: tab.id, focusComposer: true)
        for leaf in leaves {
            channels[leaf.channel]?.clearUnread()
        }
    }

    public func requestActiveComposerFocus() {
        guard focusedLeafID != nil else { return }
        composerFocusNonce &+= 1
    }

    private func setFocusedLeaf(_ leafID: UUID?, inTab tabID: UUID? = nil, focusComposer: Bool) {
        focusedLeafID = leafID
        let resolvedTabID = tabID ?? settingsStore.settings.activeTabID
        if let resolvedTabID, let leafID {
            lastFocusedLeafByTabID[resolvedTabID] = leafID
        }
        if focusComposer && leafID != nil {
            composerFocusNonce &+= 1
        }
    }

    private func resolvedFocusedLeaf(for tab: WorkspaceTab) -> UUID? {
        if let remembered = lastFocusedLeafByTabID[tab.id],
           tab.root.leaf(withID: remembered) != nil {
            return remembered
        }
        return tab.root.allLeaves.first?.id
    }

    /// Cycles to the next (+1) or previous (-1) workspace tab with clean wrap-around (Ctrl+Tab / Ctrl+Shift+Tab).
    public func selectAdjacentTab(direction: Int) {
        let tabs = settingsStore.settings.tabs
        guard tabs.count > 1 else { return }
        let currentIndex = activeTabIndex ?? 0
        let step = direction >= 0 ? 1 : -1
        let nextIndex = (currentIndex + step + tabs.count) % tabs.count
        selectTab(id: tabs[nextIndex].id)
    }

    public func showToast(
        _ text: String,
        duration: TimeInterval = 2.1,
        actionLabel: String? = nil,
        action: (() -> Void)? = nil
    ) {
        toastClearWorkItem?.cancel()
        toastMessage = text
        toastActionLabel = actionLabel
        toastAction = action
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.toastMessage = nil
                self?.toastActionLabel = nil
                self?.toastAction = nil
            }
        }
        toastClearWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    public func dismissToast() {
        toastClearWorkItem?.cancel()
        toastMessage = nil
        toastActionLabel = nil
        toastAction = nil
    }

    private struct WorkspaceUISnapshot {
        let tabs: [WorkspaceTab]
        let activeTabID: UUID?
        let focusedLeafID: UUID?
        let zoomedLeafID: UUID?
    }

    private func captureWorkspaceSnapshot() -> WorkspaceUISnapshot {
        WorkspaceUISnapshot(
            tabs: settingsStore.settings.tabs,
            activeTabID: settingsStore.settings.activeTabID,
            focusedLeafID: focusedLeafID,
            zoomedLeafID: zoomedLeafID
        )
    }

    private func restoreWorkspaceSnapshot(_ snapshot: WorkspaceUISnapshot) {
        settingsStore.settings.tabs = snapshot.tabs
        settingsStore.settings.activeTabID = snapshot.activeTabID
        setFocusedLeaf(snapshot.focusedLeafID, inTab: snapshot.activeTabID, focusComposer: true)
        zoomedLeafID = snapshot.zoomedLeafID
        syncJoinedChannelsWithWorkspace()
        showToast("Undid change", duration: 1.6)
    }

    private func showUndoToast(_ message: String, restoring snapshot: WorkspaceUISnapshot) {
        showToast(
            message,
            duration: 4.0,
            actionLabel: "Undo",
            action: { [weak self] in
                self?.restoreWorkspaceSnapshot(snapshot)
            }
        )
    }

    /// Switches into true zero-render headless background logging mode.
    /// Stops all UI timers (demo loop, 1Hz metrics/pulse, metadata polling), parts non-logged UI channels,
    /// and pipes IRC messages for `backgroundLoggedChannels` straight to disk without touching UI models.
    public func enterHeadlessBackgroundMode() {
        guard !isHeadlessBackgroundMode else { return }
        isHeadlessBackgroundMode = true

        // Pause all UI-only timers so CPU drops to near 0%
        stopUITimers(keepMetadataForNotifications: !settingsStore.settings.liveNotificationChannels.isEmpty)

        // Flush any pending UI batches first
        flushPendingBatches()
        Task { await historyStore.flushNow() }

        // Release decoded emote CGImage buffers from RAM while headless (raw files remain in
        // flat-file MediaCache on disk so restoring the window re-decodes emotes in milliseconds).
        emoteManager.clearDecodedMediaCache()

        // Keep ONLY background-logged channels joined on Twitch IRC
        syncJoinedChannelsWithWorkspace()
    }

    /// Exits headless background mode when the user reopens the main window.
    /// Restores UI timers, rejoins open tab channels, and merges all background-logged messages cleanly.
    public func exitHeadlessBackgroundMode() {
        guard isHeadlessBackgroundMode else { return }
        isHeadlessBackgroundMode = false

        // Restart UI timers
        startUITimers()

        // Rejoin all open workspace channels + merge any messages captured while headless!
        syncJoinedChannelsWithWorkspace()
        let bgChannels = Set(settingsStore.settings.backgroundLoggedChannels.map { $0.lowercased() })
        for (key, model) in channels where model.kind == .twitch {
            if bgChannels.contains(key) {
                Task { [weak self] in
                    guard let self else { return }
                    let recentDisk = await self.historyStore.loadRecentMessages(channel: key, limit: self.settingsStore.settings.recentMessagesLimit)
                    if !recentDisk.isEmpty {
                        model.mergeHistoricalMessages(recentDisk, showBoundaryDivider: self.settingsStore.settings.showHistoryDivider)
                        model.retokenizeEmotes(using: self.emoteManager.snapshot(for: key))
                    }
                }
            }
        }
    }

    public func isChannelBackgroundLogged(_ channel: String) -> Bool {
        let clean = TwitchChannel.normalize(channel)
        return settingsStore.settings.backgroundLoggedChannels.contains(clean)
    }

    public func addBackgroundLoggedChannel(_ rawChannel: String) {
        let parsed = TwitchChannel.parseChannelList(rawChannel, allowMentions: false)
        guard !parsed.isEmpty else { return }
        var added: [String] = []
        for clean in parsed {
            if !settingsStore.settings.backgroundLoggedChannels.contains(clean) {
                settingsStore.settings.backgroundLoggedChannels.append(clean)
                added.append(clean)
            }
        }
        guard !added.isEmpty else { return }
        if !settingsStore.settings.enableBackgroundMode {
            settingsStore.settings.enableBackgroundMode = true
        }
        syncJoinedChannelsWithWorkspace()
        if added.count == 1 {
            showToast("Background logging enabled for \(added[0])")
        } else {
            showToast("Background logging enabled for \(added.count) channels")
        }
    }

    public func removeBackgroundLoggedChannel(_ rawChannel: String) {
        let clean = TwitchChannel.normalize(rawChannel)
        settingsStore.settings.backgroundLoggedChannels.removeAll { $0 == clean }
        syncJoinedChannelsWithWorkspace()
        showToast("Stopped background logging \(clean)")
    }

    public func toggleBackgroundLoggedChannel(_ rawChannel: String) {
        let clean = TwitchChannel.normalize(rawChannel)
        if isChannelBackgroundLogged(clean) {
            removeBackgroundLoggedChannel(clean)
        } else {
            addBackgroundLoggedChannel(clean)
        }
    }

    public func setBackgroundLoggingPaused(_ paused: Bool) {
        settingsStore.settings.pauseBackgroundLogging = paused
        syncJoinedChannelsWithWorkspace()
    }

    public func refreshBackgroundChannelsSubscription() {
        syncJoinedChannelsWithWorkspace()
    }

    public func toggleZenMode() {
        let wasZen = isZenMode
        isZenMode.toggle()
        showToast(
            isZenMode ? "Zen Mode · ⌘⇧Z to exit" : "Exited Zen Mode",
            duration: 3.5,
            actionLabel: "Undo",
            action: { [weak self] in
                self?.isZenMode = wasZen
                self?.showToast("Undid change", duration: 1.6)
            }
        )
    }

    public func toggleBookmark(_ message: ChatMessage) {
        let added = bookmarkStore.toggle(message)
        if added {
            showToast(
                "Bookmarked @\(message.displayName)",
                duration: 3.2,
                actionLabel: "View",
                action: {
                    NotificationCenter.default.post(name: Notification.Name("com.chatter.openBookmarks"), object: nil)
                }
            )
        } else {
            showToast("Removed bookmark")
        }
    }

    public func bookmarkLatestMessageInFocusedSplit() {
        guard let leafID = focusedLeafID ?? activeTab?.root.allLeaves.first?.id,
              let leaf = activeTab?.root.leaf(withID: leafID),
              let model = channels[leaf.channel] else { return }
        for i in stride(from: model.messages.count - 1, through: 0, by: -1) {
            let msg = model.messages[i]
            if !msg.isSystemOnly && !ChatHistoryMerger.isHistoryDivider(msg) {
                toggleBookmark(msg)
                return
            }
        }
    }

    public func toggleZoomFocusedSplit() {
        guard let tab = activeTab, tab.root.allLeaves.count > 1 else {
            zoomedLeafID = nil
            return
        }
        let snapshot = captureWorkspaceSnapshot()
        if zoomedLeafID != nil {
            zoomedLeafID = nil
            showUndoToast("Restored split layout", restoring: snapshot)
        } else if let target = focusedLeafID ?? tab.root.allLeaves.first?.id,
                  let leaf = tab.root.leaf(withID: target) {
            zoomedLeafID = target
            showUndoToast("Zoomed \(leaf.displayTitle)", restoring: snapshot)
        }
    }

    public func rotateFocusedSplitAxis() {
        guard let idx = activeTabIndex,
              let target = focusedLeafID ?? settingsStore.settings.tabs[idx].root.allLeaves.first?.id else { return }
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs[idx].root = settingsStore.settings.tabs[idx].root.rotatingParentBranch(of: target)
        showUndoToast("Rotated split orientation", restoring: snapshot)
    }

    public func swapFocusedSplit() {
        guard let idx = activeTabIndex,
              let target = focusedLeafID ?? settingsStore.settings.tabs[idx].root.allLeaves.first?.id else { return }
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs[idx].root = settingsStore.settings.tabs[idx].root.swappingSibling(of: target)
        showUndoToast("Swapped split panes", restoring: snapshot)
    }

    /// Rearranges splits directly via mouse drag-and-drop (swap, stack above/below, or equal-width column move).
    public func rearrangeSplit(
        inTab tabID: UUID,
        sourceLeafID: UUID,
        targetLeafID: UUID,
        placement: SplitDropPlacement
    ) {
        guard sourceLeafID != targetLeafID,
              let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        zoomedLeafID = nil
        let updated = settingsStore.settings.tabs[idx].root.rearranging(
            sourceLeafID: sourceLeafID,
            targetLeafID: targetLeafID,
            placement: placement
        )
        settingsStore.settings.tabs[idx].root = updated
        setFocusedLeaf(sourceLeafID, inTab: tabID, focusComposer: true)
        showUndoToast(placement == .swap ? "Swapped panes" : placement.label, restoring: snapshot)
    }

    /// Moves a dragged pane to the far-left or far-right edge of the entire workspace as a full-height equal-width column.
    public func moveSplitToRootEdge(
        inTab tabID: UUID,
        sourceLeafID: UUID,
        placement: SplitDropPlacement
    ) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        zoomedLeafID = nil
        let updated = settingsStore.settings.tabs[idx].root.movingToRootEdge(
            sourceLeafID: sourceLeafID,
            placement: placement
        )
        settingsStore.settings.tabs[idx].root = updated
        setFocusedLeaf(sourceLeafID, inTab: tabID, focusComposer: true)
        showUndoToast(placement.label, restoring: snapshot)
    }

    /// Moves a dragged pane onto a unified vertical seam between columns and equally rebalances that horizontal chain.
    public func moveSplitToHorizontalSeam(
        inTab tabID: UUID,
        sourceLeafID: UUID,
        beforeLeafID: UUID,
        horizontalDepth: Int = 0
    ) {
        guard sourceLeafID != beforeLeafID,
              let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        zoomedLeafID = nil
        let updated = settingsStore.settings.tabs[idx].root.movingToHorizontalSeam(
            sourceLeafID: sourceLeafID,
            beforeLeafID: beforeLeafID,
            horizontalDepth: horizontalDepth
        )
        settingsStore.settings.tabs[idx].root = updated
        setFocusedLeaf(sourceLeafID, inTab: tabID, focusComposer: true)
        showUndoToast("Moved pane", restoring: snapshot)
    }

    /// Rearranges all panes in the active tab using a dynamic layout mode (`Smart`, `Columns Only`, `Rows Only`, `Main + Stack`).
    public func applyLayoutPreset(_ preset: SplitLayoutPreset) {
        guard let idx = activeTabIndex else { return }
        let snapshot = captureWorkspaceSnapshot()
        zoomedLeafID = nil
        let existingChannels = settingsStore.settings.tabs[idx].root.allLeaves.map(\.channel)
        guard !existingChannels.isEmpty else { return }
        let nextRoot = SplitNode.fromPreset(preset, channels: existingChannels)
        settingsStore.settings.tabs[idx].root = nextRoot
        setFocusedLeaf(nextRoot.allLeaves.first?.id, inTab: settingsStore.settings.tabs[idx].id, focusComposer: true)
        syncJoinedChannelsWithWorkspace()
        let desc = SplitNode.layoutDescription(preset: preset, count: existingChannels.count)
        showUndoToast("Layout: \(preset.rawValue) (\(desc))", restoring: snapshot)
    }

    /// Supports arbitrary space- or comma-separated multi-channel entry (e.g. "caedrel lirik shroud xqc valkyrae")
    /// to instantly open a Smart balanced multi-pane split tab with zero cap or truncation.
    public func openChannelsSmart(_ rawInput: String, customTitle: String? = nil) {
        openChannelsSmart(TwitchChannel.parseChannelList(rawInput), customTitle: customTitle)
    }

    /// Opens an explicit ordered list of channels (1, 2, 3, 4, 5, 6+...) in a single tab using `SplitNode.autoLayout`.
    public func openChannelsSmart(_ rawChannels: [String], customTitle: String? = nil) {
        openTabWithPreset(.smart, channels: rawChannels, customTitle: customTitle)
    }

    /// Creates a new tab from a chosen layout mode (`Smart`, `Columns Only`, `Rows Only`, `Main + Stack`) and any number of channels.
    public func openTabWithPreset(_ preset: SplitLayoutPreset, channels rawChannels: [String], customTitle: String? = nil) {
        var seen = Set<String>()
        let cleaned = rawChannels
            .flatMap { TwitchChannel.parseChannelList($0) }
            .filter { seen.insert($0).inserted }
        guard !cleaned.isEmpty else { return }

        let root = SplitNode.fromPreset(preset, channels: cleaned)
        let trimmedTitle = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tab = WorkspaceTab(
            customTitle: (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil,
            root: root
        )
        settingsStore.settings.tabs.append(tab)
        settingsStore.settings.activeTabID = tab.id
        zoomedLeafID = nil
        setFocusedLeaf(root.allLeaves.first?.id, inTab: tab.id, focusComposer: true)
        for leaf in root.allLeaves {
            recordRecentChannel(leaf.channel, kind: leaf.kind)
            _ = ensureChannel(name: leaf.channel, kind: leaf.kind)
        }
        syncJoinedChannelsWithWorkspace()
        let count = root.allLeaves.count
        if count == 1 {
            showToast("Opened \(root.allLeaves[0].displayTitle)")
        } else {
            showToast("Opened \(count) panes (\(SplitNode.layoutDescription(preset: preset, count: count)))")
        }
    }

    /// Appends a new pane along `axis` (column or row) at the workspace level and automatically
    /// distributes all sibling panes along that axis to EQUAL sizes (e.g. 2 cols -> 3 equal 33% cols!).
    public func addPaneToActiveTab(axis: SplitAxis, channel rawInput: String) {
        let parts = TwitchChannel.parseChannelList(rawInput)
        guard !parts.isEmpty else { return }

        guard let idx = activeTabIndex else {
            openChannelsSmart(rawInput)
            return
        }

        let snapshot = captureWorkspaceSnapshot()
        zoomedLeafID = nil
        var updatedRoot = settingsStore.settings.tabs[idx].root
        var lastLeafID: UUID?
        for ch in parts {
            let newLeaf = SplitLeaf(channel: ch)
            updatedRoot = updatedRoot.addingPane(axis: axis, newLeaf: newLeaf)
            lastLeafID = newLeaf.id
            recordRecentChannel(newLeaf.channel, kind: newLeaf.kind)
            _ = ensureChannel(name: newLeaf.channel, kind: newLeaf.kind)
        }
        settingsStore.settings.tabs[idx].root = updatedRoot
        if let lastLeafID {
            setFocusedLeaf(lastLeafID, inTab: settingsStore.settings.tabs[idx].id, focusComposer: true)
        }
        syncJoinedChannelsWithWorkspace()
        let totalAlongAxis = updatedRoot.linearChain(along: axis).count
        showUndoToast(
            axis == .horizontal ? "Added column (\(totalAlongAxis) equal columns)" : "Added row (\(totalAlongAxis) equal rows)",
            restoring: snapshot
        )
    }

    /// Equalizes all sibling panes in the active tab to even proportions.
    public func equalizeActiveTabPanes() {
        guard let idx = activeTabIndex else { return }
        let snapshot = captureWorkspaceSnapshot()
        settingsStore.settings.tabs[idx].root = settingsStore.settings.tabs[idx].root.equalized()
        showUndoToast("Equalized pane sizes", restoring: snapshot)
    }

    public func updateSplitRatio(tabID: UUID, branchID: UUID, ratio: Double) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        let updated = settingsStore.settings.tabs[idx].root.updatingRatio(branchID: branchID, ratio: ratio)
        guard updated != settingsStore.settings.tabs[idx].root else { return }
        settingsStore.settings.tabs[idx].root = updated
        showUndoToast(abs(ratio - 0.5) < 0.001 ? "Reset split divider" : "Resized panes", restoring: snapshot)
    }

    public func changeChannel(forLeaf leafID: UUID, inTab tabID: UUID, to rawChannel: String) {
        guard let idx = settingsStore.settings.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let snapshot = captureWorkspaceSnapshot()
        let tempLeaf = SplitLeaf(channel: rawChannel)
        settingsStore.settings.tabs[idx].root = settingsStore.settings.tabs[idx].root.updatingLeaf(
            leafID: leafID,
            channel: tempLeaf.channel,
            kind: tempLeaf.kind
        )
        recordRecentChannel(tempLeaf.channel, kind: tempLeaf.kind)
        _ = ensureChannel(name: tempLeaf.channel, kind: tempLeaf.kind)
        syncJoinedChannelsWithWorkspace()
        showUndoToast("Switched to \(tempLeaf.displayTitle)", restoring: snapshot)
    }

    public func focusLeaf(_ leafID: UUID, channel: String, focusComposer: Bool = false) {
        let owningTabID = settingsStore.settings.tabs.first(where: { $0.root.leaf(withID: leafID) != nil })?.id
            ?? settingsStore.settings.activeTabID
        if focusedLeafID != leafID {
            focusedLeafID = leafID
        }
        if let owningTabID {
            lastFocusedLeafByTabID[owningTabID] = leafID
        }
        if focusComposer {
            composerFocusNonce &+= 1
        }
        channels[channel.lowercased()]?.clearUnread()
    }

    public func applyBufferCapacityChange(_ newCapacity: Int) {
        for model in channels.values {
            model.resizeBuffer(to: newCapacity)
        }
    }

    // MARK: - Sending Messages & Commands

    public func sendUserInput(_ rawText: String, in channelName: String, leafID: UUID) {
        let key = channelName.lowercased()
        let action = ChatCommandParser.parse(input: rawText)

        switch action {
        case .clearLocalChat:
            channels[key]?.clearMessages()
        case .joinChannel(let target):
            openChannelInNewTab(target)
        case .openUserCard(let targetUser):
            requestedUserCard = (leafID: leafID, username: targetUser)
        case .localInfo(let info):
            if !info.isEmpty {
                enqueueMessage(.system(channel: key, text: info))
            }
        case .sendText(let text):
            let replyMsg = replyingTo.removeValue(forKey: leafID)

            let account = settingsStore.activeAccount
            if account.isAnonymous {
                enqueueMessage(.system(channel: key, text: "Sign in with a Twitch account in Settings (⌘,) to send messages in live channels."))
                return
            }

            Task { [weak self] in
                guard let self else { return }
                let sent = await self.ircClient.sendMessage(channel: key, text: text, replyParentMessageID: replyMsg?.id)
                if sent {
                    let isAction = text.lowercased().hasPrefix("/me ")
                    let displayBody = isAction ? String(text.dropFirst(4)) : text
                    let emotes = self.emoteManager.snapshot(for: key)
                    let segs = MessageParser.tokenize(text: displayBody, emotes: emotes)
                    let replyInfo = replyMsg.map {
                        ReplyInfo(parentMessageID: $0.id, parentUserLogin: $0.username, parentDisplayName: $0.displayName, parentMessageBody: $0.rawText)
                    }
                    let echo = ChatMessage(
                        id: "local-echo-\(UUID().uuidString)",
                        channel: key,
                        username: account.username,
                        displayName: account.displayName,
                        userColor: RGBColor(hex: "#A855F7"),
                        rawText: displayBody,
                        segments: segs,
                        flags: isAction ? [.action] : [],
                        reply: replyInfo
                    )
                    self.enqueueMessage(echo)
                } else {
                    self.enqueueMessage(.system(channel: key, text: "Failed to send message — check connection status."))
                }
            }
        }
    }

    // MARK: - Accounts, Official Twitch Device Code Flow & Auto-Refresh

    /// Effective Twitch Public Client ID: uses a user-configured override if set,
    /// otherwise falls back to ChatFrame's built-in Public Client ID.
    public var effectiveTwitchClientID: String {
        let custom = settingsStore.settings.twitchClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? TwitchAuthService.defaultClientID : custom
    }

    /// Starts official Twitch OAuth Device Code Flow (Public Client — no Client Secret needed).
    /// Polls until authorized, saves access + single-use refresh token to Keychain, reconnects IRC, and loads live follows.
    public func startDeviceSignIn(clientID: String? = nil, openBrowser: ((URL) -> Void)? = nil) {
        let provided = clientID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanID = provided.isEmpty ? effectiveTwitchClientID : provided
        guard !cleanID.isEmpty else {
            deviceAuthError = "Enter a valid Twitch Public Client ID."
            return
        }

        if !provided.isEmpty && provided != TwitchAuthService.defaultClientID {
            settingsStore.settings.twitchClientID = provided
        }
        deviceAuthTask?.cancel()
        deviceAuthError = nil
        deviceAuthStatusMessage = "Requesting activation code from Twitch…"
        isAuthenticating = true

        deviceAuthTask = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.authService.startDeviceAuth(clientID: cleanID)
                guard !Task.isCancelled else { return }
                self.activeDeviceAuthSession = session
                self.deviceAuthStatusMessage = "Enter code \(session.userCode) on Twitch to authorize…"
                openBrowser?(session.verificationURI)

                var pollInterval = max(3, session.interval)
                while !Task.isCancelled && !session.isExpired {
                    try? await Task.sleep(nanoseconds: UInt64(pollInterval) * 1_000_000_000)
                    guard !Task.isCancelled else { return }

                    let result = try await self.authService.pollDeviceToken(
                        clientID: cleanID,
                        deviceCode: session.deviceCode
                    )
                    switch result {
                    case .pending:
                        continue
                    case .slowDown:
                        pollInterval += 3
                        continue
                    case .authorized(let tokenResponse):
                        try await self.completeAuthorizedToken(
                            tokenResponse: tokenResponse,
                            clientID: cleanID,
                            method: .deviceCode
                        )
                        self.finishDeviceAuth(error: nil)
                        return
                    case .expired:
                        self.finishDeviceAuth(error: "Activation code expired. Click Sign in with Twitch to try again.")
                        return
                    case .denied:
                        self.finishDeviceAuth(error: "Authorization was cancelled on Twitch.")
                        return
                    case .failed(let msg):
                        self.finishDeviceAuth(error: msg)
                        return
                    }
                }
                if !Task.isCancelled {
                    self.finishDeviceAuth(error: "Activation timed out. Please try again.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.finishDeviceAuth(error: error.localizedDescription)
            }
        }
    }

    private func finishDeviceAuth(error: String?) {
        activeDeviceAuthSession = nil
        deviceAuthStatusMessage = nil
        deviceAuthError = error
        isAuthenticating = false
    }

    public func cancelDeviceSignIn() {
        deviceAuthTask?.cancel()
        deviceAuthTask = nil
        finishDeviceAuth(error: nil)
    }

    /// Called when macOS wakes from sleep so expired/expiring OAuth tokens rotate immediately
    /// instead of waiting for timers or failing IRC/Helix calls.
    public func handleSystemWake() {
        let acc = settingsStore.activeAccount
        guard !acc.isAnonymous else { return }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.refreshActiveAccountToken(force: false)
            await self.refreshFollowedLiveStreams()
            self.refreshAllStreamMetadata()
        }
    }

    /// Validates a manually pasted Access Token (and optional Refresh Token + Client ID) via Twitch's
    /// `/oauth2/validate` endpoint to auto-detect username, user ID, Client ID, scopes, and expiry.
    public func addAccountWithValidatedToken(
        oauthToken: String,
        refreshToken: String? = nil,
        clientIDOverride: String? = nil,
        usernameHint: String = ""
    ) async -> Result<TwitchAccount, Error> {
        let cleanToken = oauthToken
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "oauth:", with: "")
        let cleanRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanClientOverride = clientIDOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            return .failure(TwitchAuthError.invalidToken)
        }

        do {
            let validated = try await authService.validateToken(cleanToken)
            let resolvedClientID = (cleanClientOverride?.isEmpty == false ? cleanClientOverride : nil) ?? validated.clientID
            let resolvedRefresh = (cleanRefresh?.isEmpty == false ? cleanRefresh : nil)
            let bundle = TwitchTokenBundle(
                accessToken: cleanToken,
                refreshToken: resolvedRefresh,
                clientID: resolvedClientID,
                expiresAt: validated.expiresAt,
                scopes: validated.scopes
            )
            let acc = upsertAccount(
                username: validated.login,
                displayName: validated.login,
                userID: validated.userID,
                method: resolvedRefresh != nil ? .deviceCode : .manualToken,
                clientID: resolvedClientID,
                expiresAt: validated.expiresAt,
                scopes: validated.scopes,
                tokenBundle: bundle
            )
            lastTokenRefreshError = nil
            lastTokenValidationAt = Date()
            reconnectWithActiveAccount()
            showToast(resolvedRefresh != nil ? "Signed in as @\(acc.username) (auto-refresh enabled)" : "Signed in as @\(acc.username)")
            Task { [weak self] in
                await self?.refreshFollowedLiveStreams()
                self?.refreshAllStreamMetadata()
            }
            return .success(acc)
        } catch let authErr as TwitchAuthError {
            if case .invalidToken = authErr {
                return .failure(authErr)
            }
            // Network unreachable fallback if user provided usernameHint
            let hint = usernameHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !hint.isEmpty else { return .failure(authErr) }
            addAccount(username: hint, oauthToken: cleanToken)
            return .success(settingsStore.activeAccount)
        } catch {
            return .failure(error)
        }
    }

    private func addAccount(username: String, oauthToken: String) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanToken = oauthToken.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "oauth:", with: "")
        guard !cleanUser.isEmpty, !cleanToken.isEmpty else { return }

        let bundle = TwitchTokenBundle(accessToken: cleanToken)
        _ = upsertAccount(
            username: cleanUser,
            displayName: username.trimmingCharacters(in: .whitespacesAndNewlines),
            userID: "",
            method: .manualToken,
            clientID: nil,
            expiresAt: nil,
            scopes: [],
            tokenBundle: bundle
        )
        reconnectWithActiveAccount()
    }

    private func resetAuthState(lastValidationAt: Date? = nil) {
        authGeneration &+= 1
        inFlightTokenRefreshTask?.cancel()
        inFlightTokenRefreshTask = nil
        isRefreshingToken = false
        lastTokenRefreshError = nil
        deviceAuthError = nil
        self.lastTokenValidationAt = lastValidationAt
    }

    public func selectAccount(_ accountID: UUID?) {
        resetAuthState()
        settingsStore.settings.activeAccountID = accountID
        followedLiveStreams = []
        reconnectWithActiveAccount()
        Task { [weak self] in
            await self?.ensureValidActiveSessionOnStartup()
        }
    }

    public func removeAccount(_ accountID: UUID) {
        if let acc = settingsStore.settings.accounts.first(where: { $0.id == accountID }) {
            KeychainStore.deleteToken(forAccount: acc.username)
        }
        settingsStore.settings.accounts.removeAll { $0.id == accountID }
        if settingsStore.settings.activeAccountID == accountID {
            resetAuthState()
            settingsStore.settings.activeAccountID = nil
            followedLiveStreams = []
            reconnectWithActiveAccount()
        }
    }

    /// Validates the active account's token and silently rotates access + single-use refresh tokens when needed.
    /// Deduplicates all concurrent callers onto a single in-flight Task so Twitch's single-use refresh tokens
    /// can NEVER be double-spent or revoked by parallel startup/IRC/Helix/timer triggers!
    @discardableResult
    public func refreshActiveAccountToken(force: Bool = false) async -> Bool {
        if let existing = inFlightTokenRefreshTask {
            return await existing.value
        }

        let acc = settingsStore.activeAccount
        guard !acc.isAnonymous else { return false }
        guard let bundle = KeychainStore.loadTokenBundle(forAccount: acc.username) else {
            lastTokenRefreshError = "Token missing from Keychain — sign in again"
            return false
        }

        let fallbackCID = acc.clientID ?? effectiveTwitchClientID
        let effectiveCID = bundle.effectiveClientID(fallback: fallbackCID)
        let canRefresh = bundle.effectiveCanAutoRefresh(fallbackClientID: fallbackCID)
        let effectiveExpiry = bundle.expiresAt ?? acc.tokenExpiresAt
        let isExpiringSoon: Bool = {
            guard let exp = effectiveExpiry else { return false }
            return exp.timeIntervalSinceNow <= 30 * 60
        }()

        // Fast zero-network path on periodic 2-minute timer ticks when token is healthy (>30m left)
        // and was validated within the last 55 minutes!
        if !force && !isExpiringSoon && effectiveExpiry != nil,
           let lastVal = lastTokenValidationAt, Date().timeIntervalSince(lastVal) < 55 * 60 {
            if lastTokenRefreshError != nil {
                lastTokenRefreshError = nil
            }
            return true
        }

        let capturedGeneration = authGeneration
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            self.isRefreshingToken = true
            defer {
                if self.authGeneration == capturedGeneration {
                    self.isRefreshingToken = false
                    self.inFlightTokenRefreshTask = nil
                }
            }

            // 1. Rotate directly if forced or expiring within 30 minutes (or already expired)
            if canRefresh, let refresh = bundle.refreshToken, let clientID = effectiveCID,
               (force || isExpiringSoon) {
                return await self.performTokenRotation(
                    account: acc,
                    bundle: bundle,
                    clientID: clientID,
                    refreshToken: refresh,
                    notifySuccess: force,
                    generation: capturedGeneration
                )
            }

            // 2. Otherwise validate current token to keep expiry/userID/scopes fresh
            do {
                let validated = try await self.authService.validateToken(bundle.accessToken)
                guard !Task.isCancelled, self.authGeneration == capturedGeneration else { return false }
                let resolvedCID = effectiveCID ?? validated.clientID
                let updatedBundle = TwitchTokenBundle(
                    accessToken: bundle.accessToken,
                    refreshToken: bundle.refreshToken,
                    clientID: resolvedCID,
                    expiresAt: validated.expiresAt,
                    scopes: validated.scopes
                )
                KeychainStore.saveTokenBundle(updatedBundle, forAccount: acc.username)
                self.lastTokenValidationAt = Date()
                self.lastTokenRefreshError = nil
                if let idx = self.settingsStore.settings.accounts.firstIndex(where: { $0.id == acc.id }) {
                    self.settingsStore.settings.accounts[idx].userID = validated.userID
                    self.settingsStore.settings.accounts[idx].clientID = resolvedCID
                    self.settingsStore.settings.accounts[idx].tokenExpiresAt = validated.expiresAt
                    self.settingsStore.settings.accounts[idx].scopes = validated.scopes
                }

                // If validation reveals expiry is within 30m, rotate immediately in the same serialized task!
                if updatedBundle.effectiveCanAutoRefresh(fallbackClientID: resolvedCID),
                   let refresh = updatedBundle.refreshToken,
                   updatedBundle.needsRefresh(within: 30 * 60) {
                    return await self.performTokenRotation(
                        account: acc,
                        bundle: updatedBundle,
                        clientID: resolvedCID,
                        refreshToken: refresh,
                        notifySuccess: false,
                        generation: capturedGeneration
                    )
                }
                return true
            } catch TwitchAuthError.invalidToken {
                guard !Task.isCancelled, self.authGeneration == capturedGeneration else { return false }
                // Access token is rejected (401) — immediately rotate if we have a refresh token!
                if canRefresh, let refresh = bundle.refreshToken, let clientID = effectiveCID {
                    return await self.performTokenRotation(
                        account: acc,
                        bundle: bundle,
                        clientID: clientID,
                        refreshToken: refresh,
                        notifySuccess: force,
                        generation: capturedGeneration
                    )
                }
                self.lastTokenRefreshError = "Token expired — paste a new token or sign in"
                if let idx = self.settingsStore.settings.accounts.firstIndex(where: { $0.id == acc.id }) {
                    self.settingsStore.settings.accounts[idx].tokenExpiresAt = Date.distantPast
                }
                return false
            } catch {
                // Transient network error or cancellation: do NOT mark token expired or wipe valid credentials
                return false
            }
        }

        inFlightTokenRefreshTask = task
        return await task.value
    }

    private func performTokenRotation(
        account acc: TwitchAccount,
        bundle: TwitchTokenBundle,
        clientID: String,
        refreshToken: String,
        notifySuccess: Bool,
        generation: UInt64
    ) async -> Bool {
        do {
            let refreshed = try await authService.refreshAccessToken(clientID: clientID, refreshToken: refreshToken)
            guard !Task.isCancelled, authGeneration == generation else { return false }
            // Guarantee accurate expiresAt even if Twitch omits expires_in on refresh
            var newExpiresAt = refreshed.expiresAt
            var resolvedScopes = refreshed.scopes.isEmpty ? bundle.scopes : refreshed.scopes
            if newExpiresAt == nil {
                if let validated = try? await authService.validateToken(refreshed.accessToken) {
                    newExpiresAt = validated.expiresAt
                    if !validated.scopes.isEmpty { resolvedScopes = validated.scopes }
                } else {
                    newExpiresAt = Date().addingTimeInterval(4 * 3600)
                }
            }
            guard !Task.isCancelled, authGeneration == generation else { return false }

            // CRITICAL: Always persist the newly rotated single-use refresh token immediately!
            let nextBundle = TwitchTokenBundle(
                accessToken: refreshed.accessToken,
                refreshToken: refreshed.refreshToken ?? refreshToken,
                clientID: clientID,
                expiresAt: newExpiresAt,
                scopes: resolvedScopes
            )
            KeychainStore.saveTokenBundle(nextBundle, forAccount: acc.username)
            lastTokenValidationAt = Date()
            lastTokenRefreshError = nil
            if let idx = settingsStore.settings.accounts.firstIndex(where: { $0.id == acc.id }) {
                settingsStore.settings.accounts[idx].clientID = clientID
                settingsStore.settings.accounts[idx].tokenExpiresAt = newExpiresAt
                settingsStore.settings.accounts[idx].scopes = resolvedScopes
            }
            reconnectWithActiveAccount()
            if notifySuccess {
                showToast("Refreshed Twitch session for @\(acc.username)")
            }
            return true
        } catch is CancellationError {
            return false
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return false
        } catch let authErr as TwitchAuthError {
            guard !Task.isCancelled, authGeneration == generation else { return false }
            if case .unauthorized = authErr {
                lastTokenRefreshError = "Refresh token revoked or expired — sign in again"
                if let idx = settingsStore.settings.accounts.firstIndex(where: { $0.id == acc.id }) {
                    settingsStore.settings.accounts[idx].tokenExpiresAt = Date.distantPast
                }
                if notifySuccess {
                    showToast("Twitch session expired — sign in again in Settings")
                }
            } else {
                lastTokenRefreshError = authErr.localizedDescription
            }
            return false
        } catch {
            guard !Task.isCancelled, authGeneration == generation else { return false }
            lastTokenRefreshError = error.localizedDescription
            return false
        }
    }

    private func resolvedClientID(for account: TwitchAccount, bundle: TwitchTokenBundle) -> String? {
        bundle.effectiveClientID(fallback: account.clientID ?? effectiveTwitchClientID)
    }

    /// Fetches the signed-in user's live followed channels via official Helix `GET /helix/streams/followed`.
    public func refreshFollowedLiveStreams() async {
        let acc = settingsStore.activeAccount
        let capturedGeneration = authGeneration
        guard !acc.isAnonymous,
              let bundle = KeychainStore.loadTokenBundle(forAccount: acc.username),
              let clientID = resolvedClientID(for: acc, bundle: bundle),
              !acc.userID.isEmpty else {
            if !followedLiveStreams.isEmpty { followedLiveStreams = [] }
            return
        }
        let hasFollowScope = acc.scopes.isEmpty || acc.scopes.contains("user:read:follows")
        guard hasFollowScope else {
            if !followedLiveStreams.isEmpty { followedLiveStreams = [] }
            return
        }

        do {
            let streams = try await authService.fetchFollowedLiveStreams(
                userID: acc.userID,
                accessToken: bundle.accessToken,
                clientID: clientID
            )
            guard authGeneration == capturedGeneration else { return }
            if followedLiveStreams != streams {
                followedLiveStreams = streams
            }
        } catch TwitchAuthError.unauthorized {
            guard authGeneration == capturedGeneration else { return }
            if await refreshActiveAccountToken(force: true),
               authGeneration == capturedGeneration,
               let nextBundle = KeychainStore.loadTokenBundle(forAccount: acc.username),
               let nextClientID = resolvedClientID(for: acc, bundle: nextBundle) {
                if let streams = try? await authService.fetchFollowedLiveStreams(
                    userID: acc.userID,
                    accessToken: nextBundle.accessToken,
                    clientID: nextClientID
                ), authGeneration == capturedGeneration, followedLiveStreams != streams {
                    followedLiveStreams = streams
                }
            }
        } catch {
            // Keep existing list silently on transient network blip
        }
    }

    /// Fetches User Card relationship (subage + followage), augmenting with official Helix
    /// `GET /helix/channels/followed` when inspecting the signed-in user (since Twitch removed
    /// public unauthenticated followage lookups for other users).
    public func fetchUserRelationship(username: String, channel: String) async -> UserChannelRelationship? {
        let lowerUser = username.lowercased()
        let lowerChannel = channel.lowercased()
        var rel = await metadataService.fetchUserChannelRelationship(username: lowerUser, channel: lowerChannel)

        // If Twitch IVR returned followedAt == nil and we're inspecting the signed-in account,
        // query official Helix /helix/channels/followed using our authenticated token!
        let acc = settingsStore.activeAccount
        if rel?.followedAt == nil,
           !acc.isAnonymous,
           acc.username == lowerUser,
           !acc.userID.isEmpty,
           let bundle = KeychainStore.loadTokenBundle(forAccount: acc.username),
           let clientID = resolvedClientID(for: acc, bundle: bundle) {
            var roomID = channels[lowerChannel]?.roomState.roomID ?? ""
            if roomID.isEmpty {
                roomID = channels[lowerChannel]?.streamInfo.userID ?? ""
            }
            if roomID.isEmpty, let info = await metadataService.fetchStreamInfo(channel: lowerChannel) {
                roomID = info.userID
            }
            if !roomID.isEmpty,
               let helixDate = await authService.fetchUserFollowDate(
                   userID: acc.userID,
                   broadcasterID: roomID,
                   accessToken: bundle.accessToken,
                   clientID: clientID
               ) {
                if let existing = rel {
                    rel = UserChannelRelationship(
                        username: existing.username,
                        channel: existing.channel,
                        followedAt: helixDate,
                        isSubscribed: existing.isSubscribed,
                        subTier: existing.subTier,
                        subType: existing.subType,
                        cumulativeMonths: existing.cumulativeMonths,
                        streakMonths: existing.streakMonths,
                        subEndsAt: existing.subEndsAt,
                        subStartsAt: existing.subStartsAt,
                        giftGiverDisplayName: existing.giftGiverDisplayName,
                        isFounder: existing.isFounder
                    )
                } else {
                    rel = UserChannelRelationship(username: lowerUser, channel: lowerChannel, followedAt: helixDate)
                }
            }
        }
        return rel
    }

    public func canAutoRefreshAccount(_ account: TwitchAccount) -> Bool {
        guard !account.isAnonymous else { return false }
        let fallbackCID = account.clientID ?? effectiveTwitchClientID
        return KeychainStore.loadTokenBundle(forAccount: account.username)?
            .effectiveCanAutoRefresh(fallbackClientID: fallbackCID) ?? false
    }

    private func ensureValidActiveSessionOnStartup() async {
        let acc = settingsStore.activeAccount
        guard !acc.isAnonymous else {
            followedLiveStreams = []
            return
        }
        _ = await refreshActiveAccountToken(force: false)
        await refreshFollowedLiveStreams()
        refreshAllStreamMetadata()
    }

    private func completeAuthorizedToken(
        tokenResponse: TwitchTokenResponse,
        clientID: String,
        method: TwitchAuthMethod
    ) async throws {
        let validated = try await authService.validateToken(tokenResponse.accessToken)
        let expiresAt = tokenResponse.expiresAt ?? validated.expiresAt
        let scopes = tokenResponse.scopes.isEmpty ? validated.scopes : tokenResponse.scopes
        let bundle = TwitchTokenBundle(
            accessToken: tokenResponse.accessToken,
            refreshToken: tokenResponse.refreshToken,
            clientID: clientID,
            expiresAt: expiresAt,
            scopes: scopes
        )
        let acc = upsertAccount(
            username: validated.login,
            displayName: validated.login,
            userID: validated.userID,
            method: method,
            clientID: clientID,
            expiresAt: expiresAt,
            scopes: scopes,
            tokenBundle: bundle
        )
        reconnectWithActiveAccount()
        showToast("Signed in as @\(acc.username) (auto-refresh enabled)")
        Task { [weak self] in
            await self?.refreshFollowedLiveStreams()
            self?.refreshAllStreamMetadata()
        }
    }

    private func upsertAccount(
        username: String,
        displayName: String,
        userID: String,
        method: TwitchAuthMethod,
        clientID: String?,
        expiresAt: Date?,
        scopes: [String],
        tokenBundle: TwitchTokenBundle
    ) -> TwitchAccount {
        let cleanUser = username.lowercased()
        KeychainStore.saveTokenBundle(tokenBundle, forAccount: cleanUser)

        // Immediately clear any stale expired/revoked error state upon fresh sign-in / re-login!
        resetAuthState(lastValidationAt: Date())

        if let idx = settingsStore.settings.accounts.firstIndex(where: { $0.username == cleanUser }) {
            settingsStore.settings.accounts[idx].displayName = displayName
            if !userID.isEmpty { settingsStore.settings.accounts[idx].userID = userID }
            settingsStore.settings.accounts[idx].authMethod = method
            settingsStore.settings.accounts[idx].clientID = clientID
            settingsStore.settings.accounts[idx].tokenExpiresAt = expiresAt
            settingsStore.settings.accounts[idx].scopes = scopes
            let acc = settingsStore.settings.accounts[idx]
            settingsStore.settings.activeAccountID = acc.id
            return acc
        } else {
            let acc = TwitchAccount(
                username: cleanUser,
                displayName: displayName,
                userID: userID,
                isAnonymous: false,
                authMethod: method,
                clientID: clientID,
                tokenExpiresAt: expiresAt,
                scopes: scopes
            )
            settingsStore.settings.accounts.append(acc)
            settingsStore.settings.activeAccountID = acc.id
            return acc
        }
    }

    private func reconnectWithActiveAccount() {
        let acc = settingsStore.activeAccount
        let token = acc.isAnonymous ? nil : KeychainStore.loadToken(forAccount: acc.username)
        Task { [weak self] in
            await self?.ircClient.updateCredentials(account: acc, oauthToken: token)
        }
    }

    // MARK: - Ignore / Highlight Quick Actions

    public func ignoreUser(_ username: String) {
        let lower = username.lowercased()
        if let idx = settingsStore.settings.ignoredUsers.firstIndex(of: lower) {
            settingsStore.settings.ignoredUsers.remove(at: idx)
            showToast("Unignored @\(lower)")
        } else {
            settingsStore.settings.ignoredUsers.append(lower)
            showToast("Ignored @\(lower)")
        }
    }

    public func isUserIgnored(_ username: String) -> Bool {
        settingsStore.settings.ignoredUsers.contains(username.lowercased())
    }

    public func isUserHighlighted(_ username: String) -> Bool {
        let lower = username.lowercased()
        return settingsStore.settings.highlightRules.contains {
            $0.matchUsernameOnly && $0.pattern.lowercased() == lower && $0.isEnabled
        }
    }

    public func addUserHighlight(_ username: String) {
        let lower = username.lowercased()
        if let idx = settingsStore.settings.highlightRules.firstIndex(where: { $0.matchUsernameOnly && $0.pattern.lowercased() == lower }) {
            settingsStore.settings.highlightRules.remove(at: idx)
            showToast("Removed highlight for @\(lower)")
            return
        }
        settingsStore.settings.highlightRules.append(
            HighlightRule(
                pattern: lower,
                matchUsernameOnly: true,
                color: RGBColor(hex: "#F59E0B", alpha: 0.24),
                playSound: false,
                showInMentions: true
            )
        )
        showToast("Highlighting @\(lower)")
    }

    // MARK: - IRC Event Handling

    private func handleIRCEvent(_ event: TwitchIRCEvent) {
        switch event {
        case .connectionStateChanged(let status):
            if self.connectionStatus != status {
                self.connectionStatus = status
            }
        case .authenticated(let username, let isAnonymous):
            let isReconnect = hasAuthenticatedOnce
            hasAuthenticatedOnce = true
            let statusMsg = isAnonymous
                ? "Connected anonymously to Twitch IRC (read-only). Add an account in Settings to chat."
                : "Connected to Twitch IRC as \(username)."
            for (_, ch) in channels where ch.kind == .twitch {
                enqueueMessage(.system(channel: ch.id, text: isReconnect ? "Reconnected to Twitch IRC — checking for missed messages…" : statusMsg))
                if isReconnect && settingsStore.settings.autoBackfillOnReconnect && settingsStore.settings.enableRemoteRecentMessages {
                    let channelID = ch.id
                    let afterDate = ch.newestLiveMessageTimestamp
                    Task { [weak self] in
                        await self?.backfillReconnectGap(for: channelID, after: afterDate)
                    }
                }
            }
        case .notice(let channel, let text):
            let lowerNotice = text.lowercased()
            if lowerNotice.contains("login authentication failed") || lowerNotice.contains("improperly formatted auth") {
                if canAutoRefreshAccount(settingsStore.activeAccount) {
                    Task { [weak self] in
                        _ = await self?.refreshActiveAccountToken(force: true)
                    }
                } else {
                    showToast("Twitch token expired — update in Settings → Accounts")
                }
            }
            if let ch = channel {
                enqueueMessage(.system(channel: ch, text: text))
            }
        case .messages(let batch):
            processIRCBatch(batch)
        }
    }

    /// Directly processes an IRC batch (used internally and by tests to verify headless background logging).
    public func ingestIRCBatch(_ batch: [IRCMessage]) {
        processIRCBatch(batch)
    }

    private func processIRCBatch(_ batch: [IRCMessage]) {
        let selfUser = settingsStore.activeAccount.isAnonymous ? nil : settingsStore.activeAccount.username
        let rules = settingsStore.settings.highlightRules
        let ignored = Set(settingsStore.settings.ignoredUsers.map { $0.lowercased() })
        let blocked = settingsStore.settings.blockedWords
        let bgSet = Set(settingsStore.settings.backgroundLoggedChannels.map { $0.lowercased() })
        let bgLoggingActive = settingsStore.settings.enableBackgroundMode && !settingsStore.settings.pauseBackgroundLogging

        var directDiskBatch: [ChatMessage] = []
        // Cache per-channel emote snapshot & parser context across all messages in this batch
        var uiContexts: [String: MessageParser.Context] = [:]
        lazy var headlessContext = MessageParser.Context(
            selfUsername: selfUser,
            highlightRules: [],
            ignoredUsers: ignored,
            blockedWords: blocked,
            emotes: ChannelEmoteSnapshot()
        )

        func parserContext(for channel: String, hasUIChannel: Bool) -> MessageParser.Context {
            guard hasUIChannel else { return headlessContext }
            if let existing = uiContexts[channel] { return existing }
            let ctx = MessageParser.Context(
                selfUsername: selfUser,
                highlightRules: rules,
                ignoredUsers: ignored,
                blockedWords: blocked,
                emotes: emoteManager.snapshot(for: channel)
            )
            uiContexts[channel] = ctx
            return ctx
        }

        for irc in batch {
            switch irc.command {
            case "PRIVMSG", "USERNOTICE":
                guard let ch = irc.channel else { continue }
                let hasUIChannel = !isHeadlessBackgroundMode && channels[ch] != nil
                let isBgLogged = bgLoggingActive && bgSet.contains(ch)
                guard hasUIChannel || isBgLogged else { continue }

                let ctx = parserContext(for: ch, hasUIChannel: hasUIChannel)
                let parsed = (irc.command == "PRIVMSG")
                    ? MessageParser.parsePRIVMSG(irc, context: ctx)
                    : MessageParser.parseUSERNOTICE(irc, context: ctx)
                if let msg = parsed {
                    if hasUIChannel {
                        enqueueMessage(msg)
                    } else if isBgLogged {
                        directDiskBatch.append(msg)
                    }
                }

            case "ROOMSTATE":
                guard !isHeadlessBackgroundMode, let ch = irc.channel, let model = channels[ch] else { continue }
                var rs = model.roomState
                if let roomID = irc.tags["room-id"], !roomID.isEmpty {
                    let changed = rs.roomID != roomID
                    rs.roomID = roomID
                    if changed {
                        Task { [weak self] in
                            await self?.loadChannelEmotesAndRetokenize(channel: ch, roomID: roomID)
                        }
                    }
                }
                if let v = irc.tags["emote-only"] { rs.emoteOnly = (v == "1") }
                if let v = irc.tags["followers-only"], let mins = Int(v) { rs.followersOnlyMinutes = mins }
                if let v = irc.tags["r9k"] { rs.r9k = (v == "1") }
                if let v = irc.tags["slow"], let secs = Int(v) { rs.slowSeconds = secs }
                if let v = irc.tags["subs-only"] { rs.subsOnly = (v == "1") }
                if model.roomState != rs {
                    model.roomState = rs
                }
                if !model.isJoined {
                    model.isJoined = true
                    enqueueMessage(.system(channel: ch, text: "Joined \(ch)"))
                }

            case "CLEARCHAT":
                guard !isHeadlessBackgroundMode, let ch = irc.channel, let model = channels[ch] else { continue }
                if let targetUser = irc.trailingText, !targetUser.isEmpty {
                    let lowerTarget = targetUser.lowercased()
                    let duration = irc.tags["ban-duration"].flatMap(Int.init)
                    let reason = duration.map { "timed out (\($0)s)" } ?? "banned"
                    // Also mark any message still inside the 16ms pending batch!
                    if var pending = pendingMessages[ch] {
                        for i in pending.indices where pending[i].username == lowerTarget && !pending[i].flags.contains(.deleted) {
                            pending[i].flags.insert(.deleted)
                            pending[i].deletionReason = reason
                        }
                        pendingMessages[ch] = pending
                    }
                    model.markUserTimedOut(username: targetUser, durationSeconds: duration)
                    let desc = duration.map { "\(targetUser) was timed out for \($0)s" } ?? "\(targetUser) was permanently banned"
                    enqueueMessage(.system(channel: ch, text: desc))
                } else {
                    enqueueMessage(.system(channel: ch, text: "Chat was cleared by a moderator."))
                }

            case "CLEARMSG":
                guard !isHeadlessBackgroundMode, let ch = irc.channel, let model = channels[ch] else { continue }
                if let targetID = irc.tags["target-msg-id"], !targetID.isEmpty {
                    var foundInPending = false
                    if var pending = pendingMessages[ch] {
                        for i in pending.indices where pending[i].id == targetID {
                            pending[i].flags.insert(.deleted)
                            pending[i].deletionReason = "deleted"
                            foundInPending = true
                        }
                        if foundInPending {
                            pendingMessages[ch] = pending
                        }
                    }
                    let matchedBuffered = model.markMessageDeleted(messageID: targetID)
                    // If the message was deleted before we buffered it, synthesize it from CLEARMSG's
                    // login + trailing text so the deleted message is still preserved!
                    if !foundInPending && matchedBuffered == 0,
                       let login = irc.tags["login"], !login.isEmpty,
                       let deletedBody = irc.trailingText, !deletedBody.isEmpty {
                        let emotes = emoteManager.snapshot(for: ch)
                        let segs = MessageParser.tokenize(text: deletedBody, emotes: emotes)
                        let sentDate = irc.tags["tmi-sent-ts"].flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000.0) } ?? Date()
                        let deletedMsg = ChatMessage(
                            id: targetID,
                            channel: ch,
                            timestamp: sentDate,
                            username: login,
                            displayName: login,
                            userColor: RGBColor.defaultTwitchColor(for: login),
                            rawText: deletedBody,
                            segments: segs,
                            flags: [.deleted],
                            deletionReason: "deleted"
                        )
                        enqueueMessage(deletedMsg)
                    }
                }

            default:
                break
            }
        }

        // Zero-render background logging path: persist directly to daily JSONL disk archive!
        if !directDiskBatch.isEmpty {
            var nextCounts = backgroundStats.loggedCounts
            for msg in directDiskBatch {
                nextCounts[msg.channel, default: 0] += 1
            }
            backgroundStats.loggedCounts = nextCounts
            backgroundStats.totalLogged += directDiskBatch.count
            let toPersist = directDiskBatch
            Task { [historyStore] in
                await historyStore.enqueuePersist(toPersist)
            }
        }
    }

    private func enqueueMessage(_ message: ChatMessage) {
        pendingMessages[message.channel, default: []].append(message)
        messagesInCurrentSecond += 1

        if message.flags.contains(.mention) && message.channel != "/mentions" {
            pendingMentions.append(message)
        }
        scheduleFlushIfNeeded()
    }

    /// On-demand 16ms coalesced flush: 0% CPU when idle, 60Hz batched flushes under heavy load!
    private func scheduleFlushIfNeeded() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
            MainActor.assumeIsolated {
                self?.flushScheduled = false
                self?.flushPendingBatches()
            }
        }
    }

    private func flushPendingBatches() {
        guard !pendingMessages.isEmpty || !pendingMentions.isEmpty else { return }

        let activeTabChannels = Set(activeTab?.root.allLeaves.map(\.channel) ?? [])
        let bgLoggingActive = settingsStore.settings.enableBackgroundMode && !settingsStore.settings.pauseBackgroundLogging
        let bgSet = bgLoggingActive ? Set(settingsStore.settings.backgroundLoggedChannels.map { $0.lowercased() }) : []
        var shouldPlaySound = false
        var persistQueue: [ChatMessage] = []

        for (channelKey, batch) in pendingMessages {
            guard let model = channels[channelKey] else { continue }
            let isVisible = activeTabChannels.contains(channelKey)
            model.appendBatch(batch, isFocused: isVisible)

            if !shouldPlaySound && settingsStore.settings.playHighlightSounds {
                shouldPlaySound = batch.contains { $0.flags.contains(.highlightSound) }
            }

            let shouldPersist = model.kind != .mentions && (
                settingsStore.settings.enableLocalHistoryPersistence || bgSet.contains(channelKey)
            )
            if shouldPersist {
                persistQueue.append(contentsOf: batch)
            }
        }
        pendingMessages.removeAll(keepingCapacity: true)

        if !persistQueue.isEmpty {
            let toPersist = persistQueue
            Task { [historyStore] in
                await historyStore.enqueuePersist(toPersist)
            }
        }

        if !pendingMentions.isEmpty {
            if let mentionsModel = channels["/mentions"] {
                let isVisible = activeTabChannels.contains("/mentions")
                mentionsModel.appendBatch(pendingMentions, isFocused: isVisible)
            }
            if !shouldPlaySound && settingsStore.settings.playHighlightSounds {
                shouldPlaySound = pendingMentions.contains { $0.flags.contains(.highlightSound) }
            }
            pendingMentions.removeAll(keepingCapacity: true)
        }

        if shouldPlaySound {
            let now = Date()
            if now.timeIntervalSince(lastHighlightSoundTime) >= 2.5 {
                lastHighlightSoundTime = now
                #if canImport(AppKit)
                NSSound(named: "Tink")?.play()
                #endif
            }
        }
    }

    private func updateMetrics() {
        let rate = Double(messagesInCurrentSecond)
        messagesInCurrentSecond = 0
        if metrics.messagesPerSecond != rate {
            metrics.messagesPerSecond = rate
        }
        if settingsStore.settings.showPerformanceHUD {
            let total = channels.values.reduce(0) { $0 + $1.messages.count }
            if metrics.totalBufferedMessages != total {
                metrics.totalBufferedMessages = total
            }
        }
        if settingsStore.settings.showHypePulse {
            for model in channels.values where model.kind != .mentions {
                model.refreshPulse()
            }
        }
    }

    private var activelyJoinedIRCChannels: Set<String> = []

    private func syncJoinedChannelsWithWorkspace() {
        var desiredTwitchChannels: Set<String> = []
        var openWorkspaceChannels: Set<String> = ["/mentions"]
        var openLeafIDs: Set<UUID> = []

        // 1. Open UI workspace channels (only when NOT in headless background-only mode!)
        if !isHeadlessBackgroundMode {
            for tab in settingsStore.settings.tabs {
                for leaf in tab.root.allLeaves {
                    openLeafIDs.insert(leaf.id)
                    openWorkspaceChannels.insert(leaf.channel)
                    _ = ensureChannel(name: leaf.channel, kind: leaf.kind)
                    if leaf.kind == .twitch {
                        desiredTwitchChannels.insert(leaf.channel)
                    }
                }
            }

            // Prune closed UI channels so closed tabs stop consuming RAM, pulse ticks, and metadata polling.
            let closedChannels = channels.keys.filter { !openWorkspaceChannels.contains($0) }
            for ch in closedChannels {
                channels.removeValue(forKey: ch)
                backfilledChannels.remove(ch)
            }
            if !replyingTo.isEmpty {
                replyingTo = replyingTo.filter { openLeafIDs.contains($0.key) }
            }
        }

        // 2. Background-logged channels (joined silently even when NOT open in any tab OR when window is closed!)
        if settingsStore.settings.enableBackgroundMode && !settingsStore.settings.pauseBackgroundLogging {
            for raw in settingsStore.settings.backgroundLoggedChannels {
                if let clean = TwitchChannel.validLogin(raw) {
                    desiredTwitchChannels.insert(clean)
                }
            }
        }

        // Collect diffs synchronously and execute JOIN/PART in a single ordered Task.
        let toJoin = desiredTwitchChannels.subtracting(activelyJoinedIRCChannels)
        let toPart = activelyJoinedIRCChannels.subtracting(desiredTwitchChannels)
        activelyJoinedIRCChannels.formUnion(toJoin)
        activelyJoinedIRCChannels.subtract(toPart)

        if !toJoin.isEmpty || !toPart.isEmpty {
            Task { [weak self] in
                guard let self else { return }
                for ch in toPart {
                    await self.ircClient.part(channel: ch)
                }
                for ch in toJoin {
                    await self.ircClient.join(channel: ch)
                }
            }
        }
    }

    private func loadChannelEmotesAndRetokenize(channel: String, roomID: String, allowDelayedRetry: Bool = true) async {
        let allComplete = await emoteManager.loadChannelResources(channel: channel, roomID: roomID)
        let snap = emoteManager.snapshot(for: channel)
        channels[channel]?.retokenizeEmotes(using: snap)
        NotificationCenter.default.post(
            name: Notification.Name("com.chatter.emoteMediaLoaded"),
            object: nil,
            userInfo: ["channel": channel]
        )
        if !allComplete && allowDelayedRetry {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self, self.channels[channel] != nil else { return }
                await self.loadChannelEmotesAndRetokenize(channel: channel, roomID: roomID, allowDelayedRetry: false)
            }
        }
    }

    private func loadMetadataAndEmotes(for channel: String) async {
        if let info = await metadataService.fetchStreamInfo(channel: channel) {
            processStreamInfoUpdate(info, for: channel)
            if !info.userID.isEmpty {
                channels[channel]?.roomState.roomID = info.userID
                await loadChannelEmotesAndRetokenize(channel: channel, roomID: info.userID)
            }
        }
    }

    // MARK: - Comprehensive Chat History & Merging

    /// Loads local disk history instantly and merges remote `recent-messages.robotty.de` backfill
    /// seamlessly in chronological order with exact + fuzzy deduplication.
    public func loadInitialHistory(for channel: String) async {
        let key = channel.lowercased()
        guard let model = channels[key], model.kind == .twitch else { return }
        guard !backfilledChannels.contains(key) else { return }
        backfilledChannels.insert(key)

        model.isSyncingHistory = true
        defer { model.isSyncingHistory = false }

        let limit = settingsStore.settings.recentMessagesLimit
        let showDivider = settingsStore.settings.showHistoryDivider

        // 1. Instant local persisted history load
        if settingsStore.settings.enableLocalHistoryPersistence {
            let localMsgs = await historyStore.loadRecentMessages(channel: key, limit: limit)
            if !localMsgs.isEmpty {
                model.mergeHistoricalMessages(localMsgs, showBoundaryDivider: showDivider)
                model.retokenizeEmotes(using: emoteManager.snapshot(for: key))
            }
        }

        // 2. Remote recent-messages.robotty.de backfill (merged & deduplicated with local + live!)
        if settingsStore.settings.enableRemoteRecentMessages {
            let ircLines = await recentMessagesService.fetchRecentIRC(channel: key, limit: limit)
            let parsed = parseHistoricalIRCLines(ircLines, for: key)
            if !parsed.isEmpty {
                _ = model.mergeHistoricalMessages(parsed, showBoundaryDivider: showDivider)
                model.retokenizeEmotes(using: emoteManager.snapshot(for: key))
                if settingsStore.settings.enableLocalHistoryPersistence {
                    _ = await historyStore.mergeIntoPersistentArchive(channel: key, messages: parsed)
                }
            }
        }
    }

    /// Automatically fetches & merges ONLY messages missed during an IRC disconnect/sleep gap.
    public func backfillReconnectGap(for channel: String, after: Date?) async {
        let key = channel.lowercased()
        guard let model = channels[key], model.kind == .twitch else { return }

        model.isSyncingHistory = true
        defer { model.isSyncingHistory = false }

        let ircLines = await recentMessagesService.fetchRecentIRC(
            channel: key,
            limit: min(500, settingsStore.settings.recentMessagesLimit),
            after: after
        )
        let parsed = parseHistoricalIRCLines(ircLines, for: key)
        guard !parsed.isEmpty else { return }

        let stats = model.mergeHistoricalMessages(parsed, showBoundaryDivider: false)
        if stats.newlyAddedCount > 0 {
            enqueueMessage(.system(channel: key, text: "Synced \(stats.newlyAddedCount) missed messages across reconnect."))
            if settingsStore.settings.enableLocalHistoryPersistence {
                _ = await historyStore.mergeIntoPersistentArchive(channel: key, messages: parsed)
            }
        }
    }

    /// Loads an older page of history (prior to the oldest currently visible message) from both
    /// local disk archive and remote `recent-messages.robotty.de`, merging cleanly at the top.
    @discardableResult
    public func loadOlderHistory(for channel: String) async -> HistoryMergeStats {
        let key = channel.lowercased()
        guard let model = channels[key] else {
            return HistoryMergeStats(totalResultCount: 0, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        model.isSyncingHistory = true
        defer { model.isSyncingHistory = false }

        let beforeDate = model.oldestMessageTimestamp ?? Date()
        var remoteIncoming: [ChatMessage] = []
        var incoming: [ChatMessage] = []

        if model.kind == .twitch && settingsStore.settings.enableRemoteRecentMessages {
            let ircLines = await recentMessagesService.fetchRecentIRC(
                channel: key,
                limit: 200,
                before: beforeDate
            )
            remoteIncoming = parseHistoricalIRCLines(ircLines, for: key)
            incoming.append(contentsOf: remoteIncoming)
        }

        if settingsStore.settings.enableLocalHistoryPersistence {
            let olderLocal = await historyStore.queryHistory(channel: key, before: beforeDate, limit: 250).map { msg -> ChatMessage in
                var copy = msg
                copy.flags.insert(.historical)
                return copy
            }
            incoming.append(contentsOf: olderLocal)
        }

        guard !incoming.isEmpty else {
            return HistoryMergeStats(totalResultCount: model.messages.count, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        let stats = model.mergeHistoricalMessages(incoming, showBoundaryDivider: settingsStore.settings.showHistoryDivider)
        if settingsStore.settings.enableLocalHistoryPersistence && !remoteIncoming.isEmpty {
            _ = await historyStore.mergeIntoPersistentArchive(channel: key, messages: remoteIncoming)
        }
        return stats
    }

    /// Imports an external log file (Chatterino `.log`/`.txt`, Chatter `.jsonl`, raw IRCv3) and
    /// merges it into BOTH the persistent local archive AND the live channel buffer!
    public func importAndMergeHistory(from url: URL, into channel: String) async throws -> HistoryMergeStats {
        let key = TwitchChannel.normalize(channel)
        let emotes = emoteManager.snapshot(for: key)
        let imported = try await historyStore.parseImportedFile(url: url, targetChannel: key, emotes: emotes)
        guard !imported.isEmpty else {
            return HistoryMergeStats(totalResultCount: 0, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        let archiveStats = await historyStore.mergeIntoPersistentArchive(channel: key, messages: imported)
        if let model = channels[key] {
            model.mergeHistoricalMessages(imported, showBoundaryDivider: settingsStore.settings.showHistoryDivider)
        }
        return archiveStats
    }

    /// Merges all saved local history from `sourceChannel` into `targetChannel` (deduplicated & sorted),
    /// updating both the disk archive and the live split if open.
    public func mergeChannelHistory(from sourceChannel: String, into targetChannel: String) async -> HistoryMergeStats {
        let src = TwitchChannel.normalize(sourceChannel)
        let dst = TwitchChannel.normalize(targetChannel)
        guard !src.isEmpty, !dst.isEmpty, src != dst else {
            return HistoryMergeStats(totalResultCount: 0, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        let sourceMessages = await historyStore.queryHistory(channel: src, limit: 10_000)
        guard !sourceMessages.isEmpty else {
            return HistoryMergeStats(totalResultCount: 0, newlyAddedCount: 0, duplicatesSkipped: 0)
        }

        let retargeted = sourceMessages.map { msg -> ChatMessage in
            var flags = msg.flags
            flags.insert(.historical)
            return ChatMessage(
                id: msg.id,
                channel: dst,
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

        let stats = await historyStore.mergeIntoPersistentArchive(channel: dst, messages: retargeted)
        if let model = channels[dst] {
            model.mergeHistoricalMessages(retargeted, showBoundaryDivider: settingsStore.settings.showHistoryDivider)
        }
        return stats
    }

    /// Exports a channel's complete merged history (in-memory + persisted disk archive) to `.jsonl` or `.txt`.
    public func exportHistory(for channel: String, to url: URL, format: HistoryExportFormat) async throws -> Int {
        let key = TwitchChannel.normalize(channel)
        let persisted = await historyStore.queryHistory(channel: key, limit: 50_000)
        let inMemory = channels[key].map { Array($0.messages) } ?? []
        let (combined, _) = ChatHistoryMerger.merge(existing: persisted, incoming: inMemory)
        try await historyStore.exportMessages(combined, to: url, format: format)
        return combined.count
    }

    /// Loads merged user message history across both the live session and local persistent disk archive.
    public func loadFullUserHistory(username: String, channel: String) async -> [ChatMessage] {
        let key = channel.lowercased()
        let inMemory = channels[key]?.messagesForUser(username) ?? []
        let persisted = await historyStore.queryHistory(channel: key, username: username, limit: 250)
        let (merged, _) = ChatHistoryMerger.merge(existing: persisted, incoming: inMemory, maxCapacity: 250)
        return merged
    }

    /// Loads merged user message history across ALL channels in both memory and local disk archives.
    public func loadGlobalUserHistory(username: String) async -> [ChatMessage] {
        let lower = username.lowercased()
        var inMemory: [ChatMessage] = []
        for ch in channels.values where ch.kind != .mentions {
            inMemory.append(contentsOf: ch.messagesForUser(lower))
        }
        let persisted = await historyStore.queryHistory(channel: nil, username: lower, limit: 300)
        let (merged, _) = ChatHistoryMerger.merge(existing: persisted, incoming: inMemory, maxCapacity: 300)
        return merged
    }

    private func parseHistoricalIRCLines(_ lines: [IRCMessage], for channel: String) -> [ChatMessage] {
        guard !lines.isEmpty else { return [] }
        let selfUser = settingsStore.activeAccount.isAnonymous ? nil : settingsStore.activeAccount.username
        let rules = settingsStore.settings.highlightRules
        let ignored = Set(settingsStore.settings.ignoredUsers.map { $0.lowercased() })
        let blocked = settingsStore.settings.blockedWords
        let ctx = MessageParser.Context(
            selfUsername: selfUser,
            highlightRules: rules,
            ignoredUsers: ignored,
            blockedWords: blocked,
            emotes: emoteManager.snapshot(for: channel)
        )

        var parsed: [ChatMessage] = []
        parsed.reserveCapacity(lines.count)
        for irc in lines {
            switch irc.command {
            case "PRIVMSG":
                if var msg = MessageParser.parsePRIVMSG(irc, context: ctx) {
                    msg.flags.insert(.historical)
                    parsed.append(msg)
                }
            case "USERNOTICE":
                if var msg = MessageParser.parseUSERNOTICE(irc, context: ctx) {
                    msg.flags.insert(.historical)
                    parsed.append(msg)
                }
            default:
                break
            }
        }
        return parsed
    }

    /// Returns true if "Notify When Live" is enabled for `channel`.
    public func isLiveNotificationEnabled(for channel: String) -> Bool {
        let clean = TwitchChannel.normalize(channel)
        return settingsStore.settings.liveNotificationChannels.contains(clean)
    }

    /// Toggles "Notify When Live" alerts for `channel`.
    public func toggleLiveNotification(for channel: String) {
        guard let clean = TwitchChannel.validLogin(channel) else { return }
        if let idx = settingsStore.settings.liveNotificationChannels.firstIndex(of: clean) {
            settingsStore.settings.liveNotificationChannels.remove(at: idx)
            showToast("Live alerts off for \(clean)")
        } else {
            settingsStore.settings.liveNotificationChannels.append(clean)
            // Seed current live status so enabling notifications on an already-live stream doesn't immediately false-fire
            if let existing = channels[clean]?.streamInfo {
                lastKnownLiveStatus[clean] = existing.isLive
            }
            onRequestLiveNotificationPermission?()
            showToast("Notify when live: \(clean)")
            refreshAllStreamMetadata()
        }
    }

    /// Updates stream metadata and fires live notifications strictly on an offline -> live transition.
    public func processStreamInfoUpdate(_ info: StreamInfo, for channel: String) {
        let key = channel.lowercased()
        let previous = lastKnownLiveStatus[key]
        lastKnownLiveStatus[key] = info.isLive

        if let model = channels[key], model.streamInfo != info {
            model.streamInfo = info
        }

        // Fire ONLY on genuine offline (false) -> live (true) transitions for opted-in channels
        if previous == false && info.isLive && isLiveNotificationEnabled(for: key) {
            let name = info.displayName.isEmpty ? key : info.displayName
            let suffix = info.category.isEmpty ? "" : " · \(info.category)"
            showToast("🔴 \(name) is now live\(suffix)")
            onChannelWentLive?(key, info)
        }
    }

    private func refreshAllStreamMetadata() {
        var loginSet = Set(channels.values.filter { $0.kind == .twitch }.map(\.id))
        for watched in settingsStore.settings.liveNotificationChannels {
            if let clean = TwitchChannel.validLogin(watched) {
                loginSet.insert(clean)
            }
        }
        let twitchLogins = Array(loginSet)
        let acc = settingsStore.activeAccount
        let capturedGeneration = authGeneration

        // When signed in with official Twitch OAuth + Client ID, batch ALL open + watched channels in Helix API calls!
        if !acc.isAnonymous,
           let bundle = KeychainStore.loadTokenBundle(forAccount: acc.username),
           let clientID = resolvedClientID(for: acc, bundle: bundle) {
            Task { [weak self] in
                guard let self else { return }
                await self.refreshFollowedLiveStreams()
                guard !twitchLogins.isEmpty, self.authGeneration == capturedGeneration else { return }
                do {
                    let liveMap = try await self.authService.fetchLiveStreams(
                        logins: twitchLogins,
                        accessToken: bundle.accessToken,
                        clientID: clientID
                    )
                    guard self.authGeneration == capturedGeneration else { return }
                    for key in twitchLogins {
                        if let liveInfo = liveMap[key] {
                            self.processStreamInfoUpdate(liveInfo, for: key)
                        } else {
                            var offlineInfo = self.channels[key]?.streamInfo ?? StreamInfo()
                            offlineInfo.isLive = false
                            offlineInfo.viewerCount = 0
                            self.processStreamInfoUpdate(offlineInfo, for: key)
                        }
                    }
                } catch TwitchAuthError.unauthorized {
                    _ = await self.refreshActiveAccountToken(force: true)
                } catch {
                    // Fallback to IVR metadata per channel on Helix failure
                    for key in twitchLogins {
                        if let info = await self.metadataService.fetchStreamInfo(channel: key) {
                            self.processStreamInfoUpdate(info, for: key)
                        }
                    }
                }
            }
            return
        }

        // Anonymous fallback: IVR metadata per open & watched channel
        for key in twitchLogins {
            Task { [weak self] in
                guard let self else { return }
                if let info = await self.metadataService.fetchStreamInfo(channel: key) {
                    self.processStreamInfoUpdate(info, for: key)
                }
            }
        }
    }

    private func recordRecentChannel(_ channel: String, kind: ChannelKind) {
        guard kind == .twitch else { return }
        var list = settingsStore.settings.recentChannels
        list.removeAll { $0.caseInsensitiveCompare(channel) == .orderedSame }
        list.insert(channel, at: 0)
        if list.count > 16 { list = Array(list.prefix(16)) }
        settingsStore.settings.recentChannels = list
    }

    private var activeTabIndex: Int? {
        guard let activeID = settingsStore.settings.activeTabID else {
            return settingsStore.settings.tabs.isEmpty ? nil : 0
        }
        return settingsStore.settings.tabs.firstIndex(where: { $0.id == activeID })
    }
}
