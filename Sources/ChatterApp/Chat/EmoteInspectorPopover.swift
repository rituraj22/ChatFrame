import SwiftUI
import AppKit
import ChatterCore

/// Native AppKit NSPopover presenter for inspecting any clicked emote (or zero-width emote stack).
/// Anchors to the exact clicked emote rect in stable container coordinates so it opens on Click #1
/// and never detaches when chat scrolls.
@MainActor
public final class EmoteInspectorPresenter: NSObject, NSPopoverDelegate {
    public static let shared = EmoteInspectorPresenter()

    private var activePopover: NSPopover?

    private override init() {
        super.init()
    }

    public func dismiss() {
        activePopover?.performClose(nil)
        activePopover?.contentViewController = nil
        activePopover = nil
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closed = notification.object as? NSPopover, closed === activePopover {
            closed.contentViewController = nil
            activePopover = nil
        }
    }

    public func present(
        emoteStack: EmoteStackBox,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        animateEmotes: Bool,
        canInsert: Bool,
        anchorView: NSView,
        anchorRect: NSRect,
        onInsert: @escaping (String) -> Void,
        onShowToast: @escaping (String) -> Void
    ) {
        dismiss()
        UserCardPopoverPresenter.shared.dismiss()
        InstantTooltipHUD.shared.hide()
        guard let window = anchorView.window, let contentView = window.contentView else { return }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)

        let view = EmoteInspectorPopover(
            baseEmote: emoteStack.base,
            overlayEmotes: emoteStack.overlays,
            palette: palette,
            emoteManager: emoteManager,
            animateEmotes: animateEmotes,
            canInsert: canInsert,
            onInsert: { [weak popover] code in
                onInsert(code)
                popover?.performClose(nil)
            },
            onShowToast: onShowToast,
            onDismiss: { [weak popover] in
                popover?.performClose(nil)
            }
        )
        .preferredColorScheme(palette.isDark ? .dark : .light)

        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hosting
        self.activePopover = popover

        let expectedSize = UserCardPopoverPresenter.measuredSize(for: hosting, fallback: NSSize(width: 320, height: 340))
        popover.contentSize = expectedSize

        let safeAnchor = anchorRect.isEmpty
            ? NSRect(x: anchorView.bounds.midX, y: anchorView.bounds.midY, width: 2, height: 2)
            : anchorRect
        let rawInContent = contentView.convert(safeAnchor, from: anchorView)
        let clampedInContent = UserCardPopoverPresenter.clampedRect(rawInContent, inside: contentView.bounds)
        let preferredEdge = UserCardPopoverPresenter.bestEdge(
            forRectInContent: clampedInContent,
            in: contentView,
            window: window,
            popoverSize: expectedSize,
            preferHorizontal: false
        )

        popover.show(relativeTo: clampedInContent, of: contentView, preferredEdge: preferredEdge)
        UserCardPopoverPresenter.clampPopoverWindow(popover, relativeTo: window)
        DispatchQueue.main.async { [weak popover, weak window] in
            guard let popover, let window else { return }
            UserCardPopoverPresenter.clampPopoverWindow(popover, relativeTo: window)
        }
    }
}

/// Crisp, high-resolution animated Emote Inspector card.
/// Shows 4x/3x Retina animated preview (with dark/light backdrop toggle for dark or white emotes),
/// zero-width combo layer picker, provider/scope/dimensions metadata, and 1-click Insert / Copy Image / Copy Name / Open.
public struct EmoteInspectorPopover: View {
    public let baseEmote: Emote
    public let overlayEmotes: [Emote]
    public let palette: ThemePalette
    public let emoteManager: EmoteManager
    public let animateEmotes: Bool
    public let canInsert: Bool
    public let onInsert: (String) -> Void
    public let onShowToast: (String) -> Void
    public let onDismiss: () -> Void

    @State private var selectedEmote: Emote
    @State private var showCombinedStack: Bool
    @State private var invertStageBackdrop: Bool = false
    @State private var mediaByKey: [String: DecodedEmoteMedia] = [:]
    @State private var feedbackText: String? = nil

    public init(
        baseEmote: Emote,
        overlayEmotes: [Emote],
        palette: ThemePalette,
        emoteManager: EmoteManager,
        animateEmotes: Bool,
        canInsert: Bool,
        onInsert: @escaping (String) -> Void,
        onShowToast: @escaping (String) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.baseEmote = baseEmote
        self.overlayEmotes = overlayEmotes
        self.palette = palette
        self.emoteManager = emoteManager
        self.animateEmotes = animateEmotes
        self.canInsert = canInsert
        self.onInsert = onInsert
        self.onShowToast = onShowToast
        self.onDismiss = onDismiss
        _selectedEmote = State(initialValue: baseEmote)
        _showCombinedStack = State(initialValue: !overlayEmotes.isEmpty)
    }

    private var allEmotes: [Emote] {
        [baseEmote] + overlayEmotes
    }

    private var stageEmotes: [Emote] {
        showCombinedStack && !overlayEmotes.isEmpty ? allEmotes : [selectedEmote]
    }

    private var stageMedias: [DecodedEmoteMedia] {
        stageEmotes.compactMap { emote in
            mediaByKey[hiResKey(for: emote)]
                ?? mediaByKey[emote.cacheKey]
                ?? emoteManager.cachedMedia(forKey: emote.cacheKey)
        }
    }

    private var activeMedia: DecodedEmoteMedia? {
        mediaByKey[hiResKey(for: selectedEmote)]
            ?? mediaByKey[selectedEmote.cacheKey]
            ?? emoteManager.cachedMedia(forKey: selectedEmote.cacheKey)
    }

    private var providerColor: Color {
        switch selectedEmote.provider {
        case .sevenTV: return Color(rgb: RGBColor(hex: "#29B6F6"))
        case .bttv: return Color(rgb: RGBColor(hex: "#EF4444"))
        case .ffz: return Color(rgb: RGBColor(hex: "#10B981"))
        case .twitch: return Color(rgb: RGBColor(hex: "#9147FF"))
        }
    }

    private var insertPhrase: String {
        if showCombinedStack && !overlayEmotes.isEmpty {
            return allEmotes.map(\.code).joined(separator: " ")
        }
        return selectedEmote.code
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. High-Res Animated Emote Stage
            let stageIsLight = invertStageBackdrop ? palette.isDark : !palette.isDark
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 11)
                    .fill(
                        invertStageBackdrop
                            ? (palette.isDark ? Color(white: 0.93) : Color(white: 0.12))
                            : Color(rgb: palette.chatBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .stroke(Color(rgb: palette.border), lineWidth: 0.75)
                    )
                    .frame(height: 132)

                // Centered animated stage (composites zero-width overlays cleanly too!)
                Group {
                    if !stageMedias.isEmpty {
                        EmotePreviewStageView(
                            medias: stageMedias,
                            animate: animateEmotes
                        )
                        .frame(maxWidth: 220, maxHeight: 108)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 132)

                // Subtle Dark/Light backdrop toggle (works in both Dark and Light themes!)
                Button {
                    invertStageBackdrop.toggle()
                } label: {
                    Image(systemName: stageIsLight ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(stageIsLight ? Color.black.opacity(0.6) : Color.white.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(
                            (stageIsLight ? Color.black.opacity(0.08) : Color.white.opacity(0.12)),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .buttonStyle(.chatterInteractive)
                .padding(8)
                .help(stageIsLight ? "Switch to dark preview backdrop" : "Switch to light preview backdrop")
            }

            // 2. Title & Metadata Pills
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Text(showCombinedStack && !overlayEmotes.isEmpty ? allEmotes.map(\.code).joined(separator: " + ") : selectedEmote.code)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.primaryText))
                        .lineLimit(1)
                        .textSelection(.enabled)

                    Spacer(minLength: 4)

                    Text(selectedEmote.provider.rawValue)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(providerColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(providerColor.opacity(0.16), in: Capsule())
                }

                HStack(spacing: 5) {
                    metaPill(selectedEmote.isGlobal ? "Global" : "Channel")
                    if activeMedia?.isAnimated == true || selectedEmote.isAnimated {
                        metaPill("Animated")
                    }
                    if selectedEmote.isZeroWidth {
                        metaPill("Zero-Width")
                    }
                    if let media = activeMedia, let cg = media.firstFrame {
                        let dims = "\(cg.width)×\(cg.height)"
                        if media.isAnimated {
                            metaPill("\(dims) · \(media.frames.count)f")
                        } else {
                            metaPill(dims)
                        }
                    }
                }
            }

            // 3. Optional Zero-Width Combo Layer Switcher
            if !overlayEmotes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("EMOTE COMBO LAYERS")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color(rgb: palette.timestampText))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            layerChip("Combined", isSelected: showCombinedStack) {
                                showCombinedStack = true
                                selectedEmote = baseEmote
                            }
                            ForEach(Array(allEmotes.enumerated()), id: \.offset) { _, emote in
                                layerChip(emote.code, isSelected: !showCombinedStack && selectedEmote.cacheKey == emote.cacheKey) {
                                    showCombinedStack = false
                                    selectedEmote = emote
                                }
                            }
                        }
                    }
                }
            }

            // 4. Clean Action Bar
            HStack(spacing: 6) {
                if canInsert {
                    Button {
                        onInsert(insertPhrase)
                        onShowToast("Inserted \(insertPhrase)")
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus.bubble.fill")
                                .font(.system(size: 10.5))
                            Text("Insert")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(Color(rgb: palette.accent), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.chatterInteractive)
                    .help("Insert into chat input")
                }

                secondaryActionButton("Copy Name", icon: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(insertPhrase, forType: .string)
                    flashFeedback("Copied \"\(insertPhrase)\"")
                }

                secondaryActionButton("Copy Image", icon: "photo") {
                    copyImageToPasteboard()
                }

                Button {
                    let target = selectedEmote.webPageURL
                    if SafeURL.isHTTPOrHTTPS(target) {
                        NSWorkspace.shared.open(target)
                    }
                    onDismiss()
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(rgb: palette.secondaryText))
                        .frame(width: 28, height: 28)
                        .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border), lineWidth: 0.5))
                }
                .buttonStyle(.chatterInteractive)
                .help("Open on \(selectedEmote.provider.rawValue)")
            }

            if let feedbackText {
                Text(feedbackText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color(rgb: palette.accent))
            }
        }
        .padding(14)
        .frame(width: 348)
        .background(Color(rgb: palette.surfaceBackground))
        .onAppear {
            loadHighResEmotes()
        }
    }

    private func hiResKey(for emote: Emote) -> String {
        "\(emote.cacheKey):hires"
    }

    private func loadHighResEmotes() {
        for emote in allEmotes {
            // 1. Prioritize the smaller chat-size (2x) asset first via express lane so BOTH the popover
            // and the chat feed display the clicked emote immediately (even if 3x is much larger).
            if let cachedBase = emoteManager.cachedMedia(forKey: emote.cacheKey) {
                mediaByKey[emote.cacheKey] = cachedBase
            } else {
                emoteManager.loadMedia(
                    key: emote.cacheKey,
                    url: emote.imageURL,
                    maxPixelSize: 80,
                    priority: .userInitiated,
                    forceRetry: true
                ) { media in
                    guard let media else { return }
                    DispatchQueue.main.async {
                        self.mediaByKey[emote.cacheKey] = media
                    }
                }
            }

            // 2. Also load high-res (3x/4x) preview at user-initiated priority and upgrade seamlessly.
            let key = hiResKey(for: emote)
            if let existing = emoteManager.cachedMedia(forKey: key) {
                mediaByKey[key] = existing
            } else {
                let url = emote.highResURL ?? emote.imageURL
                emoteManager.loadMedia(
                    key: key,
                    url: url,
                    maxPixelSize: 256,
                    priority: .userInitiated,
                    forceRetry: true
                ) { media in
                    guard let media else { return }
                    DispatchQueue.main.async {
                        self.mediaByKey[key] = media
                    }
                }
            }
        }
    }

    private func copyImageToPasteboard() {
        let frames = stageMedias.compactMap(\.firstFrame)
        guard let baseCG = frames.first else {
            flashFeedback("Emote still loading…")
            return
        }
        let nsImg: NSImage
        if frames.count > 1 {
            let canvasSize = NSSize(width: baseCG.width, height: baseCG.height)
            nsImg = NSImage(size: canvasSize, flipped: false) { rect in
                for cg in frames {
                    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                    img.draw(in: rect)
                }
                return true
            }
        } else {
            nsImg = NSImage(cgImage: baseCG, size: NSSize(width: baseCG.width, height: baseCG.height))
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImg])
        flashFeedback("Copied image to clipboard")
    }

    private func flashFeedback(_ text: String) {
        feedbackText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if feedbackText == text {
                feedbackText = nil
            }
        }
    }

    private func metaPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Color(rgb: palette.secondaryText))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(Color(rgb: palette.elevatedSurface), in: Capsule())
    }

    private func layerChip(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color(rgb: palette.accent) : Color(rgb: palette.secondaryText))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color(rgb: palette.accent).opacity(0.18) : Color(rgb: palette.elevatedSurface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? Color(rgb: palette.accent).opacity(0.75) : Color(rgb: palette.border), lineWidth: 0.6)
                )
        }
        .buttonStyle(.chatterInteractive)
    }

    private func secondaryActionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(rgb: palette.primaryText))
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(Color(rgb: palette.elevatedSurface), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(rgb: palette.border), lineWidth: 0.5))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.chatterInteractive)
    }
}

/// Smooth CALayer-backed animated preview stage synchronized with EmoteAnimationClock.
private struct EmotePreviewStageView: NSViewRepresentable {
    let medias: [DecodedEmoteMedia]
    let animate: Bool

    func makeNSView(context: Context) -> StageNSView {
        let v = StageNSView()
        v.update(medias: medias, animate: animate)
        return v
    }

    func updateNSView(_ nsView: StageNSView, context: Context) {
        nsView.update(medias: medias, animate: animate)
    }

    static func dismantleNSView(_ nsView: StageNSView, coordinator: ()) {
        nsView.clearLayers()
    }

    final class StageNSView: NSView {
        private var emoteLayers: [AnimatedEmoteLayer] = []
        private var lastSignature: String = ""

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) not supported")
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                clearLayers()
            }
        }

        deinit {
            let toUnregister = emoteLayers
            Task { @MainActor in
                for l in toUnregister {
                    EmoteAnimationClock.shared.unregister(l)
                }
            }
        }

        func clearLayers() {
            for l in emoteLayers {
                EmoteAnimationClock.shared.unregister(l)
                l.removeFromSuperlayer()
            }
            emoteLayers.removeAll(keepingCapacity: true)
            lastSignature = ""
        }

        func update(medias: [DecodedEmoteMedia], animate: Bool) {
            let sig = medias.map { "\(ObjectIdentifier($0).hashValue)" }.joined(separator: "|") + ":\(animate)"
            guard sig != lastSignature else { return }
            clearLayers()
            lastSignature = sig

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for media in medias {
                let l = AnimatedEmoteLayer()
                l.hostView = self
                l.media = media
                l.frame = bounds
                l.contentsGravity = .resizeAspect
                self.layer?.addSublayer(l)
                emoteLayers.append(l)
                if animate && media.isAnimated {
                    EmoteAnimationClock.shared.register(l)
                }
            }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for l in emoteLayers {
                l.frame = bounds
            }
            CATransaction.commit()
        }
    }
}
