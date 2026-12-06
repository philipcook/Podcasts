## Project conventions

- This is a native iPhone SwiftUI app with an iOS 26 minimum deployment target. Keep the bundle identifier `org.philipcook.Podcasts`; change the visible app name through `APP_DISPLAY_NAME` in the app target's Debug and Release settings.
- Use Apple's system frameworks and the existing folder-based Xcode project structure. App code belongs under `Podcasts/App`, `Models`, `Services`, `Features`, or `Shared`; focused unit/service tests go in `PodcastsTests`, and app interaction tests go in `PodcastsUITests`.
- Persist library state through the versioned SwiftData schema in `Podcasts/Models/Models.swift`. Add a migration stage when a persistent model change requires one. `AppStore` is the main-actor observable owner of library mutations and coordinates the playback, download, and analysis services; route state transitions through it rather than duplicating behavior in views.
- Keep podcast RSS/catalog networking and feed parsing in `Podcasts/Services/FeedService.swift`. Podcast feed refresh is rate-limited and coalesced by `AppStore`; preserve cancellation, refresh scheduling, and feed identity behavior when changing it. The app deliberately supports HTTP-only feeds and audio; `Info.plist` relaxes App Transport Security, so retain explicit HTTP(S)-only URL validation and reject HTTPS-to-HTTP redirects.
- Keep episode lifecycle rules shared and deterministic in `EpisodeRules`; Now Playing is exempt from automatic inactivity and episode-limit archiving. Archive retains episode history/progress while removing its local audio.
- Speech transcription and Foundation Models analysis belong in `AnalysisService`. Preserve real audio timestamps, bounded/resumable chunks, validation of generated chapter boundaries, and the requirement that ad timestamps match the exact analyzed media. Treat generated ad labels as fallible; do not make analysis errors or unsupported model states look like success.
- OPML import/export belongs in `OPMLService` and `AppStore`. Imports are additive and idempotent: skip duplicate or existing feed URLs and do not overwrite existing subscription settings.
- Keep shared episode-row and row-inset behavior in `Podcasts/Shared/EpisodeViews.swift` and file-scoped helpers in `Podcasts/Features/RootView.swift`; preserve selected-podcast and "Go to Podcast" navigation wiring when editing Inbox or Queue rows.
- The Inbox and Queue show compact podcast/episode/date rows. Inbox includes the existing download/play trailing glyph and download progress ring; Queue retains its queue-action layout. Do not add download text or controls to Queue episode rows.
- Derive the app accent from the current or most recently played podcast artwork. If artwork is unavailable or refreshed, fall back safely without blocking app state. Artwork refresh is available from a long press on the large artwork in the podcast detail view.
- Keep feed refresh coalesced and at most hourly, including manual and launch refresh; refresh work must remain off the main actor and UI updates batched. Never perform refresh work synchronously on app startup.
- Preserve visible, specific analysis errors and retry states. Use real speech segment IDs and validated boundaries; never present chapter or ad output as proven accurate.
- Preserve uncommitted changes you did not make. Do not remove, overwrite, or use as source files generated output under `DerivedData/` or `dist/` without a specific user request. Keep transient plans and validation output outside the repository unless requested.

## Validation and tests

The shared Xcode scheme is `Podcasts`. See `README.md` for the simulator test command and physical-device validation steps. UI tests may launch the app with the Debug-only `UI_TESTING` argument, which seeds an in-memory fixture library and bypasses the hardware availability gate.

When asked to make code changes, do not automatically run tests. After completing the task, ask the user whether tests should be run and recommend whether testing is worthwhile. Documentation-only changes do not need validation unless documentation tests exist.
