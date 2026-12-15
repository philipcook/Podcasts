## Project conventions

Read `~/Repos/AGENTS.md` for shared Apple development, localisation, scope,
testing and release guidance. The testing policy below applies to Podcasts.

- This is a native iPhone SwiftUI app with an iOS 26 minimum deployment target. Keep the bundle identifier `org.philipcook.Podcasts`; change the visible app name through `APP_DISPLAY_NAME` in the app target's Debug and Release settings.
- Put regional English variants in `Podcasts/Localizable.xcstrings`. Preserve the original podcast content.
- App code belongs under `Podcasts/App`, `Models`, `Services`, `Features`, or `Shared`; focused unit/service tests go in `PodcastsTests`, and app interaction tests go in `PodcastsUITests`.
- Persist library state through the versioned SwiftData schema: current models are in `Podcasts/Models/Models.swift`, and frozen schema versions and `LibraryMigration` are in `Podcasts/Models/LibrarySchema.swift`. `AppStore` is the main-actor observable owner of library mutations and coordinates the playback, download, and analysis services; route state transitions through it rather than duplicating behavior in views.
- Keep podcast RSS/catalog networking and feed parsing in `Podcasts/Services/FeedService.swift`. Podcast feed refresh is rate-limited and coalesced by `AppStore`; preserve cancellation, refresh scheduling, and feed identity behavior when changing it. The app deliberately supports HTTP-only feeds and audio; `Info.plist` relaxes App Transport Security, so retain explicit HTTP(S)-only URL validation and reject HTTPS-to-HTTP redirects.
- Keep episode lifecycle rules shared and deterministic in `EpisodeRules`; Now Playing is exempt from automatic inactivity and episode-limit archiving. Archive retains episode history/progress while removing its local audio.
- OPML import/export belongs in `OPMLService` and `AppStore`. Imports are additive and idempotent: skip duplicate or existing feed URLs and do not overwrite existing subscription settings.
- Keep shared episode-row and row-inset behavior in `Podcasts/Shared/EpisodeViews.swift` and file-scoped helpers in `Podcasts/Features/RootView.swift`; preserve selected-podcast and "Go to Podcast" navigation wiring when editing Inbox or Queue rows.
- The Inbox and Queue show compact podcast/episode/date rows. Inbox includes the existing download/play trailing glyph and download progress ring; Queue retains its queue-action layout. Do not add download text or controls to Queue episode rows.
- Derive the app accent from the current or most recently played podcast artwork. If artwork is unavailable or refreshed, fall back safely without blocking app state. Artwork refresh is available from a long press on the large artwork in the podcast detail view.
- Keep feed refresh coalesced and at most hourly, including manual and launch refresh; batch UI updates and keep feed refresh off the main actor.
- New episode notifications include podcast artwork where available, with a text-only fallback. Tapping a notification opens the corresponding episode detail screen in Inbox, including on cold launch. Back returns to Inbox. Preserve playback state and episode placement.
- Notification actions use the same SF Symbols as their corresponding `EpisodeAction` menu items. Preserve the order Download, Play Now, Play Next, Play Last and Archive.
- Existing paired devices must be able to synchronise subscriptions and retrieve monitoring coverage while awaiting APNs registration. Distinguish registered shows, successfully monitored shows and unknown coverage. Never display zero coverage solely because registration or synchronisation is pending.

## Transcripts and chapters

- Dynamic advertising can substantially change episode duration and chapter boundaries between downloads of the same episode. Never reuse chapter timings based solely on episode GUID. When comparing chapter generators, use the same downloaded audio and fully timestamped transcript from Shortcuts’ **Get Transcript** action. The player's **Copy Transcript** groups 30 segments into paragraphs and is unsuitable for precise boundary evaluation.
- Keep Speech transcription and Foundation Models classification on-device in `AnalysisService`. Save the timestamped transcript to the episode as soon as transcription finishes. The player's **Transcript** view and chapter retries must be able to use it even if classification fails.
- Prioritise preserving editorial speech when detecting skippable breaks. Ask the model for clearly evidenced Intro, Advert, Promotion and Outro ranges. All four are deselected unless enabled in **Settings › Chapter Defaults** for newly generated or imported chapters. Changing the defaults does not change saved selections. Playback follows each episode's selections without a separate advert override.
- Only expose selectable IDs from the current chunk. Validate marker endpoints against its real transcript segments and apply skips only to the matching download. Accept at most one Intro and one Outro, each supported by speech near its end of the episode. Group intervening speech locally as **Segment 1**, **Segment 2** and so on. When playback enters a deselected chapter, seek in one step to the start of the next selected chapter, passing over any further deselected chapters and gaps; if no selected chapter follows, mark the episode played.
- Checkpoint completed chunks. Use bounded retries for refusals and invalid model boundaries, keep unresolved speech playable, and continue with the remaining chunks. Report the reason and allow a targeted retry from the saved transcript. Keep model unavailability, rate limits and source or storage errors visible.
- The show's own merchandise plugs are Promotions. Hosts selling personal belongings, such as their cars, is editorial. A cold-open teaser before the welcome belongs to the Intro.
- Model output varies between runs on borderline boundaries. When the model repeatedly ignores a clear instruction, prefer a deterministic, tested correction in `ShortcutChapters.checkedChapters`, logged under ADJUSTED, over adding more prompt wording.

## Validation and tests

The shared Xcode scheme is `Podcasts`. See `README.md` for the simulator test command and physical-device validation steps. UI tests may launch the app with the Debug-only `UI_TESTING` argument, which seeds an in-memory fixture library and bypasses the hardware availability gate.

Log new state transitions through the `AppLog` loggers in `Podcasts/Shared/Diagnostics.swift` at `notice` level.

When asked to make code changes, do not automatically run tests. After completing the task, ask the user whether tests should be run and recommend whether testing is worthwhile.

## Git commits

Commit often, once per coherent change, unless the user says otherwise.
Follow the Git guidance in `~/Repos/AGENTS.md`. Review the diff, include only
your task changes, use a concise imperative subject and push only on request.
