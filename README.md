# Podcasts

Native iPhone podcast player for iOS 26+ with a watchOS 26+ playback remote.
Bundle identifier: `org.philipcook.Podcasts`.

## Open and run

Open `Podcasts.xcodeproj`, choose the shared **Podcasts** scheme, and select an iPhone.
For a physical device, select your development team in Signing & Capabilities.
The project uses Apple frameworks only; there are no third-party runtime dependencies.

For a connected iPhone with Developer Mode enabled, run `scripts/install-release-testing.sh`
to incrementally build and install the development-signed Release app without an archive or IPA.
If multiple iPhones are connected, set `DEVICE` to the desired device's UDID. The build uses
the project's signing settings and must be reinstalled when its provisioning profile expires.

Playback works independently of Apple Intelligence. Native model classification requires compatible hardware. If Intelligence is disabled or its model
is still preparing, the app explains the condition and queues analysis until the model is ready.
The simulator can exercise the interface and deterministic tests, but is not evidence of
on-device model accuracy or background execution.

Change `APP_DISPLAY_NAME` in the app target's Debug and Release build settings to rename the
app. In-app branding reads the configured display name. Renaming does not change the bundle
identifier or persisted library.

App wording follows the iOS app language where regional English differs (for example, **Analyse**
in British English and **Analyze** in US English). Podcast content stays in its original language.

## Apple Watch

The shared Podcasts scheme embeds PodiumWatch and PodiumWatchWidget. Use the same
development team for all targets. The two Watch targets share the existing
`group.org.philipcook.Podcasts` App Group on the Watch. WatchConnectivity carries
commands and playback information between the devices. The iPhone owns all audio
and library state. The Watch has no download or streaming mode.

Open Podium on a paired Watch to control Now Playing. Turn the Crown for iPhone
volume, tap a skip button for the configured interval, hold it for a chapter jump,
or tap the chapter title to choose a selected chapter. Swipe left to play an item
from Up Next. Add the circular complication for quick access or the rectangular
Smart Stack widget for the episode and a play/pause action that opens the remote.

For device validation, try a locked iPhone with headphones, a pause and resume
from the widget, Double Tap, and Crown scrolling in both lists. Check that a hold
sends just one chapter command, that an episode change invalidates stale commands,
and that reconnecting after moving out of range never replays missed taps.
Check the player on a smaller Watch and with larger text as well as on Ultra.

## Features

| Tab | Behavior |
| --- | --- |
| Queue | Separate Now Playing and reorderable Up Next; rows show the podcast, episode title, publish date, and time left. Toolbar controls sort and whether playback continues. The Now Playing row fills as playback progresses. |
| Inbox | Unplayed episodes placed in Inbox; episode details, show notes, download and queue actions. |
| Someday | Episodes saved for later, with the same context-menu actions as Queue. |
| Library | Subscribed-show artwork grid; Search toolbar glyph opens Apple's public podcast search and validated direct HTTP(S) RSS subscriptions; podcast details with large centred artwork, publisher, expandable description, episode search and All/Unplayed/Played filters; per-podcast download/playback/retention settings. |
| Settings | Playback preferences, **Swipe Actions**, subscription import/export, automatic chapter analysis, **Chapter Defaults**, **Chapters from Shortcut**, the chapter queue, and app version. |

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
Episode lists reuse their filtered, sorted results until membership or ordering changes.
Inbox date sections are grouped in one pass, and retention checks inspect active episodes
rather than the archived back catalogue when applying queue and Inbox actions.
Episode list rows use a consistent height that scales with Dynamic Type. Titles are limited
to two lines with trailing truncation, and the text block is vertically centred. Podcast-detail
episode rows use the same podcast, episode and date/duration layout without repeated artwork.
Library badges share cached unplayed counts, including archived episodes, and update when
episodes are added, removed or marked played/unplayed. Podcast episode lists load only when opened.
Artwork is downsampled off the main thread to its displayed size, cached in memory, and retained in a bounded disk cache for scrolling and later launches. Refreshing artwork replaces cached copies.
Controls and accent-coloured labels follow the current or most recently played podcast's
artwork colour, including Settings picker values when playback switches podcasts.

**Settings › Appearance › Backgrounds** independently selects None, Artwork, Gradient or Color Wash for
Now Playing, episode, podcast and mini-player backgrounds. Artwork dims bright areas of the
blurred background to keep white text and controls readable, with extra dimming when Increase
Contrast is on. The cover itself stays unchanged. Gradient and Color Wash use the
podcast artwork's colour; existing Accent selections become Color Wash.

The mini-player stays above the tab bar while an episode is in Now Playing. Tap its artwork or title
to open the full player. Both players have rewind, play/pause and forward controls.

The full player's bottom toolbar starts with Share Episode, Move to Inbox, Archive and Mark Played.
Open **… › Customise Toolbar** and drag actions into your preferred order. The first four appear
as icons on every player tab. The remaining actions stay in **…** in the order you chose.
Your order is saved on this device.

Tap rewind or forward to skip by the intervals set in **Settings › Playback** (30 and 60 seconds
by default). Remote time skips use the same intervals.
Hold forward to go to the next selected chapter or finish the episode from the last selected chapter.
Hold rewind to restart the current chapter. Hold again within three seconds, or while at the
chapter start, to go to the previous selected chapter. VoiceOver offers chapter actions on both skip buttons.
**Headphone Controls** chooses between time skips and chapter navigation.
The full player shows the current chapter below the episode title when matching chapters are available.
**Show Chapter Title in Mini-Player** is off by default; when enabled, the current chapter replaces
the episode title in the mini-player, Now Playing widget, system media controls and CarPlay.
The episode title remains visible when playback is outside a matching chapter.
Background audio, Now Playing metadata, interruptions, and remote controls use Apple's media APIs.
Chapter controls navigate selected chapter groups on matching downloaded audio; they are unavailable
without a usable selection. Previous restarts the first selected chapter when there is no earlier one.
Next from the final selected chapter marks the episode played and starts the next playable episode in Up Next.
Outside a selected chapter, Next seeks the next selected chapter if there is one; otherwise it is disabled.
Deselected chapters are not chapter-navigation targets.

### Adding a podcast by URL

Library search accepts an RSS feed or Apple Podcasts show link. The preview lists all
supported episodes, newest first. Tap **Subscribe** to add the show or **Done** to leave
the library unchanged.

To share links from Safari or Apple Podcasts, create a shortcut with **Show in Share Sheet**
enabled. Set it to receive URLs and pass **Shortcut Input** to Podium’s **Add Podcast by URL**
action. Sharing an Apple Podcasts episode link opens the parent show.

Other apps can open `podium://subscribe?url=https%3A%2F%2Fexample.com%2Ffeed.xml`.
Percent-encode the entire nested URL, including any query parameters. The existing
`org.philipcook.podcasts` scheme also accepts the same subscribe route. Links using
`feed://` or `podcast://` default to HTTPS. For an HTTP-only feed, pass the explicit
HTTP URL through the subscribe route. Avoid publishing links containing private feed tokens.

### Episode lifecycle

- Subscribing adds the newest existing episode to Inbox and keeps the back catalogue in Library.
- Newly discovered episodes appear in Inbox. Refresh preserves queue, Someday, archive, played, and progress state.
- Feed sync runs at most once per hour, including manual refresh, reopening, and background tasks.
  Attempts are remembered across launches, even if a feed fails. Concurrent refreshes share one job.
  Network/feed parsing and audio-file checks run off the UI thread; library updates are applied
  in small batches so navigation and playback remain available while refreshing.
- Play replaces Now Playing and moves the previous episode to the front of Up Next.
- Play Next/Last move an episode without duplicates and do not interrupt current playback.
- Moving an undownloaded episode to Up Next starts a download regardless of Auto-Download.
- Move to Someday preserves unplayed progress and existing analysis, starts any needed download
  regardless of Auto-Download, and follows the same analysis preference as other downloads.
  Saved episodes stay out of Inbox and Queue until moved or played, and are exempt from automatic
  inactivity and episode-limit archiving.
- Archive removes an episode from active lists and deletes its download, retaining metadata and progress in Library. Use Unarchive, Move to Inbox or Mark Unplayed to restore it.
- Mark Played additionally sets its played status. Archive and Mark Played on Now Playing advance to the next queued
  episode, as do completion and Next Chapter from the final selected chapter. Completion marks played and deletes local
  audio. The End of Episode sleep timer stops playback instead of advancing. Offline, playback continues with the first
  readable download in queue order. If none is available, playback stops and the remaining episodes stay queued.
  Turn it off in the Queue toolbar to stop and leave the rest of the queue in place. The former
  Settings preference resets to on when upgrading; subsequent choices are remembered.
- Inactivity uses last playback activity, or arrival if never played. Episode limits retain queued episodes
  in queue order before Inbox episodes, where they keep the newest. Archived episodes are not active for
  retention or automatic downloads.
  Now Playing is excluded from both rules, including while paused.
- Auto-Archive Filters (per podcast) match episode titles by Begins With, Ends With, Contains or Is Exactly,
  ignoring case and accents. Matching new episodes are archived on arrival and never auto-downloaded; adding
  a filter also archives matching Inbox episodes, leaving Queue, Someday and Now Playing alone. The daily
  count appears as Auto-Archived by Filters in Settings › Listening Stats.
- Defaults: Auto-Download off; Skip First/Last zero; Inactive Episodes Never; Episode Limit No Limit; no Auto-Archive Filters.
- Auto-Download downloads newly received Inbox episodes for that podcast. Turning it on does not
  download episodes already in Inbox. Moving an episode to Inbox also follows the setting.
  Turning it off cancels outstanding automatic Inbox downloads recorded by this version.
  Manual requests, Queue and Someday moves and existing audio are preserved. Playing an episode
  requests a download for chapter generation; player restoration alone does not.
  The filled download icon in Inbox indicates a local copy. Some feeds omit the file size.
- Settings › Notifications selects shows for new episode alerts. Individual Podcast Settings
  use the same switch. All shows start selected. Feed Monitoring and New Episode Alerts
  must be enabled for delivery. Muting a show leaves feed refresh and chapter automation alone.
  Episode banners show the podcast and episode titles with a cover when available.
  Expand for duration, a show notes preview and Download, Play Now, Play Next, Play Last
  and Archive actions. Tap the banner to open episode details in Inbox.
- OPML import is additive and idempotent: it adds missing feeds, skips duplicates, and leaves
  existing subscriptions unchanged.

### Transcription, chapters, and ads

Every completed download is queued for chapter generation. **Generate Chapters** and explicit
Shortcut requests also work on demand and download audio if needed.
Apple Speech saves the timestamped transcript to the episode as soon as transcription finishes.
Open **Transcript** in the player to read it while chapters are being generated, while Apple
Intelligence is unavailable, or after a chapter error. With the matching download loaded, the
current spoken passage stays centred as the text scrolls and a single highlight flows between
passages (animations are disabled with Reduce Motion). The reading view has no timestamps.
Tap a passage to seek; manually
scrolling pauses following until **Resume Following** is selected. The native iOS search bar finds
text without changing playback, and search results remain available when following resumes.
Highlighting follows speech passages rather than individual words. Tap **Copy Transcript** to copy the full
text with the existing paragraph timestamps. A transcript remains readable and searchable if
its audio does not match, but following and seeking are unavailable.
Long recordings checkpoint transcription every five minutes of audio.

Apple Intelligence first identifies clearly evidenced Intro, Advert, Promotion and Outro ranges
using real transcript segment IDs. Swift validates the ranges and keeps the rest as editorial speech.
The app accepts at most one Intro and one Outro, each tied to a recognisable spoken opening or sign-off near the corresponding end of the episode. Speech between markers appears as Segment 1, Segment 2 and so on, including in previously analysed episodes. The app numbers these locally. There is no model request for editorial titles. Adjacent marker fragments can share one row and toggle, while playback skips only the validated intervals.
 Each request uses a fresh session and bounded
transcript input. On iOS 26.4 and later the app also counts the instructions, prompt and schema
against the model's context window and reserves space for the response.

All four marker types are deselected initially; editorial and unclassified speech is selected.
In **Settings › Chapters › Chapter Defaults**, choose **Include**, **Skip** or **Skip If Shorter Than…**
for Intro and Outro independently. Enter a positive number of whole seconds. With a 30-second limit,
a 29-second intro is skipped and a 30-second intro plays. Turn on Advert or Promotion to include those
chapters. Override each rule in a podcast’s **Playback Preferences**, or choose **App Default** to
follow the app-wide setting. Changes apply to newly generated or imported chapters and leave saved
selections unchanged.
Use the chapter checkboxes on the episode page or in the player's **Chapters** sheet to choose what plays.
Excluding editorial speech requires a matching transcript and skips only its speech intervals, not gaps.
The player dims chapters that have ended at the current playback position. Tap any chapter title
to replay it once. To hear adverts, turn on **Advert** in **Chapter Defaults** for future chapters,
or select the advert chapters in an existing episode.

Generation checkpoints each completed chunk. If Apple Intelligence declines a span or returns invalid
marker boundaries, the app tries smaller pieces, splitting up to twice. Unresolved speech is included
by default and generation continues. The episode reports refusals and invalid boundaries separately.
An advert or promotion range longer than three minutes is treated as an invalid boundary.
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
  **Publisher**, **Episode ID**, **Episode URL** (audio URL), **Published Date**, **Duration Seconds**
  (when known), **Playback Position Seconds**, and **Show Notes** (as supplied by the feed). Episode
  results can be passed to other episode actions.
- **Get Playback Info**: returns true when playing, otherwise false.
- **Get Queue Count**: returns the number of **Up Next** episodes, excluding Now Playing.
- **Play or Pause**: toggles the current episode's playback. With no current episode, it plays
  the first episode in Up Next; an empty queue reports an error.
- **Resume Playback**: resumes Now Playing or starts the first playable episode in Up Next.
- **Pause Playback**: pauses without changing the current episode or queue.
- **Find Episodes**: searches titles in Inbox, Up Next, Someday, or All Unplayed, with an optional
  episode/podcast title search and a result limit of up to 50. Results can be connected to other actions.
- **Add Episode to Queue**: adds a Find Episodes or Get Current Episodes result Next or Last without
  interrupting playback. Moving an episode into Up Next follows the app's normal download behavior.
- **Get Show Notes**: returns the feed's notes for the selected episode, or Now Playing when omitted.
- **Get Chapters**: returns chapter titles, start/end seconds, marker kind, and whether each chapter
  is included in playback. Leave Episode empty to use Now Playing.
- **Seek to Time**: seeks Now Playing to a number of seconds. An optional Episode must be Now Playing.
- **Skip to Next Chapter** and **Skip to Previous Chapter**: navigate selected chapters in Now Playing.
  Skipping next from the final selected chapter completes the episode and advances the queue.

### Chapters from a Shortcut

Turn on **Settings › Chapters › Chapters from Shortcut** to use a cloud model, such as ChatGPT through the
Shortcuts **Use Model** action, instead of on-device classification. Downloads are still transcribed
on the iPhone, but the app does not classify them. Downloads and episodes requested with
**Generate Chapters** join a persistent FIFO queue. The app posts one silent notification
titled **Transcript Available** at a time after its transcript is ready, whose text is an opaque request URL for this transcript and download. Allow notifications
for the app so these can be delivered. A successful **Import Chapters** advances the queue.

**Settings › Chapter Queue** shows one row per episode as its on-device and Shortcut work progresses. If a Shortcut
does not return within 15 minutes, the app marks its attempt failed and advances when it next runs. Use **Retry** or **Skip** on the affected job. These controls cannot cancel a Shortcut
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
  `Outro` become markers that follow **Chapter Defaults**. Opening music is included in the first chapter.
  Earlier discussion before a late advert gets a playable Opening chapter. Lines starting `Evidence` are not
  chapters, but an `Evidence … | starts <time> … | ends <time> | Advert: Brand` line adds that break when the
  chapter list has nothing between its first line and the line after it. A final return line such as "So back to the
  podcast" moves from a break to the following chapter, and an editorial piece under 20 seconds between a break or the
  episode edge and the Intro or Outro joins it. These adjustments appear in the analysis log. Imported adverts retain
  their Advert marker. A promotion that does not start at a transcript line, whose subject is not said within it and
  whose lines have no advert small print (such as "18 plus", "subject to availability" or "terms apply"), or that
  lasts more than three minutes is reclassified as an **Advert**. Previously saved unconfirmed adverts and promotions
  are also converted to adverts, preserving explicit chapter selections. Import requires a transcript from the
  current download.

For **Get Transcript**, an empty Episode URL uses Now Playing. For manual workflows pass the returned **Chapter Request URL** into **Import Chapters**. Notification-driven workflows can pass the original notification URL to both actions. Suggested Shortcut:

1. Automation: **When I get a notification** from the app with title **Transcript Available**, run
   immediately. Pass the notification's body to **Get URLs from Input**.
2. **Repeat** up to 30 times: **Get Transcript** for the URL; if Status is Pending, **Wait** for Retry After
   Seconds, otherwise stop repeating.
3. **Use Model** with the chapter prompt followed by the transcript's Text. Include this timing rule:
   > In the first chunk, classify the first passage and start its chapter at 00:00.000, including any
   > opening music or silence. Use Intro only for a genuine introduction. Copy every subsequent start
   > exactly from the transcript. In later chunks, continue the previous chapter until the content changes.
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

### Home Screen widget

The **Now Playing** widget comes in two sizes. Small shows the current episode with its
artwork, progress, and skip back, play/pause and skip forward controls. Medium adds up to three
**Up Next** episodes; tap one to play it. With nothing playing, the widget offers the next
playable queued episode. Tap elsewhere on the widget to open the player.

The app writes a snapshot and small artwork files to the `group.org.philipcook.Podcasts` App
Group, and the widget buttons run as audio playback intents in the app. Automatic signing
provisions the App Group for the app and for the widget (`org.philipcook.Podcasts.Widgets`).

### CarPlay

CarPlay opens to **Queue**, with **Inbox** and **Someday** available alongside it. Select an
episode to open **Episode Actions**. Choose **Play** to open Apple's **Now Playing**, or use
Back or **Cancel** at the bottom of the list to return without making changes.
CarPlay prefers a readable download, otherwise
it streams through the same player as the iPhone. Both screens use the same queue, progress,
and saved chapter skip rules. Episode rows display podcast artwork. Now Playing provides
previous and next chapter, chapter browsing, and mark as played; chapter seeking requires
the matching downloaded audio. Connecting doesn't start playback. Manage subscriptions,
downloads, queue order, and chapter selections on iPhone.

The app's signing entitlements include `com.apple.developer.carplay-audio`. To run the
CarPlay interface, [request Apple's CarPlay Audio entitlement](https://developer.apple.com/contact/carplay/)
for `org.philipcook.Podcasts`. After approval, enable **CarPlay Audio App** on that App ID per
[Apple's instructions](https://developer.apple.com/documentation/carplay/preparing-your-ios-app-for-carplay-development).
The project uses automatic signing, and Xcode's team provisioning profile includes the granted entitlement.
With iOS 27 and later, install the signed build on a connected iPhone and open CarPlay
Simulator from Xcode's Device Hub.

## Validation

### Trim Silence evaluation

With Trim Silence enabled, downloads queue for silence analysis one at a time.
Playback prepares cached cuts before starting. On a cache miss, check that audio
starts untrimmed and continues uninterrupted until a pause or seek applies ready
cuts. A playing stream also waits for a pause, seek or playback failure before
switching to a completed download. Check that a seek lands at the requested
original episode time and that an interruption resumes the correct episode.

The existing global-threshold detector remains in use. Representative, identically
downloaded recordings and physical-device comparisons are still needed to
establish speech safety, naturalness, interruption duration and energy impact.
Synthetic fixtures do not establish protection of real speech.

The silence cache is disposable and tied to the downloaded file and its metadata,
not the episode identity. Validate cold and warm playback, changed downloads,
seeks, chapter skips, cancellation and recovery on a physical device. A valid warm
cache should avoid decoding; no performance or battery improvement has yet been
measured. Tracks with non-zero start offsets still fall back to original audio;
encoder priming and alignment across compressed formats require further validation.

Run the app's unit/service and UI tests on an installed iPhone simulator:

Use `xcrun simctl list devices available` and replace `<SIMULATOR_ID>` with the iPhone Air UDID.

```sh
xcodebuild -project Podcasts.xcodeproj -scheme Podcasts \
  -destination 'platform=iOS Simulator,id=<SIMULATOR_ID>' \
  -derivedDataPath build/DerivedData -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test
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

For performance comparisons, use the same large fixture library and long transcript in both
Release builds. In Instruments, compare main-thread work and hitches during cold launch, playback
with CarPlay connected, opening Chapters or Transcript, chapter preparation, and widget updates.
Use a fixture device or isolated data, not a personal library.

With a CarPlay-enabled build, verify cold launch with the phone locked after first unlock,
one-tap playback, queue changes in both directions, offline downloaded playback, and an
unavailable stream. Check narrow and wide displays, touch and rotary input, and reconnection
without autoplay. Verify audio routing, interruptions, and steering-wheel controls in a
compatible car or head unit before release.

### Logs

App logs use the `org.philipcook.Podcasts` subsystem through `AppLog` (Library, Feeds,
Playback, Downloads, Chapters, UI) and `ChapterAnalysis`. Key state transitions log at `notice` level.
Stream them live with
`log stream --predicate 'subsystem == "org.philipcook.Podcasts"'` for the simulator, or Console.app
for a device.

To investigate inaccurate chapters, turn on **Settings › Chapters › Diagnostics › Record Analysis Log**
and generate or import chapters again. For each chunk the log records its segment range, advert cues,
the model's raw marker ranges with their first and last transcript lines, and whether validation accepted
them. Shortcut imports record the raw text returned by the shortcut and each imported chapter's boundary
lines. Copy the log from the toolbar of the player's **Chapters** sheet; it also includes the current
chapters and the fully timestamped transcript. Logs stay on the device, and turning the setting off
deletes them.
