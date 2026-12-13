import SwiftUI
import ChatterCore

/// Native macOS Settings sheet/window covering Appearance, Behavior, Twitch Accounts, and Highlights/Filters.
public struct SettingsView: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    public let initialSection: Section
    public let onClose: (() -> Void)?

    @State private var selectedSection: Section
    @State private var newAccountUsername = ""
    @State private var newAccountToken = ""
    @State private var newAccountRefreshToken = ""
    @State private var newAccountClientID = ""
    @State private var showManualTokenEntry = false
    @State private var isValidatingManualToken = false
    @State private var manualTokenError: String? = nil
    @State private var isRefreshingToken = false
    @State private var newHighlightPattern = ""
    @State private var newHighlightIsRegex = false
    @State private var newHighlightUserOnly = false
    @State private var highlightRuleError: String? = nil
    @State private var newIgnoredUser = ""
    @State private var newBlockedWord = ""
    @State private var newBackgroundChannel = ""

    public init(
        engine: ChatEngine,
        settingsStore: SettingsStore,
        initialSection: Section = .appearance,
        onClose: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.settingsStore = settingsStore
        self.initialSection = initialSection
        self.onClose = onClose
        _selectedSection = State(initialValue: initialSection)
    }

    public enum Section: String, CaseIterable, Identifiable {
        case appearance = "Appearance"
        case behavior = "Behavior"
        case history = "History & Logs"
        case accounts = "Accounts"
        case highlights = "Highlights & Filters"
        public var id: String { rawValue }
        var icon: String {
            switch self {
            case .appearance: return "paintbrush"
            case .behavior: return "slider.horizontal.3"
            case .history: return "clock.arrow.circlepath"
            case .accounts: return "person.crop.circle"
            case .highlights: return "sparkles"
            }
        }
    }

    private var palette: ThemePalette { settingsStore.activePalette }

    public var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)

                ForEach(Section.allCases) { sec in
                    Button {
                        selectedSection = sec
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: sec.icon)
                                .font(.system(size: 12.5))
                                .frame(width: 18)
                            Text(sec.rawValue)
                                .font(.system(size: 12.5, weight: selectedSection == sec ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7)
                                .fill(selectedSection == sec ? Color(rgb: palette.accent).opacity(0.22) : .clear)
                        )
                        .foregroundStyle(selectedSection == sec ? Color(rgb: palette.accent) : Color(rgb: palette.primaryText))
                    }
                    .buttonStyle(.chatterInteractive)
                }

                Spacer()

                if let onClose {
                    Button(action: onClose) {
                        Text("Done")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.chatterInteractive)
                    .keyboardShortcut(.cancelAction)
                }
            }
            .padding(14)
            .frame(width: 212)
            .background(Color(rgb: palette.windowBackground))

            Divider().overlay(Color(rgb: palette.border))

            // Right Detail Pane
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch selectedSection {
                    case .appearance:
                        appearanceSection
                    case .behavior:
                        behaviorSection
                    case .history:
                        historySection
                    case .accounts:
                        accountsSection
                    case .highlights:
                        highlightsSection
                    }
                }
                .padding(22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(rgb: palette.surfaceBackground))
        }
        .frame(width: 680, height: 500)
        .onChange(of: initialSection) { _, next in
            selectedSection = next
        }
        .onChange(of: showManualTokenEntry) { _, expanded in
            if !expanded {
                clearManualTokenDraft()
            }
        }
        .onDisappear {
            clearManualTokenDraft()
        }
    }

    private func clearManualTokenDraft() {
        newAccountToken = ""
        newAccountRefreshToken = ""
        newAccountClientID = ""
        newAccountUsername = ""
        manualTokenError = nil
    }

    // MARK: - Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("Theme")

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(ThemeID.allCases) { theme in
                    let p = theme.palette
                    let selected = settingsStore.settings.theme == theme
                    Button {
                        settingsStore.settings.theme = theme
                    } label: {
                        HStack(spacing: 10) {
                            VStack(spacing: 0) {
                                Rectangle()
                                    .fill(Color(rgb: p.surfaceBackground))
                                    .frame(height: 8)
                                    .overlay(alignment: .leading) {
                                        HStack(spacing: 2.5) {
                                            Circle().fill(Color(rgb: p.accent)).frame(width: 4, height: 4)
                                            RoundedRectangle(cornerRadius: 1).fill(Color(rgb: p.secondaryText)).frame(width: 10, height: 2)
                                        }
                                        .padding(.leading, 4)
                                    }
                                Rectangle()
                                    .fill(Color(rgb: p.chatBackground))
                                    .overlay(alignment: .leading) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 3) {
                                                RoundedRectangle(cornerRadius: 1).fill(Color(rgb: p.accent)).frame(width: 8, height: 2.5)
                                                RoundedRectangle(cornerRadius: 1).fill(Color(rgb: p.primaryText)).frame(width: 14, height: 2.5)
                                            }
                                            HStack(spacing: 3) {
                                                RoundedRectangle(cornerRadius: 1).fill(Color(rgb: p.link)).frame(width: 6, height: 2.5)
                                                RoundedRectangle(cornerRadius: 1).fill(Color(rgb: p.primaryText).opacity(0.65)).frame(width: 12, height: 2.5)
                                            }
                                        }
                                        .padding(.leading, 4)
                                    }
                            }
                            .frame(width: 38, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(rgb: p.border), lineWidth: 1))

                            Text(theme.displayName)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                .foregroundStyle(Color(rgb: palette.primaryText))
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Color(rgb: palette.accent))
                            }
                        }
                        .padding(10)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9)
                                .stroke(selected ? Color(rgb: palette.accent) : Color(rgb: palette.border), lineWidth: selected ? 1.5 : 0.75)
                        )
                    }
                    .buttonStyle(.chatterInteractive)
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Typography & Density")

            HStack {
                Text("Font Family")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Picker("", selection: $settingsStore.settings.fontStyle) {
                    ForEach(ChatFontStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            HStack {
                Text("Font Size (\(String(format: "%.1f", settingsStore.settings.fontSize)) pt)")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Slider(value: $settingsStore.settings.fontSize, in: 10.5...20.0, step: 0.5)
                    .frame(width: 220)
            }

            HStack {
                Text("Message Density")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Picker("", selection: $settingsStore.settings.density) {
                    ForEach(ChatDensity.allCases) { d in
                        Text(d.displayName).tag(d)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Display Options")
            Toggle("Show timestamps", isOn: $settingsStore.settings.showTimestamps)
            Toggle("Show seconds in timestamps", isOn: $settingsStore.settings.showSecondsInTimestamps)
                .disabled(!settingsStore.settings.showTimestamps)
            Toggle("Use 24-hour clock", isOn: $settingsStore.settings.use24HourClock)
                .disabled(!settingsStore.settings.showTimestamps)
            Toggle("Alternating row backgrounds (striping)", isOn: $settingsStore.settings.alternatingRowBackgrounds)
            Toggle("Show user badges (Broadcaster, Mod, VIP, Sub)", isOn: $settingsStore.settings.showBadges)
            Toggle("Animate 7TV / BTTV / Twitch emotes", isOn: $settingsStore.settings.animateEmotes)
            Toggle("Auto-adjust username contrast (WCAG readability)", isOn: $settingsStore.settings.adjustUsernameContrast)
            Toggle("Strikethrough deleted & timed-out messages", isOn: $settingsStore.settings.showDeletedMessagesStrikethrough)
            Toggle("Show live stream title & category sub-bar", isOn: $settingsStore.settings.showStreamInfoSubbar)
            Toggle("Show live hype sparkline & emote combo badges", isOn: $settingsStore.settings.showHypePulse)
            Toggle("Subtle dividers between messages", isOn: $settingsStore.settings.showMessageDividers)

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Window & Floating Overlay")
            Toggle("Float window always on top (⌥⌘F)", isOn: $settingsStore.settings.alwaysOnTop)
            HStack {
                Text("Window Opacity (\(Int(round(settingsStore.settings.windowOpacity * 100)))%)")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Slider(value: $settingsStore.settings.windowOpacity, in: 0.60...1.0, step: 0.05)
                    .frame(width: 220)
            }
        }
        .font(.system(size: 12.5))
    }

    // MARK: - Behavior

    private var behaviorSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("Scrolling & Input")
            Toggle("Pause chat scrolling on mouse hover (Chatterino mode)", isOn: $settingsStore.settings.pauseOnHover)
            Toggle("Play subtle alert sound on @mentions & highlights", isOn: $settingsStore.settings.playHighlightSounds)
            Toggle("Show Performance Telemetry HUD (⌥⌘P)", isOn: $settingsStore.settings.showPerformanceHUD)

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Memory & Buffer")
            HStack {
                Text("Max buffered messages per channel")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Picker("", selection: $settingsStore.settings.maxMessagesPerChannel) {
                    Text("500").tag(500)
                    Text("1,500").tag(1500)
                    Text("2,000").tag(2000)
                    Text("5,000").tag(5000)
                }
                .frame(width: 120)
                .onChange(of: settingsStore.settings.maxMessagesPerChannel) { _, newValue in
                    engine.applyBufferCapacityChange(newValue)
                }
            }
            Text("ChatFrame uses an O(1) circular ring buffer per channel so memory stays constant even during 300+ msg/sec streams.")
                .font(.system(size: 11))
                .foregroundStyle(Color(rgb: palette.secondaryText))
        }
        .font(.system(size: 12.5))
    }

    // MARK: - History & Logs

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("Remote & Reconnect Backfill")
            Toggle("Fetch recent channel messages on join (recent-messages.robotty.de)", isOn: $settingsStore.settings.enableRemoteRecentMessages)
            Toggle("Automatically merge missed messages after IRC reconnect", isOn: $settingsStore.settings.autoBackfillOnReconnect)
                .disabled(!settingsStore.settings.enableRemoteRecentMessages)

            HStack {
                Text("Recent messages backfill limit")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Picker("", selection: $settingsStore.settings.recentMessagesLimit) {
                    Text("50").tag(50)
                    Text("100").tag(100)
                    Text("200").tag(200)
                    Text("500").tag(500)
                }
                .frame(width: 110)
            }
            .disabled(!settingsStore.settings.enableRemoteRecentMessages)

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Local Persistence & Display")
            Toggle("Persist chat history locally across sessions (daily JSONL archives)", isOn: $settingsStore.settings.enableLocalHistoryPersistence)
            Toggle("Subtly dim historical messages vs live chat", isOn: $settingsStore.settings.dimHistoricalMessages)
            Toggle("Show \"Live chat resumed\" boundary divider", isOn: $settingsStore.settings.showHistoryDivider)

            HStack {
                Text("Local log retention")
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
                Picker("", selection: $settingsStore.settings.historyRetentionDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("Unlimited").tag(0)
                }
                .frame(width: 130)
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Background Headless Logging (Zero Rendering)")
            Toggle("Keep running in Menu Bar to log selected channels when window closes", isOn: $settingsStore.settings.enableBackgroundMode)
                .onChange(of: settingsStore.settings.enableBackgroundMode) { _, _ in
                    engine.refreshBackgroundChannelsSubscription()
                }
            Text("When you close the window or press ⌘⇧B, ChatFrame halts all rendering, animations, and timers while silently streaming selected Twitch chats straight to daily .jsonl archives.")
                .font(.system(size: 11))
                .foregroundStyle(Color(rgb: palette.secondaryText))

            HStack(spacing: 8) {
                TextField("Add Twitch channel to log in background (e.g. xqc, caedrel)…", text: $newBackgroundChannel)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let ch = newBackgroundChannel.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !ch.isEmpty else { return }
                        engine.addBackgroundLoggedChannel(ch)
                        newBackgroundChannel = ""
                    }
                Button("Add") {
                    let ch = newBackgroundChannel.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !ch.isEmpty else { return }
                    engine.addBackgroundLoggedChannel(ch)
                    newBackgroundChannel = ""
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(rgb: palette.accent))
                .disabled(newBackgroundChannel.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if !settingsStore.settings.backgroundLoggedChannels.isEmpty {
                VStack(spacing: 5) {
                    ForEach(settingsStore.settings.backgroundLoggedChannels, id: \.self) { ch in
                        HStack {
                            Circle()
                                .fill(settingsStore.settings.pauseBackgroundLogging ? Color.orange : Color.green)
                                .frame(width: 6.5, height: 6.5)
                            Text("\(ch)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Color(rgb: palette.primaryText))
                            Spacer()
                            BackgroundLoggedCountBadge(stats: engine.backgroundStats, channel: ch, palette: palette)
                            Button {
                                engine.removeBackgroundLoggedChannel(ch)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                            }
                            .buttonStyle(.chatterInteractive)
                            .help("Stop background logging \(ch)")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }

            if settingsStore.settings.enableBackgroundMode {
                HStack(spacing: 10) {
                    Toggle("Pause background logging", isOn: Binding(
                        get: { settingsStore.settings.pauseBackgroundLogging },
                        set: { engine.setBackgroundLoggingPaused($0) }
                    ))
                    Spacer()
                    Button("Hide to Background Now (⌘⇧B)") {
                        onClose?()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            NotificationCenter.default.post(name: .chatterHideToBackgroundMode, object: nil)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium))
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Archive Maintenance")
            HStack(spacing: 10) {
                Button("Open History Folder in Finder") {
                    let dir = engine.historyStore.rootDirectory
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }

                Button("Open History Browser & Merger…") {
                    onClose?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        NotificationCenter.default.post(name: .chatterOpenHistoryBrowser, object: nil)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(rgb: palette.accent))
            }
            Text("Historical messages from local archives, remote recent-messages, reconnect gaps, and imported Chatterino logs are automatically deduplicated and merged chronologically.")
                .font(.system(size: 11))
                .foregroundStyle(Color(rgb: palette.secondaryText))
        }
        .font(.system(size: 12.5))
    }

    // MARK: - Accounts

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("Twitch Accounts")
            Text("ChatFrame works anonymously (read-only) out of the box. Sign in with Twitch to send messages, auto-refresh tokens, and load your live Followed Channels via official Helix APIs.")
                .font(.system(size: 11.5))
                .foregroundStyle(Color(rgb: palette.secondaryText))

            // Active Account Picker
            VStack(alignment: .leading, spacing: 6) {
                accountRow(
                    title: "Anonymous (Read-only)",
                    subtitle: "No login required",
                    isSelected: settingsStore.settings.activeAccountID == nil,
                    canRefresh: false,
                    onSelect: { engine.selectAccount(nil) },
                    onRefresh: nil,
                    onDelete: nil
                )
                ForEach(settingsStore.settings.accounts) { acc in
                    let canRefresh = engine.canAutoRefreshAccount(acc)
                    let isSelected = settingsStore.settings.activeAccountID == acc.id
                    accountRow(
                        title: acc.displayName,
                        subtitle: accountSubtitle(for: acc, canRefresh: canRefresh, isActive: isSelected),
                        isSelected: isSelected,
                        canRefresh: canRefresh && isSelected,
                        onSelect: { engine.selectAccount(acc.id) },
                        onRefresh: {
                            isRefreshingToken = true
                            Task {
                                _ = await engine.refreshActiveAccountToken(force: true)
                                await engine.refreshFollowedLiveStreams()
                                isRefreshingToken = false
                            }
                        },
                        onDelete: { engine.removeAccount(acc.id) }
                    )
                }

                if let err = engine.lastTokenRefreshError, !settingsStore.activeAccount.isAnonymous {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    .padding(.top, 2)
                }
            }
            .onAppear {
                let acc = settingsStore.activeAccount
                guard !acc.isAnonymous else { return }
                let expiringOrExpired = acc.tokenExpiresAt == nil || (acc.tokenExpiresAt?.timeIntervalSinceNow ?? 0) <= 30 * 60
                if expiringOrExpired && engine.canAutoRefreshAccount(acc) {
                    Task {
                        _ = await engine.refreshActiveAccountToken(force: false)
                    }
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            // 1. Official Twitch Device Code Flow (Built-in Public Client — 1-click sign-in!)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sectionTitle("Sign in with Twitch")
                    Spacer()
                    if engine.isAuthenticating {
                        Button("Cancel") {
                            engine.cancelDeviceSignIn()
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button {
                            engine.startDeviceSignIn { url in
                                if SafeURL.isTwitchAuthURL(url) {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "person.badge.key.fill")
                                    .font(.system(size: 11))
                                Text("Sign in with Twitch")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(rgb: palette.accent))
                    }
                }

                Text("Uses Twitch's official Device Flow with ChatFrame's Public Client ID. Tokens store encrypted in macOS Keychain and refresh automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(rgb: palette.secondaryText))

                // Active Device Code Activation Card
                if let session = engine.activeDeviceAuthSession {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("ACTIVATION CODE")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                                Text(session.userCode)
                                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                                    .textSelection(.enabled)
                            }

                            Spacer()

                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(session.userCode, forType: .string)
                                engine.showToast("Copied code \(session.userCode)")
                            } label: {
                                Label("Copy Code", systemImage: "doc.on.doc")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)

                            Button {
                                if SafeURL.isTwitchAuthURL(session.verificationURI) {
                                    NSWorkspace.shared.open(session.verificationURI)
                                }
                            } label: {
                                Label("Open Twitch", systemImage: "safari")
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(rgb: palette.accent))
                        }

                        HStack(spacing: 7) {
                            ProgressView().controlSize(.mini)
                            Text("Waiting for you to click Authorize at \(session.verificationURI.absoluteString)…")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(rgb: palette.secondaryText))
                        }
                    }
                    .padding(12)
                    .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color(rgb: palette.accent).opacity(0.55), lineWidth: 1))
                } else if let status = engine.deviceAuthStatusMessage {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.mini)
                        Text(status)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                    }
                }

                if let err = engine.deviceAuthError {
                    Text(err)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.red.opacity(0.9))
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            // 2. Advanced: Custom Client ID override or manual Access Token entry
            DisclosureGroup(isExpanded: $showManualTokenEntry) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Custom Twitch Public Client ID (optional override)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                        Spacer()
                        if !settingsStore.settings.twitchClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("Use Built-in Default") {
                                settingsStore.settings.twitchClientID = ""
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .buttonStyle(.chatterInteractive)
                            .foregroundStyle(Color(rgb: palette.accent))
                        }
                    }
                    .padding(.top, 4)

                    TextField("Leave blank to use ChatFrame's built-in Client ID", text: $settingsStore.settings.twitchClientID)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .disabled(engine.isAuthenticating)

                    Divider().overlay(Color(rgb: palette.border)).padding(.vertical, 2)

                    Text("Or paste a Twitch Access Token directly (omit Refresh Token for Confidential third-party tokens).")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(rgb: palette.secondaryText))

                    SecureField("Access Token (with or without oauth:)", text: $newAccountToken)
                        .textFieldStyle(.roundedBorder)

                    SecureField("Refresh Token (optional — enables auto-refresh)", text: $newAccountRefreshToken)
                        .textFieldStyle(.roundedBorder)

                    TextField("Client ID (optional — auto-detected from Access Token)", text: $newAccountClientID)
                        .textFieldStyle(.roundedBorder)

                    TextField("Twitch Username (optional — auto-detected)", text: $newAccountUsername)
                        .textFieldStyle(.roundedBorder)

                    if let err = manualTokenError {
                        Text(err)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.red.opacity(0.9))
                    }

                    HStack {
                        Button("Open Twitch Token Generator (3rd-party)…") {
                            if let url = URL(string: "https://twitchtokengenerator.com/") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .font(.system(size: 11.5))
                        .help("Opens third-party community site twitchtokengenerator.com in your browser")

                        Spacer()

                        if isValidatingManualToken {
                            ProgressView().controlSize(.small)
                        }

                        Button("Validate & Connect") {
                            manualTokenError = nil
                            isValidatingManualToken = true
                            let token = newAccountToken
                            let refresh = newAccountRefreshToken
                            let cid = newAccountClientID
                            let hint = newAccountUsername
                            Task {
                                let res = await engine.addAccountWithValidatedToken(
                                    oauthToken: token,
                                    refreshToken: refresh.isEmpty ? nil : refresh,
                                    clientIDOverride: cid.isEmpty ? nil : cid,
                                    usernameHint: hint
                                )
                                isValidatingManualToken = false
                                switch res {
                                case .success:
                                    newAccountToken = ""
                                    newAccountRefreshToken = ""
                                    newAccountClientID = ""
                                    newAccountUsername = ""
                                    manualTokenError = nil
                                case .failure(let err):
                                    manualTokenError = err.localizedDescription
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(rgb: palette.accent))
                        .disabled(isValidatingManualToken || newAccountToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } label: {
                Text("Advanced: Custom Client ID or manual token")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            }
        }
        .font(.system(size: 12.5))
    }

    private func accountSubtitle(for account: TwitchAccount, canRefresh: Bool, isActive: Bool) -> String {
        var parts: [String] = ["@\(account.username)"]
        parts.append(canRefresh ? "Auto-refresh" : "Manual token")
        if isActive && engine.isRefreshingToken {
            parts.append("Refreshing…")
        } else if let exp = account.tokenExpiresAt {
            let remaining = Int(exp.timeIntervalSinceNow)
            if remaining <= 0 {
                if isActive && engine.lastTokenRefreshError != nil {
                    parts.append("Sign in again")
                } else {
                    parts.append(canRefresh ? "Expiring — auto-refreshing" : "Expired")
                }
            } else if remaining >= 86400 {
                parts.append("Valid \(remaining / 86400)d")
            } else if remaining >= 3600 {
                let h = remaining / 3600
                let m = (remaining % 3600) / 60
                parts.append("Valid \(h)h \(m)m")
            } else {
                parts.append("Valid \(max(1, remaining / 60))m")
            }
        } else {
            parts.append("Keychain")
        }
        return parts.joined(separator: " · ")
    }

    private func accountRow(
        title: String,
        subtitle: String,
        isSelected: Bool,
        canRefresh: Bool,
        onSelect: @escaping () -> Void,
        onRefresh: (() -> Void)?,
        onDelete: (() -> Void)?
    ) -> some View {
        HStack {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isSelected ? Color(rgb: palette.accent) : Color(rgb: palette.secondaryText))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color(rgb: palette.primaryText))
                Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Color(rgb: palette.secondaryText))
            }
            Spacer()
            if canRefresh, let onRefresh {
                let busy = isRefreshingToken || engine.isRefreshingToken
                Button(action: onRefresh) {
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("Refresh")
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(rgb: palette.surfaceBackground), in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .buttonStyle(.chatterInteractive)
                .foregroundStyle(Color(rgb: palette.secondaryText))
                .disabled(busy)
                .help("Rotate OAuth token & refresh followed streams now")
            }
            if let onDelete {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.chatterInteractive)
                .foregroundStyle(.red.opacity(0.85))
                .help("Remove account")
            }
        }
        .padding(9)
        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .arrowCursor()
    }

    // MARK: - Highlights & Filters

    private var highlightsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("Highlight Rules")

            HStack(spacing: 8) {
                TextField("Keyword, regex, or username…", text: $newHighlightPattern)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addHighlightRule)
                    .onChange(of: newHighlightPattern) { _, _ in highlightRuleError = nil }
                Toggle("Regex", isOn: $newHighlightIsRegex)
                    .toggleStyle(.checkbox)
                    .onChange(of: newHighlightIsRegex) { _, _ in highlightRuleError = nil }
                Toggle("User", isOn: $newHighlightUserOnly).toggleStyle(.checkbox)
                Button("Add", action: addHighlightRule)
                    .buttonStyle(.borderedProminent)
                    .tint(Color(rgb: palette.accent))
                    .disabled(newHighlightPattern.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let err = highlightRuleError {
                Text(err)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.red.opacity(0.9))
            }

            ForEach(settingsStore.settings.highlightRules) { rule in
                HStack {
                    Circle().fill(Color(rgb: rule.color).opacity(1)).frame(width: 9, height: 9)
                    Text(rule.pattern).font(.system(size: 12.5, weight: .medium))
                    if rule.isRegex {
                        Text("REGEX").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1).background(Color(rgb: palette.elevatedSurface), in: Capsule())
                    }
                    if rule.matchUsernameOnly {
                        Text("USER").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1).background(Color(rgb: palette.elevatedSurface), in: Capsule())
                    }
                    Spacer()
                    Button {
                        settingsStore.settings.highlightRules.removeAll { $0.id == rule.id }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Remove highlight rule")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Ignored Users")
            HStack {
                TextField("Username to hide…", text: $newIgnoredUser)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addIgnoredUser)
                Button("Ignore", action: addIgnoredUser)
                    .disabled(TwitchChannel.sanitizeUsername(newIgnoredUser).isEmpty)
            }
            if !settingsStore.settings.ignoredUsers.isEmpty {
                FlowChipsView(items: settingsStore.settings.ignoredUsers, palette: palette) { u in
                    settingsStore.settings.ignoredUsers.removeAll { $0 == u }
                }
            }

            Divider().overlay(Color(rgb: palette.border))

            sectionTitle("Blocked Words")
            HStack {
                TextField("Word or phrase to filter out…", text: $newBlockedWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addBlockedWord)
                Button("Block", action: addBlockedWord)
                    .disabled(newBlockedWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if !settingsStore.settings.blockedWords.isEmpty {
                FlowChipsView(items: settingsStore.settings.blockedWords, palette: palette) { w in
                    settingsStore.settings.blockedWords.removeAll { $0 == w }
                }
            }
        }
        .font(.system(size: 12.5))
    }

    private func addHighlightRule() {
        let trimmed = newHighlightPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if newHighlightIsRegex, let error = HighlightRule.validateRegex(trimmed) {
            highlightRuleError = error
            return
        }
        let isDuplicate = settingsStore.settings.highlightRules.contains {
            $0.isRegex == newHighlightIsRegex
                && $0.matchUsernameOnly == newHighlightUserOnly
                && $0.pattern.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !isDuplicate else {
            highlightRuleError = "A matching highlight rule already exists."
            return
        }
        highlightRuleError = nil
        settingsStore.settings.highlightRules.append(
            HighlightRule(
                pattern: trimmed,
                isRegex: newHighlightIsRegex,
                matchUsernameOnly: newHighlightUserOnly
            )
        )
        newHighlightPattern = ""
    }

    private func addIgnoredUser() {
        let u = TwitchChannel.sanitizeUsername(newIgnoredUser).lowercased()
        guard !u.isEmpty else { return }
        engine.ignoreUser(u)
        newIgnoredUser = ""
    }

    private func addBlockedWord() {
        let w = newBlockedWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return }
        if !settingsStore.settings.blockedWords.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) {
            settingsStore.settings.blockedWords.append(w)
        }
        newBlockedWord = ""
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13.5, weight: .bold))
            .foregroundStyle(Color(rgb: palette.primaryText))
    }
}

private struct FlowChipsView: View {
    let items: [String]
    let palette: ThemePalette
    let onRemove: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.self) { item in
                HStack(spacing: 4) {
                    Text(item)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    Button { onRemove(item) } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .buttonStyle(.chatterInteractive)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(rgb: palette.elevatedSurface), in: Capsule())
                .foregroundStyle(Color(rgb: palette.primaryText))
            }
        }
    }
}

private struct BackgroundLoggedCountBadge: View {
    @ObservedObject var stats: BackgroundLoggingStats
    let channel: String
    let palette: ThemePalette

    var body: some View {
        let count = stats.loggedCounts[channel] ?? 0
        if count > 0 {
            Text("\(count) logged")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(rgb: palette.secondaryText))
        }
    }
}
