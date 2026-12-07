# App integration widgets: progress note (handoff to the PC)

Branch: `claude/project-thread-sabjew`. Written 2026-12-07 when the work moved from the cloud thread back to Peter's PC.

## Done

- `Integrations` target (Package.swift), depends on SystemMetrics and HUDKit. HUDKit is merged into this branch.
- All widgets are listed in `IntegrationWidgets.all` and registered with one line in `Sources/Halcyon/Overlay/HUDSetup.swift`.
- **Claude widget** (`Sources/Integrations/Claude/`)
  - Plan limits (5-hour and weekly) come from an opt-in status line hook (`ClaudeStatusHook`). It writes `~/.claude/halcyon-statusline.sh`, chains the user's previous status line, and restores it on disconnect. It never touches the login or OAuth token.
  - Tokens and estimated cost for today, 7 days and 30 days, a daily chart, a per-session breakdown and the models used.
  - Usage comes from Claude Code's JSONL transcripts. `ClaudeUsageLedger` reads only the appended bytes, byte-scans each line instead of fully parsing the JSON, and dedupes each response by message id and request id.
  - Prices are API list prices (`ClaudePricing`), so on Pro or Max the cost is an estimate only.
- **Dev Tasks widget** (`Sources/Integrations/DevTasks/`): running builds (swift, xcodebuild, gradle, cargo, make, npm and others), long terminal jobs and active Claude Code sessions. It reads processes through libproc and shows the git branch from `.git/HEAD`.
- **Downloads widget** (`Sources/Integrations/Downloads/`): live browser downloads through `Progress.addSubscriber`, with a fallback that watches partial files. Recent files can be opened, revealed or dragged out.
- Each monitor runs only while its widget is on screen, through `SampleSchedule` and `.task { await X.shared.demand() }`.
- Tests are in `Tests/IntegrationsTests/IntegrationsTests.swift`.
- After pushing 52b1ab6, a proofreading pass fixed two things in the monitors. `Darwin.open` is now named in full, because the bare `open` call resolved to the monitor's own `open(_:)` method. A captured `var` was copied to a `let` before a dispatch.

## Not done yet

1. **No CI result yet.** This code has never compiled. Check the CI results for the latest commit with `git fetch origin ci-results/claude/project-thread-sabjew`, then read `test-errors.txt` and `build-errors.txt`. Fix what fails.
2. Proofreading after the push covered ClaudeMonitor, DownloadsMonitor, FSEventsWatcher, ClaudeStatusHook and ClaudeUsageModels, plus most of ClaudeUsageLedger. It did not cover ByteScan, ClaudePricing, the three widget views or DevTasksMonitor.
3. Merge the Spotify and Discord branch from the PC thread, and add its two types to `IntegrationWidgets.all`.
4. Open the PR. The body needs the project attribution header. Ask Peter before tagging a release.
5. Test on a real Mac:
   - the Downloads folder permission prompt
   - which browsers publish file progress
   - installing and removing the status line hook
   - session titles from the Claude app (best effort, because that file format isn't documented)
