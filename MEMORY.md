# Repository memory

This file records durable repository-specific architecture and workflow facts for future coding sessions. Update it when the shared implementation conventions change.

## App and build

- **Podcasts** is a SwiftUI iPhone app with iOS 26 as its minimum deployment target. Its bundle identifier is `org.philipcook.Podcasts`; the visible app name is configured with the `APP_DISPLAY_NAME` build setting.
- The project is `Podcasts.xcodeproj`, with a shared `Podcasts` scheme. The Xcode project uses folder-synchronized groups for `Podcasts/`, `PodcastsTests/`, and `PodcastsUITests/`; new Swift files in those folders are included by the corresponding target automatically.
- The app uses Apple's frameworks and does not have third-party runtime dependencies. See `README.md` for setup, validation commands, platform constraints, and physical-device verification.

## Architecture

- `Podcasts/Models/Models.swift` defines the versioned SwiftData schema (`LibrarySchema`) and persisted podcast/episode state, including placement, queue order, download state, progress, transcript, chapters, and resumable analysis checkpoints.
- `Podcasts/App/AppStore.swift` is the `@MainActor` observable library coordinator. It owns feed refresh, subscriptions, episode placement and retention, downloads, playback, and analysis coordination. Keep shared lifecycle transitions here so context-menu, detail, and player actions behave consistently.
- `Podcasts/Services/EpisodeRules.swift` holds pure episode retention, playback-offset, and ad-skip policy. Unit tests cover boundary conditions.
- `Podcasts/Services/FeedService.swift` owns Apple catalog search, HTTP(S) feed fetching, URL validation, and RSS parsing. `AppStore` coalesces feed refreshes and rate-limits attempts. Feed requests are bounded and cancelable; secure redirects must not downgrade from HTTPS.
- HTTP-only podcast servers are intentionally supported. `Podcasts/Info.plist` relaxes App Transport Security, so feed and audio URL validation and HTTPS-downgrade blocking are security-relevant safeguards. Avoid tightening the transport policy or weakening URL/redirect checks without considering feeds that only serve HTTP.
- `Podcasts/Services/OPMLService.swift` handles size-limited OPML parsing and escaped export. Import is additive and idempotent; existing subscriptions/settings remain unchanged. `PodcastsTests/OPMLTests.swift` covers nested outlines, invalid/empty/oversized input, and round-trip escaping.
- `Podcasts/Services/DownloadManager.swift` persists download requests and uses a redirect-aware session for new transfers. Relaunch recovers staged audio or restarts unfinished requests. The legacy background session drains existing transfers. Task tokens reject stale callbacks.
- `Podcasts/Services/PlaybackController.swift` owns `AVPlayer`, background/remote playback, interruption handling, progress, and timestamp-aware chapter/ad seeking.
- `Podcasts/Services/AnalysisService.swift` coordinates on-device Speech transcription with Foundation Models generation. Chapter times are mapped from timestamped transcript segment IDs, not generated as free-form timestamps. Analysis chunks and results are validated and checkpointed so failed regeneration preserves published results. Ad intervals are only used against the exact analyzed download.
- `Podcasts/Features/` contains the five tab/player feature views; shared episode rows/actions and show-note presentation live in `Podcasts/Shared/EpisodeViews.swift`.
- The current product scope is an iPhone app. Watch, CarPlay, accounts/cloud sync, video, bookmarks, and playback-speed controls are not currently implemented features.

## Product and UI decisions

- Queue and Inbox rows use a compact three-line structure: podcast name, bold episode title, then publish date and remaining length. Queue's current-episode row uses the playback-progress fill; Inbox row padding is deliberately compact.
- Long-pressing an Inbox or Queue episode provides **Go to Podcast** and opens the existing podcast detail destination. Keep this wiring intact when changing `RootView.swift`.
- Inbox episode rows show a trailing download/play glyph. Downloaded episodes show play; undownloaded episodes show download; tapping a download animates progress from 12 o'clock clockwise around the glyph. Episode-row download text and controls are not displayed in Queue.
- The Library is a three-column artwork grid. The podcast detail page has large centred artwork, bold podcast name, publisher, collapsed expandable description, All/Unplayed/Played filtering, and an episode search field.
- Long-pressing or using the refresh accessibility action on podcast artwork in the detail page forces artwork refresh. Missing artwork must be handled without disrupting the detail view or feed refresh.
- The app derives a runtime accent colour from the currently or most recently played podcast artwork. The exact extraction may be service/infrastructure work, but `AppStore.accentColor` is the shared UI tint source.
- The player keeps its controls horizontal and centred, exposes previous-chapter and existing timeline actions, and does not add a global Skip Ads toggle. Skip Ads belongs in per-podcast settings.
- The chapter prompt is editable in Settings, limited to 5,000 characters, and acts as a starter prompt. Blank and oversized prompts are rejected visibly; prompt changes affect only future/regenerated results.
- Feed sync attempts are coalesced and remembered across launches, run at most once per hour, and must not make app launch or navigation sluggish. Manual refresh shares the same hourly/rate-limit and coalescing rules.
- OPML re-import is additive: it adds missing feeds and never overwrites an existing subscription's settings or duplicates a feed.

## Analysis reliability decisions

- Transcription and Foundation Models analysis run on-device. Audio/transcripts must not be sent to a third-party service.
- Long transcripts are divided into bounded passages with context, context overflow retries smaller chunks, and completed chunk work is checkpointed. Previous-chapter context helps titles remain consistent across chunk boundaries.
- Chapters must reference real transcript segment IDs and cover the analyzed passage with no gaps or conflicting overlaps. Invalid, omitted, or conflicting output is rejected visibly rather than published.
- Chapter/ad generation failures should preserve previously published chapters and transcript where possible and expose the specific failure reason through the existing analysis state/error UI.
- Generated sponsor/ad classifications are fallible. Ads are skipped only for the exact downloaded media that was analyzed; redownloaded or streamed media may differ and must not inherit old ad timestamps. UI copy should warn users to inspect chapters or replay ad sections.
- AI chapter quality and timestamp accuracy require physical-device validation with known audio and independent ad annotations; unit/UI tests do not prove model accuracy.

## Tests and verification

- `PodcastsTests/PodcastTests.swift` covers feed parsing, library lifecycle/persistence, downloads, and analysis/chapter policies. `PodcastsTests/OPMLTests.swift` covers OPML. `PodcastsUITests/NavigationTests.swift` covers navigation, menu actions, and player/settings access.
- The Debug-only `UI_TESTING` launch argument seeds an in-memory library and bypasses Apple Intelligence hardware gating to enable deterministic UI tests. It does not validate real transcription or model output.
- Use the simulator test command in `README.md`. Apple Intelligence accuracy, background execution, and actual audio playback require a separate signed physical-device check; do not claim these are proven by simulator tests.

## Editing guidance

- Read `AGENTS.md` before making changes. Preserve unrelated work in a dirty checkout and do not delete, overwrite, or commit generated `DerivedData/` or `dist/` output.
- Avoid running tests automatically for code changes; ask the user whether they want tests run and recommend whether validation is worthwhile.
