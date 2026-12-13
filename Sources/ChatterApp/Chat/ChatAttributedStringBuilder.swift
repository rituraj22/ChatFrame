import AppKit
import ChatterCore

public extension NSAttributedString.Key {
    static let chatterUsername = NSAttributedString.Key("com.chatter.username")
    static let chatterLinkURL = NSAttributedString.Key("com.chatter.linkURL")
    static let chatterEmoteStack = NSAttributedString.Key("com.chatter.emoteStack")
    static let chatterEmoteInfo = NSAttributedString.Key("com.chatter.emoteInfo")
    static let chatterEmoteTooltip = NSAttributedString.Key("com.chatter.emoteTooltip")
    static let chatterBadgeTooltip = NSAttributedString.Key("com.chatter.badgeTooltip")
}

/// Wrapper for storing emote + zero-width overlays inside NSAttributedString attributes.
public final class EmoteStackBox: NSObject {
    public let base: Emote
    public let overlays: [Emote]

    public init(base: Emote, overlays: [Emote]) {
        self.base = base
        self.overlays = overlays
    }

    public var tooltipText: String {
        if overlays.isEmpty {
            return "\(base.code) · \(base.provider.rawValue)"
        }
        let names = ([base.code] + overlays.map(\.code)).joined(separator: " + ")
        return "\(names) · \(base.provider.rawValue)"
    }
}

/// Builds crisp, Retina-sharp NSAttributedStrings for chat messages with inline badges,
/// WCAG contrast-adjusted usernames, links, replies, banners, and emote placeholders.
@MainActor
public final class ChatAttributedStringBuilder {
    private static let timeFormatter24: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let timeFormatter24Sec: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let timeFormatter12: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f
    }()

    private static let timeFormatter12Sec: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm:ss a"
        return f
    }()

    /// Cache of vector-rendered fallback badge images (keyed by "setID:size") so badges look sharp even offline.
    private static var fallbackBadgeCache: [String: NSImage] = [:]
    private static var transparentPlaceholderCache: [String: NSImage] = [:]
    /// Bounded cache of static emote & badge NSImage wrappers so we don't allocate NSImage per message.
    private static let staticImageCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 600
        return c
    }()

    /// Unique cache key for a resolved Twitch badge graphic (uses imageURL so channel-specific
    /// subscriber/bits badges with identical setID/version NEVER collide across split panes!).
    public static func badgeMediaKey(for badge: ChatBadge) -> String {
        "badge:\(badge.imageURL.absoluteString)"
    }

    /// Cached font/color/paragraph bundle per style configuration to avoid per-message allocations.
    private struct ResolvedStyle {
        let key: Int
        let bodyFont: NSFont
        let italicBodyFont: NSFont
        let boldFont: NSFont
        let metaFont: NSFont
        let timeFont: NSFont
        let bannerFont: NSFont
        let dividerFont: NSFont
        let systemFont: NSFont
        let firstFont: NSFont
        let codePillFont: NSFont
        let paragraph: NSParagraphStyle
        let centerParagraph: NSParagraphStyle
        let primaryColor: NSColor
        let primaryDimmedColor: NSColor
        let secondaryColor: NSColor
        let timestampColor: NSColor
        let deletedColor: NSColor
        let accentColor: NSColor
        let linkColor: NSColor
        let elevatedSurfaceColor: NSColor
        let firstGreenColor: NSColor
        let cheerGoldColor: NSColor
        let searchHighlightColor: NSColor
    }

    private static var cachedStyle: ResolvedStyle?

    private static func resolveStyle(settings: AppSettings, palette: ThemePalette) -> ResolvedStyle {
        var h = Hasher()
        h.combine(settings.fontStyle)
        h.combine(settings.fontSize)
        h.combine(settings.density)
        h.combine(palette.id)
        let key = h.finalize()
        if let existing = cachedStyle, existing.key == key {
            return existing
        }

        let fontSize = CGFloat(settings.fontSize)
        let bodyFont = makeFont(style: settings.fontStyle, size: fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = settings.density.lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        let centerParagraph = NSMutableParagraphStyle()
        centerParagraph.alignment = .center
        centerParagraph.lineSpacing = 1

        let style = ResolvedStyle(
            key: key,
            bodyFont: bodyFont,
            italicBodyFont: italicize(bodyFont),
            boldFont: makeFont(style: settings.fontStyle, size: fontSize, weight: .bold),
            metaFont: makeFont(style: .system, size: max(10.5, fontSize - 2.0), weight: .medium),
            timeFont: NSFont.monospacedDigitSystemFont(ofSize: max(10.5, fontSize - 2.5), weight: .medium),
            bannerFont: makeFont(style: .system, size: max(11.0, fontSize - 1.0), weight: .semibold),
            dividerFont: makeFont(style: .system, size: max(10.0, fontSize - 2.5), weight: .semibold),
            systemFont: makeFont(style: settings.fontStyle, size: max(11.5, fontSize - 0.8), weight: .regular),
            firstFont: makeFont(style: .system, size: max(9.0, fontSize - 4.0), weight: .bold),
            codePillFont: makeFont(style: settings.fontStyle, size: fontSize * 0.92, weight: .medium),
            paragraph: paragraph,
            centerParagraph: centerParagraph,
            primaryColor: palette.primaryText.nsColor,
            primaryDimmedColor: palette.primaryText.nsColor.withAlphaComponent(0.86),
            secondaryColor: palette.secondaryText.nsColor,
            timestampColor: palette.timestampText.nsColor,
            deletedColor: palette.deletedText.nsColor,
            accentColor: palette.accent.nsColor,
            linkColor: palette.link.nsColor,
            elevatedSurfaceColor: palette.elevatedSurface.nsColor,
            firstGreenColor: RGBColor(hex: "#10B981").nsColor,
            cheerGoldColor: RGBColor(hex: "#F59E0B").nsColor,
            searchHighlightColor: RGBColor(hex: "#F59E0B", alpha: 0.42).nsColor
        )
        cachedStyle = style
        return style
    }

    public static func clearStaticImageCache() {
        staticImageCache.removeAllObjects()
        transparentPlaceholderCache.removeAll(keepingCapacity: false)
    }

    private static func cachedStaticImage(key: String, cgImage: CGImage, size: NSSize) -> NSImage {
        let fullKey = "\(key):\(Int(size.width))x\(Int(size.height))" as NSString
        if let cached = staticImageCache.object(forKey: fullKey) {
            return cached
        }
        let img = NSImage(cgImage: cgImage, size: size)
        staticImageCache.setObject(img, forKey: fullKey)
        return img
    }

    private static func makeFont(style: ChatFontStyle, size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        switch style {
        case .system:
            return NSFont.systemFont(ofSize: size, weight: weight)
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if let desc = base.fontDescriptor.withDesign(.rounded),
               let font = NSFont(descriptor: desc, size: size) {
                return font
            }
            return base
        case .monospace:
            return NSFont.monospacedSystemFont(ofSize: size * 0.94, weight: weight)
        }
    }

    public static func build(
        message: ChatMessage,
        settings: AppSettings,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        searchHighlight: String = "",
        triggerMediaLoads: Bool = true,
        mediaLoadPriority: EmoteMediaPriority = .visible
    ) -> NSAttributedString {
        let fontSize = CGFloat(settings.fontSize)
        let st = resolveStyle(settings: settings, palette: palette)
        let bodyFont = st.bodyFont
        let boldFont = st.boldFont
        let metaFont = st.metaFont
        let timeFont = st.timeFont
        let paragraph = st.paragraph

        let result = NSMutableAttributedString()

        // 0. Special sleek centered history boundary divider row
        if ChatHistoryMerger.isHistoryDivider(message) {
            return NSAttributedString(
                string: message.rawText,
                attributes: [
                    .font: st.dividerFont,
                    .foregroundColor: st.accentColor.withAlphaComponent(0.75),
                    .paragraphStyle: st.centerParagraph
                ]
            )
        }

        // 1. Optional System Banner (Sub / Resub / Announcement / Raid)
        if let banner = message.systemBanner, !banner.isEmpty {
            let bannerColor: NSColor
            if message.flags.contains(.subscription) {
                bannerColor = st.accentColor
            } else if message.flags.contains(.announcement) {
                bannerColor = st.linkColor
            } else {
                bannerColor = st.secondaryColor
            }

            let iconPrefix: String
            if message.flags.contains(.subscription) {
                iconPrefix = "★ "
            } else if message.flags.contains(.announcement) {
                iconPrefix = "📣 "
            } else if message.flags.contains(.raid) {
                iconPrefix = "⚡ "
            } else {
                iconPrefix = ""
            }

            if message.segments.isEmpty && settings.showTimestamps {
                let tsStr = formatTimestamp(message.timestamp, use24h: settings.use24HourClock, showSec: settings.showSecondsInTimestamps)
                result.append(NSAttributedString(
                    string: tsStr + " ",
                    attributes: [
                        .font: timeFont,
                        .foregroundColor: st.timestampColor,
                        .paragraphStyle: paragraph
                    ]
                ))
            }

            let bannerStr = NSAttributedString(
                string: iconPrefix + banner + (message.segments.isEmpty ? "" : "\n"),
                attributes: [
                    .font: st.bannerFont,
                    .foregroundColor: bannerColor,
                    .paragraphStyle: paragraph
                ]
            )
            result.append(bannerStr)
            if message.segments.isEmpty {
                return result
            }
        }

        // 2. Optional Reply Context Line
        if let reply = message.reply {
            let truncatedBody = reply.parentMessageBody.count > 72
                ? String(reply.parentMessageBody.prefix(72)) + "…"
                : reply.parentMessageBody
            let replyLine = NSAttributedString(
                string: "↩ Replying to @\(reply.parentDisplayName): \(truncatedBody)\n",
                attributes: [
                    .font: metaFont,
                    .foregroundColor: st.secondaryColor,
                    .paragraphStyle: paragraph
                ]
            )
            result.append(replyLine)
        }

        // 3. Timestamp
        if settings.showTimestamps {
            let tsStr = formatTimestamp(message.timestamp, use24h: settings.use24HourClock, showSec: settings.showSecondsInTimestamps)
            result.append(NSAttributedString(
                string: tsStr + " ",
                attributes: [
                    .font: timeFont,
                    .foregroundColor: st.timestampColor,
                    .paragraphStyle: paragraph
                ]
            ))
        }

        // System-only message (no author)
        if message.isSystemOnly {
            result.append(NSAttributedString(
                string: message.rawText,
                attributes: [
                    .font: st.systemFont,
                    .foregroundColor: st.secondaryColor,
                    .paragraphStyle: paragraph
                ]
            ))
            return result
        }

        // First-Time Chatter subtle tag
        if message.flags.contains(.firstMessage) {
            result.append(NSAttributedString(
                string: "FIRST ",
                attributes: [
                    .font: st.firstFont,
                    .foregroundColor: st.firstGreenColor,
                    .paragraphStyle: paragraph
                ]
            ))
        }

        // 4. Badges (with 0ms hover tooltip titles!)
        if settings.showBadges && !message.badges.isEmpty {
            let badgeSize = round(fontSize * 1.15)
            let yOffset = round((bodyFont.capHeight - badgeSize) * 0.5) - 0.5
            for ref in message.badges {
                if let badgeImg = resolveBadgeImage(
                    ref: ref,
                    channel: message.channel,
                    size: badgeSize,
                    emoteManager: emoteManager,
                    triggerMediaLoads: triggerMediaLoads,
                    priority: mediaLoadPriority
                ) {
                    let attachment = NSTextAttachment()
                    attachment.image = badgeImg
                    attachment.bounds = CGRect(x: 0, y: yOffset, width: badgeSize, height: badgeSize)
                    let badgeTitle = resolveBadgeTitle(ref: ref, channel: message.channel, emoteManager: emoteManager)
                    let attStr = NSMutableAttributedString(attachment: attachment)
                    attStr.addAttributes([
                        .chatterBadgeTooltip: badgeTitle,
                        .paragraphStyle: paragraph
                    ], range: NSRange(location: 0, length: attStr.length))
                    result.append(attStr)
                    result.append(NSAttributedString(string: " ", attributes: [.font: bodyFont, .paragraphStyle: paragraph]))
                }
            }
        }

        // 5. Username (perceptual OKLCH contrast adjusted against worst-case row background)
        let contrastBg = settings.alternatingRowBackgrounds ? palette.alternatingRow : palette.chatBackground
        let resolvedUserRGB = settings.adjustUsernameContrast
            ? message.userColor.adjustedForReadability(on: contrastBg)
            : message.userColor
        let isDeleted = message.flags.contains(.deleted)
        let userNSColor = isDeleted ? st.deletedColor : resolvedUserRGB.nsColor

        let isAction = message.flags.contains(.action)
        let bodyKern: CGFloat = settings.fontStyle == .monospace ? 0.0 : 0.12
        let usernameAttrs: [NSAttributedString.Key: Any] = [
            .font: boldFont,
            .foregroundColor: userNSColor,
            .chatterUsername: message.username,
            .kern: bodyKern,
            .paragraphStyle: paragraph
        ]
        result.append(NSAttributedString(string: message.displayName, attributes: usernameAttrs))

        let separator = isAction ? " " : ": "
        result.append(NSAttributedString(
            string: separator,
            attributes: [
                .font: bodyFont,
                .foregroundColor: isDeleted ? st.deletedColor : st.secondaryColor,
                .kern: bodyKern,
                .paragraphStyle: paragraph
            ]
        ))

        // 6. Message Body Segments
        let isHistoricalDimmed = message.flags.contains(.historical) && settings.dimHistoricalMessages
        let baseBodyColor: NSColor
        if isDeleted {
            baseBodyColor = st.deletedColor
        } else if isAction {
            baseBodyColor = isHistoricalDimmed ? resolvedUserRGB.nsColor.withAlphaComponent(0.82) : resolvedUserRGB.nsColor
        } else {
            baseBodyColor = isHistoricalDimmed ? st.primaryDimmedColor : st.primaryColor
        }

        var bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: isAction ? st.italicBodyFont : bodyFont,
            .foregroundColor: baseBodyColor,
            .kern: bodyKern,
            .paragraphStyle: paragraph
        ]
        if isDeleted && settings.showDeletedMessagesStrikethrough {
            bodyAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }

        let emoteHeight = round(fontSize * 1.75)
        let emoteYOffset = round((bodyFont.ascender + bodyFont.descender - emoteHeight) * 0.5)
        let bodyStartLocation = result.length

        appendSegments(
            message.segments,
            to: result,
            bodyAttrs: bodyAttrs,
            boldFont: boldFont,
            codePillFont: st.codePillFont,
            paragraph: paragraph,
            isDeleted: isDeleted,
            emoteHeight: emoteHeight,
            emoteYOffset: emoteYOffset,
            animateEmotes: settings.animateEmotes,
            accentColor: st.accentColor,
            linkColor: st.linkColor,
            deletedColor: st.deletedColor,
            secondaryColor: st.secondaryColor,
            elevatedSurfaceColor: st.elevatedSurfaceColor,
            cheerGoldColor: st.cheerGoldColor,
            emoteManager: emoteManager,
            triggerMediaLoads: triggerMediaLoads,
            mediaLoadPriority: mediaLoadPriority
        )
        let bodyEndLocation = result.length

        // Optional deletion reason badge
        if isDeleted, let reason = message.deletionReason {
            result.append(NSAttributedString(
                string: "  [\(reason)]",
                attributes: [
                    .font: metaFont,
                    .foregroundColor: st.deletedColor,
                    .paragraphStyle: paragraph
                ]
            ))
        }

        // Highlight in-chat search query matches strictly inside the message body (never splitting timestamps or username click ranges)
        if !searchHighlight.isEmpty && bodyEndLocation > bodyStartLocation {
            let fullString = result.string as NSString
            var searchRange = NSRange(location: bodyStartLocation, length: bodyEndLocation - bodyStartLocation)
            while searchRange.length > 0 {
                let found = fullString.range(of: searchHighlight, options: .caseInsensitive, range: searchRange)
                if found.location == NSNotFound { break }
                result.addAttribute(.backgroundColor, value: st.searchHighlightColor, range: found)
                let nextLoc = found.location + found.length
                searchRange = NSRange(location: nextLoc, length: max(0, bodyEndLocation - nextLoc))
            }
        }

        return result
    }

    /// Builds a compact, rich attributed body string (with inline Twitch/7TV/BTTV/FFZ emotes,
    /// animated overlays, mentions, and links) for User Card history rows & compact previews.
    public static func buildMessageBody(
        message: ChatMessage,
        fontSize: CGFloat = 14.0,
        fontStyle: ChatFontStyle = .system,
        palette: ThemePalette,
        emoteManager: EmoteManager,
        animateEmotes: Bool = true,
        timestampText: String? = nil,
        channelTag: String? = nil,
        channelTagColor: RGBColor? = nil,
        searchHighlight: String = ""
    ) -> NSAttributedString {
        let bodyFont = makeFont(style: fontStyle, size: fontSize, weight: .regular)
        let italicBodyFont = italicize(bodyFont)
        let boldFont = makeFont(style: fontStyle, size: fontSize, weight: .semibold)
        let metaFont = NSFont.systemFont(ofSize: max(11.0, fontSize - 2.0), weight: .medium)
        let timeFont = NSFont.monospacedDigitSystemFont(ofSize: max(11.0, fontSize - 2.5), weight: .medium)
        let codePillFont = makeFont(style: fontStyle, size: fontSize * 0.92, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5
        paragraph.lineBreakMode = .byWordWrapping

        let isDeleted = message.flags.contains(.deleted)
        let isAction = message.flags.contains(.action)
        let isHistorical = message.flags.contains(.historical)
        let textColor: NSColor
        if isDeleted {
            textColor = palette.deletedText.nsColor
        } else if isAction {
            textColor = message.userColor.adjustedForReadability(on: palette.chatBackground).nsColor
        } else if isHistorical {
            textColor = palette.primaryText.nsColor.withAlphaComponent(0.84)
        } else {
            textColor = palette.primaryText.nsColor
        }

        let bodyKern: CGFloat = fontStyle == .monospace ? 0.0 : 0.1
        var bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: isAction ? italicBodyFont : bodyFont,
            .foregroundColor: textColor,
            .kern: bodyKern,
            .paragraphStyle: paragraph
        ]
        if isDeleted {
            bodyAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }

        // Re-tokenize text segments against live channel emotes so disk-loaded or pre-emote messages still render emotes!
        let snapshot = emoteManager.snapshot(for: message.channel)
        let resolvedSegments: [MessageSegment]
        if message.segments.isEmpty {
            resolvedSegments = MessageParser.tokenize(text: message.rawText, emotes: snapshot)
        } else if !snapshot.channelEmotes.isEmpty || !snapshot.globalEmotes.isEmpty {
            var expanded: [MessageSegment] = []
            expanded.reserveCapacity(message.segments.count + 2)
            for seg in message.segments {
                if case .text(let str) = seg {
                    for subSeg in MessageParser.tokenize(text: str, emotes: snapshot) {
                        if case .emote(let overlayEmote, let nested) = subSeg,
                           overlayEmote.isZeroWidth, nested.isEmpty {
                            if let lastIdx = expanded.indices.last,
                               case .text(let ws) = expanded[lastIdx],
                               ws.trimmingCharacters(in: .whitespaces).isEmpty,
                               lastIdx > 0,
                               case .emote(let base, var overlays) = expanded[lastIdx - 1] {
                                expanded.removeLast()
                                overlays.append(overlayEmote)
                                expanded[lastIdx - 1] = .emote(base, overlays: overlays)
                                continue
                            } else if let lastIdx = expanded.indices.last,
                                      case .emote(let base, var overlays) = expanded[lastIdx] {
                                overlays.append(overlayEmote)
                                expanded[lastIdx] = .emote(base, overlays: overlays)
                                continue
                            }
                        }
                        expanded.append(subSeg)
                    }
                } else {
                    expanded.append(seg)
                }
            }
            resolvedSegments = expanded
        } else {
            resolvedSegments = message.segments
        }

        let emoteHeight = round(fontSize * 1.65)
        let emoteYOffset = round((bodyFont.ascender + bodyFont.descender - emoteHeight) * 0.5)
        let result = NSMutableAttributedString()

        // Optional compact reply context header matching main chat
        if let reply = message.reply {
            let replyPrefix = "↳ @\(reply.parentDisplayName): \(reply.parentMessageBody.prefix(56))\n"
            result.append(NSAttributedString(string: replyPrefix, attributes: [
                .font: metaFont,
                .foregroundColor: palette.secondaryText.nsColor,
                .paragraphStyle: paragraph
            ]))
        }

        // Inline baseline-aligned timestamp matching main chat
        if let timestampText, !timestampText.isEmpty {
            result.append(NSAttributedString(string: "\(timestampText) ", attributes: [
                .font: timeFont,
                .foregroundColor: palette.timestampText.nsColor,
                .paragraphStyle: paragraph
            ]))
        }

        // Optional inline channel label in All-channels scope
        if let channelTag, !channelTag.isEmpty {
            let tagColor = (channelTagColor ?? palette.accent)
                .adjustedForReadability(on: palette.chatBackground)
                .nsColor
            result.append(NSAttributedString(string: "#\(channelTag) ", attributes: [
                .font: NSFont.systemFont(ofSize: max(10.5, fontSize - 1.5), weight: .semibold),
                .foregroundColor: tagColor,
                .paragraphStyle: paragraph
            ]))
        }

        let bodyStartLocation = result.length

        appendSegments(
            resolvedSegments,
            to: result,
            bodyAttrs: bodyAttrs,
            boldFont: boldFont,
            codePillFont: codePillFont,
            paragraph: paragraph,
            isDeleted: isDeleted,
            emoteHeight: emoteHeight,
            emoteYOffset: emoteYOffset,
            animateEmotes: animateEmotes,
            accentColor: palette.accent.nsColor,
            linkColor: palette.link.nsColor,
            deletedColor: palette.deletedText.nsColor,
            secondaryColor: palette.secondaryText.nsColor,
            elevatedSurfaceColor: palette.elevatedSurface.nsColor,
            cheerGoldColor: RGBColor(hex: "#F59E0B").nsColor,
            emoteManager: emoteManager
        )

        let trimmedSearch = searchHighlight.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty && result.length > bodyStartLocation {
            let fullString = result.string as NSString
            let highlightColor = RGBColor(hex: "#F59E0B", alpha: 0.42).nsColor
            var searchRange = NSRange(location: bodyStartLocation, length: result.length - bodyStartLocation)
            while searchRange.length > 0 {
                let found = fullString.range(of: trimmedSearch, options: [.caseInsensitive], range: searchRange)
                if found.location == NSNotFound { break }
                result.addAttribute(.backgroundColor, value: highlightColor, range: found)
                let nextLoc = NSMaxRange(found)
                searchRange = NSRange(location: nextLoc, length: result.length - nextLoc)
            }
        }

        return result
    }

    private static func appendSegments(
        _ segments: [MessageSegment],
        to result: NSMutableAttributedString,
        bodyAttrs: [NSAttributedString.Key: Any],
        boldFont: NSFont,
        codePillFont: NSFont,
        paragraph: NSParagraphStyle,
        isDeleted: Bool,
        emoteHeight: CGFloat,
        emoteYOffset: CGFloat,
        animateEmotes: Bool,
        accentColor: NSColor,
        linkColor: NSColor,
        deletedColor: NSColor,
        secondaryColor: NSColor,
        elevatedSurfaceColor: NSColor,
        cheerGoldColor: NSColor,
        emoteManager: EmoteManager,
        triggerMediaLoads: Bool = true,
        mediaLoadPriority: EmoteMediaPriority = .visible
    ) {
        for segment in segments {
            switch segment {
            case .text(let str):
                result.append(NSAttributedString(string: str, attributes: bodyAttrs))

            case .mention(let handle):
                var mentionAttrs = bodyAttrs
                mentionAttrs[.font] = boldFont
                mentionAttrs[.foregroundColor] = isDeleted ? deletedColor : accentColor
                mentionAttrs[.chatterUsername] = handle.trimmingCharacters(in: CharacterSet(charactersIn: "@")).lowercased()
                result.append(NSAttributedString(string: handle, attributes: mentionAttrs))

            case .link(let url, let display):
                var linkAttrs = bodyAttrs
                linkAttrs[.foregroundColor] = isDeleted ? deletedColor : linkColor
                linkAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                linkAttrs[.chatterLinkURL] = url
                result.append(NSAttributedString(string: display, attributes: linkAttrs))

            case .cheer(let prefix, let bits):
                var cheerAttrs = bodyAttrs
                cheerAttrs[.font] = boldFont
                cheerAttrs[.foregroundColor] = isDeleted ? deletedColor : cheerGoldColor
                result.append(NSAttributedString(string: "\(prefix)\(bits)", attributes: cheerAttrs))

            case .emote(let emote, let overlays):
                let media = emoteManager.cachedMedia(forKey: emote.cacheKey)
                if media == nil && triggerMediaLoads {
                    emoteManager.loadMedia(
                        key: emote.cacheKey,
                        url: emote.imageURL,
                        maxPixelSize: 80,
                        priority: mediaLoadPriority
                    )
                }
                if triggerMediaLoads {
                    for ov in overlays where emoteManager.cachedMedia(forKey: ov.cacheKey) == nil {
                        emoteManager.loadMedia(
                            key: ov.cacheKey,
                            url: ov.imageURL,
                            maxPixelSize: 80,
                            priority: mediaLoadPriority
                        )
                    }
                }

                let ratio = media?.aspectRatio ?? emote.aspectRatio
                let emoteWidth = max(emoteHeight * 0.6, min(emoteHeight * 3.2, round(emoteHeight * ratio)))
                let needsOverlayLayer = (animateEmotes && (media?.isAnimated == true || emote.isAnimated)) || !overlays.isEmpty

                if let media, let firstCG = media.firstFrame, !needsOverlayLayer {
                    // Static emote: render inline directly via cached NSImage NSTextAttachment!
                    let nsImg = cachedStaticImage(
                        key: emote.cacheKey,
                        cgImage: firstCG,
                        size: NSSize(width: emoteWidth, height: emoteHeight)
                    )
                    let attachment = NSTextAttachment()
                    attachment.image = nsImg
                    attachment.bounds = CGRect(x: 0, y: emoteYOffset, width: emoteWidth, height: emoteHeight)
                    let attStr = NSMutableAttributedString(attachment: attachment)
                    let box = EmoteStackBox(base: emote, overlays: overlays)
                    attStr.addAttributes([
                        .chatterEmoteInfo: box,
                        .chatterEmoteTooltip: box.tooltipText,
                        .paragraphStyle: paragraph
                    ], range: NSRange(location: 0, length: attStr.length))
                    result.append(attStr)
                } else if media != nil {
                    // Animated emote or zero-width overlay stack: transparent placeholder + overlay CALayer!
                    let attachment = NSTextAttachment()
                    attachment.image = transparentImage(width: emoteWidth, height: emoteHeight)
                    attachment.bounds = CGRect(x: 0, y: emoteYOffset, width: emoteWidth, height: emoteHeight)
                    let attStr = NSMutableAttributedString(attachment: attachment)
                    let box = EmoteStackBox(base: emote, overlays: overlays)
                    attStr.addAttributes([
                        .chatterEmoteStack: box,
                        .chatterEmoteInfo: box,
                        .chatterEmoteTooltip: box.tooltipText,
                        .paragraphStyle: paragraph
                    ], range: NSRange(location: 0, length: attStr.length))
                    result.append(attStr)
                } else {
                    // Emote still downloading: show subtle styled emote code pill while loading
                    let box = EmoteStackBox(base: emote, overlays: overlays)
                    var codeAttrs = bodyAttrs
                    codeAttrs[.font] = codePillFont
                    codeAttrs[.foregroundColor] = secondaryColor
                    codeAttrs[.backgroundColor] = elevatedSurfaceColor
                    codeAttrs[.chatterEmoteInfo] = box
                    codeAttrs[.chatterEmoteTooltip] = box.tooltipText
                    result.append(NSAttributedString(string: " \(emote.code) ", attributes: codeAttrs))
                }
            }
        }
    }

    private static func formatTimestamp(_ date: Date, use24h: Bool, showSec: Bool) -> String {
        switch (use24h, showSec) {
        case (true, false): return timeFormatter24.string(from: date)
        case (true, true): return timeFormatter24Sec.string(from: date)
        case (false, false): return timeFormatter12.string(from: date)
        case (false, true): return timeFormatter12Sec.string(from: date)
        }
    }

    private static func italicize(_ font: NSFont) -> NSFont {
        NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }

    private static func transparentImage(width: CGFloat, height: CGFloat) -> NSImage {
        let key = "\(Int(width))x\(Int(height))"
        if let cached = transparentPlaceholderCache[key] { return cached }
        let img = NSImage(size: NSSize(width: max(1, width), height: max(1, height)))
        transparentPlaceholderCache[key] = img
        return img
    }

    private static func resolveBadgeTitle(
        ref: BadgeReference,
        channel: String,
        emoteManager: EmoteManager
    ) -> String {
        if let badge = emoteManager.badge(for: ref, channel: channel), !badge.title.isEmpty {
            return badge.title
        }
        switch ref.setID {
        case "broadcaster": return "Broadcaster"
        case "moderator": return "Moderator"
        case "vip": return "VIP"
        case "subscriber": return ref.version.isEmpty ? "Subscriber" : "Subscriber (v\(ref.version))"
        case "founder": return "Founder"
        case "premium", "prime": return "Prime Gaming"
        case "turbo": return "Twitch Turbo"
        case "partner": return "Verified"
        case "staff": return "Twitch Staff"
        case "sub-gifter": return "Sub Gifter (\(ref.version))"
        case "bits": return "Cheer \(ref.version)"
        case "predictions": return "Predictions"
        default:
            return ref.setID
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .capitalized
        }
    }

    private static func resolveBadgeImage(
        ref: BadgeReference,
        channel: String,
        size: CGFloat,
        emoteManager: EmoteManager,
        triggerMediaLoads: Bool = true,
        priority: EmoteMediaPriority = .visible
    ) -> NSImage? {
        if let badge = emoteManager.badge(for: ref, channel: channel) {
            let cacheKey = badgeMediaKey(for: badge)
            if let media = emoteManager.cachedMedia(forKey: cacheKey), let cg = media.firstFrame {
                return cachedStaticImage(key: cacheKey, cgImage: cg, size: NSSize(width: size, height: size))
            }
            if triggerMediaLoads {
                emoteManager.loadMedia(key: cacheKey, url: badge.imageURL, maxPixelSize: 48, priority: priority)
            }
        }
        return fallbackBadgeImage(setID: ref.setID, size: size)
    }

    /// Vector-drawn crisp fallback badges (Broadcaster, Mod, VIP, Sub, Founder, Prime, Turbo)
    /// so badges render cleanly immediately and in offline/demo mode.
    private static func fallbackBadgeImage(setID: String, size: CGFloat) -> NSImage? {
        let spec: (bg: String, symbol: String)? = {
            switch setID {
            case "broadcaster": return ("#E91916", "video.fill")
            case "moderator": return ("#00AD03", "shield.lefthalf.filled")
            case "vip": return ("#E005B9", "diamond.fill")
            case "subscriber": return ("#9147FF", "star.fill")
            case "founder": return ("#F59E0B", "crown.fill")
            case "premium", "prime": return ("#00A8FC", "crown.fill")
            case "turbo": return ("#6441A5", "bolt.fill")
            case "partner": return ("#9147FF", "checkmark.seal.fill")
            case "staff": return ("#1F2937", "wrench.fill")
            default: return nil
            }
        }()
        guard let spec else { return nil }

        let key = "\(setID):\(Int(size))"
        if let cached = fallbackBadgeCache[key] { return cached }

        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: size * 0.24, yRadius: size * 0.24)
            RGBColor(hex: spec.bg).nsColor.setFill()
            path.fill()

            if let sf = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: setID) {
                let config = NSImage.SymbolConfiguration(pointSize: size * 0.54, weight: .bold)
                if let configured = sf.withSymbolConfiguration(config) {
                    let tinted = NSImage(size: configured.size, flipped: false) { sRect in
                        configured.draw(in: sRect)
                        NSColor.white.set()
                        sRect.fill(using: .sourceAtop)
                        return true
                    }
                    let drawRect = CGRect(
                        x: (rect.width - configured.size.width) * 0.5,
                        y: (rect.height - configured.size.height) * 0.5,
                        width: configured.size.width,
                        height: configured.size.height
                    )
                    tinted.draw(in: drawRect)
                }
            }
            return true
        }
        fallbackBadgeCache[key] = img
        return img
    }
}
