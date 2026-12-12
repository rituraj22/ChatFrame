# ChatFrame

An ultra-fast, native macOS Twitch chat client built in Swift, AppKit, and SwiftUI.

**Website:** [https://rituraj.xyz/chat](https://rituraj.xyz/chat) · **Releases:** [GitHub Releases](https://github.com/rituraj22/ChatFrame/releases/latest) · **Issues:** [GitHub Issues](https://github.com/rituraj22/ChatFrame/issues)

## Install (macOS 14+ · Apple Silicon)

### Homebrew (Recommended — no Gatekeeper warning)
```bash
brew install --cask --no-quarantine rituraj22/tap/chatframe
```

### Direct Download
1. Download `ChatFrame-macOS-arm64.zip` from [GitHub Releases](https://github.com/rituraj22/ChatFrame/releases/latest), unzip, and move `ChatFrame.app` to `/Applications`.
2. ChatFrame is free and open-source without Apple notarization — clear the browser quarantine attribute once:
   ```bash
   xattr -cr /Applications/ChatFrame.app
   ```

## Highlights

- **Native macOS Performance Engine**
  - Custom AppKit `NSTableView` message feed with O(1) circular ring buffers (`RingBuffer<ChatMessage>`), true incremental `insertRows` / `removeRows` updates, cached row heights, strict vertical-only scrolling, and 16ms coalesced batch flushes.
  - Shared single-clock animated emote renderer (`EmoteAnimationClock` + `CALayer` frame deduplication) supporting animated WebP/GIF/APNG emotes, **7TV zero-width emote overlays**, and an interactive **Emote Inspector** popover on click.
  - Built-in **Performance Telemetry HUD** (`⌥⌘P`) showing real-time throughput (`msg/s`), buffered messages, emote cache hit rate, resident memory, and display refresh rate.
- **Full Twitch IRC, Auth & Third-Party Emotes**
  - Direct WebSocket Twitch IRC (`wss://irc-ws.chat.twitch.tv:443`) with full IRCv3 tag parsing, replies, subs/resubs/raids/announcements, preserved deleted-message strikethroughs (`CLEARCHAT`/`CLEARMSG`), and exponential-backoff reconnect.
  - Works immediately **read-only out of the box** (anonymous IRC), plus native **Twitch Device Code OAuth** (with automatic token refresh stored encrypted in macOS Keychain) and live followed-channels discovery.
  - Automatic loading of **Twitch**, **7TV v3**, **BTTV v3**, and **FFZ v1** global & channel emotes (with channel emotes ranked first), **Twitch global & channel badges** with instant hover tooltips, and live stream metadata.
- **Multi-Pane & Multi-Tab Power Workflow**
  - Unified 40pt Chrome-style shrinking **titlebar tab strip** with live indicators, unread/mention counts, inline slide-to-reorder, double-click rename, instant single-frame titlebar maximize, and smooth window dragging.
  - Unlimited recursive **horizontal & vertical splits** with dynamic layout modes (`Smart`, `Columns Only`, `Rows Only`, `Main + Stack`), equal-width column/row insertion, unified seam drag-and-drop (`Swap`, `Move Here`, `Move to Left/Right`, `Stack Above/Below`), and draggable dividers.
  - **One-click `Undo` toasts** for manual UI, tab, and split layout changes.
  - **Pause on Scroll** & optional **Pause on Hover** with floating `"Chat paused · N new ↓"` pill and local **Catch-Up Digest**.
  - **Saved Bookmarks** with instant filled icon state, self-hiding titlebar quick popover, and local JSON persistence (`~/Library/Application Support/ChatFrame/bookmarks.json`).
  - **Background Chat Monitoring & Logging (Including Deleted Chats)**: hide the window (`⌘⇧B`) to keep monitoring channels from the menu bar at near-zero CPU, archiving every message — including deleted and timed-out chats — into daily local NDJSON logs with Chatterino log import/export, chronological merging, and remote recent-messages backfill.
  - **Live Notifications**: right-click any streamer header to toggle native macOS notifications when they go live.
  - **Spotlight-style Command Palette (`⌘K`)**, **In-Chat Filter (`⌘F`)** (`author:user`, `is:mod`, `is:sub`, `is:first`, `is:highlight`, `has:link`, `has:emote`, `-negation`), **Tab Autocomplete**, **Emote Picker (`⌘E`)**, **User Card Popover** (follow/sub age + full channel & cross-channel history), and **4 Themes** with automatic WCAG username color contrast adjustment.

## Build & Run

```bash
# Run unit & performance tests
swift test

# Build optimized Release ChatFrame.app bundle (with native Liquid Glass .icon & ad-hoc codesign)
./Scripts/build_app.sh release

# Launch ChatFrame
open dist/ChatFrame.app
```

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘K` | Quick Switcher & Command Palette |
| `⌘T` | Open Channel(s) in New Tab |
| `⌘D` / `⌘⇧D` | Add Equal Column / Add Equal Row |
| `⌘⇧↵` | Zoom / Restore Focused Split |
| `⌥⌘R` / `⌥⌘S` | Rotate Split Axis / Swap Panes |
| `⌃Tab` / `⌃⇧Tab` | Next / Previous Tab |
| `⌃⇧←` / `⌃⇧→` | Move Active Tab Left / Right |
| `⌘1`–`⌘9` | Switch to Tab 1–9 |
| `⌥⌘←` / `⌥⌘→` | Focus Previous / Next Split |
| `⌘W` | Close Focused Split or Tab |
| `⌘F` | Filter & Search Focused Chat |
| `⌘E` | Toggle Emote Picker |
| `⌘B` | Bookmark Latest Message |
| `⌘⇧B` | Hide Window to Headless Background Logger |
| `⌘⇧H` | Chat History Browser & Log Merger |
| `⌘⇧L` | Load Older History in Focused Split |
| `⌘\` | Toggle Live Channels Sidebar |
| `⌘⇧Z` | Toggle Zen Mode (Frameless Focus) |
| `⌥⌘F` | Toggle Always-on-Top Floating Window |
| `⌘+` / `⌘-` / `⌘0` | Increase / Decrease / Reset Font Size |
| `⌥⌘P` | Toggle Performance HUD |
| `⌘,` | Settings |
| `Esc` | Dismiss Overlay / Close Search / Resume Paused Chat |

## Privacy & Data Disclosure

ChatFrame runs **100% natively on your Mac** with no telemetry, no analytics, and no ChatFrame backend server.

### Stored Locally on Your Mac
- **Twitch OAuth tokens**: Stored encrypted in your **macOS Keychain** (`xyz.rituraj.chatframe.oauth.bundle`, device-only, never synced to iCloud or written to disk in plain text, using non-interactive Keychain access so ChatFrame never pops up a Mac login password dialog).
- **Settings & layouts**: Stored locally at `~/Library/Application Support/ChatFrame/settings.json`.
- **Saved bookmarks**: Stored locally at `~/Library/Application Support/ChatFrame/bookmarks.json`.
- **Chat history archives**: Optional daily NDJSON logs stored locally at `~/Library/Application Support/ChatFrame/History/` (configurable retention or disabled in Settings).

### Third-Party Services Contacted Directly
To display live chat, emotes, badges, and stream metadata, ChatFrame connects directly from your Mac to:
- **Twitch** (`irc-ws.chat.twitch.tv`, `id.twitch.tv`, `api.twitch.tv`, `static-cdn.jtvnw.net`) — live IRC chat, official Device Code OAuth sign-in, token validation/refresh, followed live channels, and Twitch emotes.
- **7TV** (`7tv.io`, `cdn.7tv.app`) — global and channel emotes (including animated & zero-width overlays).
- **BetterTTV** (`api.betterttv.net`, `cdn.betterttv.net`) — global and channel emotes.
- **FrankerFaceZ** (`api.frankerfacez.com`, `cdn.frankerfacez.com`) — global and channel emotes.
- **IVR API** (`api.ivr.fi`) — public Twitch channel/user metadata, badges, and subage lookups.
- **Recent Messages** (`recent-messages.robotty.de`) — optional recent chat history backfill on join/reconnect (can be turned off in **Settings → History & Logs**).

## License

MIT License — see [LICENSE](LICENSE).
