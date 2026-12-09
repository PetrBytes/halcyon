# Integration widgets

Widgets for other apps, in the `Integrations` target: Claude Code usage, Dev Tasks, Downloads,
Spotify and Discord. They plug into the widget HUD like the built-in ones and follow the same
rule: nothing runs while a widget isn't on screen. None of them signs in anywhere or reads a
password or token.

## How each widget works

- `Integrations` target (Package.swift), depends on SystemMetrics and HUDKit, and links the system SQLite.
- All five widgets are listed in `IntegrationWidgets.all` and registered with one line in `Sources/Halcyon/Overlay/HUDSetup.swift`.
- Each monitor runs only while its widget is on screen, through `SampleSchedule` and `.task { await X.shared.demand() }`, so a hidden widget costs nothing.
- **Claude widget** (`Sources/Integrations/Claude/`)
  - Plan limits (5-hour and weekly) come from an opt-in status line hook (`ClaudeStatusHook`). It writes `~/.claude/halcyon-statusline.sh`, chains the user's previous status line, and restores it on disconnect. It never touches the login or OAuth token.
  - Tokens and estimated cost for today, 7 days and 30 days, a daily chart, a per-session breakdown and the models used.
  - Usage comes from Claude Code's JSONL transcripts. `ClaudeUsageLedger` reads only the appended bytes, byte-scans each line instead of fully parsing the JSON, and dedupes each response by message id and request id.
  - Prices are API list prices (`ClaudePricing`), so on Pro or Max the cost is an estimate only.
- **Dev Tasks widget** (`Sources/Integrations/DevTasks/`): running builds (swift, xcodebuild, gradle, cargo, make, npm and others), long terminal jobs and active Claude Code sessions, read through libproc, with the git branch from `.git/HEAD`.
- **Downloads widget** (`Sources/Integrations/Downloads/`): live browser downloads through `Progress.addSubscriber`, with a fallback that watches partial files. Recent files can be opened, revealed or dragged out.
- **Spotify widget** (`Sources/Integrations/Spotify/`)
  - The track comes from Spotify's `com.spotify.client.PlaybackStateChanged` broadcast, which needs no permission. The listener asks for immediate delivery, because AppKit holds distributed notifications back from background apps. It starts the first time a widget shows Spotify and then stays, so the track is ready whenever the widget opens.
  - Play/pause, previous, next and shuffle go through Scripting Bridge on a serial queue. macOS asks once for Automation permission (`AEDeterminePermissionToAutomateTarget`). With permission, the widget also reads the track when it opens mid-song and re-syncs the position every 10 s while playing.
  - Never sends an Apple Event while Spotify is closed, because that would launch it.
  - Album art from Scripting Bridge's `artworkUrl` when allowed, otherwise from Spotify's public oEmbed endpoint. Only HTTPS hosts under scdn.co, spotifycdn.com and spotify.com, at most 2 MB, once per track, and only while the widget shows art.
  - Progress bar redraws once a second, only while playing and on screen.
  - Features: album art, progress, album name (off by default), controls (only where the widget can be clicked).
- **Discord widget** (`Sources/Integrations/Discord/`)
  - The unread count is Discord's Dock badge, read with `lsappinfo info -only StatusLabel` every 4 s while shown. No permission needed. Works for Discord, PTB and Canary.
  - Message previews come from the notifications Discord already shows, read from macOS's notification database (SQLite, read-only). macOS 15 and later keep it in `~/Library/Group Containers/group.com.apple.usernoted/db2/db`, which needs Full Disk Access; macOS 14 keeps it under `DARWIN_USER_DIR`. The folder is watched with FSEvents, with a 30 s fallback.
  - Titles are split into sender and place: DM "Name", group "Name (Group)", server "Name (#channel, Server)".
  - Discord's Do Not Disturb stops all of its notifications, so there is nothing to preview. When the unread count goes up and no notification follows within a few seconds, `DiscordMonitor.previewsSilenced` turns on and the widget suggests Invisible plus silencing Discord's banners in System Settings › Notifications (alert style None, Notification Center on): notifications still reach the database, silently. Reading Discord's local cache was ruled out (it only holds chats already opened, not new messages, and sits beside the login token), and so was Accessibility reading of the Discord window (no message text, and it keeps Chromium's accessibility tree on in Discord).
  - Never signs in to Discord, never uses a user token and never automates the account.
  - Features: unread count, DM previews, server previews (off by default), message text.
- Tests: `Tests/IntegrationsTests/IntegrationsTests.swift` and `SpotifyDiscordTests.swift` (broadcast parsing, positions, artwork URLs, Dock badge parsing, title splitting, and reading a notification database end to end).

## Checking on a real Mac

Things CI can't check, worth trying by hand after changes here:

- Downloads: the Downloads folder permission prompt, and which browsers publish file progress.
- Claude: installing and removing the status line hook; session titles from the Claude app (best effort, the file format isn't documented).
- Spotify: the track appears without any permission; the Automation prompt appears on the first control; play/pause, next, previous and shuffle; the progress bar keeps time; album art for a song and a podcast episode; quitting and reopening Spotify.
- Discord: the unread number matches the Dock badge (and a dot when Discord shows one); the Full Disk Access placeholder, then previews after granting it; DMs, group DMs and server messages land in the right place; turning off "message text" hides the text.
