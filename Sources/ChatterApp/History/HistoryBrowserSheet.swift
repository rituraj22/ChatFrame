import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ChatterCore

/// Comprehensive macOS-native Chat History Browser, Cross-Channel Log Merger, and Importer/Exporter (⌘⇧H).
public struct HistoryBrowserSheet: View {
    @ObservedObject public var engine: ChatEngine
    @ObservedObject public var settingsStore: SettingsStore
    @ObservedObject private var bookmarkStore: BookmarkStore
    public let initialChannel: String?
    public let startInBookmarks: Bool
    public let onClose: () -> Void

    @State private var summaries: [ChannelHistorySummary] = []
    @State private var selectedChannel: String? = nil // nil = All Channels Merged
    @State private var viewingBookmarks: Bool = false
    @State private var selectedDay: String? = nil     // nil = All Days
    @State private var searchQuery: String = ""
    @State private var messages: [ChatMessage] = []
    @State private var isLoading: Bool = false
    @State private var statusBanner: String? = nil
    @State private var showMergeChannelPopover: Bool = false
    @State private var mergeSourceChannel: String = ""
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var channelPendingDelete: String? = nil
    @State private var showClearBookmarksAlert: Bool = false

    public init(
        engine: ChatEngine,
        settingsStore: SettingsStore,
        initialChannel: String?,
        startInBookmarks: Bool,
        onClose: @escaping () -> Void
    ) {
        self.engine = engine
        self.settingsStore = settingsStore
        self._bookmarkStore = ObservedObject(wrappedValue: engine.bookmarkStore)
        self.initialChannel = initialChannel
        self.startInBookmarks = startInBookmarks
        self.onClose = onClose
    }

    private var palette: ThemePalette { settingsStore.activePalette }

    private var filteredBookmarks: [BookmarkedMessage] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return bookmarkStore.bookmarks }
        return bookmarkStore.bookmarks.filter {
            $0.text.localizedCaseInsensitiveContains(q)
                || $0.displayName.localizedCaseInsensitiveContains(q)
                || $0.channel.localizedCaseInsensitiveContains(q)
        }
    }

    private var availableDays: [String] {
        guard let ch = selectedChannel,
              let summary = summaries.first(where: { $0.channel == ch }) else {
            return []
        }
        return summary.days
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(Color(rgb: palette.border))
            detailPane
        }
        .frame(width: 860, height: 580)
        .background(Color(rgb: palette.surfaceBackground))
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onExitCommand(perform: onClose)
        .onDisappear {
            searchTask?.cancel()
            searchTask = nil
        }
        .alert(
            "Delete \(channelPendingDelete ?? "") History?",
            isPresented: Binding(
                get: { channelPendingDelete != nil },
                set: { if !$0 { channelPendingDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { channelPendingDelete = nil }
            Button("Delete", role: .destructive) {
                guard let ch = channelPendingDelete else { return }
                channelPendingDelete = nil
                Task {
                    await engine.historyStore.clearHistory(channel: ch)
                    if selectedChannel == ch { selectedChannel = nil }
                    statusBanner = "Cleared local history for \(ch)"
                    await reloadSummariesAndMessages()
                }
            }
        } message: {
            Text("This permanently deletes all saved local log files for this channel.")
        }
        .alert("Clear All Saved Bookmarks?", isPresented: $showClearBookmarksAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All", role: .destructive) {
                bookmarkStore.clearAll()
                statusBanner = "Cleared all bookmarks"
            }
        } message: {
            Text("This permanently removes all \(bookmarkStore.bookmarks.count) saved bookmarks.")
        }
        .task {
            viewingBookmarks = startInBookmarks
            selectedChannel = initialChannel?.lowercased()
            await reloadSummariesAndMessages()
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Chat History", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Color(rgb: palette.primaryText))
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    channelRow(
                        title: "All Channels (Merged)",
                        subtitle: "\(summaries.count) saved archives",
                        icon: "tray.2.fill",
                        isSelected: !viewingBookmarks && selectedChannel == nil
                    ) {
                        viewingBookmarks = false
                        selectedChannel = nil
                        selectedDay = nil
                        Task { await loadMessages() }
                    }

                    channelRow(
                        title: "Saved Bookmarks",
                        subtitle: "\(bookmarkStore.bookmarks.count) moments",
                        icon: "bookmark.fill",
                        isSelected: viewingBookmarks
                    ) {
                        viewingBookmarks = true
                        selectedDay = nil
                    }

                    if !summaries.isEmpty {
                        Text("SAVED CHANNELS")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                    }

                    ForEach(summaries) { item in
                        channelRow(
                            title: "\(item.channel)",
                            subtitle: "\(item.days.count)d · \(item.formattedSize)",
                            icon: "number",
                            isSelected: !viewingBookmarks && selectedChannel == item.channel
                        ) {
                            viewingBookmarks = false
                            selectedChannel = item.channel
                            selectedDay = nil
                            Task { await loadMessages() }
                        }
                        .contextMenu {
                            Button("Delete \(item.channel) History", role: .destructive) {
                                channelPendingDelete = item.channel
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            Divider().overlay(Color(rgb: palette.border))

            // Merge / Import / Export Actions
            VStack(spacing: 6) {
                Button {
                    runImportAndMerge()
                } label: {
                    Label("Import & Merge Log…", systemImage: "square.and.arrow.down.on.square")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                }
                .buttonStyle(.chatterInteractive)
                .help("Import Chatterino (.log/.txt), ChatFrame (.jsonl), or raw IRCv3 logs and merge chronologically")

                if let target = selectedChannel, summaries.count >= 2 {
                    Button {
                        mergeSourceChannel = summaries.first(where: { $0.channel != target })?.channel ?? ""
                        showMergeChannelPopover = true
                    } label: {
                        Label("Merge Channel Into \(target)…", systemImage: "arrow.triangle.merge")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(Color(rgb: palette.primaryText))
                    }
                    .buttonStyle(.chatterInteractive)
                    .popover(isPresented: $showMergeChannelPopover, arrowEdge: .trailing) {
                        mergeChannelPopover(target: target)
                    }
                }

                Menu {
                    Button("Export as Readable Log (.txt)") { runExport(format: .plainText) }
                    Button("Export as ChatFrame Archive (.jsonl)") { runExport(format: .jsonl) }
                } label: {
                    Label("Export History…", systemImage: "square.and.arrow.up")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))

                Button(action: onClose) {
                    Text("Done")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.chatterInteractive)
                .padding(.top, 2)
            }
            .padding(10)
        }
        .frame(width: 230)
        .background(Color(rgb: palette.windowBackground))
    }

    private func channelRow(title: String, subtitle: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isSelected ? Color(rgb: palette.accent) : Color(rgb: palette.secondaryText))
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                }
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? Color(rgb: palette.accent).opacity(0.20) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.chatterInteractive)
    }

    private func mergeChannelPopover(target: String) -> some View {
        let candidates = summaries.map(\.channel).filter { $0 != target }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Merge History Into \(target)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(rgb: palette.primaryText))
            Text("Combines and deduplicates all saved messages from the source channel chronologically into \(target).")
                .font(.system(size: 11))
                .foregroundStyle(Color(rgb: palette.secondaryText))

            Picker("Source channel", selection: $mergeSourceChannel) {
                ForEach(candidates, id: \.self) { ch in
                    Text("\(ch)").tag(ch)
                }
            }
            .labelsHidden()

            HStack {
                Spacer()
                Button("Cancel") { showMergeChannelPopover = false }
                Button("Merge") {
                    let src = mergeSourceChannel
                    showMergeChannelPopover = false
                    Task {
                        let stats = await engine.mergeChannelHistory(from: src, into: target)
                        statusBanner = "Merged \(src) → \(target): +\(stats.newlyAddedCount) added, \(stats.duplicatesSkipped) duplicates skipped"
                        await reloadSummariesAndMessages()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(rgb: palette.accent))
                .disabled(mergeSourceChannel.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
        .background(Color(rgb: palette.surfaceBackground))
    }

    // MARK: - Right Detail Pane

    private var detailPane: some View {
        VStack(spacing: 0) {
            // Top Search & Day Filter Bar
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                        EscapeAwareTextField(
                            text: $searchQuery,
                            placeholder: viewingBookmarks
                                ? "Search saved bookmarks by message, user, or channel…"
                                : "Search history (author:name, is:mod, has:link, keyword)…",
                            fontSize: 12.5,
                            textColor: NSColor(Color(rgb: palette.primaryText)),
                            placeholderColor: NSColor(Color(rgb: palette.timestampText)),
                            autoFocus: false,
                            onSubmit: {
                                guard !viewingBookmarks else { return }
                                searchTask?.cancel()
                                Task { await loadMessages() }
                            },
                            onEscape: onClose
                        )
                        .frame(height: 18)
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                                if !viewingBookmarks {
                                    searchTask?.cancel()
                                    Task { await loadMessages() }
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color(rgb: palette.secondaryText))
                            }
                            .buttonStyle(.chatterInteractive)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border), lineWidth: 0.5))

                    if !viewingBookmarks, let ch = selectedChannel {
                        Button {
                            Task {
                                isLoading = true
                                let stats = await engine.loadOlderHistory(for: ch)
                                statusBanner = stats.newlyAddedCount > 0
                                    ? "Synced +\(stats.newlyAddedCount) older remote messages for \(ch)"
                                    : "Remote history for \(ch) is up to date"
                                await reloadSummariesAndMessages()
                            }
                        } label: {
                            Label("Sync Older", systemImage: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                                .foregroundStyle(Color(rgb: palette.accent))
                        }
                        .buttonStyle(.chatterInteractive)
                        .help("Fetch older messages from recent-messages.robotty.de and merge into archive")
                    }
                }

                // Day Filter Chips + Result Count
                HStack(spacing: 6) {
                    if viewingBookmarks {
                        Text("Saved messages & stream moments")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.secondaryText))
                        Spacer()
                        Text("\(filteredBookmarks.count) bookmarks")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                    } else {
                        if !availableDays.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    dayChip(title: "All Days", isActive: selectedDay == nil) {
                                        selectedDay = nil
                                        Task { await loadMessages() }
                                    }
                                    ForEach(availableDays, id: \.self) { day in
                                        dayChip(title: day, isActive: selectedDay == day) {
                                            selectedDay = day
                                            Task { await loadMessages() }
                                        }
                                    }
                                }
                            }
                        } else {
                            Text(selectedChannel == nil ? "Chronologically merged across all saved channels" : "\(selectedChannel ?? "")")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(rgb: palette.secondaryText))
                            Spacer()
                        }

                        Text("\(messages.count) msgs")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(rgb: palette.timestampText))
                    }
                }

                if let banner = statusBanner {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(rgb: palette.accent))
                        Text(banner)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color(rgb: palette.primaryText))
                        Spacer()
                        Button { statusBanner = nil } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color(rgb: palette.secondaryText))
                        }
                        .buttonStyle(.chatterInteractive)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(rgb: palette.accent).opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .padding(12)
            .background(Color(rgb: palette.surfaceBackground))
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color(rgb: palette.border)).frame(height: 0.5)
            }

            // Message Results List (or Saved Bookmarks view)
            if viewingBookmarks {
                bookmarksListView
            } else if isLoading {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading & merging history…")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if messages.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 28))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    Text(searchQuery.isEmpty ? "No saved messages yet" : "No messages match \"\(searchQuery)\"")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                    Text("ChatFrame automatically persists chat logs as you watch, or import Chatterino / .jsonl logs on the left.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(messages.enumerated()), id: \.element.id) { idx, msg in
                            historyRow(msg, isAlt: settingsStore.settings.alternatingRowBackgrounds && idx % 2 == 1)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .background(Color(rgb: palette.chatBackground))
            }
        }
        .onChange(of: searchQuery) { _, _ in
            guard !viewingBookmarks else { return }
            searchTask?.cancel()
            searchTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                await loadMessages()
            }
        }
    }

    private var bookmarksListView: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = filteredBookmarks
        return VStack(spacing: 0) {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 28))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                    Text(q.isEmpty ? "No bookmarked messages yet" : "No bookmarks match \"\(q)\"")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                    Text("Hover any message and click the bookmark icon, or press ⌘B to save the latest message.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(rgb: palette.timestampText))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(items) { bm in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Self.rowDateFormatter.string(from: bm.messageTimestamp))
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Color(rgb: palette.timestampText))
                                Text("\(bm.channel)")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Color(rgb: palette.accent))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color(rgb: palette.accent).opacity(0.14), in: Capsule())
                                Text("\(bm.displayName):")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(Color(rgb: bm.userColor.adjustedForReadability(on: palette.chatBackground)))
                                Text(bm.text)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color(rgb: palette.primaryText))
                                    .textSelection(.enabled)
                                Spacer(minLength: 4)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("\(bm.displayName): \(bm.text)", forType: .string)
                                    statusBanner = "Copied bookmarked message"
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Color(rgb: palette.secondaryText))
                                }
                                .buttonStyle(.chatterInteractive)
                                .help("Copy message")
                                Button {
                                    bookmarkStore.remove(id: bm.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.red.opacity(0.8))
                                }
                                .buttonStyle(.chatterInteractive)
                                .help("Remove bookmark")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(rgb: palette.elevatedSurface).opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    .padding(10)
                }
                .background(Color(rgb: palette.chatBackground))
            }

            Divider()
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                Text("Stored locally in \(bookmarkStore.storageURL.path)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(rgb: palette.timestampText))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([bookmarkStore.storageURL])
                } label: {
                    Text("Reveal in Finder")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                }
                .buttonStyle(.chatterInteractive)
                if !bookmarkStore.bookmarks.isEmpty {
                    Button {
                        showClearBookmarksAlert = true
                    } label: {
                        Text("Clear All")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.red.opacity(0.85))
                    }
                    .buttonStyle(.chatterInteractive)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(rgb: palette.surfaceBackground))
        }
    }

    private func dayChip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(isActive ? Color(rgb: palette.accent) : Color(rgb: palette.elevatedSurface)))
                .foregroundStyle(isActive ? Color.white : Color(rgb: palette.secondaryText))
        }
        .buttonStyle(.chatterInteractive)
    }

    private func historyRow(_ msg: ChatMessage, isAlt: Bool) -> some View {
        let adjustedColor = msg.userColor.adjustedForReadability(on: palette.chatBackground)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Self.rowDateFormatter.string(from: msg.timestamp))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(Color(rgb: palette.timestampText))

            if selectedChannel == nil {
                Text("\(msg.channel)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.accent))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color(rgb: palette.accent).opacity(0.14), in: Capsule())
            }

            if !msg.isSystemOnly {
                Text("\(msg.displayName):")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color(rgb: adjustedColor))
            }

            Text(msg.rawText)
                .font(.system(size: 12.5))
                .foregroundStyle(Color(rgb: msg.flags.contains(.deleted) ? palette.deletedText : palette.primaryText))
                .strikethrough(msg.flags.contains(.deleted))
                .textSelection(.enabled)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4.5)
        .background(isAlt ? Color(rgb: palette.alternatingRow) : .clear)
    }

    private static let rowDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm:ss"
        return f
    }()

    // MARK: - Data & File Actions

    private func reloadSummariesAndMessages() async {
        summaries = await engine.historyStore.listChannelSummaries()
        if let sel = selectedChannel, !summaries.contains(where: { $0.channel == sel }) {
            // Keep selectedChannel if it's currently open in workspace, else fallback
            if engine.channels[sel] == nil {
                selectedChannel = nil
            }
        }
        await loadMessages()
    }

    private func loadMessages() async {
        isLoading = true
        let q = MessageFilterQuery(searchQuery)
        let loaded = await engine.historyStore.queryHistory(
            channel: selectedChannel,
            day: selectedDay,
            filterQuery: q,
            limit: 1200
        )
        messages = loaded
        isLoading = false
    }

    private func runImportAndMerge() {
        let panel = NSOpenPanel()
        panel.title = "Import & Merge Chat History"
        panel.message = "Select a ChatFrame archive (.jsonl), Chatterino log (.log/.txt), or raw IRC log to merge chronologically."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var allowed: [UTType] = [.plainText, .json]
        for ext in ["log", "jsonl", "ndjson"] {
            if let ut = UTType(filenameExtension: ext), !allowed.contains(ut) {
                allowed.append(ut)
            }
        }
        panel.allowedContentTypes = allowed

        let handleURLs: ([URL]) -> Void = { urls in
            guard !urls.isEmpty else { return }
            let target = selectedChannel ?? engine.activeTab?.root.allLeaves.first?.channel ?? "imported"

            Task {
                var totalAdded = 0
                var totalDupes = 0
                var failedFiles: [String] = []
                for url in urls {
                    do {
                        let stats = try await engine.importAndMergeHistory(from: url, into: target)
                        totalAdded += stats.newlyAddedCount
                        totalDupes += stats.duplicatesSkipped
                    } catch {
                        failedFiles.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
                selectedChannel = target
                viewingBookmarks = false
                if failedFiles.isEmpty {
                    statusBanner = "Imported & merged into \(target): +\(totalAdded) new messages (\(totalDupes) duplicates skipped)"
                } else {
                    statusBanner = "Imported +\(totalAdded) into \(target) · Failed: \(failedFiles.joined(separator: "; "))"
                }
                await reloadSummariesAndMessages()
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK { handleURLs(panel.urls) }
            }
        } else {
            panel.begin { response in
                if response == .OK { handleURLs(panel.urls) }
            }
        }
    }

    private func runExport(format: HistoryExportFormat) {
        let panel = NSSavePanel()
        let baseName = selectedChannel ?? "all-channels-merged"
        panel.title = "Export Chat History"
        panel.nameFieldStringValue = "\(baseName)-history.\(format.fileExtension)"
        panel.canCreateDirectories = true

        let handleDest: (URL?) -> Void = { dest in
            guard let dest else { return }
            Task {
                do {
                    if let ch = selectedChannel {
                        let count = try await engine.exportHistory(for: ch, to: dest, format: format)
                        statusBanner = "Exported \(count) merged messages to \(dest.lastPathComponent)"
                    } else {
                        let all = await engine.historyStore.queryHistory(channel: nil, limit: 50_000)
                        try await engine.historyStore.exportMessages(all, to: dest, format: format)
                        statusBanner = "Exported \(all.count) merged messages to \(dest.lastPathComponent)"
                    }
                } catch {
                    statusBanner = "Export failed: \(error.localizedDescription)"
                }
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK { handleDest(panel.url) }
            }
        } else {
            panel.begin { response in
                if response == .OK { handleDest(panel.url) }
            }
        }
    }
}
