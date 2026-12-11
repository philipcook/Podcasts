## Project conventions

- When a change is requested, consider its applicability across all supported app surfaces and versions: iOS, iPadOS, macOS, watchOS, CarPlay, Shortcuts/App Intents, and widgets. If the change should also be considered for another surface or version, flag that to the user rather than silently expanding the requested scope.
- For each requested change, consider whether users should be able to control the behavior with a setting. If a setting would be appropriate, suggest what setting to add and its intended behavior.
- This is a native iPhone SwiftUI app with an iOS 26 minimum deployment target. Keep the bundle identifier `org.philipcook.Podcasts`; change the visible app name through `APP_DISPLAY_NAME` in the app target's Debug and Release settings.
- Use native localization for app copy. Put regional English variants in `Podcasts/Localizable.xcstrings` so iOS selects the spelling from the preferred app language. Keep persisted state and podcast content independent of the UI language.
- Use Apple's system frameworks and the existing folder-based Xcode project structure. App code belongs under `Podcasts/App`, `Models`, `Services`, `Features`, or `Shared`; focused unit/service tests go in `PodcastsTests`, and app interaction tests go in `PodcastsUITests`.
- Persist library state through the versioned SwiftData schema: current models are in `Podcasts/Models/Models.swift`, and frozen schema versions and `LibraryMigration` are in `Podcasts/Models/LibrarySchema.swift`. Add a migration stage when a persistent model change requires one. `AppStore` is the main-actor observable owner of library mutations and coordinates the playback, download, and analysis services; route state transitions through it rather than duplicating behavior in views.
- Keep podcast RSS/catalog networking and feed parsing in `Podcasts/Services/FeedService.swift`. Podcast feed refresh is rate-limited and coalesced by `AppStore`; preserve cancellation, refresh scheduling, and feed identity behavior when changing it. The app deliberately supports HTTP-only feeds and audio; `Info.plist` relaxes App Transport Security, so retain explicit HTTP(S)-only URL validation and reject HTTPS-to-HTTP redirects.
- Keep episode lifecycle rules shared and deterministic in `EpisodeRules`; Now Playing is exempt from automatic inactivity and episode-limit archiving. Archive retains episode history/progress while removing its local audio.
- OPML import/export belongs in `OPMLService` and `AppStore`. Imports are additive and idempotent: skip duplicate or existing feed URLs and do not overwrite existing subscription settings.
- Keep shared episode-row and row-inset behavior in `Podcasts/Shared/EpisodeViews.swift` and file-scoped helpers in `Podcasts/Features/RootView.swift`; preserve selected-podcast and "Go to Podcast" navigation wiring when editing Inbox or Queue rows.
- The Inbox and Queue show compact podcast/episode/date rows. Inbox includes the existing download/play trailing glyph and download progress ring; Queue retains its queue-action layout. Do not add download text or controls to Queue episode rows.
- Derive the app accent from the current or most recently played podcast artwork. If artwork is unavailable or refreshed, fall back safely without blocking app state. Artwork refresh is available from a long press on the large artwork in the podcast detail view.
- Keep feed refresh coalesced and at most hourly, including manual and launch refresh; refresh work must remain off the main actor and UI updates batched. Never perform refresh work synchronously on app startup.
- Preserve uncommitted changes you did not make. Do not remove, overwrite, or use as source files generated output under `DerivedData/` or `dist/` without a specific user request. Keep transient plans and validation output outside the repository unless requested.

## Transcripts and chapters

- Keep Speech transcription and Foundation Models classification on-device in `AnalysisService`. Save the timestamped transcript to the episode as soon as transcription finishes. The player's **Transcript** view and chapter retries must be able to use it even if classification fails.
- Prioritise preserving editorial speech when detecting skippable breaks. Ask the model for clearly evidenced Intro, Advert, Promotion and Outro ranges. All four are deselected unless enabled in **Settings › Chapter Defaults** for newly generated or imported chapters. Changing the defaults does not change saved selections. Playback follows each episode's selections without a separate advert override.
- Only expose selectable IDs from the current chunk. Validate marker endpoints against its real transcript segments and apply skips only to the matching download. Accept at most one Intro and one Outro, each supported by speech near its end of the episode. Group intervening speech locally as **Segment 1**, **Segment 2** and so on. When playback enters a deselected chapter, seek in one step to the start of the next selected chapter, passing over any further deselected chapters and gaps; if no selected chapter follows, mark the episode played.
- Checkpoint completed chunks. Use bounded retries for refusals and invalid model boundaries, keep unresolved speech playable, and continue with the remaining chunks. Report the reason and allow a targeted retry from the saved transcript. Keep model unavailability, rate limits and source or storage errors visible.

## Validation and tests

The shared Xcode scheme is `Podcasts`. See `README.md` for the simulator test command and physical-device validation steps. UI tests may launch the app with the Debug-only `UI_TESTING` argument, which seeds an in-memory fixture library and bypasses the hardware availability gate.

Log new state transitions through the `AppLog` loggers in `Podcasts/Shared/Diagnostics.swift` at `notice` level, marking non-sensitive values `privacy: .public`.

When asked to make code changes, do not automatically run tests. After completing the task, ask the user whether tests should be run and recommend whether testing is worthwhile. Documentation-only changes do not need validation unless documentation tests exist.
