// Integrations: widgets for other apps (Claude Code usage, downloads, dev tasks, Spotify,
// Discord). Each widget lives in its own folder with an @Observable monitor that samples
// through SystemMetrics' Monitor / SampleSchedule, so a hidden widget costs nothing.
//
// Folders while work is in flight:
//   Claude/, Downloads/, DevTasks/, Support/   cloud thread (claude/project-thread-sabjew)
//   Spotify/, Discord/                          PC thread (branch cut from claude/project-thread-sabjew)
//
// Once HUDKit (claude/project-thread-qlo49h) lands, every widget conforms to HUDWidget and is
// listed in `IntegrationWidgets.all`; the app registers them all at launch with one line.
public enum IntegrationWidgets {}
