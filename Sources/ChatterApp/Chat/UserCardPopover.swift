import SwiftUI
import AppKit
import ChatterCore

/// Rich macOS User Card inspector showing Twitch profile, Follow Date/Age, Sub Tier/Months/Streak/Gifter,
/// Account Creation Date, toggleable Highlight/Ignore, Mod shortcuts, and searchable per-channel & cross-channel history.
public struct UserCardPopover: View {
    public let username: String
    public let channel: ChannelModel
    public let palette: ThemePalette
    public let metadataService: ChannelMetadataService
    public let emoteManager: EmoteManager
    public let animateEmotes: Bool
    public let alternatingRowBackgrounds: Bool
    public let isHighlighted: Bool
    public let isIgnored: Bool
    public let loadRelationship: () async -> UserChannelRelationship?
    public let loadChannelHistory: () async -> [ChatMessage]
    public let loadGlobalHistory: () async -> [ChatMessage]
    public let onMention: (String) -> Void
    public let onHighlight: (String) -> Void
    public let onIgnore: (String) -> Void
    public let onQuickCommand: (String) -> Void
    public let onDismiss: () -> Void

    @State private var profile: UserProfileInfo?
    @State private var relationship: UserChannelRelationship?
    @State private var isLoadingMeta = true
    @State private var channelMessages: [ChatMessage] = []
    @State private var globalMessages: [ChatMessage] = []
    @State private var historyScope: HistoryScope = .channel
    @State private var historySearch: String = ""
    @State private var copiedFeedback: String? = nil
    @State private var emoteMediaRevision: UInt64 = 0
    @State private var streamerColors: [String: RGBColor] = [:]
    @State private var highlighted: Bool
    @State private var ignored: Bool

    public init(
        username: String,
        channel: ChannelModel,
        palette: ThemePalette,
        metadataService: ChannelMetadataService,
        emoteManager: EmoteManager,
        animateEmotes: Bool,
        alternatingRowBackgrounds: Bool = true,
        isHighlighted: Bool,
        isIgnored: Bool,
        loadRelationship: @escaping () async -> UserChannelRelationship?,
        loadChannelHistory: @escaping () async -> [ChatMessage],
        loadGlobalHistory: @escaping () async -> [ChatMessage],
        onMention: @escaping (String) -> Void,
        onHighlight: @escaping (String) -> Void,
        onIgnore: @escaping (String) -> Void,
        onQuickCommand: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.username = username
        self.channel = channel
        self.palette = palette
        self.metadataService = metadataService
        self.emoteManager = emoteManager
        self.animateEmotes = animateEmotes
        self.alternatingRowBackgrounds = alternatingRowBackgrounds
        self.isHighlighted = isHighlighted
        self.isIgnored = isIgnored
        self.loadRelationship = loadRelationship
        self.loadChannelHistory = loadChannelHistory
        self.loadGlobalHistory = loadGlobalHistory
        self.onMention = onMention
        self.onHighlight = onHighlight
        self.onIgnore = onIgnore
        self.onQuickCommand = onQuickCommand
        self.onDismiss = onDismiss
        _highlighted = State(initialValue: isHighlighted)
        _ignored = State(initialValue: isIgnored)
    }

    private enum HistoryScope: Hashable {
        case channel
        case global
    }

    private var accentUserRGB: RGBColor {
        let base = profile?.chatColor ?? RGBColor.defaultTwitchColor(for: username)
        return base.adjustedForReadability(on: palette.surfaceBackground)
    }

    private var displayedMessages: [ChatMessage] {
        let source: [ChatMessage]
        switch historyScope {
        case .channel:
            source = channelMessages.isEmpty ? channel.messagesForUser(username) : channelMessages
        case .global:
            source = globalMessages
        }
        let trimmed = historySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? source
            : source.filter { $0.rawText.localizedCaseInsensitiveContains(trimmed) }
        return Array(filtered.suffix(80).reversed())
    }

    public var body: some View {
        let visibleMessages = displayedMessages
        let safeCommandUser = TwitchChannel.sanitizeUsername(username)
        VStack(alignment: .leading, spacing: 0) {
            // 1. Identity Header with subtle user-color ambient wash
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [
                        Color(rgb: accentUserRGB).opacity(palette.isDark ? 0.22 : 0.14),
                        Color(rgb: palette.surfaceBackground).opacity(0.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 82)

                HStack(spacing: 11) {
                    AsyncImage(url: profile?.avatarURL) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        default:
                            ZStack {
                                Circle().fill(Color(rgb: accentUserRGB))
                                Text(String(username.prefix(1)).uppercased())
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .frame(width: 50, height: 50)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color(rgb: accentUserRGB).opacity(0.75), lineWidth: 1.5))
                    .shadow(color: Color.black.opacity(0.25), radius: 5, y: 2)

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5) {
                            Text(profile?.displayName ?? username)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color(rgb: palette.primaryText))
                                .lineLimit(1)

                            if profile?.isPartner == true {
                                roleBadge("Partner", color: Color(rgb: palette.accent))
                            } else if profile?.isAffiliate == true {
                                roleBadge("Affiliate", color: .blue)
                            }
                            if profile?.isStaff == true {
                                roleBadge("Staff", color: .orange)
                            }
                            if relationship?.isFounder == true {
                                roleBadge("Founder", color: Color(rgb: RGBColor(hex: "#F59E0B")))
                            }
                        }

                        HStack(spacing: 6) {
                            Text("@\(username.lowercased())")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Color(rgb: palette.secondaryText))

                            if let uid = profile?.userID, !uid.isEmpty {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(uid, forType: .string)
                                    flashCopied("Copied ID")
                                } label: {
                                    Text("ID \(uid)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Color(rgb: palette.timestampText))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color(rgb: palette.elevatedSurface), in: Capsule())
                                }
                                .buttonStyle(.chatterInteractive)
                                .help("Click to copy Twitch User ID")
                            }
                        }

                        if let created = profile?.createdAt {
                            HStack(spacing: 6) {
                                Text("Account: \(created.formatted(date: .abbreviated, time: .omitted)) (\(UserChannelRelationship.formatRelativeAge(since: created)))")
                                if let followers = profile?.followersCount {
                                    Text("·")
                                    Text("\(ViewerCountFormatter.format(followers)) followers")
                                }
                            }
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                        } else if isLoadingMeta {
                            Text("Fetching Twitch profile & subage…")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Color(rgb: palette.timestampText))
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 10)
            }

            VStack(alignment: .leading, spacing: 10) {
                if let bio = profile?.bio, !bio.isEmpty {
                    Text(bio)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .lineLimit(2)
                }

                // 2. Followage & Subage Relationship Stat Cards (for Twitch channels)
                if channel.kind == .twitch {
                    HStack(spacing: 8) {
                        followCard
                        subCard
                    }
                }

                // 3. Action Strip (Mention, Highlight, Ignore, Mod, Twitch)
                HStack(spacing: 6) {
                    actionButton("Mention", icon: "at", active: false) {
                        onMention(profile?.displayName ?? username)
                        onDismiss()
                    }
                    actionButton(highlighted ? "Highlighted" : "Highlight", icon: "sparkles", active: highlighted) {
                        highlighted.toggle()
                        onHighlight(username)
                    }
                    actionButton(ignored ? "Ignored" : "Ignore", icon: "eye.slash", active: ignored) {
                        ignored.toggle()
                        onIgnore(username)
                    }
                    actionButton("Profile", icon: "arrow.up.right.square", active: false) {
                        if let url = SafeURL.twitchProfileURL(for: username) {
                            NSWorkspace.shared.open(url)
                        }
                        onDismiss()
                    }

                    Spacer(minLength: 2)

                    if channel.kind == .twitch && !safeCommandUser.isEmpty {
                        Menu {
                            Button("Timeout 1m") { onQuickCommand("/timeout \(safeCommandUser) 60"); onDismiss() }
                            Button("Timeout 10m") { onQuickCommand("/timeout \(safeCommandUser) 600"); onDismiss() }
                            Button("Timeout 1h") { onQuickCommand("/timeout \(safeCommandUser) 3600"); onDismiss() }
                            Divider()
                            Button("Ban @\(safeCommandUser)", role: .destructive) { onQuickCommand("/ban \(safeCommandUser)"); onDismiss() }
                            Button("Unban @\(safeCommandUser)") { onQuickCommand("/unban \(safeCommandUser)"); onDismiss() }
                        } label: {
                            Image(systemName: "shield.lefthalf.filled")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(rgb: palette.secondaryText))
                                .frame(width: 26, height: 24)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .frame(width: 26, height: 24)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(rgb: palette.border), lineWidth: 0.5))
                        .help("Moderation Actions")
                    }
                }

                if let copiedFeedback {
                    Text(copiedFeedback)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color(rgb: palette.accent))
                }

                Divider().overlay(Color(rgb: palette.border))

                // 4. Searchable Cross-Session Chat History
                HStack(spacing: 8) {
                    Picker("", selection: $historyScope) {
                        Text("\(channel.id) (\(channelMessages.isEmpty ? channel.messagesForUser(username).count : channelMessages.count))")
                            .tag(HistoryScope.channel)
                        Text("All (\(globalMessages.count))")
                            .tag(HistoryScope.global)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .frame(width: 190)

                    HStack(spacing: 4) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                        EscapeAwareTextField(
                            text: $historySearch,
                            placeholder: "Filter messages…",
                            fontSize: 11,
                            textColor: palette.primaryText.nsColor,
                            placeholderColor: palette.timestampText.nsColor,
                            autoFocus: false,
                            onEscape: {
                                if !historySearch.isEmpty {
                                    historySearch = ""
                                } else {
                                    onDismiss()
                                }
                            }
                        )
                        .frame(height: 16)
                        if !historySearch.isEmpty {
                            Button { historySearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 6))
                }

                if visibleMessages.isEmpty {
                    VStack(spacing: 5) {
                        Image(systemName: historySearch.isEmpty ? "bubble.left" : "magnifyingglass")
                            .font(.system(size: 16))
                            .foregroundStyle(Color(rgb: palette.timestampText).opacity(0.8))
                        Text(historySearch.isEmpty ? "No messages recorded for @\(username) yet." : "No messages match \"\(historySearch)\".")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                    }
                    .frame(maxWidth: .infinity, minHeight: 110)
                    .background(Color(rgb: palette.chatBackground), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.border).opacity(0.75), lineWidth: 0.6))
                } else {
                    let daySections = Self.groupMessagesByDay(visibleMessages)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(daySections) { section in
                                dateDividerHeader(section.title)

                                ForEach(Array(section.messages.enumerated()), id: \.element.id) { idx, msg in
                                    let chKey = msg.channel.lowercased()
                                    let channelColor = historyScope == .global
                                        ? (streamerColors[chKey] ?? RGBColor.defaultTwitchColor(for: chKey))
                                        : nil
                                    UserCardHistoryRow(
                                        message: msg,
                                        isAlt: alternatingRowBackgrounds && idx % 2 == 1,
                                        showChannel: historyScope == .global,
                                        channelColor: channelColor,
                                        searchHighlight: historySearch,
                                        timestampText: Self.msgTimeFmt.string(from: msg.timestamp),
                                        fullDateText: Self.fullDateFmt.string(from: msg.timestamp),
                                        palette: palette,
                                        emoteManager: emoteManager,
                                        animateEmotes: animateEmotes,
                                        mediaRevision: emoteMediaRevision,
                                        onCopy: { text, feedback in
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(text, forType: .string)
                                            flashCopied(feedback)
                                        }
                                    )
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .frame(height: 210)
                    .background(Color(rgb: palette.chatBackground), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.border).opacity(0.75), lineWidth: 0.6))
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .frame(width: 430)
        .background(Color(rgb: palette.surfaceBackground))
        .onReceive(NotificationCenter.default.publisher(for: .chatterEmoteMediaLoaded)) { note in
            if let ch = note.userInfo?["channel"] as? String,
               historyScope == .channel,
               ch.caseInsensitiveCompare(channel.id) != .orderedSame {
                return
            }
            if !visibleMessages.isEmpty {
                emoteMediaRevision &+= 1
            }
        }
        .task(id: historyScope == .global ? globalMessages.count : 0) {
            guard historyScope == .global else { return }
            let missing = Set(globalMessages.map { $0.channel.lowercased() })
                .filter { streamerColors[$0] == nil }
                .prefix(20)
            guard !missing.isEmpty else { return }
            await withTaskGroup(of: (String, RGBColor?).self) { group in
                for login in missing {
                    group.addTask {
                        let color = await metadataService.fetchUserProfile(login: login)?.chatColor
                        return (login, color)
                    }
                }
                for await (login, color) in group {
                    streamerColors[login] = color ?? RGBColor.defaultTwitchColor(for: login)
                }
            }
        }
        .task {
            isLoadingMeta = true
            let isTwitch = channel.kind == .twitch
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    let prof = await metadataService.fetchUserProfile(login: username)
                    await MainActor.run {
                        self.profile = prof
                    }
                }
                group.addTask {
                    let rel: UserChannelRelationship? = isTwitch
                        ? await loadRelationship()
                        : nil
                    await MainActor.run {
                        self.relationship = rel
                    }
                }
                group.addTask {
                    let chHist = await loadChannelHistory()
                    await MainActor.run {
                        self.channelMessages = chHist
                    }
                }
                group.addTask {
                    let globHist = await loadGlobalHistory()
                    await MainActor.run {
                        self.globalMessages = globHist
                    }
                }
            }
            isLoadingMeta = false
        }
    }

    // MARK: - Followage & Subage Cards

    private var followCard: some View {
        let followed = relationship?.followedAt
        return VStack(alignment: .leading, spacing: 3) {
            if let date = followed {
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.pink)
                    Text("FOLLOWING \(channel.id.uppercased())")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                        .lineLimit(1)
                }
                Text(UserChannelRelationship.formatRelativeAge(since: date))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Text("Since \(date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            } else if isLoadingMeta {
                HStack(spacing: 4) {
                    Image(systemName: "person.text.rectangle")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    Text("ACCOUNT")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                }
                Text("Loading…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            } else if let created = profile?.createdAt {
                // Twitch deprecated public unauthenticated followage lookups for other users;
                // display verified Account Age instead of a misleading "Not following"!
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.accent))
                    Text("TWITCH ACCOUNT")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                        .lineLimit(1)
                }
                Text(UserChannelRelationship.formatRelativeAge(since: created))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Text("Joined \(created.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "heart")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    Text("FOLLOWAGE")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                }
                Text("Private on Twitch")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                Text("Follow dates hidden by Twitch")
                    .font(.system(size: 9.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(rgb: palette.border), lineWidth: 0.5))
    }

    private var subCard: some View {
        let isSub = relationship?.isSubscribed == true
        let cumMonths = relationship?.cumulativeMonths ?? 0
        let streak = relationship?.streakMonths ?? 0

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: isSub ? "star.fill" : "star")
                    .font(.system(size: 10))
                    .foregroundStyle(isSub ? Color(rgb: palette.accent) : Color(rgb: palette.timestampText))
                Text("SUBSCRIPTION")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            }

            if isSub {
                let tierLabel: String = {
                    if relationship?.subType == "prime" { return "Prime" }
                    if let t = relationship?.subTier { return "Tier \(t)" }
                    return "Sub"
                }()
                Text(cumMonths > 0 ? "\(tierLabel) · \(cumMonths) mo\(cumMonths == 1 ? "" : "s")" : tierLabel)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))

                if let gifter = relationship?.giftGiverDisplayName, !gifter.isEmpty {
                    Text("Gifted by @\(gifter)")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.accent))
                        .lineLimit(1)
                } else if streak > 1 {
                    Text("\(streak)m streak" + (relationship?.subEndsAt.map { " · Ends \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? ""))
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .lineLimit(1)
                } else if let ends = relationship?.subEndsAt {
                    Text("Renews/Ends \(ends.formatted(date: .abbreviated, time: .omitted))")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .lineLimit(1)
                } else {
                    Text("Active subscriber")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
            } else if isLoadingMeta {
                Text("Loading…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            } else if cumMonths > 0 {
                Text("Previously \(cumMonths) mo\(cumMonths == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                Text("Not currently subscribed")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            } else {
                Text("Not subscribed")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(rgb: palette.secondaryText))
                Text("No active sub")
                    .font(.system(size: 10))
                    .foregroundStyle(Color(rgb: palette.timestampText))
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSub ? Color(rgb: palette.accent).opacity(0.45) : Color(rgb: palette.border), lineWidth: isSub ? 0.85 : 0.5)
        )
    }

    // MARK: - Helpers

    private func roleBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color, in: Capsule())
    }

    private func actionButton(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(active ? Color(rgb: palette.accent).opacity(0.22) : Color(rgb: palette.elevatedSurface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(active ? Color(rgb: palette.accent) : Color(rgb: palette.border), lineWidth: 0.6)
            )
            .foregroundStyle(active ? Color(rgb: palette.accent) : Color(rgb: palette.primaryText))
        }
        .buttonStyle(.chatterInteractive)
    }

    private func flashCopied(_ text: String) {
        copiedFeedback = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if copiedFeedback == text { copiedFeedback = nil }
        }
    }

    private func dateDividerHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color(rgb: palette.border).opacity(0.65))
                .frame(height: 0.5)
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color(rgb: palette.timestampText))
                .fixedSize()
            Rectangle()
                .fill(Color(rgb: palette.border).opacity(0.65))
                .frame(height: 0.5)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 3)
    }

    private struct DaySection: Identifiable {
        let id: Date
        let title: String
        let messages: [ChatMessage]
    }

    private static func groupMessagesByDay(_ messages: [ChatMessage]) -> [DaySection] {
        let cal = Calendar.current
        let currentYear = cal.component(.year, from: Date())
        var sections: [DaySection] = []
        var currentDay: Date?
        var currentBucket: [ChatMessage] = []

        func flush() {
            guard let day = currentDay, !currentBucket.isEmpty else { return }
            let title: String
            if cal.isDateInToday(day) {
                title = "Today · \(shortDateFmt.string(from: day))"
            } else if cal.isDateInYesterday(day) {
                title = "Yesterday · \(shortDateFmt.string(from: day))"
            } else if cal.component(.year, from: day) == currentYear {
                title = shortDateFmt.string(from: day)
            } else {
                title = yearDateFmt.string(from: day)
            }
            sections.append(DaySection(id: day, title: title, messages: currentBucket))
            currentBucket = []
        }

        for msg in messages {
            let day = cal.startOfDay(for: msg.timestamp)
            if day != currentDay {
                flush()
                currentDay = day
            }
            currentBucket.append(msg)
        }
        flush()
        return sections
    }

    private static let msgTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let shortDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return f
    }()

    private static let yearDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    private static let fullDateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy · HH:mm:ss"
        return f
    }()
}

// MARK: - Consistent Main-Chat-Style History Row for User Card Popover

private struct UserCardHistoryRow: View {
    let message: ChatMessage
    let isAlt: Bool
    let showChannel: Bool
    let channelColor: RGBColor?
    let searchHighlight: String
    let timestampText: String
    let fullDateText: String
    let palette: ThemePalette
    let emoteManager: EmoteManager
    let animateEmotes: Bool
    let mediaRevision: UInt64
    let onCopy: (String, String) -> Void

    @State private var isHovered = false

    private var accentColor: Color? {
        if let customHL = message.highlightColor {
            return Color(rgb: customHL).opacity(0.95)
        } else if message.flags.contains(.mention) || message.flags.contains(.subscription) || message.flags.contains(.highlighted) {
            return Color(rgb: palette.accent)
        } else if message.flags.contains(.announcement) {
            return Color(rgb: palette.link)
        } else if message.flags.contains(.firstMessage) {
            return Color(rgb: RGBColor(hex: "#10B981"))
        }
        return nil
    }

    private var rowBackground: Color {
        if isHovered {
            return Color(rgb: palette.hoverRow)
        }
        if let customHL = message.highlightColor {
            return Color(rgb: customHL)
        } else if message.flags.contains(.mention) || message.flags.contains(.highlighted) {
            return Color(rgb: palette.mentionBackground)
        } else if message.flags.contains(.subscription) {
            return Color(rgb: palette.subBackground)
        } else if message.flags.contains(.announcement) {
            return Color(rgb: palette.announcementBackground)
        } else if message.flags.contains(.firstMessage) {
            return Color(rgb: palette.firstMessageBackground)
        }
        return isAlt ? Color(rgb: palette.alternatingRow) : .clear
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            HStack(alignment: .top, spacing: 0) {
                UserCardMessageBodyView(
                    message: message,
                    palette: palette,
                    emoteManager: emoteManager,
                    animateEmotes: animateEmotes,
                    timestampText: timestampText,
                    channelTag: showChannel ? message.channel : nil,
                    channelTagColor: channelColor,
                    searchHighlight: searchHighlight,
                    mediaRevision: mediaRevision
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(rowBackground)
            .overlay(alignment: .leading) {
                if let accentColor {
                    Rectangle()
                        .fill(accentColor)
                        .frame(width: 2.5)
                }
            }

            if isHovered {
                ChatterGhostIconButton(
                    symbol: "doc.on.doc",
                    iconSize: 10,
                    iconWeight: .medium,
                    width: 22,
                    height: 20,
                    cornerRadius: 5,
                    palette: palette
                ) {
                    onCopy(message.rawText, "Copied message")
                }
                .padding(2)
                .background(Color(rgb: palette.surfaceBackground).opacity(0.96), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(rgb: palette.border).opacity(0.9), lineWidth: 0.6))
                .shadow(color: Color.black.opacity(0.22), radius: 4, y: 1)
                .padding(.top, 2)
                .padding(.trailing, 6)
                .help("Copy message · \(fullDateText)")
            }
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button("Copy Message") {
                onCopy(message.rawText, "Copied message")
            }
            Button("Copy with Date & Time") {
                onCopy("[\(fullDateText)] \(message.displayName): \(message.rawText)", "Copied with timestamp")
            }
        }
    }
}

// MARK: - Rich Emote Renderer for User Card History Rows (Static + Animated + Zero-Width Overlays)

private struct UserCardMessageBodyView: NSViewRepresentable {
    let message: ChatMessage
    let palette: ThemePalette
    let emoteManager: EmoteManager
    let animateEmotes: Bool
    let timestampText: String
    let channelTag: String?
    let channelTagColor: RGBColor?
    let searchHighlight: String
    let mediaRevision: UInt64

    func makeNSView(context: Context) -> EmoteHistoryTextView {
        let tv = EmoteHistoryTextView()
        update(tv)
        return tv
    }

    func updateNSView(_ nsView: EmoteHistoryTextView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: EmoteHistoryTextView, coordinator: ()) {
        nsView.clearEmoteOverlays()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EmoteHistoryTextView, context: Context) -> CGSize? {
        let width = max(80, proposal.width ?? 360)
        guard let lm = nsView.layoutManager, let tc = nsView.textContainer else {
            return CGSize(width: width, height: 18)
        }
        tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        return CGSize(width: width, height: max(17, ceil(used.height + 2.0)))
    }

    private func update(_ tv: EmoteHistoryTextView) {
        let colorKey = channelTagColor.map { "\($0.r),\($0.g),\($0.b)" } ?? ""
        let key = "\(message.id)|\(palette.id.rawValue)|\(animateEmotes)|\(timestampText)|\(channelTag ?? "")|\(colorKey)|\(searchHighlight)|\(mediaRevision)"
        guard tv.lastRenderKey != key else { return }
        tv.lastRenderKey = key

        let attr = ChatAttributedStringBuilder.buildMessageBody(
            message: message,
            fontSize: 12.0,
            palette: palette,
            emoteManager: emoteManager,
            animateEmotes: animateEmotes,
            timestampText: timestampText,
            channelTag: channelTag,
            channelTagColor: channelTagColor,
            searchHighlight: searchHighlight
        )
        tv.currentPalette = palette
        tv.textStorage?.setAttributedString(attr)
        tv.scheduleEmoteOverlaySync(emoteManager: emoteManager, animate: animateEmotes)
    }
}

private final class EmoteHistoryTextView: NSTextView {
    var lastRenderKey: String = ""
    var currentPalette: ThemePalette = ThemeID.dark.palette
    private var activeEmoteBindings: [(layer: AnimatedEmoteLayer, range: NSRange)] = []
    private var tooltipTrackingArea: NSTrackingArea?
    private var needsSync = false
    private var lastLayoutWidth: CGFloat = 0
    private weak var lastEmoteManager: EmoteManager?
    private var lastAnimate = true

    convenience init() {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        let tc = NSTextContainer(size: NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        storage.addLayoutManager(lm)
        self.init(frame: .zero, textContainer: tc)
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            clearEmoteOverlays()
        }
    }

    deinit {
        let bindings = activeEmoteBindings
        Task { @MainActor in
            for binding in bindings {
                EmoteAnimationClock.shared.unregister(binding.layer)
            }
        }
    }

    func clearEmoteOverlays() {
        for binding in activeEmoteBindings {
            EmoteAnimationClock.shared.unregister(binding.layer)
            binding.layer.removeFromSuperlayer()
        }
        activeEmoteBindings.removeAll(keepingCapacity: true)
        needsSync = false
        lastLayoutWidth = 0
    }

    func scheduleEmoteOverlaySync(emoteManager: EmoteManager, animate: Bool) {
        lastEmoteManager = emoteManager
        lastAnimate = animate
        needsSync = true
        syncOverlaysIfNeeded()
    }

    override func layout() {
        super.layout()
        if needsSync {
            syncOverlaysIfNeeded()
        } else if !activeEmoteBindings.isEmpty && abs(bounds.width - lastLayoutWidth) >= 1.0 && bounds.width > 10 {
            repositionOverlays()
        }
    }

    private func repositionOverlays() {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else { return }
        lastLayoutWidth = bounds.width
        tc.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for binding in activeEmoteBindings where NSMaxRange(binding.range) <= storage.length {
            let gr = lm.glyphRange(forCharacterRange: binding.range, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: gr, in: tc)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y
            binding.layer.frame = rect
        }
        CATransaction.commit()
    }

    private func syncOverlaysIfNeeded() {
        guard let emoteManager = lastEmoteManager, bounds.width > 10, bounds.height > 6 else { return }
        clearEmoteOverlays()
        guard let storage = textStorage, let lm = layoutManager, let tc = textContainer, storage.length > 0 else { return }
        lastLayoutWidth = bounds.width
        tc.containerSize = NSSize(width: bounds.width, height: .greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)

        let fullRange = NSRange(location: 0, length: storage.length)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        storage.enumerateAttribute(.chatterEmoteStack, in: fullRange, options: []) { value, range, _ in
            guard let stack = value as? EmoteStackBox else { return }
            let gr = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: gr, in: tc)
            rect.origin.x += textContainerOrigin.x
            rect.origin.y += textContainerOrigin.y

            for emote in [stack.base] + stack.overlays {
                guard let media = emoteManager.cachedMedia(forKey: emote.cacheKey) else { continue }
                let layer = AnimatedEmoteLayer()
                layer.hostView = self
                layer.frame = rect
                layer.media = media
                self.layer?.addSublayer(layer)
                self.activeEmoteBindings.append((layer: layer, range: range))
                if lastAnimate && media.isAnimated {
                    EmoteAnimationClock.shared.register(layer)
                }
            }
        }
        CATransaction.commit()
    }

    private func exactHitCharacterIndex(at point: NSPoint) -> Int? {
        guard let lm = layoutManager, let tc = textContainer, let storage = textStorage, storage.length > 0 else {
            return nil
        }
        let textPt = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        guard textPt.x >= 0, textPt.y >= 0 else { return nil }
        let glyphIdx = lm.glyphIndex(for: textPt, in: tc, fractionOfDistanceThroughGlyph: nil)
        guard glyphIdx < lm.numberOfGlyphs else { return nil }
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: tc)
        guard glyphRect.insetBy(dx: -1.5, dy: -1.5).contains(textPt) else { return nil }
        let charIdx = lm.characterIndexForGlyph(at: glyphIdx)
        return charIdx < storage.length ? charIdx : nil
    }

    override func mouseMoved(with event: NSEvent) {
        if PointerCursorCoordinator.shared.hasActiveOverride {
            InstantTooltipHUD.shared.hide()
            return
        }
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        guard let storage = textStorage, let charIdx = exactHitCharacterIndex(at: point) else {
            InstantTooltipHUD.shared.hide()
            PointerCursorCoordinator.shared.applyCurrentCursor()
            return
        }
        let attrs = storage.attributes(at: charIdx, effectiveRange: nil)
        if let tip = attrs[.chatterEmoteTooltip] as? String {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            InstantTooltipHUD.shared.show(text: tip, nearScreenPoint: screenPt, palette: currentPalette)
            NSCursor.arrow.set()
        } else if let url = attrs[.chatterLinkURL] as? URL {
            let screenPt = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            InstantTooltipHUD.shared.show(text: url.absoluteString, nearScreenPoint: screenPt, palette: currentPalette)
            NSCursor.pointingHand.set()
        } else {
            InstantTooltipHUD.shared.hide()
            NSCursor.iBeam.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        InstantTooltipHUD.shared.hide()
        PointerCursorCoordinator.shared.applyCurrentCursor()
    }

    override func mouseDown(with event: NSEvent) {
        InstantTooltipHUD.shared.hide()
        let point = convert(event.locationInWindow, from: nil)
        if let storage = textStorage,
           let charIdx = exactHitCharacterIndex(at: point),
           let url = storage.attribute(.chatterLinkURL, at: charIdx, effectiveRange: nil) as? URL,
           SafeURL.isHTTPOrHTTPS(url) {
            NSWorkspace.shared.open(url)
            return
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = tooltipTrackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tooltipTrackingArea = area
    }
}
