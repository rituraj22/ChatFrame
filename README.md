<div align="center">
  <img src="docs/assets/icon.png" alt="ChatFrame App Icon" width="144" height="144" />

  <h1>ChatFrame</h1>

  <p><strong>An ultra-fast, native macOS Twitch chat client built in Swift, AppKit, and SwiftUI.</strong></p>

  <p>
    <a href="https://github.com/rituraj22/ChatFrame/releases/latest">
      <img src="https://img.shields.io/github/v/release/rituraj22/ChatFrame?color=7c3aed&label=Release&style=flat-square" alt="Latest Release" />
    </a>
    <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-0ea5e9?style=flat-square" alt="macOS 14+ Apple Silicon" />
    <img src="https://img.shields.io/badge/Swift-5.9%20Native-f97316?style=flat-square" alt="Swift 5.9 Native" />
    <a href="LICENSE">
      <img src="https://img.shields.io/badge/License-MIT-10b981?style=flat-square" alt="MIT License" />
    </a>
  </p>

  <p>
    <a href="https://github.com/rituraj22/ChatFrame/releases/latest/download/ChatFrame-macOS-arm64.dmg"><strong>Download v1.3.6 (.dmg)</strong></a>
    &nbsp;·&nbsp;
    <a href="https://rituraj.xyz/chat">Website</a>
    &nbsp;·&nbsp;
    <a href="#install">Install Guide</a>
    &nbsp;·&nbsp;
    <a href="https://github.com/rituraj22/ChatFrame/issues">Report an Issue</a>
  </p>
</div>

<br />

<div align="center">
  <img src="docs/assets/screenshot-splits.png" alt="ChatFrame 4-pane multi-channel split grid on macOS with Prime sub highlights, 7TV/BTTV/FFZ emotes, badges, and first-time chatter highlights" width="900" />
  <br />
  <sub><em>4-pane recursive split grid with live emotes, Prime sub highlights, badges, and zero-overhead native AppKit feeds.</em></sub>
</div>

---

## Install

Requires **macOS 14 Sonoma or later** (Apple Silicon native).

### Option 1: Homebrew (Recommended)

```bash
brew install --cask rituraj22/tap/chatframe
xattr -dr com.apple.quarantine /Applications/ChatFrame.app
```

> If Homebrew asks you to trust the custom tap first, run:
> ```bash
> brew tap rituraj22/tap && brew trust rituraj22/tap
> brew install --cask rituraj22/tap/chatframe
> xattr -dr com.apple.quarantine /Applications/ChatFrame.app
> ```
> To update later: `brew upgrade --cask chatframe`.

### Option 2: Direct Download (.dmg)

1. Download [**ChatFrame-macOS-arm64.dmg**](https://github.com/rituraj22/ChatFrame/releases/latest/download/ChatFrame-macOS-arm64.dmg) from [GitHub Releases](https://github.com/rituraj22/ChatFrame/releases/latest).
2. Open the `.dmg` and drag **`ChatFrame.app`** onto the **`Applications`** shortcut.
3. Because ChatFrame is free and open-source without Apple's paid notarization, macOS flags downloaded apps until you clear the quarantine attribute once in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/ChatFrame.app
   ```
4. Launch **ChatFrame** from `/Applications` or Spotlight.

### Option 3: Build from Source

Zero external Swift dependencies — compiles cleanly with SwiftPM:

```bash
git clone https://github.com/rituraj22/ChatFrame.git
cd ChatFrame
swift test
./Scripts/build_app.sh release
open dist/ChatFrame.app
```

---

## Quick Start

1. **Watch immediately**: ChatFrame works read-only out of the box over anonymous Twitch IRC — press `⌘T` (or `⌘K`) and type one or more channel names separated by spaces (e.g. `caedrel lirik shroud`) to open a multi-split tab immediately.
2. **1-Click Twitch Sign-In**: Press `⌘,` → **Accounts** → **Sign in with Twitch** to authorize with Twitch's official Public Device Flow. Tokens stay encrypted in macOS Keychain with automatic refresh and zero Mac login password prompts.
3. **Background Monitoring & Deleted Chat Logs**: Press `⌘⇧B` to hide the window to the menu bar and keep logging all joined channels (including deleted and timed-out messages) at near-zero CPU.

---

## Highlights

<div align="center">
  <img src="docs/assets/screenshot-chat.png" alt="ChatFrame focused channel view with threaded replies, clickable links, mod and verified badges, first-time chatter highlights, and emotes" width="900" />
  <br />
  <sub><em>Focused single-channel view with threaded replies, clickable links, mod/bot/verified badges, and first-time chatter highlights.</em></sub>
</div>

<br />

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
  - **Spotlight-style Command Palette (`⌘K`)**, **In-Chat Filter (`⌘F`)** (`author:user`, `is:mod`, `is:sub`, `is:first`, `is:highlight`, `has:link`, `has:emote`, `-negation`), **Tab Autocomplete**, **Emote Picker (`⌘E`)**, **User Card Popover** (follow/sub age + full channel & cross-channel history with streamer colors), and **6 Themes** (`Dark`, `Graphite`, `Ocean`, `Forest`, `Light`, `Sand`) with automatic WCAG username color contrast adjustment.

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

---

*ChatFrame is an independent open-source client and is not affiliated with or endorsed by Twitch Interactive, Inc.*
