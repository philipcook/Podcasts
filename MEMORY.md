# Repository memory

Read `~/Repos/MEMORY.md` for shared performance, Xcode, verification and handover
guidance. Read local `AGENTS.md` before editing, especially for the test policy.

## App and build

- **Podcasts** is a SwiftUI iPhone app with iOS 26 as its minimum deployment target. Its bundle identifier is `org.philipcook.Podcasts`; the visible app name is configured with the `APP_DISPLAY_NAME` build setting.
- The project is `Podcasts.xcodeproj`, with a shared `Podcasts` scheme. The Xcode project uses folder-synchronized groups for `Podcasts/`, `PodcastsTests/`, and `PodcastsUITests/`; new Swift files in those folders are included by the corresponding target automatically.
- The app uses Apple's frameworks and does not have third-party runtime dependencies. See `README.md` for setup, validation commands, platform constraints, and physical-device verification.
- Explicitly link `UserNotificationsUI.framework` in the `PodcastsNotification` target. Importing it in Swift alone previously produced blank expanded notifications despite successful builds. If this recurs, inspect the embedded extension with `otool -L` before changing the layout.

## Responsiveness

- Check large libraries, long feeds and scrolling during active playback.
  Pay particular attention to library scans in episode rows and repeated work
  in playback callbacks.

## Architecture

- `Podcasts/Models/Models.swift` defines the versioned SwiftData schema (`LibrarySchema`) and persisted podcast/episode state, including placement, queue order, download state, progress, transcript, chapters, and resumable analysis checkpoints.
- `Podcasts/App/AppStore.swift` is the `@MainActor` observable library coordinator. It owns feed refresh, subscriptions, episode placement and retention, downloads, playback, and analysis coordination. Keep shared lifecycle transitions here so context-menu, detail, and player actions behave consistently.
- `Podcasts/Services/EpisodeRules.swift` holds pure episode retention, playback-offset, and ad-skip policy. Unit tests cover boundary conditions.
- `Podcasts/Services/FeedService.swift` owns Apple catalog search, HTTP(S) feed fetching, URL validation, and RSS parsing. `AppStore` coalesces feed refreshes and rate-limits attempts. Feed requests are bounded and cancelable; secure redirects must not downgrade from HTTPS.
- HTTP-only podcast servers are intentionally supported. `Podcasts/Info.plist` relaxes App Transport Security, so feed and audio URL validation and HTTPS-downgrade blocking are security-relevant safeguards. Avoid tightening the transport policy or weakening URL/redirect checks without considering feeds that only serve HTTP.
- `Podcasts/Services/OPMLService.swift` handles size-limited OPML parsing and escaped export. Import is additive and idempotent; existing subscriptions/settings remain unchanged. `PodcastsTests/OPMLTests.swift` covers nested outlines, invalid/empty/oversized input, and round-trip escaping.
- `Podcasts/Services/DownloadManager.swift` persists download requests and uses a redirect-aware session for new transfers. Relaunch recovers staged audio or restarts unfinished requests. The legacy background session drains existing transfers. Task tokens reject stale callbacks.
- Every completed download queues chapter generation, including downloads requested while playing a streamed episode. Restoring a player alone does not download missing audio; legacy automatic-analysis opt-outs no longer apply.
- `Podcasts/Services/PlaybackController.swift` owns `AVPlayer`, background/remote playback, interruption handling, progress, and timestamp-aware chapter/ad seeking.
- `Podcasts/Services/AnalysisService.swift` coordinates on-device Speech transcription with Foundation Models generation. Chapter times are mapped from timestamped transcript segment IDs, not generated as free-form timestamps. Analysis chunks and results are validated and checkpointed so failed regeneration preserves published results. Ad intervals are only used against the exact analyzed download.
- `Podcasts/Features/` contains the five tab/player feature views; shared episode rows/actions and show-note presentation live in `Podcasts/Shared/EpisodeViews.swift`.
- `PodcastsWidget/` is the WidgetKit extension (small and medium **Now Playing** widget). `Podcasts/Services/WidgetPublisher.swift` observes `AppStore`, debounces, and writes `WidgetSnapshot` JSON plus artwork JPEGs to the `group.org.philipcook.Podcasts` container, reloading timelines only when the rendered state changes. `Podcasts/Shared/WidgetSnapshot.swift` and `WidgetIntents.swift` are compiled into both targets through a synchronized-group membership exception; the intents are `AudioPlaybackIntent`s that run in the app, and their widget copies compile out under `WIDGET_EXTENSION`.
- The current product scope is an iPhone app with CarPlay and a Home Screen widget. Watch, accounts/cloud sync, video, and bookmarks are not currently implemented features.

## Product and UI decisions

- Queue and Inbox rows use a compact three-line structure: podcast name, bold episode title, then publish date and remaining length. Queue's current-episode row uses the playback-progress fill; Inbox row padding is deliberately compact.
- Long-pressing an Inbox or Queue episode provides **Go to Podcast** and opens the existing podcast detail destination. Keep this wiring intact when changing `RootView.swift`.
- Inbox episode rows open episode details; download and playback actions remain available through episode actions. Episode-row download text and controls are not displayed in Queue.
- The Library is a three-column artwork grid. The podcast detail page has large centred artwork, bold podcast name, publisher, collapsed expandable description, All/Unplayed/Played filtering, and an episode search field.
- Long-pressing or using the refresh accessibility action on podcast artwork in the detail page forces artwork refresh. Missing artwork must be handled without disrupting the detail view or feed refresh.
- The app derives a runtime accent colour from the currently or most recently played podcast artwork. The exact extraction may be service/infrastructure work, but `AppStore.accentColor` is the shared UI tint source.
- The player keeps its controls horizontal and centred, exposes previous-chapter and existing timeline actions, and does not add a global Skip Ads toggle. Skip Ads belongs in per-podcast settings.
- Chapter classification uses fixed marker instructions in `AnalysisService`. The earlier editable starter prompt and separate editorial-title generation pass have been removed.
- Cloudflare Workers and D1 are used for optional RSS monitoring and APNs notifications. The deployed development Worker uses the APNs sandbox. Cloudflare chapter classification remains deferred. Retain on-device analysis and the existing ChatGPT via Shortcuts workflow. See `FeedMonitor/README.md` for deployment and configuration.
- Use Pocket Casts as the notification design reference. Keep collapsed alerts compact, with podcast and episode titles and thumbnail artwork. Expanded alerts retain small artwork alongside the titles and duration, followed by a divider and dynamically sized show notes. Avoid oversized artwork and unnecessary empty space.
- Settings › Notifications provides alphabetically sorted podcast rows with artwork, title, publisher and individual switches, plus bulk enable/disable actions and a selected-show count. Podcast Settings shares the same saved preference.
- Feed sync attempts are coalesced and remembered across launches, run at most once per hour, and must not make app launch or navigation sluggish. Manual refresh shares the same hourly/rate-limit and coalescing rules.
- OPML re-import is additive: it adds missing feeds and never overwrites an existing subscription's settings or duplicates a feed.

## Analysis reliability decisions

- `AnalysisCoordinator.prepareTranscript` saves timestamped speech and its download identity on the episode before checking model availability. The player can display it immediately. Retrying chapters against that download reuses the transcript.
- Each model request starts a fresh session. `MarkerRanges` contains only `first`, `last` (inclusive BODY segment IDs) and `kind` for each proposed marker. An empty list is valid. Neighbouring text gives context without selectable IDs. Swift validates ordered, non-overlapping ranges and fills the remaining speech as editorial.
- `EpisodeBookends` limits Intro and Outro to one eligible speech segment each. It checks for a spoken show opening or sign-off near the corresponding episode boundary. `AppStore` also uses it to repair implausible Intro/Outro markers in older results. Build 5 retains the `chapter-markers-v3\n` checkpoint prefix for compatible work.
- `ChapterGroup` creates the player's numbered **Segment** rows across chunk boundaries. Editorial and unclassified speech can share a row. Adjacent fragments of the same marker can share a toggle. `PlaybackController` checks the download identity and `EpisodeRules` evaluates the underlying intervals, so the gap between grouped fragments remains playable.
- Invalid marker boundaries and model refusals each allow up to two levels of splitting. Unresolved spans are checkpointed as playable with an `unclassifiedReason`. The episode reports **Partially classified** or **No sections classified**. **Retry Unclassified Sections** revisits those spans. If every span is unresolved, existing useful chapters for the same download are retained. Context overflow splits the input separately, while a rate limit pauses work at the checkpoint.

### Shortcut chapter import, 15 December 2026

- The **Generate Podcast Chapters** Shortcut (https://www.icloud.com/shortcuts/54ded643f6bf4e018f3f5bd8bb53bd6b) splits the transcript with a Match Text regex, sends each chunk and the previous chunk's last chapter to ChatGPT, then calls Import Chapters. The chunk size is 60,000 characters. At 120,000, a 76-minute episode was sent in one request and the model skipped instructions; at 30,000 it produced about 25 fragmented editorial chapters. The prompt is `prompts/Prompt.txt`, pasted into the Shortcut by hand, so prompt changes need no app build. The app parser relies on its Evidence line format.
- To diagnose chapter problems, enable **Settings › Chapters › Diagnostics › Record Analysis Log**, import, then use **Copy Analysis Log** in the player's Chapters sheet. It shows the RAW Shortcut output and the ADJUSTED, RECLASSIFIED AS ADVERTS, IMPORTED and UNMARKED ADVERT CUES sections.
- Auto Alex *S2 Ep51: The Science Behind Modern Headlight 'Blindness'…* (76:34, 1747 segments) is a regression check for host-read adverts. Correct breaks: BJ's 00:00.000–00:30.060; Intro, including a cold-open teaser, from 00:30.060; the hosts' merch plug from about 01:14.700 until 01:46.320 ("Anyway, should we get straight into it?"); Custodian 13:31.260–15:29.940; Shopify 48:35.700–49:50.340, with "So back to the podcast" at 49:50.340 starting the next chapter; Outro from about 76:05–76:09. "February is one of our sponsors" at 15:59 and the hosts selling their own cars at 24:03 are editorial.

### Cloudflare evaluation, 14 December 2026

- GPT-OSS 20B was evaluated against two fully timestamped on-device transcripts containing ten manually identified adverts and promotions. The supplied chapter lists detected eight breaks with seven exact boundaries. Cloudflare's dedicated two-pass detection identified all ten but achieved only three exact boundaries. Direct chapter generation could incorrectly skip almost three minutes of editorial material despite returning valid timestamps. Endpoint validation alone cannot establish classification accuracy. Retain `prompts/Prompt-3.txt` and the comparison scripts (`scripts/cloudflare_chapters.py` and `scripts/compare_chapters.py`) as references for future evaluations.
- A potential commercial architecture would retain on-device transcription and use a private Cloudflare Worker for chapter classification. The December 2026 experiment indicated approximately 600 Neurons per hour of audio for two-pass break detection, excluding title generation and retries. Recheck pricing before implementation. Potential future benchmarks include GPT-OSS 120B, Llama 3.3 70B and Qwen3 30B. Prioritise accurate advert boundaries and preservation of editorial speech when comparing models.

### Shetland pony episode investigation, 6 December 2026

- The attached iPhone's saved data for Matt Chorley's *How do you get a Shetland pony into a radio studio?* contained 814 speech segments and 637 chapter entries over 45:29. Of those entries, 508 were labelled Intro and 87 Outro, including editorial speech well into the episode. Six spans were declined. This episode is a useful check for false skips and excessive chapter counts.
- The later **Generating chapters 1 of 31** alert was a boundary-validation error after transcription. In the earlier code a second invalid response after splitting could abort the episode. The first chunk's prompt also exposed the episode's closing candidate, ID 813. The alert did not identify which endpoints the model returned or establish a usage limit.
- Build 5 restricts the prompt to eligible IDs and isolates invalid output. For a repeat failure, inspect the `ChapterAnalysis` log for the chunk, partition, BODY IDs and proposed ranges. The Release app and Debug test targets compiled. The regression tests and a signed build 5 rerun against this episode were outstanding at the end of the session. On the phone, check that processing passes chunk one, unresolved speech plays and confirmed skips stop before editorial speech resumes.

## Tests and verification

- Useful feed monitoring regression cases include The Story and Times Radio News Briefing for large public Acast feeds, Economist Podcasts for a publicly verifiable Acast access URL, and a Patreon subscription for private-feed exclusion. Use synthetic equivalents in automated tests.
- `PodcastsTests/PodcastTests.swift` covers feed parsing, library lifecycle/persistence, downloads, and analysis/chapter policies. `PodcastsTests/OPMLTests.swift` covers OPML. `PodcastsUITests/NavigationTests.swift` covers navigation, menu actions, and player/settings access.
- The Debug-only `UI_TESTING` launch argument seeds an in-memory library and bypasses Apple Intelligence hardware gating to enable deterministic UI tests. It does not validate real transcription or model output.
- Use the simulator test command in `README.md`. Apple Intelligence accuracy, background execution, and actual audio playback require a separate signed physical-device check.
- `LibraryTests.testPlayMovesPreviousCurrentToFrontAndPreservesProgress` checks that replacing the current episode preserves its progress and queues it without silently downloading when the show's auto-download is disabled. It uses offline state to avoid real network transfers.
