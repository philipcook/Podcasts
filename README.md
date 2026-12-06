# Podcasts

Native iPhone podcast player for iOS 26+, requiring an Apple Intelligence-capable iPhone.
Bundle identifier: `org.philipcook.Podcasts`.

## Open and run

Open `Podcasts.xcodeproj`, choose the shared **Podcasts** scheme, and select an iPhone.
For a physical device, select your development team in Signing & Capabilities.
The project uses Apple frameworks only; there are no third-party runtime dependencies.

The app requires Apple Intelligence-capable hardware. If Intelligence is disabled or its model
is still preparing, the app explains the condition and queues analysis until the model is ready.
The simulator can exercise the interface and deterministic tests, but is not evidence of
on-device model accuracy or background execution.

Change `APP_DISPLAY_NAME` in the app target's Debug and Release build settings to rename the
app. In-app branding reads the configured display name. Renaming does not change the bundle
identifier or persisted library.

## Features

| Tab | Behavior |
| --- | --- |
| Queue | Separate Now Playing and reorderable Up Next; rows show the podcast, episode title, publish date, and time left. The Now Playing row fills as playback progresses. |
| Inbox | Newest episodes first with the podcast, episode title, publish date, time left, and available file size; episode details, show notes, download and queue actions. |
| Library | Subscribed-show artwork grid; podcast details with large centred artwork, publisher, expandable description, episode search and All/Unplayed/Played filters; per-podcast download/playback/retention settings. |
| Search | Apple's public podcast search API and validated direct HTTP(S) RSS subscriptions. |
| Settings | Editable, persisted chapter-generation prompt. |

In Queue and Inbox, long-press an episode and choose **Go to Podcast** to open its show page.

A persistent mini-player opens the full player. The player includes seeking, rewind 30 seconds,
forward 60 seconds, previous chapter, next episode, chapters, transcript, and Up Next.
Background audio, Now Playing metadata, interruptions, and remote controls use Apple's media APIs.

### Episode lifecycle

- Subscribing seeds only the latest existing episode into Inbox; older feed episodes remain in Library.
- Newly discovered episodes enter Inbox. Refresh preserves queue, archive, played, and progress state.
- Feed sync runs at most once per hour, including manual refresh, reopening, and background tasks.
  Attempts are remembered across launches, even if a feed fails. Concurrent refreshes share one job.
  Network/feed parsing and audio-file checks run off the UI thread; library updates are applied
  in small batches so navigation and playback remain available while refreshing.
- Play replaces Now Playing and moves the previous episode to the front of Up Next.
- Play Next/Last move an episode without duplicates and do not interrupt current playback.
- Archive removes an episode from active lists and deletes its download, retaining metadata/progress.
- Mark as Played additionally sets its played status. Completion and Next Episode mark played,
  delete local audio, and advance automatically.
- Inactivity uses last playback activity, or arrival if never played. Episode limits keep the newest
  active Inbox/Up Next episodes. Now Playing is excluded from both rules, including while paused.
- Defaults: Auto Download off; Skip Ads on; Skip First/Last zero; Inactive Episodes Never; Episode Limit No Limit. Existing podcasts retain the previous global Skip Ads setting until individually changed.
- Auto Download covers eligible active episodes, not the historical back catalog.
- OPML import is additive and idempotent: it adds missing feeds, skips duplicates, and leaves
  existing subscriptions unchanged.

### Transcription, chapters, and ads

Completed downloads automatically queue analysis. **Generate Chapters** downloads audio if needed.
Apple Speech's `SpeechTranscriber` and `SpeechAnalyzer` produce time-indexed transcription;
Apple's on-device Foundation Models language model produces topic chapters and Intro, Advert,
Promotion and Outro markers. The classifier is instructed to keep mixed or uncertain passages as editorial content.
Audio and transcripts are not sent to third-party AI services.

The editable **Chapter Prompt** in Settings customizes editorial topics and titles, not the marker rules.
Blank prompts and prompts over 5,000 characters are rejected visibly. Prompt changes apply to
new generation; existing chapters change when regenerated.

Long transcripts are split into bounded passages/chunks with neighboring context and fresh
model sessions. Each chunk uses the last accepted chapter as a hint to keep a topic's title
consistent across boundaries. Context overflow retries smaller chunks. Output references real speech segment
IDs, not invented times, and must cover each chunk without gaps or conflicting overlaps.
Long recordings checkpoint transcription every five minutes of audio. Completed transcript and chapter work is checkpointed. Failed regeneration preserves previous published
chapters and transcript.

Markers are excluded from playback by default on the exact downloaded audio analyzed, unless
Skip Ads is already off for that podcast. In Chapters, turn on a marker to include it in playback,
or tap its title to replay it once. Regeneration replaces the markers and their selections.

If Apple Intelligence refuses a section, usually because of a sensitive topic, the app retries
smaller pieces. Any section it still refuses becomes a “Not classified” content chapter that is
never skipped, and the episode shows a warning. Rate limits and busy states are not failures.
Analysis keeps its progress and resumes automatically about a minute later.
Redownloading or streaming a different version does not inherit old skip timestamps.
AI classification is fallible: structural validation does **not** prove that a passage is safe to skip.

### Platform constraints

- Download requests persist across launches. New transfers validate each redirect and can pause while iOS suspends the app. After termination, unfinished transfers restart and completed files awaiting validation are recovered. Analysis/refresh use system-managed
  background tasks and foreground reconciliation; iOS does not guarantee immediate processing
  or exact archive deadlines. Background analysis requests power-connected execution.
- Unsupported languages, missing speech assets, unavailable models, invalid feeds, storage errors,
  and failed generation have visible error/retry states.
- Direct feeds and audio enclosures may use HTTP or HTTPS. App Transport Security is relaxed to
  support HTTP-only podcast servers; prefer HTTPS because HTTP traffic can be observed or modified
  in transit. Feed and download code accepts only HTTP(S) URLs and blocks HTTPS-to-HTTP redirects.
- Show notes use a script-disabled, nonpersistent web view with a restrictive content policy.
  HTTPS links open externally; embedded remote resources do not load.
- Local storage only: no account/sync, CarPlay, Watch app, video, bookmarks, or speed controls.
- App Store distribution still requires production signing and final icon/branding.

## Validation

Run the app's unit/service and UI tests on an installed iPhone simulator:

```sh
xcodebuild -project Podcasts.xcodeproj -scheme Podcasts \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
```

Tests use local feed fixtures, isolated SwiftData stores, and deterministic analysis policies.
The Debug-only `UI_TESTING` launch argument creates an in-memory fixture library and bypasses
the hardware gate for UI navigation; it is not supported in Release builds.

Before treating AI and background behavior as release-ready, use a signed build on a compatible
physical iPhone with Apple Intelligence enabled:

1. Subscribe through catalog search and a direct RSS URL, refresh, and verify new episodes.
2. Download a short known audio sample, generate transcript/chapters, and compare timestamps
   against the audio. Also analyze a long episode and test interruption/resumption.
3. Use independently annotated sponsor/ad samples; record missed ads, false skips, and boundary
   error in seconds. Do not infer accuracy from model completion or unit-test success.
4. Verify skip toggling and replay, changed downloaded media, chapter seeking, queue progression,
   lock-screen controls, headphones disconnect, phone interruptions, and background audio.
5. Verify download completion while backgrounded, app termination/relaunch reconciliation, storage
   errors, unavailable model/language states, and retention with a paused current episode.

Physical-device AI quality and system-managed background behavior require separate device validation.
