# Podcasts

Native iPhone podcast player for iOS 26+, requiring an Apple Intelligence-capable iPhone.
Bundle identifier: `org.philipcook.Podcasts`.

## Open and run

Open `Podcasts.xcodeproj`, choose the shared **Podcasts** scheme, and select an iPhone.
For a physical device, select your development team in Signing & Capabilities.
The project uses Apple frameworks only; there are no third-party runtime dependencies.

For a connected iPhone with Developer Mode enabled, run `scripts/install-release-testing.sh`
to incrementally build and install the development-signed Release app without an archive or IPA.
If multiple iPhones are connected, set `DEVICE` to the desired device's UDID. The build uses
the project's signing settings and must be reinstalled when its provisioning profile expires.

The app requires Apple Intelligence-capable hardware. If Intelligence is disabled or its model
is still preparing, the app explains the condition and queues analysis until the model is ready.
The simulator can exercise the interface and deterministic tests, but is not evidence of
on-device model accuracy or background execution.

Change `APP_DISPLAY_NAME` in the app target's Debug and Release build settings to rename the
app. In-app branding reads the configured display name. Renaming does not change the bundle
identifier or persisted library.

App wording follows the iOS app language where regional English differs (for example, **Analyse**
in British English and **Analyze** in US English). Podcast content stays in its original language.

## Features

| Tab | Behavior |
| --- | --- |
| Queue | Separate Now Playing and reorderable Up Next; rows show the podcast, episode title, publish date, and time left. Toolbar controls sort and whether playback continues. The Now Playing row fills as playback progresses. |
| Inbox | Unplayed episodes placed in Inbox; episode details, show notes, download and queue actions. |
| Someday | Episodes saved for later, with the same context-menu actions as Queue. |
| Library | Subscribed-show artwork grid; Search toolbar glyph opens Apple's public podcast search and validated direct HTTP(S) RSS subscriptions; podcast details with large centred artwork, publisher, expandable description, episode search and All/Unplayed/Played filters; per-podcast download/playback/retention settings. |
| Settings | Playback preferences, **Swipe Actions**, subscription import/export, automatic chapter analysis, **Chapter Defaults**, **Chapters from Shortcut**, the chapter queue, **Shake to Debug**, and app version. |

In Queue, Inbox, and Someday, long-press an episode and choose **Go to Podcast** to open its show page.
Choose **Move to Someday** from a Queue, Inbox, or Library episode menu to save it for later.

**Settings › Swipe Actions** configures short and long swipes in each direction separately for Queue,
Inbox, Someday and Library episode rows. All actions are off by default. A short swipe reveals the
available action buttons; a full swipe performs the configured long-swipe action. Actions unavailable
for an episode are hidden. Library settings apply to podcast episode lists opened from any tab.
To reorder **Up Next**, touch and hold an episode row, then drag it to its new position.
Queue, Inbox and Someday default to newest publication date first; each toolbar's Sort button
switches its remembered direction. Queue follows this order for playback. A manual move or
Play Next/Last creates a custom queue order until Sort is tapped again.
Episode list rows use a consistent height that scales with Dynamic Type. Titles are limited
to two lines with trailing truncation, and the text block is vertically centred. Podcast-detail
episode rows use the same podcast, episode and date/duration layout without repeated artwork.
Library badges share cached unplayed counts, including archived episodes, and update when
episodes are added, removed or marked played/unplayed. Podcast episode lists load only when opened.
Artwork is downsampled off the main thread to its displayed size, cached in memory, and retained in a bounded disk cache for scrolling and later launches. Refreshing artwork replaces cached copies.

**Settings › Background** independently selects None, Artwork, Gradient or Color Wash for
Now Playing, episode, podcast and mini-player backgrounds. Gradient and Color Wash use the
podcast artwork's colour; existing Accent selections become Color Wash.

The mini-player stays above the tab bar while an episode is in Now Playing. Tap its artwork or title
to open the full player. Full player controls (previous chapter, rewind,
play/pause, forward, and next chapter) sit between the seek bar and the bottom
row with **Chapters**, **Transcript**, and **Up Next**. Chapter generation status is shown in detail views.
**Settings › Playback** sets the rewind and forward intervals independently (30 and 60 seconds by
default). The player, mini-player forward button, and remote time skips use the same intervals.
**Headphone Controls** chooses between time skips and chapter navigation.
Background audio, Now Playing metadata, interruptions, and remote controls use Apple's media APIs.
Chapter controls navigate selected chapter groups on matching downloaded audio; they are unavailable
without a usable selection. Previous restarts the first selected chapter when there is no earlier one.
Next from the final selected chapter marks the episode played and follows Queue's **Continue Playing** control.
Outside a selected chapter, Next seeks the next selected chapter if there is one; otherwise it is disabled.
Deselected chapters are not chapter-navigation targets.

### Episode lifecycle

- Subscribing adds existing feed episodes to Inbox.
- Newly discovered episodes appear in Inbox. Refresh preserves queue, Someday, archive, played, and progress state.
- Feed sync runs at most once per hour, including manual refresh, reopening, and background tasks.
  Attempts are remembered across launches, even if a feed fails. Concurrent refreshes share one job.
  Network/feed parsing and audio-file checks run off the UI thread; library updates are applied
  in small batches so navigation and playback remain available while refreshing.
- Play replaces Now Playing and moves the previous episode to the front of Up Next.
- Play Next/Last move an episode without duplicates and do not interrupt current playback.
- Moving an undownloaded episode to Up Next starts a download regardless of Auto Download.
- Move to Someday preserves unplayed progress and existing analysis, starts any needed download
  regardless of Auto Download, and follows the same analysis preference as other downloads.
  Saved episodes stay out of Inbox and Queue until moved or played, and are exempt from automatic
  inactivity and episode-limit archiving.
- Archive removes an episode from active lists and deletes its download, retaining metadata and progress in Library. Use Move to Inbox or Mark as Unplayed to restore it.
- Mark as Played additionally sets its played status. Completion and Next Chapter from the final selected chapter mark played,
  delete local audio, and advance when Queue's **Continue Playing** is on (the default).
  Turn it off in the Queue toolbar to stop and leave the rest of the queue in place. The former
  Settings preference resets to on when upgrading; subsequent choices are remembered.
- Inactivity uses last playback activity, or arrival if never played. Episode limits keep the newest
  active Inbox/Up Next episodes. Archived episodes are not active for retention or automatic downloads.
  Now Playing is excluded from both rules, including while paused.
- Defaults: Auto Download off; Skip First/Last zero; Inactive Episodes Never; Episode Limit No Limit.
- Auto Download downloads newly received Inbox episodes for that podcast. Turning it on does not
  download episodes already in Inbox; moving an episode to Inbox also follows the setting.
- OPML import is additive and idempotent: it adds missing feeds, skips duplicates, and leaves
  existing subscriptions unchanged.

### Transcription, chapters, and ads

**Settings › Chapter Analysis › Automatically Analyze Downloads** is on by default. In **Podcast
Settings › Analyze Downloads**, each show can follow the app default or override it. Turning off
automatic analysis prevents new automatic jobs without changing saved chapters or jobs already
queued. **Generate Chapters** and explicit Shortcut requests still work on demand and download
audio if needed.
Apple Speech saves the timestamped transcript to the episode as soon as transcription finishes.
Open **Transcript** in the player to read it while chapters are being generated, while Apple
Intelligence is unavailable, or after a chapter error. Tapping a timestamp requires the matching download.
Tap the copy icon at the top of **Transcript** to copy the full text with timestamps.
Long recordings checkpoint transcription every five minutes of audio.

Apple Intelligence first identifies clearly evidenced Intro, Advert, Promotion and Outro ranges
using real transcript segment IDs. Swift validates the ranges and keeps the rest as editorial speech.
The app accepts at most one Intro and one Outro, each tied to a recognisable spoken opening or sign-off near the corresponding end of the episode. Speech between markers appears as Segment 1, Segment 2 and so on, including in previously analysed episodes. The app numbers these locally. There is no model request for editorial titles. Adjacent marker fragments can share one row and toggle, while playback skips only the validated intervals.
 Each request uses a fresh session and bounded
transcript input. On iOS 26.4 and later the app also counts the instructions, prompt and schema
against the model's context window and reserves space for the response.

All four marker types are deselected initially; editorial and unclassified speech is selected.
In **Settings › Chapter Defaults**, turn on Intro, Advert, Promotion or Outro to include that type
in playback for newly generated or imported chapters. Changing these defaults does not alter saved
chapter selections.
Use the chapter checkboxes on the episode page or in the player's **Chapters** sheet to choose what plays.
Excluding editorial speech requires a matching transcript and skips only its speech intervals, not gaps.
The player dims chapters that have ended at the current playback position. Tap any chapter title
to replay it once. To hear adverts, turn on **Advert** in **Chapter Defaults** for future chapters,
or select the advert chapters in an existing episode.

Generation checkpoints each completed chunk. If Apple Intelligence declines a span or returns invalid
marker boundaries, the app tries smaller pieces, splitting up to twice. Unresolved speech is included
by default and generation continues. The episode reports refusals and invalid boundaries separately.
**Retry Unclassified Sections** revisits the unresolved spans using the saved transcript. If no span
can be classified, the app keeps existing useful chapters for the same download. Rate limits pause chapter generation and keep its checkpoint.
Redownloading or streaming a different version does not inherit old skip timestamps.
AI classification is fallible: structural validation does **not** prove that a passage is safe to skip.

### Playback Shortcuts

Touch and hold the app icon on the Home Screen and choose **Play** to resume the current
episode, or start the first episode in Up Next when none is selected. While playing, choose **Pause** instead.

The app provides these actions in Shortcuts without opening its interface:

- **Get Current Episodes**: returns a list containing the Now Playing episode, including while
  paused, or an empty list if none is selected. Its properties are **Episode Title**, **Podcast Title**,
  **Publisher**, **Episode URL** (audio URL), **Published Date**, **Duration Seconds** (when known),
  **Playback Position Seconds**, and **Show Notes** (as supplied by the feed).
- **Get Playback Info**: returns true when playing, otherwise false.
- **Get Queue Count**: returns the number of **Up Next** episodes, excluding Now Playing.
- **Play or Pause**: toggles the current episode's playback. With no current episode, it plays
  the first episode in Up Next; an empty queue reports an error.

### Chapters from a Shortcut

Turn on **Settings › Chapters from Shortcut** to use a cloud model, such as ChatGPT through the
Shortcuts **Use Model** action, instead of on-device classification. Downloads are still transcribed
on the iPhone, but the app does not classify them. Downloads with automatic analysis enabled, and
episodes requested with **Generate Chapters**, join a persistent FIFO queue. The app posts one silent notification
titled **Transcript Available** at a time after its transcript is ready, whose text is the episode's audio URL. Allow notifications
for the app so these can be delivered. A successful **Import Chapters** advances the queue.

**Settings › Chapter Queue** shows one row per episode as its on-device and Shortcut work progresses. If a Shortcut
does not return, use **Retry** or **Skip** on its active job. These controls cannot cancel a Shortcut
already running, so an earlier run may overlap. Turning off Shortcut chapters pauses dispatch until
the setting is enabled again.

The app also provides two chapter Shortcuts actions:

- **Get Transcript** (Episode URL, Transcribe If Necessary): returns a `Transcript` with **Text** (one
  `mm:ss.mmm text` line per sentence; minutes are not wrapped into hours), **Status** (Ready or
  Pending) and **Retry After Seconds**. If necessary it downloads and transcribes the episode, waiting
  about 24 seconds before returning Pending, because Shortcuts stops actions after about 30 seconds.
- **Import Chapters** (Chapters, Episode URL): replaces the episode's chapters with lines such as
  `04:15 Topic`, `1:02:03 Outro` or `09:40 Advert: Squarespace`, and returns the number imported.
  Other lines are ignored. Titles starting `Advert:`/`Sponsor:`, `Promotion:`, or exactly `Intro` or
  `Outro` become markers that follow **Chapter Defaults**. Each time snaps to the transcript segment that
  starts in that second (or the nearest one). Import fails if the transcript is not from the current download.

Leaving the Episode URL empty uses the episode that is playing. Suggested Shortcut:

1. Automation: **When I get a notification** from the app with title **Transcript Available**, run
   immediately. Pass the notification's body to **Get URLs from Input**.
2. **Repeat** up to 30 times: **Get Transcript** for the URL; if Status is Pending, **Wait** for Retry After
   Seconds, otherwise stop repeating.
3. **Use Model** with the chapter prompt followed by the transcript's Text.
4. **Import Chapters** with the model's response and the same URL.

Imported chapters keep their titles instead of being grouped into numbered segments.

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
- Local storage only: no account/sync, Watch app, video, bookmarks, or speed controls.
- App Store distribution still requires production signing and final icon/branding.

### CarPlay

CarPlay opens to **Queue**, with **Inbox** and **Someday** available alongside it. Select an
episode to play it in Apple's **Now Playing**. CarPlay prefers a readable download, otherwise
it streams through the same player as the iPhone. Both screens use the same queue, progress,
and saved chapter skip rules. Episode rows display podcast artwork. Now Playing provides
previous and next chapter, chapter browsing, and mark as played; chapter seeking requires
the matching downloaded audio. Connecting doesn't start playback. Manage subscriptions,
downloads, queue order, and chapter selections on iPhone.

The app's signing entitlements include `com.apple.developer.carplay-audio`. To run the
CarPlay interface, [request Apple's CarPlay Audio entitlement](https://developer.apple.com/contact/carplay/)
for `org.philipcook.Podcasts`. After approval, enable **CarPlay Audio App** on that App ID,
generate a matching development provisioning profile, and configure the iPhone build to use it per
[Apple's signing instructions](https://developer.apple.com/documentation/carplay/preparing-your-ios-app-for-carplay-development).
With iOS 27 and later, install the signed build on a connected iPhone and open CarPlay
Simulator from Xcode's Device Hub.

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

With a CarPlay-enabled build, verify cold launch with the phone locked after first unlock,
one-tap playback, queue changes in both directions, offline downloaded playback, and an
unavailable stream. Check narrow and wide displays, touch and rotary input, and reconnection
without autoplay. Verify audio routing, interruptions, and steering-wheel controls in a
compatible car or head unit before release.

### Debug reports and logs

Turn on **Settings › Shake to Debug**, then shake the iPhone when something looks wrong. Add a
note and tap **Save**. The app saves `report.md` (your note plus app, playback and queue state),
`screenshot.png` (the screen before the sheet opened) and `log.txt` (this launch's app log) to
`Documents/Debug Reports/<date time>/`. Reports appear in Files › On My iPhone › Podcasts and in
Finder's iPhone › Files tab.

Copy reports to `~/Downloads/Podcasts Debug Reports` (override with `DEST`):

```sh
scripts/pull-debug-reports.sh               # connected iPhone (or DEVICE=<udid|name>)
scripts/pull-debug-reports.sh --simulator   # booted simulator
```

App logs use the `org.philipcook.Podcasts` subsystem through `AppLog` (Library, Feeds,
Playback, Downloads, Chapters, UI) and `ChapterAnalysis`. Key state transitions log at `notice` level so
they persist. Stream them live with
`log stream --predicate 'subsystem == "org.philipcook.Podcasts"'` for the simulator, or Console.app
for a device. In Debug builds, the `SIMULATE_SHAKE` launch argument opens the report sheet
without a physical shake.
