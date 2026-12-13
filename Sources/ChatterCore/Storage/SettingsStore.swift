import Foundation
import Combine

public struct AppSettings: Codable, Equatable, Sendable {
    public static let defaultFontSize: Double = 14.5

    // Appearance
    public var theme: ThemeID = .dark
    public var fontStyle: ChatFontStyle = .system
    public var fontSize: Double = AppSettings.defaultFontSize
    public var density: ChatDensity = .cozy
    public var showTimestamps: Bool = true
    public var showSecondsInTimestamps: Bool = false
    public var use24HourClock: Bool = true
    public var alternatingRowBackgrounds: Bool = true
    public var showBadges: Bool = true
    public var animateEmotes: Bool = true
    public var showDeletedMessagesStrikethrough: Bool = true
    public var adjustUsernameContrast: Bool = true
    public var showMessageDividers: Bool = false
    public var showStreamInfoSubbar: Bool = false // Minimal & uncluttered by default
    public var showChannelSidebar: Bool = false
    public var alwaysOnTop: Bool = false
    public var windowOpacity: Double = 1.0
    public var showHypePulse: Bool = true

    // Behavior
    public var pauseOnHover: Bool = false
    public var allowDuplicateBypass: Bool = true
    public var maxMessagesPerChannel: Int = 2000
    public var showPerformanceHUD: Bool = false
    public var playHighlightSounds: Bool = true

    // Chat History & Merging
    public var enableLocalHistoryPersistence: Bool = true
    public var enableRemoteRecentMessages: Bool = true
    public var recentMessagesLimit: Int = 200
    public var autoBackfillOnReconnect: Bool = true
    public var dimHistoricalMessages: Bool = true
    public var showHistoryDivider: Bool = true
    public var historyRetentionDays: Int = 30 // 0 = unlimited

    // Background Headless Logging Mode (Zero Rendering)
    public var enableBackgroundMode: Bool = false
    public var backgroundLoggedChannels: [String] = []
    public var pauseBackgroundLogging: Bool = false

    // Live Stream Notifications
    public var liveNotificationChannels: [String] = []

    // Highlights, Ignores, Filters
    public var highlightRules: [HighlightRule] = [
        HighlightRule(pattern: "chatframe", color: RGBColor(hex: "#9147FF", alpha: 0.24), playSound: false, showInMentions: true)
    ]
    public var ignoredUsers: [String] = []
    public var blockedWords: [String] = []

    // Accounts & Official Twitch OAuth
    public var twitchClientID: String = ""
    public var accounts: [TwitchAccount] = []
    public var activeAccountID: UUID?

    // Workspace Layout
    public var tabs: [WorkspaceTab] = []
    public var activeTabID: UUID?
    public var recentChannels: [String] = []

    public init() {}

    /// Resilient decoder so upgrading ChatFrame with new settings fields never resets existing user config/tabs.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        theme = try c.decodeIfPresent(ThemeID.self, forKey: .theme) ?? d.theme
        fontStyle = try c.decodeIfPresent(ChatFontStyle.self, forKey: .fontStyle) ?? d.fontStyle
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        density = try c.decodeIfPresent(ChatDensity.self, forKey: .density) ?? d.density
        showTimestamps = try c.decodeIfPresent(Bool.self, forKey: .showTimestamps) ?? d.showTimestamps
        showSecondsInTimestamps = try c.decodeIfPresent(Bool.self, forKey: .showSecondsInTimestamps) ?? d.showSecondsInTimestamps
        use24HourClock = try c.decodeIfPresent(Bool.self, forKey: .use24HourClock) ?? d.use24HourClock
        alternatingRowBackgrounds = try c.decodeIfPresent(Bool.self, forKey: .alternatingRowBackgrounds) ?? d.alternatingRowBackgrounds
        showBadges = try c.decodeIfPresent(Bool.self, forKey: .showBadges) ?? d.showBadges
        animateEmotes = try c.decodeIfPresent(Bool.self, forKey: .animateEmotes) ?? d.animateEmotes
        showDeletedMessagesStrikethrough = try c.decodeIfPresent(Bool.self, forKey: .showDeletedMessagesStrikethrough) ?? d.showDeletedMessagesStrikethrough
        adjustUsernameContrast = try c.decodeIfPresent(Bool.self, forKey: .adjustUsernameContrast) ?? d.adjustUsernameContrast
        showMessageDividers = try c.decodeIfPresent(Bool.self, forKey: .showMessageDividers) ?? d.showMessageDividers
        showStreamInfoSubbar = try c.decodeIfPresent(Bool.self, forKey: .showStreamInfoSubbar) ?? d.showStreamInfoSubbar
        showChannelSidebar = try c.decodeIfPresent(Bool.self, forKey: .showChannelSidebar) ?? d.showChannelSidebar
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? d.alwaysOnTop
        windowOpacity = try c.decodeIfPresent(Double.self, forKey: .windowOpacity) ?? d.windowOpacity
        showHypePulse = try c.decodeIfPresent(Bool.self, forKey: .showHypePulse) ?? d.showHypePulse
        pauseOnHover = try c.decodeIfPresent(Bool.self, forKey: .pauseOnHover) ?? d.pauseOnHover
        allowDuplicateBypass = try c.decodeIfPresent(Bool.self, forKey: .allowDuplicateBypass) ?? d.allowDuplicateBypass
        maxMessagesPerChannel = try c.decodeIfPresent(Int.self, forKey: .maxMessagesPerChannel) ?? d.maxMessagesPerChannel
        showPerformanceHUD = try c.decodeIfPresent(Bool.self, forKey: .showPerformanceHUD) ?? d.showPerformanceHUD
        playHighlightSounds = try c.decodeIfPresent(Bool.self, forKey: .playHighlightSounds) ?? d.playHighlightSounds
        enableLocalHistoryPersistence = try c.decodeIfPresent(Bool.self, forKey: .enableLocalHistoryPersistence) ?? d.enableLocalHistoryPersistence
        enableRemoteRecentMessages = try c.decodeIfPresent(Bool.self, forKey: .enableRemoteRecentMessages) ?? d.enableRemoteRecentMessages
        recentMessagesLimit = try c.decodeIfPresent(Int.self, forKey: .recentMessagesLimit) ?? d.recentMessagesLimit
        autoBackfillOnReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoBackfillOnReconnect) ?? d.autoBackfillOnReconnect
        dimHistoricalMessages = try c.decodeIfPresent(Bool.self, forKey: .dimHistoricalMessages) ?? d.dimHistoricalMessages
        showHistoryDivider = try c.decodeIfPresent(Bool.self, forKey: .showHistoryDivider) ?? d.showHistoryDivider
        historyRetentionDays = try c.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? d.historyRetentionDays
        enableBackgroundMode = try c.decodeIfPresent(Bool.self, forKey: .enableBackgroundMode) ?? d.enableBackgroundMode
        backgroundLoggedChannels = try c.decodeIfPresent([String].self, forKey: .backgroundLoggedChannels) ?? d.backgroundLoggedChannels
        pauseBackgroundLogging = try c.decodeIfPresent(Bool.self, forKey: .pauseBackgroundLogging) ?? d.pauseBackgroundLogging
        liveNotificationChannels = try c.decodeIfPresent([String].self, forKey: .liveNotificationChannels) ?? d.liveNotificationChannels
        highlightRules = try c.decodeIfPresent([HighlightRule].self, forKey: .highlightRules) ?? d.highlightRules
        ignoredUsers = try c.decodeIfPresent([String].self, forKey: .ignoredUsers) ?? d.ignoredUsers
        blockedWords = try c.decodeIfPresent([String].self, forKey: .blockedWords) ?? d.blockedWords
        twitchClientID = try c.decodeIfPresent(String.self, forKey: .twitchClientID) ?? d.twitchClientID
        accounts = try c.decodeIfPresent([TwitchAccount].self, forKey: .accounts) ?? d.accounts
        activeAccountID = try c.decodeIfPresent(UUID.self, forKey: .activeAccountID)
        tabs = try c.decodeIfPresent([WorkspaceTab].self, forKey: .tabs) ?? d.tabs
        activeTabID = try c.decodeIfPresent(UUID.self, forKey: .activeTabID)
        recentChannels = try c.decodeIfPresent([String].self, forKey: .recentChannels) ?? d.recentChannels
    }
}

@MainActor
public final class SettingsStore: ObservableObject {
    @Published public var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            scheduleSave()
        }
    }

    private let fileURL: URL
    private let anonymousAccount: TwitchAccount = .anonymous()
    private let ioQueue = DispatchQueue(label: "com.chatter.settings.io", qos: .utility)
    private var saveWorkItem: DispatchWorkItem?

    public init(fileURL: URL? = nil) {
        if let fileURL {
            AppSupportPaths.ensureParentDirectory(for: fileURL)
            self.fileURL = fileURL
        } else {
            self.fileURL = AppSupportPaths.chatterDirectory().appendingPathComponent("settings.json")
        }

        if let data = try? Data(contentsOf: self.fileURL) {
            if let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
                self.settings = decoded
            } else {
                // Preserve unreadable file before falling back to defaults.
                let backup = self.fileURL.appendingPathExtension("corrupt")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.copyItem(at: self.fileURL, to: backup)
                self.settings = AppSettings()
            }
        } else {
            // Start clean with zero pre-joined channels or demo streams — user picks what they want!
            self.settings = AppSettings()
        }
    }

    public var activePalette: ThemePalette {
        settings.theme.palette
    }

    public var activeAccount: TwitchAccount {
        if let id = settings.activeAccountID,
           let found = settings.accounts.first(where: { $0.id == id }) {
            return found
        }
        return anonymousAccount
    }

    public func saveImmediately() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let snapshot = settings
        let targetURL = fileURL
        ioQueue.sync {
            Self.writeSettings(snapshot, to: targetURL)
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let snapshot = self.settings
            let targetURL = self.fileURL
            self.ioQueue.async {
                Self.writeSettings(snapshot, to: targetURL)
            }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private nonisolated static func writeSettings(_ snapshot: AppSettings, to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            AppSupportPaths.ensureParentDirectory(for: url)
            try? data.write(to: url, options: .atomic)
        }
    }
}
