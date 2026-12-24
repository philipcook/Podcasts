import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

private actor RefreshLoader {
    private let feed: PodcastFeed
    private let fail: Bool
    private let delay: Duration
    private(set) var calls = 0

    init(feed: PodcastFeed, fail: Bool = false, delay: Duration = .zero) {
        self.feed = feed
        self.fail = fail
        self.delay = delay
    }

    func load(_ url: String) async throws -> PodcastFeed {
        calls += 1
        try await Task.sleep(for: delay)
        if fail { throw AppFailure.message("Feed unavailable") }
        return feed
    }
}

@MainActor final class LibraryTests: XCTestCase {
    func testLibrarySortIgnoresOnlyLeadingTheWhenEnabled() {
        let titles = ["Alpha Podcast", "Charlie Podcast", "THE  Bravo Podcast", "Theatre"]
        let shows = titles.enumerated().map { index, title in
            Podcast(feedURL: "https://example.com/\(index)", title: title, publisher: "Publisher")
        }
        XCTAssertEqual(LibrarySort.sorted(shows, ignoringThe: true).map(\.displayTitle),
                       ["Alpha Podcast", "THE  Bravo Podcast", "Charlie Podcast", "Theatre"])
        XCTAssertEqual(LibrarySort.sorted(shows, ignoringThe: false).map(\.displayTitle), titles)
    }

    private func testDefaults() -> UserDefaults { isolatedDefaults() }

    private func store(defaults: UserDefaults? = nil) throws -> AppStore {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return try AppStore(context: container.mainContext, defaults: defaults ?? testDefaults())
    }
    private func feed(episodeCount: Int = 4) -> PodcastFeed {
        PodcastFeed(url: "https://example.com/rss", title: "Show", publisher: "Publisher", language: "en",
                    episodes: (0..<episodeCount).reversed().map {
            FeedEpisode(key: "\($0)", title: "Episode \($0)", enclosureURL: "https://example.com/\($0).mp3",
                        published: Date(timeIntervalSince1970: Double($0) * 86400), notes: "Notes")
        })
    }

    func testEpisodeAlertReplacesInboxNavigationWithoutChangingPlacement() throws {
        let library = try store()
        try library.subscribe(feed())
        let episode = try XCTUnwrap(library.inbox.first)
        library.selectedTab = 4
        library.showPlayer = true
        library.inboxPath = [.podcast(episode.podcastID)]
        let identifier = EpisodeAlert.identifier(for: episode.id)
        XCTAssertEqual(identifier, "episode." + episode.id.uuidString)
        library.openEpisodeAlert(identifier)
        library.openEpisodeAlert(identifier)
        XCTAssertEqual(library.selectedTab, 1)
        XCTAssertFalse(library.showPlayer)
        XCTAssertEqual(library.inboxPath, [.episode(episode.id)])
        XCTAssertEqual(episode.placement, .inbox)
    }

    func testEpisodeAlertIgnoresUnrelatedNotificationsAndHandlesMissingEpisode() throws {
        let library = try store()
        library.selectedTab = 3
        library.openEpisodeAlert("chapterAutomation-" + UUID().uuidString)
        library.openEpisodeAlert("episode.invalid")
        XCTAssertEqual(library.selectedTab, 3)
        library.openEpisodeAlert(EpisodeAlert.identifier(for: UUID()))
        XCTAssertEqual(library.selectedTab, 1)
        XCTAssertTrue(library.inboxPath.isEmpty)
        XCTAssertNotNil(library.refreshMessage)
    }

    func testEpisodeArtworkMetadataMigrationClearsFeedValidatorsOnlyOnce() throws {
        let defaults = testDefaults()
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let podcast = Podcast(feedURL: "https://example.com/economist.xml",
                              title: "Economist Podcasts", publisher: "The Economist")
        container.mainContext.insert(podcast)
        try container.mainContext.save()
        let validatorKey = "feed.validators." + podcast.id.uuidString
        defaults.set(["If-None-Match": "cached"], forKey: validatorKey)

        _ = try AppStore(context: container.mainContext, defaults: defaults)
        XCTAssertNil(defaults.dictionary(forKey: validatorKey))

        defaults.set(["If-None-Match": "new"], forKey: validatorKey)
        _ = try AppStore(context: container.mainContext, defaults: defaults)
        XCTAssertEqual(defaults.dictionary(forKey: validatorKey)?["If-None-Match"] as? String, "new")
    }

    func testPlaybackShortcutsReturnPausedEpisodeDetailsAndUpNextCount() async throws {
        let store = try store()
        let previousStore = AppDelegate.store
        AppDelegate.store = store
        defer { AppDelegate.store = previousStore }
        try UITestFixtures.seed(store)

        let result = try await GetCurrentEpisodesIntent().perform()
        let episode = try XCTUnwrap(result.value?.first)
        XCTAssertEqual(result.value?.count, 1)
        XCTAssertEqual(episode.episodeTitle, "Episode 1")
        XCTAssertEqual(episode.podcastTitle, "Example Podcast")
        XCTAssertEqual(episode.publisher, "Example Publisher")
        XCTAssertEqual(episode.episodeURL?.absoluteString, "https://example.com/0.mp3")
        XCTAssertEqual(episode.publishedDate, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(episode.durationSeconds, 1800)
        XCTAssertEqual(episode.playbackPositionSeconds, 720)
        XCTAssertEqual(episode.showNotes, "<p>Episode show notes.</p>")
        let playback = try await GetPlaybackInfoIntent().perform()
        XCTAssertEqual(playback.value, false)
        let queue = try await GetQueueCountIntent().perform()
        XCTAssertEqual(queue.value, 1)
    }

    func testPlaybackShortcutsHandleEmptyLibrary() async throws {
        let store = try store()
        let previousStore = AppDelegate.store
        AppDelegate.store = store
        defer { AppDelegate.store = previousStore }

        let current = try await GetCurrentEpisodesIntent().perform()
        XCTAssertEqual(current.value?.count, 0)
        let playback = try await GetPlaybackInfoIntent().perform()
        XCTAssertEqual(playback.value, false)
        let queue = try await GetQueueCountIntent().perform()
        XCTAssertEqual(queue.value, 0)
        XCTAssertThrowsError(try store.shortcutPlayOrPause())
    }

    func testHomeScreenPlayRoutesAndReportsErrors() throws {
        let store = try store()
        let previousStore = AppDelegate.store
        AppDelegate.store = store
        defer { AppDelegate.store = previousStore }
        let play = UIApplicationShortcutItem(type: HomeScreenSceneDelegate.playAction, localizedTitle: "Play")
        let unknown = UIApplicationShortcutItem(type: "unknown", localizedTitle: "Unknown")

        XCTAssertFalse(HomeScreenSceneDelegate.handle(unknown))
        XCTAssertFalse(HomeScreenSceneDelegate.handle(play))
        XCTAssertNotNil(store.errorMessage)

        try UITestFixtures.seed(store)
        store.errorMessage = nil
        XCTAssertTrue(HomeScreenSceneDelegate.handle(play))
        XCTAssertTrue(store.playback.isStarting || store.playback.playing)
        XCTAssertNil(store.errorMessage)
    }

    func testHomeScreenActionReflectsPlayback() throws {
        HomeScreenSceneDelegate.updateShortcut(playing: true)
        let pause = try XCTUnwrap(UIApplication.shared.shortcutItems?.first)
        XCTAssertEqual(pause.type, HomeScreenSceneDelegate.pauseAction)
        XCTAssertEqual(pause.localizedTitle, "Pause")
        HomeScreenSceneDelegate.updateShortcut(playing: false)
        let play = try XCTUnwrap(UIApplication.shared.shortcutItems?.first)
        XCTAssertEqual(play.type, HomeScreenSceneDelegate.playAction)
        XCTAssertEqual(play.localizedTitle, "Play")
    }

    func testShortcutJobsAreDeduplicatedAndAdvanceOnImport() throws {
        let defaults = testDefaults()
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        let store = try store(defaults: defaults)
        store.shortcutNotifier = { _ in }
        try UITestFixtures.seed(store)
        let episodes = Array(store.episodes.prefix(2))
        XCTAssertEqual(episodes.count, 2)
        for (index, episode) in episodes.enumerated() {
            episode.localFilename = "job-\(index).mp3"
            episode.transcriptMediaID = episode.localFilename
            episode.transcript = [TranscriptSegment(id: 1, start: 0, end: 5, text: "Hello")]
        }
        store.enqueueShortcutChapters(episodes[0])
        store.enqueueShortcutChapters(episodes[0])
        store.enqueueShortcutChapters(episodes[1])
        XCTAssertEqual(store.shortcutChapterJobs.count, 2)
        XCTAssertEqual(store.shortcutChapterJobs.map(\.state), ["Processing", "Queued"])
        _ = try store.importShortcutChapters("00:00 Topic", into: episodes[0])
        XCTAssertEqual(store.shortcutChapterJobs.count, 1)
        XCTAssertEqual(store.shortcutChapterJobs.first?.episodeID, episodes[1].id)
        XCTAssertEqual(store.shortcutChapterJobs.first?.state, "Processing")
    }

    func testShortcutJobsSurviveReloadWithoutRedispatchingActiveJob() throws {
        let defaults = testDefaults()
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        let store = try store(defaults: defaults)
        store.shortcutNotifier = { _ in }
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.episodes.first)
        episode.localFilename = "persisted.mp3"
        episode.transcriptMediaID = episode.localFilename
        episode.transcript = [TranscriptSegment(id: 1, start: 0, end: 5, text: "Hello")]
        store.enqueueShortcutChapters(episode)
        let reloaded = try AppStore(context: store.container.mainContext, defaults: defaults)
        XCTAssertEqual(reloaded.shortcutChapterJobs.count, 1)
        XCTAssertEqual(reloaded.shortcutChapterJobs.first?.state, "Processing")
        reloaded.dispatchShortcutChapters()
        XCTAssertEqual(reloaded.shortcutChapterJobs.first?.state, "Processing")
    }

    func testShortcutQueueWaitsForTranscriptAndSkipsChangedDownloads() throws {
        let defaults = testDefaults()
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        let store = try store(defaults: defaults)
        store.shortcutNotifier = { _ in }
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.episodes.first)
        episode.localFilename = "original.mp3"
        store.enqueueShortcutChapters(episode)
        XCTAssertEqual(store.shortcutChapterJobs.first?.state, "Queued")
        episode.localFilename = "replacement.mp3"
        store.dispatchShortcutChapters()
        XCTAssertTrue(store.shortcutChapterJobs.isEmpty)
    }

    func testDirectShortcutRequestSurvivesReloadWithoutAutomaticNotification() throws {
        let defaults = testDefaults()
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        let store = try store(defaults: defaults)
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.episodes.first)
        let request = ShortcutChapterJob(episodeID: episode.id, mediaID: "", order: 1)
        request.state = "Direct"
        store.context.insert(request)
        try store.save()
        let reloaded = try AppStore(context: store.container.mainContext, defaults: store.defaults)
        let reloadedEpisode = try XCTUnwrap(reloaded.episode(withID: episode.id))
        reloadedEpisode.localFilename = "download.mp3"
        reloaded.enqueueShortcutChapters(reloadedEpisode)
        XCTAssertTrue(reloaded.shortcutChapterJobs.isEmpty)
    }

    func testChapterQueueCombinesEpisodeStagesIntoOneRow() throws {
        let episode = Episode(podcastID: UUID(), identity: "queue-test", title: "Episode",
                              enclosureURL: "https://example.com/audio.mp3", published: .now)
        episode.pendingGeneration = true
        let job = ShortcutChapterJob(episodeID: episode.id, mediaID: "audio.mp3", order: 1)
        let entries = ChapterQueueEntry.entries(episodes: [episode], jobs: [job])
        XCTAssertEqual(entries.count, 1)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.status(activeID: nil), "Downloading audio")

        episode.localFilename = "audio.mp3"
        episode.analysisState = "Transcribing audio"
        XCTAssertEqual(entry.status(activeID: episode.id), "Transcribing audio")
        episode.analysisState = "Generating chapters 1 of 2"
        XCTAssertEqual(entry.status(activeID: episode.id), "Generating chapters 1 of 2")
        episode.pendingGeneration = false
        job.state = "Processing"
        XCTAssertEqual(entry.status(activeID: nil), "Waiting for Shortcut chapters")
        job.state = "Failed"
        XCTAssertEqual(entry.status(activeID: nil), "Shortcut failed")
        job.state = "Completed"
        XCTAssertTrue(ChapterQueueEntry.entries(episodes: [episode], jobs: [job]).isEmpty)
    }

    func testCurrentEpisodeShortcutRejectsInvalidAudioURL() throws {
        let store = try store()
        try UITestFixtures.seed(store)
        store.current?.enclosureURL = "file:///private/audio.mp3"
        XCTAssertThrowsError(try store.shortcutCurrentEpisodes())
    }

    func testCarPlayListsKeepLibraryOrderWithinVehicleLimits() throws {
        let store = try store()
        let podcast = Podcast(feedURL: "https://example.com/rss", title: "Show", publisher: "Publisher")
        podcast.artworkURL = "https://example.com/artwork.jpg"
        store.context.insert(podcast)
        store.podcasts = [podcast]
        func episode(_ index: Int, placement: Placement, order: Int = 0) -> Episode {
            let episode = Episode(podcastID: podcast.id, identity: "\(index)", title: "Episode \(index)",
                                  enclosureURL: "https://example.com/\(index).mp3",
                                  published: Date(timeIntervalSince1970: Double(index)), duration: 120, notes: "")
            episode.placement = placement
            episode.queueOrder = order
            store.context.insert(episode)
            store.episodes.append(episode)
            return episode
        }
        let current = episode(1, placement: .current)
        let second = episode(2, placement: .queued, order: 2)
        let first = episode(3, placement: .queued, order: 1)
        let older = episode(4, placement: .inbox)
        let newest = episode(5, placement: .inbox)
        episode(6, placement: .history).played = true
        let saved = episode(7, placement: .someday)

        let lists = CarPlayEpisodeLists(store: store, playing: true, itemLimit: 2, sectionLimit: 2)
        XCTAssertEqual(lists.queue.map { $0.rows.map(\.id) }, [[current.id], [first.id]])
        XCTAssertEqual(lists.queue.first?.rows.first?.playing, true)
        XCTAssertEqual(lists.queue.first?.rows.first?.artworkURL, "https://example.com/artwork.jpg")
        XCTAssertEqual(lists.upNext.flatMap(\.rows).map(\.id), [first.id, second.id])
        XCTAssertEqual(lists.inbox.flatMap(\.rows).map(\.id), [newest.id, older.id])
        XCTAssertEqual(lists.someday.flatMap(\.rows).map(\.id), [saved.id])

        let oneSection = CarPlayEpisodeLists(store: store, playing: false, itemLimit: 2, sectionLimit: 1)
        XCTAssertEqual(oneSection.queue.flatMap(\.rows).map(\.id), [current.id])
        XCTAssertEqual(oneSection.upNext, lists.upNext)
    }

    func testCarPlayQueueProgressChangesSubtitleWithoutInvalidatingRows() throws {
        let store = try store()
        try UITestFixtures.seed(store)
        let current = try XCTUnwrap(store.current)
        current.duration = 180
        current.progress = 0
        for episode in store.queue { episode.duration = 120 }
        let invalidated = expectation(description: "Progress does not invalidate CarPlay list rows")
        invalidated.isInverted = true
        let lists = withObservationTracking {
            CarPlayEpisodeLists(store: store, playing: true, itemLimit: 10, sectionLimit: 2)
        } onChange: {
            invalidated.fulfill()
        }

        let before = lists.queueWithPlaybackState(store: store)
        current.progress = 61
        let after = lists.queueWithPlaybackState(store: store)
        XCTAssertNotNil(before.last?.subtitle)
        XCTAssertNotEqual(before.last?.subtitle, after.last?.subtitle)
        XCTAssertEqual(before.map(\.rows), after.map(\.rows))
        wait(for: [invalidated], timeout: 0.01)
    }

    func testCarPlaySomedayGroupingFollowsPodcastTitleOrder() throws {
        let store = try store()
        let zulu = Podcast(feedURL: "https://example.com/zulu", title: "Zulu", publisher: "Publisher")
        let alpha = Podcast(feedURL: "https://example.com/alpha", title: "Alpha", publisher: "Publisher")
        store.context.insert(zulu)
        store.context.insert(alpha)
        store.podcasts = [zulu, alpha]

        func savedEpisode(_ identity: String, podcast: Podcast) -> Episode {
            let episode = Episode(podcastID: podcast.id, identity: identity, title: identity,
                                  enclosureURL: "https://example.com/\(identity).mp3",
                                  published: Date(timeIntervalSince1970: 1), duration: 120, notes: "")
            episode.placement = .someday
            store.context.insert(episode)
            store.episodes.append(episode)
            return episode
        }

        let zuluEpisode = savedEpisode("zulu", podcast: zulu)
        let alphaEpisode = savedEpisode("alpha", podcast: alpha)
        let lists = CarPlayEpisodeLists(store: store, playing: false, itemLimit: 10, sectionLimit: 10,
                                        groupSomedayByPodcast: true)

        XCTAssertEqual(lists.someday.map(\.title), ["Alpha", "Zulu"])
        XCTAssertEqual(lists.someday.flatMap(\.rows).map(\.id), [alphaEpisode.id, zuluEpisode.id])
    }

    func testCarPlayChapterRowsKeepSkippedChaptersButCannotSeekWithoutMatchingAudio() throws {
        let store = try store()
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.current)
        episode.chapters = [
            Chapter(id: "intro", title: "", start: 0, end: 15, isAdvertisement: false, marker: .intro),
            Chapter(id: "story", title: "Story", start: 15, end: 80, isAdvertisement: false)
        ]
        let chapters = CarPlayChapters(store: store, itemLimit: 2)
        XCTAssertEqual(chapters.episodeID, episode.id)
        XCTAssertEqual(chapters.rows.map(\.id), ["intro", "story"])
        XCTAssertEqual(chapters.rows.map(\.included), [false, true])
        XCTAssertFalse(chapters.canSeek)
        XCTAssertEqual(CarPlayChapters(store: store, itemLimit: 1).rows.map(\.id), ["intro"])
    }

    func testChapterTitlePreferencePersistsAndFallsBackWithoutMatchingAudio() throws {
        let defaults = testDefaults()
        let store = try store(defaults: defaults)
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.current)
        episode.chapters = [
            Chapter(id: "chapter", title: "Chapter", start: 0, end: 100, isAdvertisement: false, imported: true)
        ]
        XCTAssertFalse(store.showChapterTitle)
        XCTAssertEqual(store.playback.displayTitle(for: episode), episode.title)

        store.showChapterTitle = true
        XCTAssertNil(store.playback.currentChapterTitle(for: episode))
        XCTAssertEqual(store.playback.displayTitle(for: episode), episode.title)
        XCTAssertTrue(try self.store(defaults: defaults).showChapterTitle)
        store.showChapterTitle = false
        XCTAssertFalse(try self.store(defaults: defaults).showChapterTitle)
    }

    func testPlaybackReportsInvalidSourceWithoutStarting() throws {
        let store = try store()
        let episode = Episode(podcastID: UUID(), identity: "invalid-audio", title: "Unavailable",
                              enclosureURL: "ftp://example.com/episode.mp3", published: .now,
                              duration: 120, notes: "")
        store.context.insert(episode)
        store.episodes = [episode]

        store.play(episode)

        XCTAssertNil(store.current)
        XCTAssertFalse(store.playback.isStarting)
        XCTAssertFalse(store.playback.playing)
        XCTAssertNotNil(store.playbackMessage)
    }

    func testChapterTimelineEligibilityObservesLoadedEpisodeChanges() throws {
        let store = try store()
        let filename = "chapter-observation-\(UUID().uuidString).mp3"
        let url = DownloadManager.directory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: DownloadManager.directory, withIntermediateDirectories: true)
        try Data().write(to: url)
        defer {
            store.playback.stop()
            try? FileManager.default.removeItem(at: url)
        }

        let first = Episode(podcastID: UUID(), identity: "first", title: "First", enclosureURL: "", published: .now)
        let second = Episode(podcastID: UUID(), identity: "second", title: "Second", enclosureURL: "", published: .now)
        for episode in [first, second] {
            episode.localFilename = filename
            episode.analysisMediaID = filename
        }
        store.playback.load(first, autoplay: nil)
        XCTAssertTrue(store.playback.canUseTimeline(for: first))
        let changed = expectation(description: "Timeline eligibility changes with the loaded episode")
        withObservationTracking {
            XCTAssertFalse(store.playback.canUseTimeline(for: second))
        } onChange: {
            changed.fulfill()
        }
        store.playback.load(second, autoplay: nil)
        XCTAssertTrue(store.playback.canUseTimeline(for: second))
        XCTAssertFalse(store.playback.canUseTimeline(for: first))
        wait(for: [changed], timeout: 1)

        second.analysisMediaID = "different.mp3"
        XCTAssertFalse(store.playback.canUseTimeline(for: second))
    }

    func testLateAdvertDoesNotSkipEarlierSpeech() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 495, text: "Interview"),
            TranscriptSegment(id: 1, start: 495, end: 540, text: "Sponsor"),
            TranscriptSegment(id: 2, start: 540, end: 600, text: "Discussion")
        ]
        let chapters = try ShortcutChapters.chapters(from: "08:15 Advert\n09:00 Discussion", transcript: transcript, duration: 600)
        XCTAssertEqual(chapters.map(\.kind), [.content, .advert, .content])
        XCTAssertEqual(chapters.first?.end, 495)
        XCTAssertNil(EpisodeRules.chapterSkip(at: 480, chapters: chapters, bypassIDs: []))
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 495, chapters: chapters, bypassIDs: [])?.target, 540)
    }

    func testShortcutChapterTextPreservesTimestampsAndMarkers() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 1.2, end: 29, text: "McMillan Darts sponsor"),
            TranscriptSegment(id: 1, start: 30.4, end: 75, text: "Welcome"),
            TranscriptSegment(id: 2, start: 75.5, end: 3700, text: "Story"),
            TranscriptSegment(id: 3, start: 3725.9, end: 3790, text: "Bye")
        ]
        let text = """
        Here are the chapters:
        Evidence 00:20.000 website mcmillandarts.com
        01:20.000 Evidence offer free trial
        00:00 Advert: McMillan Darts
        - **00:30** Intro
        01:15 Listener Messages
        1:02:05 Outro
        """
        let chapters = try ShortcutChapters.chapters(from: text, transcript: transcript, duration: 3800)
        XCTAssertEqual(Set(chapters.map(\.id)).count, 4)
        XCTAssertEqual(chapters.map(\.kind), [.advert, .intro, .content, .outro])
        XCTAssertEqual(chapters.map(\.start), [0, 30, 75, 3725])
        XCTAssertEqual(chapters.map(\.end), [30, 75, 3725, 3800])
        XCTAssertEqual(chapters.map(\.isIncluded), [false, false, true, false])
        let groups = ChapterGroup.groups(for: chapters)
        XCTAssertEqual(groups.map(\.displayTitle), ["Advert: McMillan Darts", "Intro", "Listener Messages", "Outro"])
        XCTAssertEqual(ShortcutChapters.transcriptText(Array(transcript.suffix(1))), "62:05.900 Bye")
        XCTAssertThrowsError(try ShortcutChapters.chapters(from: "No chapters", transcript: transcript, duration: 3800))
        XCTAssertThrowsError(try ShortcutChapters.chapters(from: "70:00 Late", transcript: transcript, duration: 3800))
    }
    func testUnsupportedImportedPromotionsAreReclassifiedAsAdverts() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 20, text: "Welcome back."),
            TranscriptSegment(id: 1, start: 20, end: 60, text: "Go to shopify.co.uk forward slash show."),
            TranscriptSegment(id: 2, start: 60, end: 62, text: "Yeah."),
            TranscriptSegment(id: 3, start: 62, end: 120, text: "My family was always poor."),
            TranscriptSegment(id: 4, start: 120, end: 400, text: "Custodian insures my car."),
            TranscriptSegment(id: 5, start: 400, end: 410, text: "Bye.")
        ]
        let text = """
        00:00 Topic
        00:20 Advert: Shopify
        01:00 Advert: Custodian
        01:01.300 Promotion
        02:00 Advert: Custodian
        06:40 Outro
        """
        let (chapters, reclassified, _) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript, duration: 410)
        XCTAssertEqual(chapters.map(\.kind), [.content, .advert, .advert, .advert, .advert, .outro])
        XCTAssertEqual(chapters.map(\.displayTitle), ["Topic", "Advert: Shopify", "Advert: Custodian",
                                                      "Advert", "Advert: Custodian", "Outro"])
        XCTAssertTrue(chapters[3].isAdvertisement)
        XCTAssertFalse(chapters[3].isIncluded)
        XCTAssertEqual(reclassified.count, 1)
        let skip = EpisodeRules.chapterSkip(at: 60, chapters: chapters, bypassIDs: [])
        XCTAssertEqual(skip?.chapter.kind, .advert)
        XCTAssertNil(skip?.target)
    }

    func testLegacyUnconfirmedPromotionsBecomeAdvertMarkers() {
        var chapters = [
            Chapter(id: "legacy", title: "Unconfirmed promotion: Custodian", start: 10, end: 20,
                    isAdvertisement: false, marker: .content, imported: true),
            Chapter(id: "editorial", title: "Unconfirmed promotion discussion", start: 20, end: 30,
                    isAdvertisement: false, marker: .content, imported: true)
        ]

        XCTAssertEqual(ShortcutChapters.migrateLegacyUnconfirmedBreaks(&chapters), 1)
        XCTAssertEqual(chapters[0].kind, .advert)
        XCTAssertTrue(chapters[0].isAdvertisement)
        XCTAssertEqual(chapters[0].title, "Custodian")
        XCTAssertEqual(chapters[0].displayTitle, "Advert: Custodian")
        XCTAssertFalse(chapters[0].isIncluded)
        XCTAssertEqual(chapters[1].kind, .content)
    }

    func testLegacyUnconfirmedAdvertsMigrateAndPersistOnReload() throws {
        let store = try store()
        try store.subscribe(feed(episodeCount: 1))
        let episode = try XCTUnwrap(store.episodes.first)
        episode.chapters = [
            Chapter(id: "legacy", title: "Unconfirmed advert: Loveable", start: 10, end: 198,
                    isAdvertisement: false, marker: .content, imported: true),
            Chapter(id: "selected", title: "Unconfirmed advert: Other", start: 198, end: 210,
                    isAdvertisement: false, marker: .content, inclusionOverride: true, imported: true),
            Chapter(id: "editorial", title: "Unconfirmed advert discussion", start: 210, end: 230,
                    isAdvertisement: false, marker: .content, imported: true)
        ]
        try store.save()

        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        let saved = try XCTUnwrap(reloaded.episodes.first(where: { $0.id == episode.id }))
        XCTAssertEqual(saved.chapters.map(\.kind), [.advert, .advert, .content])
        XCTAssertEqual(saved.chapters.map(\.displayTitle),
                       ["Advert: Loveable", "Advert: Other", "Unconfirmed advert discussion"])
        XCTAssertEqual(saved.chapters.map(\.isIncluded), [false, true, true])
        XCTAssertTrue(saved.chapters[0].isAdvertisement)
        let reopened = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reopened.episodes.first?.chapters, saved.chapters)
    }

    func testShortcutImportClassifiesLegacyUnconfirmedAdvertAsAdvert() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 10, text: "Discussion."),
            TranscriptSegment(id: 1, start: 10, end: 30, text: "A sponsor."),
            TranscriptSegment(id: 2, start: 30, end: 50, text: "Back to the discussion.")
        ]
        let chapters = try ShortcutChapters.chapters(
            from: "00:00 Topic\n00:10 Unconfirmed advert: Loveable\n00:30 Discussion",
            transcript: transcript, duration: 50
        )
        XCTAssertEqual(chapters.map(\.kind), [.content, .advert, .content])
        XCTAssertEqual(chapters[1].displayTitle, "Advert: Loveable")
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 10, chapters: chapters, bypassIDs: [])?.target, 30)
    }

    func testImportedAdvertsRemainMarkedWithOrWithoutSmallPrintSupport() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 12, text: "Find your little wonderland with a Christmas dinner."),
            TranscriptSegment(id: 1, start: 12, end: 20, text: "Liddle, 18 plus GB only, subject to availability."),
            TranscriptSegment(id: 2, start: 20, end: 60, text: "Welcome to the podcast."),
            TranscriptSegment(id: 3, start: 60, end: 80, text: "From bad weather to tight bends."),
            TranscriptSegment(id: 4, start: 80, end: 90, text: "Estimate your jackpot, rules apply 18 plus."),
            TranscriptSegment(id: 5, start: 90, end: 120, text: "Lidl was mentioned on the show.")
        ]
        let text = """
        00:00 Advert: Lidl
        00:20 Topic
        01:00 Advert: National Lottery
        01:30 Advert: Starbucks
        """
        let (chapters, reclassified, _) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript, duration: 120)
        XCTAssertEqual(chapters.map(\.kind), [.advert, .content, .advert, .advert])
        XCTAssertEqual(reclassified.count, 0)
    }

    func testEvidenceBreakAtPreviousBreakResumeIsAdded() throws {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 10, text: "Welcome to the programme."),
            TranscriptSegment(id: 1, start: 10, end: 15, text: "PWC helps businesses grow."),
            TranscriptSegment(id: 2, start: 15, end: 20, text: "PWC, terms apply."),
            TranscriptSegment(id: 3, start: 20, end: 25, text: "Etsy helps makers sell."),
            TranscriptSegment(id: 4, start: 25, end: 30, text: "Visit Etsy.com."),
            TranscriptSegment(id: 5, start: 30, end: 60, text: "Back to the story.")
        ]
        let text = """
        Evidence 00:10.000 brand PWC | starts 00:10.000 "PWC helps businesses grow" | ends 00:15.000 | Advert: PWC
        Evidence 00:20.000 brand Etsy | starts 00:20.000 "Etsy helps makers sell" | ends 00:25.000 | Advert: Etsy
        00:00.000 Intro
        00:30.000 Discussion
        """

        let (chapters, reclassified, adjusted) = try ShortcutChapters.checkedChapters(
            from: text, transcript: transcript, duration: 60
        )

        XCTAssertEqual(chapters.map(\.start), [0, 10, 20, 30])
        XCTAssertEqual(chapters.map(\.kind), [.intro, .advert, .advert, .content])
        XCTAssertEqual(chapters.map(\.displayTitle), ["Intro", "Advert: PWC", "Advert: Etsy", "Discussion"])
        XCTAssertTrue(reclassified.isEmpty)
        XCTAssertEqual(adjusted.count, 2)
    }

    func testConsecutiveEvidenceBreaksPreserveResumedEditorialTitle() throws {
        let lines = ["The discussion.", "McDonald's advert.", "McDonald's terms apply.",
                     "IG advert.", "IG terms apply.", "The discussion resumes.", "A new topic."]
        let starts: [Double] = [0, 10, 15, 20, 25, 30, 50]
        let transcript = lines.indices.map {
            TranscriptSegment(id: $0, start: starts[$0], end: starts.indices.contains($0 + 1) ? starts[$0 + 1] : 60,
                              text: lines[$0])
        }
        let text = """
        Evidence 00:10.000 | starts 00:10.000 "McDonald's advert" | ends 00:15.000 | Advert: McDonald's
        Evidence 00:20.000 | starts 00:20.000 "IG advert" | ends 00:25.000 | Advert: IG
        00:00.000 Discussion
        00:50.000 New topic
        """

        let (chapters, reclassified, adjusted) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript,
                                                                                 duration: 60)

        XCTAssertEqual(chapters.map(\.start), [0, 10, 20, 30, 50])
        XCTAssertEqual(chapters.map(\.title), ["Discussion", "McDonald's", "IG", "Discussion", "New topic"])
        XCTAssertEqual(chapters.map(\.kind), [.content, .advert, .advert, .content, .content])
        XCTAssertTrue(reclassified.isEmpty)
        XCTAssertEqual(adjusted.count, 2)
    }

    func testEvidenceBreakEndingAtNextChapterIsAddedDespiteWindowOffsetRounding() throws {
        // Transcription windows add a 600s offset, so the resume line is 855.1800000000001, not 855.18.
        let lines: [(Double, String)] = [(0, "Welcome."), (600 + 174.78, "Not horror."),
                                         (600 + 183.12, "This episode is sponsored by Google."),
                                         (600 + 239.7, "PWC refers to the PWC network."),
                                         (600 + 255.18, "Let us now turn to my column.")]
        let transcript = lines.indices.map {
            TranscriptSegment(id: $0, start: lines[$0].0, end: lines.indices.contains($0 + 1) ? lines[$0 + 1].0 : 1000,
                              text: lines[$0].1)
        }
        XCTAssertGreaterThan(transcript[4].start, 855.18)
        let text = """
        Evidence 13:26.700 website | starts 13:03.120 "This episode" | ends 13:59.700 | Advert: Google, PWC
        00:00.000 Burnham's plan
        14:15.180 Climate change
        """

        let (chapters, _, adjusted) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript,
                                                                           duration: 1000)

        XCTAssertEqual(chapters.map(\.displayTitle), ["Burnham's plan", "Advert: Google, PWC", "Climate change"])
        XCTAssertEqual(chapters[1].start, transcript[2].start)
        XCTAssertEqual(chapters[2].start, 855.18)
        XCTAssertEqual(adjusted.count, 1)
    }

    func testEvidenceBreakExtendsToLastBrandLineBeforeNextChapter() throws {
        let lines = ["Not horror.", "This episode is sponsored by Google.", "Visit grow.google.com.",
                     "At PWC, we optimise the systems", "what's possible.", "From blueprint to breakthrough.",
                     "PWC, so you can.", "PWC refers to the PWC network.", "Let us now turn to my column.",
                     "Google came up in the column."]
        let starts: [Double] = [0, 10, 20, 30, 40, 45, 50, 55, 70, 100]
        let transcript = lines.indices.map {
            TranscriptSegment(id: $0, start: starts[$0], end: starts.indices.contains($0 + 1) ? starts[$0 + 1] : 120,
                              text: lines[$0])
        }
        let text = """
        Evidence 00:20.000 website | starts 00:10.000 "This episode" | ends 00:30.000 | Advert: Google, PWC
        00:00.000 BBC licence fee
        01:10.000 Climate change
        """

        let (chapters, reclassified, adjusted) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript,
                                                                                 duration: 120)

        XCTAssertEqual(chapters.map(\.displayTitle), ["BBC licence fee", "Advert: Google, PWC", "Climate change"])
        XCTAssertEqual(chapters.map(\.start), [0, 10, 70])
        XCTAssertTrue(reclassified.isEmpty)
        XCTAssertEqual(adjusted.count, 1)
    }

    func testMarkersStartEarlyWithoutCuttingPrecedingSpeech() {
        let transcript = [
            TranscriptSegment(id: 0, start: 0, end: 50, text: "Not horror."),
            TranscriptSegment(id: 1, start: 53, end: 60, text: "This episode is sponsored by Google."),
            TranscriptSegment(id: 2, start: 60, end: 99.6, text: "Let us now turn to my column."),
            TranscriptSegment(id: 3, start: 100, end: 110, text: "You've been listening.")
        ]
        let chapters = [
            Chapter(id: "a", title: "Topic", start: 0, end: 53, isAdvertisement: false, marker: .content),
            Chapter(id: "b", title: "Google", start: 53, end: 60, isAdvertisement: true, marker: .advert),
            Chapter(id: "c", title: "Column", start: 60, end: 100, isAdvertisement: false, marker: .content),
            Chapter(id: "d", title: "", start: 100, end: 110, isAdvertisement: false, marker: .outro)
        ]

        let led = ChapterValidation.leadingIntoMarkers(chapters, transcript: transcript)

        XCTAssertEqual(led.map(\.start), [0, 52, 60, 99.6])
        XCTAssertEqual(led.map(\.end), [52, 60, 99.6, 110])
        XCTAssertEqual(ChapterValidation.leadingIntoMarkers(led, transcript: transcript), led)
    }

    func testImportCorrectsEvidenceReturnLinesAndIntroPieces() throws {
        let lines = ["BJ's gifting event.", "Visit bjs.com.", "A lorry wafted onto the line.", "Welcome back.",
                     "Today, looking rich.", "Before that, buy our hoodie.", "Anyway, should we get straight into it?",
                     "Rule one.", "Shopify trial at shopify.co.uk.", "So back to the podcast.", "Taylor's story.", "Bye."]
        let starts: [Double] = [0, 20, 30, 40, 46, 60, 100, 110, 400, 470, 480, 600]
        let transcript = lines.indices.map {
            TranscriptSegment(id: $0, start: starts[$0], end: starts.indices.contains($0 + 1) ? starts[$0 + 1] : 610,
                              text: lines[$0])
        }
        let text = """
        Evidence 01:00.000 offer buy now | starts 01:00.000 "Before that" | ends 01:40.000 | Promotion: Hoodie
        Evidence 06:40.000 website shopify.co.uk | starts 06:40.000 "Shopify" | ends 07:50.000 | Advert: Shopify
        00:00.000 Advert: BJ's
        00:30.000 Near miss
        00:40.000 Intro
        00:46.000 Looking rich
        06:40.000 Advert: Shopify
        07:51.000 Taylor
        10:00.000 Outro
        """
        let (chapters, reclassified, adjusted) = try ShortcutChapters.checkedChapters(from: text, transcript: transcript,
                                                                                 duration: 610)
        XCTAssertEqual(chapters.map(\.displayTitle),
                       ["Advert: BJ's", "Intro", "Looking rich", "Promotion: Hoodie", "Looking rich", "Advert: Shopify",
                        "Taylor", "Outro"])
        XCTAssertEqual(chapters.map(\.start), [0, 30, 46, 60, 100, 400, 470, 600])
        XCTAssertTrue(reclassified.isEmpty)
        XCTAssertEqual(adjusted.count, 4)
    }

    func testShortcutChapterImportRequiresMatchingTranscriptAndPersists() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        XCTAssertIdentical(try store.shortcutEpisode(for: URL(string: episode.enclosureURL)), episode)
        episode.localFilename = "new.mp3"
        episode.transcript = [TranscriptSegment(id: 0, start: 3.42, end: 60, text: "Hello"),
                              TranscriptSegment(id: 1, start: 60, end: 120, text: "Brand sponsor")]
        episode.transcriptMediaID = "old.mp3"
        XCTAssertNil(store.shortcutTranscript(for: episode))
        XCTAssertThrowsError(try store.importShortcutChapters("00:00 Topic", into: episode))
        episode.transcriptMediaID = "new.mp3"
        XCTAssertEqual(store.shortcutTranscript(for: episode), "00:03.420 Hello\n01:00.000 Brand sponsor")
        try store.importShortcutChapters("00:03.420 Intro\n00:26.100 Topic\n01:00 Advert: Brand\n01:45 Outro", into: episode)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        let saved = try XCTUnwrap(reloaded.episodes.first(where: { $0.id == episode.id }))
        XCTAssertTrue(saved.hasImportedChapters)
        XCTAssertEqual(saved.analysisState, "Chapters ready")
        XCTAssertEqual(saved.chapters.map(\.displayTitle), ["Intro", "Topic", "Advert: Brand", "Outro"])
        XCTAssertEqual(saved.chapters.map(\.start), [0, 26.1, 60, 105])
        XCTAssertEqual(saved.chapters.map(\.kind), [.intro, .content, .advert, .outro])
    }
    func testShortcutEpisodeMatchesRotatedSignedURL() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        episode.enclosureURL = "https://sphinx.acast.com/p/open/s/show/e/episode/media.mp3?tk=old"

        let requestedURL = try XCTUnwrap(URL(string:
            "https://sphinx.acast.com/p/open/s/show/e/episode/media.mp3?tk=new&si=signature"))
        XCTAssertIdentical(try store.shortcutEpisode(for: requestedURL), episode)
    }

    func testShortcutEpisodeRejectsAmbiguousRotatedSignedURL() throws {
        let store = try store()
        try store.subscribe(feed())
        let episodes = Array(store.episodes.prefix(2))
        XCTAssertEqual(episodes.count, 2)
        for (index, episode) in episodes.enumerated() {
            episode.enclosureURL = "https://sphinx.acast.com/p/open/s/show/e/episode/media.mp3?tk=\(index)"
        }

        let requestedURL = try XCTUnwrap(URL(string:
            "https://sphinx.acast.com/p/open/s/show/e/episode/media.mp3?tk=rotated"))
        XCTAssertThrowsError(try store.shortcutEpisode(for: requestedURL))
    }

    func testSwipeAssignmentsPersistIndependentlyAndRejectUnsupportedActions() throws {
        let store = try store()
        for section in EpisodeSwipeSection.allCases {
            for gesture in EpisodeSwipeGesture.allCases {
                XCTAssertNil(store.swipeAction(section: section, gesture: gesture))
            }
        }
        store.setSwipeAction(.playNext, section: .queue, gesture: .longRight)
        store.setSwipeAction(.archive, section: .queue, gesture: .shortRight)
        store.setSwipeAction(.download, section: .inbox, gesture: .longLeft)
        store.setSwipeAction(.goToPodcast, section: .library, gesture: .shortLeft)
        XCTAssertNil(store.swipeAction(section: .library, gesture: .shortLeft))
        let defaults = store.defaults
        let reopened = try AppStore(context: ModelContext(store.container), defaults: defaults)
        XCTAssertEqual(reopened.swipeAction(section: .queue, gesture: .longRight), .playNext)
        XCTAssertEqual(reopened.swipeAction(section: .queue, gesture: .shortRight), .archive)
        XCTAssertEqual(reopened.swipeAction(section: .inbox, gesture: .longLeft), .download)
        XCTAssertNil(reopened.swipeAction(section: .queue, gesture: .longLeft))
        reopened.setSwipeAction(nil, section: .queue, gesture: .longRight)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: defaults)
        XCTAssertNil(reloaded.swipeAction(section: .queue, gesture: .longRight))
        XCTAssertEqual(reloaded.swipeAction(section: .queue, gesture: .shortRight), .archive)
    }

    func testSwipeAvailabilityAndFullSwipeMapping() {
        let episode = Episode(podcastID: UUID(), identity: "swipe", title: "Episode",
                              enclosureURL: "", published: .now)
        XCTAssertTrue(EpisodeAction.download.isVisible(for: episode, inbox: true, canGoToPodcast: false))
        XCTAssertFalse(EpisodeAction.download.isVisible(for: episode, inbox: false, canGoToPodcast: false))
        XCTAssertTrue(EpisodeAction.download.isEnabled(for: episode))
        episode.downloadState = "Downloading"
        XCTAssertFalse(EpisodeAction.download.isEnabled(for: episode))
        episode.placement = .current
        XCTAssertFalse(EpisodeAction.playNext.isEnabled(for: episode))
        episode.played = true
        XCTAssertFalse(EpisodeAction.markPlayed.isVisible(for: episode, inbox: false, canGoToPodcast: false))
        XCTAssertTrue(EpisodeAction.markUnplayed.isVisible(for: episode, inbox: false, canGoToPodcast: false))

        let both = EpisodeSwipePair(long: .archive, short: .play)
        XCTAssertEqual(both.buttons, [.archive, .play])
        XCTAssertTrue(both.allowsFullSwipe)
        let shortOnly = EpisodeSwipePair(long: nil, short: .play)
        XCTAssertEqual(shortOnly.buttons, [.play])
        XCTAssertFalse(shortOnly.allowsFullSwipe)
    }

    func testChapterDefaultsPersistAndOnlyApplyToNewImports() throws {
        let store = try store()
        try store.subscribe(feed())
        let existing = try XCTUnwrap(store.episodes.first)
        let next = try XCTUnwrap(store.episodes.last)
        for episode in [existing, next] {
            episode.localFilename = "\(episode.id).mp3"
            episode.transcriptMediaID = episode.localFilename
            episode.transcript = (0..<5).map {
                TranscriptSegment(id: $0, start: Double($0 * 10), end: Double(($0 + 1) * 10),
                                  text: ["Speech", "Brand offer", "Speech", "Show trailer", "Speech"][$0])
            }
        }
        let text = "00:00 Intro\n00:10 Advert: Brand\n00:20 Topic\n00:30 Promotion: Show\n00:40 Outro"
        try store.importShortcutChapters(text, into: existing)
        store.setChapterIncludedByDefault(true, kind: .intro)
        store.setChapterIncludedByDefault(true, kind: .advert)
        store.setChapterIncludedByDefault(true, kind: .promotion)
        let defaults = store.defaults
        let reopened = try AppStore(context: ModelContext(store.container), defaults: defaults)
        let savedExisting = try XCTUnwrap(reopened.episode(withID: existing.id))
        let savedNext = try XCTUnwrap(reopened.episode(withID: next.id))
        XCTAssertEqual(savedExisting.chapters.map(\.isIncluded), [false, false, true, false, false])
        let chapters = try reopened.importShortcutChapters(text, into: savedNext)
        XCTAssertEqual(chapters.map(\.isIncluded), [true, true, true, true, false])
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 15, chapters: savedExisting.chapters, bypassIDs: [])?.chapter.kind, .advert)
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 15, chapters: savedExisting.chapters, bypassIDs: [])?.target, 20)
        XCTAssertNil(EpisodeRules.chapterSkip(at: 15, chapters: chapters, bypassIDs: []))
    }
    func testSubscriptionShowsUnplayedEpisodesAndRejectsDuplicate() throws {
        let store = try store()
        try store.subscribe(feed(), catalogID: 123)
        XCTAssertEqual(store.episodes.count, 4)
        XCTAssertEqual(store.inbox.map(\.title), ["Episode 3"])
        XCTAssertThrowsError(try store.subscribe(feed(), catalogID: 123))
        var alias = feed()
        alias.url = "https://example.com/alias"
        XCTAssertThrowsError(try store.subscribe(alias, catalogID: 123))
    }
    func testEditorialChapterSelectionPersistsForGroupMembers() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        episode.chapters = [
            Chapter(id: "a", title: "First", start: 0, end: 10, isAdvertisement: false),
            Chapter(id: "b", title: "Second", start: 12, end: 20, isAdvertisement: false),
            Chapter(id: "c", title: "Unclassified", start: 20, end: 30, isAdvertisement: false, unclassified: true)
        ]
        let group = try XCTUnwrap(ChapterGroup.groups(for: episode.chapters).first)
        store.setChapterIncluded(false, group: group, in: episode)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        let saved = try XCTUnwrap(reloaded.episodes.first(where: { $0.id == episode.id }))
        XCTAssertEqual(saved.chapters.map(\.isIncluded), [false, false, true])
        store.setChapterIncluded(true, group: group, in: episode)
        XCTAssertTrue(episode.chapters.allSatisfy(\.isIncluded))
    }
    func testUnplayedCountAndUnsubscribeRemovePodcastAndEpisodes() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        store.episodes.forEach { $0.placement = .inbox }
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)
        let playedEpisode = try XCTUnwrap(store.episodes.first)
        playedEpisode.played = true
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 3)

        try store.unsubscribe(podcast)

        XCTAssertTrue(store.podcasts.isEmpty)
        XCTAssertTrue(store.episodes.isEmpty)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertTrue(reloaded.podcasts.isEmpty)
        XCTAssertTrue(reloaded.episodes.isEmpty)
    }
    func testCachedUnplayedCountsFollowMembershipAndRepeatedPlayedChanges() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        store.episodes.forEach { $0.placement = .inbox }
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)

        var otherFeed = feed()
        otherFeed.url = "https://example.com/other"
        try store.subscribe(otherFeed)
        let otherPodcast = try XCTUnwrap(store.podcasts.first { $0.id != podcast.id })
        store.episodes.filter { $0.podcastID == otherPodcast.id }.forEach { $0.placement = .inbox }
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 4)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)

        let episode = try XCTUnwrap(store.episodes.first)
        for _ in 0..<3 {
            store.archive(episode, played: true)
            XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 3)
            XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 4)
            store.markUnplayed(episode)
            XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)
        }
        episode.podcastID = otherPodcast.id
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 3)
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 5)

        store.episodes.removeAll { $0.id == episode.id }
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 4)
        store.episodes.append(episode)
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 5)

        try store.unsubscribe(otherPodcast)
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 0)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 3)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.unplayedEpisodeCount(for: podcast), 3)
    }
    func testCachedUnplayedCountsDoNotInvalidateForPlaybackOrDownloadProgress() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let episode = try XCTUnwrap(store.episodes.first)
        store.episodes.forEach { $0.placement = .inbox }
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)
        let invalidated = expectation(description: "Unplayed counts remain cached")
        invalidated.isInverted = true
        withObservationTracking {
            _ = store.unplayedEpisodeCount(for: podcast)
        } onChange: {
            invalidated.fulfill()
        }

        episode.progress = 120
        episode.downloadProgress = 0.5
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 4)
        wait(for: [invalidated], timeout: 0.01)
    }
    func testUnplayedBadgeCountExcludesArchivedEpisodesAndTracksPlacementChanges() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let archived = try XCTUnwrap(store.episodes.first { $0.placement == .history })
        let active = try XCTUnwrap(store.episodes.first { $0.placement == .inbox })

        XCTAssertFalse(archived.played)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 1)
        store.moveToInbox(archived)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 2)
        store.archive(active)
        XCTAssertFalse(active.played)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 1)
        store.moveToInbox(active)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 2)
    }
    func testMarkUnplayedRestoresArchivedEpisodeToInbox() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        store.archive(episode, played: true)
        episode.progress = 120

        EpisodeAction.markUnplayed.perform(episode, store: store, inbox: false, onGoToPodcast: nil)

        XCTAssertFalse(episode.played)
        XCTAssertEqual(episode.progress, 0)
        XCTAssertEqual(episode.placement, .inbox)
        XCTAssertTrue(store.inbox.contains { $0.id == episode.id })
        store.finishInteractionWork()
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        let saved = try XCTUnwrap(reloaded.episode(withID: episode.id))
        XCTAssertFalse(saved.played)
        XCTAssertEqual(saved.progress, 0)
        XCTAssertEqual(saved.placement, .inbox)
        XCTAssertTrue(reloaded.inbox.contains { $0.id == episode.id })
    }
    func testInboxExcludesPlayedQueuedAndCurrentEpisodes() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.published > $1.published }
        rows[0].placement = .queued
        rows[1].placement = .current
        rows[2].placement = .inbox
        rows[3].placement = .inbox
        rows[2].played = true

        XCTAssertEqual(store.inbox.map(\.id), [rows[3].id])

        rows[2].played = false
        XCTAssertEqual(store.inbox.map(\.id), [rows[2].id, rows[3].id])

        rows[0].played = true
        store.markUnplayed(rows[0])
        XCTAssertEqual(rows[0].placement, .queued)
        XCTAssertEqual(store.inbox.map(\.id), [rows[2].id, rows[3].id])
    }
    func testArchiveAllPreservesPlayedStatusAndProgressForSelectedPodcast() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let rows = store.episodes
        rows[0].placement = .current
        rows[0].progress = 42
        rows[1].placement = .queued
        rows[1].played = true
        rows[2].placement = .someday
        rows[3].placement = .history
        var otherFeed = feed()
        otherFeed.url = "https://example.com/other"
        try store.subscribe(otherFeed)
        let otherPodcast = try XCTUnwrap(store.podcasts.first { $0.id != podcast.id })

        store.archiveAll(for: podcast)

        XCTAssertNil(store.current)
        XCTAssertTrue(rows.allSatisfy { $0.placement == .history })
        XCTAssertEqual(rows.map(\.played), [false, true, false, false])
        XCTAssertEqual(rows[0].progress, 42)
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 1)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        let saved = try XCTUnwrap(reloaded.episode(withID: rows[0].id))
        XCTAssertEqual(saved.placement, .history)
        XCTAssertFalse(saved.played)
        XCTAssertEqual(saved.progress, 42)
        XCTAssertTrue(try XCTUnwrap(reloaded.episode(withID: rows[1].id)).played)
    }
    func testMarkAllPlayedArchivesOnlyUnplayedEpisodesOfSelectedPodcast() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let alreadyPlayed = try XCTUnwrap(store.episodes.first)
        alreadyPlayed.played = true
        alreadyPlayed.placement = .history
        alreadyPlayed.progress = 120
        let current = try XCTUnwrap(store.episodes.last)
        current.placement = .current
        var otherFeed = feed()
        otherFeed.url = "https://example.com/other"
        try store.subscribe(otherFeed)
        let otherPodcast = try XCTUnwrap(store.podcasts.first { $0.id != podcast.id })

        store.markAllPlayed(for: podcast)

        XCTAssertNil(store.current)
        XCTAssertEqual(store.unplayedEpisodeCount(for: podcast), 0)
        XCTAssertEqual(store.unplayedEpisodeCount(for: otherPodcast), 1)
        XCTAssertEqual(alreadyPlayed.progress, 120)
        XCTAssertTrue(store.episodes.filter { $0.podcastID == podcast.id }.allSatisfy {
            $0.played && $0.placement == .history
        })
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.unplayedEpisodeCount(for: podcast), 0)
        XCTAssertEqual(reloaded.unplayedEpisodeCount(for: otherPodcast), 1)
    }
    func testPodcastOverridesSurviveRefreshAndResetToLatestFeed() async throws {
        let library = try store()
        var source = feed(episodeCount: 1)
        source.episodes[0].artworkURL = "https://example.com/episode.jpg"
        try library.subscribe(source)
        let podcast = try XCTUnwrap(library.podcasts.first)
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 80, height: 40))
        }
        let jpeg = try await PodcastCover.prepare(photo)
        try await library.setPodcastOverrides(for: podcast, title: " My Show ", publisher: "My Publisher",
                                              artwork: .replace(jpeg))
        let id = try XCTUnwrap(podcast.artworkOverrideID)
        defer { PodcastCover.remove(id) }
        source.title = "New Show"
        source.publisher = "New Publisher"
        source.artworkURL = "https://example.com/new.jpg"
        let loader = RefreshLoader(feed: source)
        await library.refreshFeeds { try await loader.load($0) }

        let reloaded = try AppStore(context: ModelContext(library.container), defaults: library.defaults)
        let show = try XCTUnwrap(reloaded.podcasts.first)
        XCTAssertEqual(show.displayTitle, "My Show")
        XCTAssertEqual(show.displayPublisher, "My Publisher")
        XCTAssertEqual(reloaded.episodes.first?.episodeArtworkURL, source.episodes[0].artworkURL)
        let url = try XCTUnwrap(show.displayArtworkURL.flatMap(URL.init(string:)))
        let image = await ArtworkCache.shared.image(for: url, pixelSize: 64)
        let cover = try XCTUnwrap(image)
        XCTAssertEqual(cover.size.width, cover.size.height)

        try await reloaded.setPodcastOverrides(for: show, title: "  ", publisher: "My Publisher", artwork: .unchanged)
        XCTAssertEqual(show.displayTitle, source.title)
        XCTAssertEqual(show.displayPublisher, "My Publisher")
        XCTAssertEqual(show.artworkOverrideID, id)
        try await reloaded.setPodcastOverrides(for: show, title: "", publisher: "", artwork: .useFeed)
        XCTAssertEqual(show.displayPublisher, source.publisher)
        XCTAssertEqual(show.displayArtworkURL, source.artworkURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PodcastCover.file(for: id).path))
    }

    func testVersionSixPodcastMigratesWithFeedDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ModelConfiguration(url: directory.appendingPathComponent("Library.store"))
        do {
            let old = try ModelContainer(for: Schema(versionedSchema: LibrarySchemaV6.self), configurations: config)
            let podcast = LibrarySchemaV6.Podcast(feedURL: "https://example.com/rss", title: "Show", publisher: "Publisher")
            podcast.artworkURL = "https://example.com/cover.jpg"
            podcast.autoDownload = true
            old.mainContext.insert(podcast)
            try old.mainContext.save()
        }
        let new = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                     migrationPlan: LibraryMigration.self, configurations: config)
        let podcast = try XCTUnwrap(new.mainContext.fetch(FetchDescriptor<Podcast>()).first)
        XCTAssertTrue(podcast.autoDownload)
        XCTAssertEqual(podcast.displayTitle, "Show")
        XCTAssertEqual(podcast.displayPublisher, "Publisher")
        XCTAssertEqual(podcast.displayArtworkURL, "https://example.com/cover.jpg")
    }

    func testPodcastDescriptionPersistsAndUpdatesOnRefresh() async throws {
        let store = try store()
        var original = feed()
        original.summary = "Original description"
        try store.subscribe(original)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.podcasts.first?.summary, original.summary)

        original.summary = "Updated description"
        let loader = RefreshLoader(feed: original)
        await store.refreshFeeds { try await loader.load($0) }
        let refreshed = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(refreshed.podcasts.first?.summary, original.summary)
    }
    func testConcurrentRefreshAppliesEachFeedToItsOwnPodcast() async throws {
        let store = try store()
        @Sendable func show(_ number: Int, episodes: Int) -> PodcastFeed {
            PodcastFeed(url: "https://example.com/\(number).rss", title: "Show \(number)", publisher: "Publisher",
                        language: "en", episodes: (0..<episodes).map {
                FeedEpisode(key: "\(number)-\($0)", title: "Show \(number) episode \($0)",
                            enclosureURL: "https://example.com/\(number)/\($0).mp3",
                            published: Date(timeIntervalSince1970: Double($0) * 86400), notes: "")
            })
        }
        for number in 0..<6 { try store.subscribe(show(number, episodes: 1)) }
        await store.refreshFeeds { url in
            let number = Int(url.split(separator: "/").last!.split(separator: ".").first!)!
            try await Task.sleep(for: .milliseconds((6 - number) * 5))
            return show(number, episodes: 3)
        }
        for podcast in store.podcasts {
            let number = Int(podcast.feedURL.split(separator: "/").last!.split(separator: ".").first!)!
            XCTAssertEqual(podcast.title, "Show \(number)")
            let titles = Set(store.episodes.filter { $0.podcastID == podcast.id }.map(\.title))
            XCTAssertEqual(titles, Set((0..<3).map { "Show \(number) episode \($0)" }))
        }
    }
    func testRefreshIsHourlyIncludingAcrossStoreRecreation() async throws {
        let store = try store()
        let feed = feed()
        try store.subscribe(feed)
        let loader = RefreshLoader(feed: feed)
        let start = Date()
        await store.refreshFeeds(now: start) { try await loader.load($0) }
        let firstCount = await loader.calls
        XCTAssertEqual(firstCount, 1)
        XCTAssertEqual(store.nextRefreshDate, start.addingTimeInterval(3600))
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        reloaded.refresh()
        XCTAssertFalse(reloaded.refreshing)
        await reloaded.refreshFeeds(now: start.addingTimeInterval(3599)) { try await loader.load($0) }
        let throttledCount = await loader.calls
        XCTAssertEqual(throttledCount, 1)
        await reloaded.refreshFeeds(now: start.addingTimeInterval(3600)) { try await loader.load($0) }
        let hourlyCount = await loader.calls
        XCTAssertEqual(hourlyCount, 2)
    }
    func testManualRefreshRespectsHourlyLimit() async throws {
        let store = try store()
        let feed = feed()
        try store.subscribe(feed)
        let loader = RefreshLoader(feed: feed)
        let start = Date()

        await store.refreshFeeds(now: start) { try await loader.load($0) }
        await store.refreshFeeds(now: start.addingTimeInterval(60), manual: true) {
            try await loader.load($0)
        }

        let count = await loader.calls
        XCTAssertEqual(count, 1)
        XCTAssertEqual(store.nextRefreshDate, start.addingTimeInterval(3600))
    }

    func testFailedRefreshIsAlsoThrottledAndClearsBusyState() async throws {
        let store = try store()
        try store.subscribe(feed())
        let loader = RefreshLoader(feed: feed(), fail: true)
        let start = Date()
        await store.refreshFeeds(now: start) { try await loader.load($0) }
        XCTAssertFalse(store.refreshing)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.failedFeedCount, 1)
        await store.refreshFeeds(now: start.addingTimeInterval(1800)) { try await loader.load($0) }
        let count = await loader.calls
        XCTAssertEqual(count, 1)
    }
    func testRefreshUpdatesMetadataWithoutReplacingCurrentMediaOrPlaybackState() async throws {
        let store = try store()
        let original = feed()
        try store.subscribe(original)
        let current = try XCTUnwrap(store.inbox.first)
        current.placement = .current
        current.progress = 42
        let archived = try XCTUnwrap(store.episodes.first { $0.identity.hasSuffix("|0") })
        archived.placement = .history
        archived.played = true
        archived.progress = 60
        var updated = original
        updated.episodes[0].enclosureURL = "https://example.com/replaced.mp3"
        updated.episodes[3].title = "Updated title"
        updated.episodes[3].fileSize = 5000
        let loader = RefreshLoader(feed: updated)
        await store.refreshFeeds { try await loader.load($0) }
        XCTAssertEqual(current.enclosureURL, original.episodes[0].enclosureURL)
        XCTAssertEqual(current.placement, .current)
        XCTAssertEqual(current.progress, 42)
        XCTAssertEqual(archived.placement, .history)
        XCTAssertTrue(archived.played)
        XCTAssertEqual(archived.progress, 60)
        XCTAssertEqual(archived.title, "Updated title")
        XCTAssertEqual(archived.fileSize, 5000)
    }
    func testAutoDownloadAppliesOnlyToNewInboxEpisodes() async throws {
        let store = try store()
        var original = feed()
        original.episodes = Array(original.episodes.prefix(1))
        try store.subscribe(original)
        let podcast = try XCTUnwrap(store.podcasts.first)
        let existing = try XCTUnwrap(store.inbox.first)

        var disabledFeed = original
        disabledFeed.episodes.insert(
            FeedEpisode(key: "new-off", title: "Off", enclosureURL: "http://127.0.0.1:1/off.mp3",
                        published: .now, notes: ""), at: 0
        )
        let start = Date()
        await store.refreshFeeds(now: start) { [disabledFeed] _ in disabledFeed }
        let disabledEpisode = try XCTUnwrap(store.episodes.first { $0.identity.hasSuffix("|new-off") })
        XCTAssertNil(disabledEpisode.downloadToken)

        podcast.autoDownload = true
        store.settingsChanged()
        XCTAssertNil(existing.downloadToken)
        XCTAssertNil(disabledEpisode.downloadToken)

        var enabledFeed = disabledFeed
        enabledFeed.episodes.insert(
            FeedEpisode(key: "new-on", title: "On", enclosureURL: "http://127.0.0.1:1/on.mp3",
                        published: .now, notes: ""), at: 0
        )
        await store.refreshFeeds(now: start.addingTimeInterval(3600)) { [enabledFeed] _ in enabledFeed }
        let enabledEpisode = try XCTUnwrap(store.episodes.first { $0.identity.hasSuffix("|new-on") })
        XCTAssertNotNil(enabledEpisode.downloadToken)
        XCTAssertNil(disabledEpisode.downloadToken)
        store.cancelDownload(enabledEpisode)

        await store.refreshFeeds(now: start.addingTimeInterval(7200)) { [enabledFeed] _ in enabledFeed }
        XCTAssertNil(enabledEpisode.downloadToken)
    }
    func testAutoDownloadStartsBeforeOtherPodcastRefreshCompletes() async throws {
        let store = try store()
        var fastFeed = feed(episodeCount: 1)
        fastFeed.url = "https://example.com/fast.rss"
        var slowFeed = feed(episodeCount: 1)
        slowFeed.url = "https://example.com/slow.rss"
        try store.subscribe(fastFeed)
        try store.subscribe(slowFeed)
        let fastPodcast = try XCTUnwrap(store.podcasts.first { $0.feedURL == fastFeed.url })
        fastPodcast.autoDownload = true

        var updatedFastFeed = fastFeed
        updatedFastFeed.episodes.insert(
            FeedEpisode(key: "new", title: "New episode", enclosureURL: "http://127.0.0.1:1/new.mp3",
                        published: .now, notes: ""), at: 0
        )
        let fastUpdate = updatedFastFeed
        let slowUpdate = slowFeed
        let refresh = Task {
            await store.refreshFeeds { url in
                if url == slowUpdate.url {
                    try await Task.sleep(for: .seconds(30))
                    return slowUpdate
                }
                return fastUpdate
            }
        }

        var newEpisode: Episode?
        for _ in 0..<100 {
            newEpisode = store.episodes.first { $0.identity.hasSuffix("|new") }
            if let newEpisode, newEpisode.downloadState != "Not downloaded" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let downloadStarted = newEpisode.map { $0.downloadState != "Not downloaded" } ?? false
        refresh.cancel()
        await refresh.value
        if let newEpisode { store.cancelDownload(newEpisode) }

        XCTAssertTrue(downloadStarted)
    }

    func testConcurrentRefreshCallersWaitForTheSameJob() async throws {
        let store = try store()
        try store.subscribe(feed())
        let loader = RefreshLoader(feed: feed(), delay: .milliseconds(40))
        let first = Task { await store.refreshFeeds { try await loader.load($0) } }
        while !store.refreshing { await Task.yield() }
        await store.refreshFeeds { try await loader.load($0) }
        XCTAssertFalse(store.refreshing)
        await first.value
        let count = await loader.calls
        XCTAssertEqual(count, 1)
    }
    func testCancellationStopsRefreshWithoutErrorOrImmediateRetry() async throws {
        let store = try store()
        try store.subscribe(feed())
        let loader = RefreshLoader(feed: feed(), delay: .seconds(60))
        let work = Task { await store.refreshFeeds { try await loader.load($0) } }
        while await loader.calls == 0 { await Task.yield() }
        work.cancel()
        await work.value
        XCTAssertFalse(store.refreshing)
        XCTAssertNil(store.errorMessage)
        await store.refreshFeeds { try await loader.load($0) }
        let count = await loader.calls
        XCTAssertEqual(count, 1)
    }
    func testLargeRefreshYieldsToUIAndPreservesUserChangesAndPersistsEpisodes() async throws {
        let store = try store()
        let originalFeed = feed()
        try store.subscribe(originalFeed)
        let existing = try XCTUnwrap(store.inbox.first)
        existing.progress = 42
        var updated = originalFeed
        updated.episodes += (4..<1004).map {
            FeedEpisode(key: "\($0)", title: "Episode \($0)", enclosureURL: "https://example.com/\($0).mp3",
                        published: Date(timeIntervalSince1970: Double($0) * 86400), notes: "New notes")
        }
        // Repeated GUIDs must not create duplicate models, including within a batch.
        updated.episodes.append(updated.episodes[50])
        let loader = RefreshLoader(feed: updated)
        var uiTurns = 0
        let work = Task { await store.refreshFeeds { try await loader.load($0) } }
        while !store.refreshing { await Task.yield() }
        while store.refreshing {
            try await Task.sleep(for: .milliseconds(1))
            uiTurns += 1
            if uiTurns == 1 {
                store.enqueue(existing, first: true)
                // Queueing starts a real download; cancel it so the test never depends on example.com.
                store.cancelDownload(existing)
            }
        }
        await work.value
        XCTAssertGreaterThan(uiTurns, 5)
        XCTAssertEqual(store.episodes.count, 1004)
        XCTAssertEqual(store.queue.map(\.id), [existing.id])
        XCTAssertEqual(existing.progress, 42)
        XCTAssertNil(store.errorMessage)
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.episodes.count, 1004)
        XCTAssertEqual(reloaded.queue.map(\.id), [existing.id])
    }
    func testReimportingOPMLSkipsExistingFeedsAndPreservesTheirState() async throws {
        let store = try store()
        try store.subscribe(feed())
        let existing = try XCTUnwrap(store.podcasts.first)
        existing.title = "My Show Name"
        existing.automaticDownloadAnalysisOverride = false
        let originalEpisodes = store.episodes.count
        try store.save()

        var missingFeed = feed()
        missingFeed.url = "http://example.com/missing"
        missingFeed.title = "New Show"
        let opml = Data("""
        <opml><body>
          <outline text="Show" type="rss" xmlUrl="HTTPS://EXAMPLE.COM:443/rss#old"/>
          <outline text="Show again" type="rss" xmlUrl="https://example.com/rss"/>
          <outline text="New show" type="rss" xmlUrl="http://example.com/missing"/>
          <outline text="New show again" type="rss" xmlUrl="http://example.com/missing"/>
        </body></opml>
        """.utf8)
        var loadedURLs: [String] = []
        let result = try await store.importOPML(opml) { url in
            loadedURLs.append(url)
            return missingFeed
        }

        XCTAssertEqual(result.imported, 1)
        XCTAssertEqual(result.skipped, 3)
        XCTAssertTrue(result.failures.isEmpty)
        XCTAssertEqual(loadedURLs, ["http://example.com/missing"])
        XCTAssertEqual(store.podcasts.count, 2)
        let preserved = try XCTUnwrap(store.podcasts.first { $0.id == existing.id })
        XCTAssertEqual(preserved.title, "My Show Name")
        XCTAssertEqual(preserved.automaticDownloadAnalysisOverride, false)
        XCTAssertEqual(store.episodes.count, originalEpisodes + missingFeed.episodes.count)
    }
    func testPodcastAnalysisSettingsAndEpisodeSizePersistIndependently() throws {
        let store = try store()
        var firstFeed = feed()
        firstFeed.episodes[0].fileSize = 4_000_000
        try store.subscribe(firstFeed)
        var secondFeed = feed()
        secondFeed.url = "https://example.com/other"
        try store.subscribe(secondFeed)
        store.podcasts[0].automaticDownloadAnalysisOverride = false
        store.podcasts[1].automaticDownloadAnalysisOverride = true
        try store.save()
        let reloaded = try AppStore(context: ModelContext(store.context.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.podcasts.first { $0.feedURL == firstFeed.url }?.automaticDownloadAnalysisOverride, false)
        XCTAssertEqual(reloaded.podcasts.first { $0.feedURL == secondFeed.url }?.automaticDownloadAnalysisOverride, true)
        XCTAssertEqual(reloaded.episodes.first { $0.identity == store.episodes[0].identity }?.fileSize, 4_000_000)
    }
    func testQueueActionsDeduplicateReorderAndPersist() throws {
        let defaults = testDefaults()
        let store = try store(defaults: defaults)
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.title < $1.title }
        store.enqueue(rows[0], first: false)
        store.enqueue(rows[1], first: false)
        store.enqueue(rows[0], first: false)
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id])
        store.enqueue(rows[2], first: true)
        store.reorder(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id, rows[2].id])
        let reloaded = try AppStore(context: ModelContext(store.context.container), defaults: defaults)
        XCTAssertEqual(reloaded.queue.map(\.id), store.queue.map(\.id))
        store.moveToInbox(rows[0])
        XCTAssertFalse(store.queue.contains { $0.id == rows[0].id })
    }

    func testCachedEpisodeListsTrackMembershipPlayedStateAndLibraryChanges() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.published > $1.published }
        for episode in rows { episode.placement = .history }

        func check(queue: [Episode] = [], inbox: [Episode] = [], someday: [Episode] = []) {
            // Read twice to exercise both freshly built and cached lists.
            for _ in 0..<2 {
                XCTAssertEqual(store.queue.map(\.id), queue.map(\.id))
                XCTAssertEqual(store.inbox.map(\.id), inbox.map(\.id))
                XCTAssertEqual(store.someday.map(\.id), someday.map(\.id))
            }
        }

        check()
        rows[0].placement = .inbox
        rows[1].placement = .queued
        rows[2].placement = .someday
        check(queue: [rows[1]], inbox: [rows[0]], someday: [rows[2]])
        rows[0].played = true
        check(queue: [rows[1]], someday: [rows[2]])
        rows[0].played = false
        check(queue: [rows[1]], inbox: [rows[0]], someday: [rows[2]])
        rows[1].placement = .current
        rows[2].placement = .inbox
        check(inbox: [rows[0], rows[2]])

        let added = Episode(podcastID: rows[0].podcastID, identity: "cached-list-added",
                            title: "Added", enclosureURL: "https://example.com/added.mp3",
                            published: .distantFuture, duration: nil, notes: "")
        added.placement = .inbox
        store.context.insert(added)
        store.episodes.append(added)
        check(inbox: [added, rows[0], rows[2]])
        store.episodes.removeAll { $0.id == added.id }
        store.context.delete(added)
        check(inbox: [rows[0], rows[2]])
    }

    func testMaintenanceRemovesEpisodesWithoutPodcast() throws {
        let store = try store()
        try store.subscribe(feed())
        let kept = store.episodes.count
        let orphan = Episode(podcastID: UUID(), identity: "orphan", title: "Orphan",
                             enclosureURL: "https://example.com/orphan.mp3", published: .now, duration: nil, notes: "")
        orphan.placement = .inbox
        store.context.insert(orphan)
        store.episodes.append(orphan)
        store.persist()
        XCTAssertTrue(store.inbox.contains { $0.id == orphan.id })

        store.removeOrphanedEpisodes()
        XCTAssertEqual(store.episodes.count, kept)
        XCTAssertNil(store.episode(withID: orphan.id))
        XCTAssertFalse(store.inbox.contains { $0.id == orphan.id })
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.episodes.count, kept)
    }

    func testDownloadedAudioKeepsOnlyKnownAudioExtensions() {
        XCTAssertEqual(DownloadManager.audioFileExtension(url: URL(string: "https://example.com/a/Show.M4A?x=1"), mimeType: nil), "m4a")
        XCTAssertEqual(DownloadManager.audioFileExtension(url: URL(string: "https://example.com/get.php?id=1"), mimeType: "audio/mp4"), "m4a")
        XCTAssertEqual(DownloadManager.audioFileExtension(url: URL(string: "https://example.com/stream"), mimeType: "application/octet-stream"), "mp3")
        XCTAssertEqual(DownloadManager.audioFileExtension(url: nil, mimeType: nil), "mp3")
    }

    func testDownloadedAudioRejectsHTTPStatusAndHTTPSDowngrade() throws {
        let https = try XCTUnwrap(URL(string: "https://example.com/audio.mp3"))
        let http = try XCTUnwrap(URL(string: "http://example.com/audio.mp3"))
        let forbidden = HTTPURLResponse(url: https, statusCode: 403, httpVersion: nil, headerFields: nil)!

        XCTAssertEqual(DownloadManager.responseError(response: forbidden,
                                                     originalURL: https,
                                                     responseURL: https)?.localizedDescription,
                       "The audio server returned HTTP 403.")
        XCTAssertEqual(DownloadManager.responseError(response: HTTPURLResponse(url: http,
                                                                               statusCode: 200,
                                                                               httpVersion: nil,
                                                                               headerFields: nil),
                                                     originalURL: https,
                                                     responseURL: http)?.localizedDescription,
                       "The audio server redirected from HTTPS to HTTP.")
    }

    func testAsyncDownloadFailureDoesNotOpenModalAlert() throws {
        let store = try store()
        try store.subscribe(feed(episodeCount: 1))
        let episode = try XCTUnwrap(store.episodes.first)
        episode.downloadState = "Downloading"
        episode.downloadToken = "download-token"

        store.downloadFailed(id: episode.id,
                             token: "download-token",
                             error: AppFailure.message("The audio server returned HTTP 403."))

        XCTAssertEqual(episode.downloadState, "Download failed")
        XCTAssertEqual(episode.analysisError, "The audio server returned HTTP 403.")
        XCTAssertNil(store.errorMessage)
    }

    func testCachedEpisodeListsTrackPublicationAndCustomQueueOrdering() throws {
        let store = try store()
        try store.subscribe(feed(episodeCount: 6))
        let rows = store.episodes.sorted { $0.published > $1.published }
        for (index, episode) in rows.enumerated() {
            episode.placement = index < 2 ? .queued : index < 4 ? .inbox : .someday
            episode.queueOrder = index
        }
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id, rows[1].id])
        XCTAssertEqual(store.inbox.map(\.id), [rows[2].id, rows[3].id])
        XCTAssertEqual(store.someday.map(\.id), [rows[4].id, rows[5].id])

        for index in [1, 3, 5] { rows[index].published = .distantFuture }
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id])
        XCTAssertEqual(store.inbox.map(\.id), [rows[3].id, rows[2].id])
        XCTAssertEqual(store.someday.map(\.id), [rows[5].id, rows[4].id])

        store.useManualQueueOrder()
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id, rows[1].id])
        rows[1].queueOrder = -1
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id])
        store.setSort(for: .queue, oldestFirst: true)
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id, rows[1].id])
        store.setSort(for: .inbox, oldestFirst: true)
        XCTAssertEqual(store.inbox.map(\.id), [rows[2].id, rows[3].id])
        store.setSort(for: .someday, oldestFirst: true)
        XCTAssertEqual(store.someday.map(\.id), [rows[4].id, rows[5].id])
    }

    func testListSortDirectionsAreIndependentAndPersisted() throws {
        let defaults = testDefaults()
        let store = try store(defaults: defaults)
        try store.subscribe(feed(episodeCount: 6))
        let rows = store.episodes.sorted { $0.published < $1.published }
        for episode in rows[0...1] { episode.placement = .queued }
        for episode in rows[2...3] { episode.placement = .inbox }
        for episode in rows[4...5] { episode.placement = .someday }
        store.persist()

        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id])
        XCTAssertEqual(store.inbox.map(\.id), [rows[3].id, rows[2].id])
        XCTAssertEqual(store.someday.map(\.id), [rows[5].id, rows[4].id])
        store.setSort(for: .queue, oldestFirst: true)
        store.setSort(for: .someday, oldestFirst: true)
        let reloaded = try AppStore(context: ModelContext(store.context.container), defaults: defaults)
        XCTAssertEqual(reloaded.queue.map(\.id), [rows[0].id, rows[1].id])
        XCTAssertEqual(reloaded.inbox.map(\.id), [rows[3].id, rows[2].id])
        XCTAssertEqual(reloaded.someday.map(\.id), [rows[4].id, rows[5].id])
        reloaded.setSort(for: .inbox, oldestFirst: true)
        XCTAssertEqual(reloaded.inbox.map(\.id), [rows[2].id, rows[3].id])

        rows[0].published = rows[1].published
        let tied = [rows[0], rows[1]].sorted { $0.identity < $1.identity }.map(\.id)
        XCTAssertEqual(store.queue.map(\.id), tied)
        store.setSort(for: .queue, oldestFirst: false)
        XCTAssertEqual(store.queue.map(\.id), tied)
    }

    func testQueueSortAndCustomOrderControlPlaybackAndSurviveReload() throws {
        let defaults = testDefaults()
        let store = try store(defaults: defaults)
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.published < $1.published }
        rows[0].placement = .current
        for episode in rows[1...] { episode.placement = .queued }
        store.persist()

        XCTAssertEqual(store.queue.map(\.id), [rows[3].id, rows[2].id, rows[1].id])
        store.enqueue(rows[3], first: true)
        store.move(rows[3], by: -1)
        XCTAssertFalse(store.queueUsesCustomOrder)
        store.move(rows[1], by: -1)
        XCTAssertTrue(store.queueUsesCustomOrder)
        XCTAssertEqual(store.queue.map(\.id), [rows[3].id, rows[1].id, rows[2].id])
        store.enqueue(rows[2], first: true)
        XCTAssertEqual(store.queue.map(\.id), [rows[2].id, rows[3].id, rows[1].id])
        let reloaded = try AppStore(context: ModelContext(store.context.container), defaults: defaults)
        XCTAssertTrue(reloaded.queueUsesCustomOrder)
        XCTAssertEqual(reloaded.queue.map(\.id), [rows[2].id, rows[3].id, rows[1].id])
        reloaded.setSort(for: .queue, oldestFirst: true)
        XCTAssertFalse(reloaded.queueUsesCustomOrder)
        XCTAssertEqual(reloaded.queue.map(\.id), [rows[1].id, rows[2].id, rows[3].id])
        reloaded.useManualQueueOrder()
        XCTAssertTrue(reloaded.queueUsesCustomOrder)
        // Manual restores the remembered custom order rather than the date order shown before.
        XCTAssertEqual(reloaded.queue.map(\.id), [rows[2].id, rows[3].id, rows[1].id])
        reloaded.completeCurrent()
        XCTAssertEqual(reloaded.current?.id, rows[2].id)
        reloaded.playback.stop()
    }

    func testQueueAndSomedayDownloadWithoutAutoDownload() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        XCTAssertFalse(podcast.autoDownload)
        let rows = store.episodes.sorted { $0.title < $1.title }
        for episode in rows {
            episode.enclosureURL = "http://127.0.0.1:1/\(episode.id).mp3"
        }

        store.enqueue(rows[0], first: true)
        XCTAssertNotNil(rows[0].downloadToken)
        let queueToken = rows[0].downloadToken
        store.enqueue(rows[0], first: false)
        XCTAssertEqual(rows[0].downloadToken, queueToken)

        store.moveToSomeday(rows[1])
        XCTAssertNotNil(rows[1].downloadToken)
        let somedayToken = rows[1].downloadToken
        store.enqueue(rows[1], first: false)
        XCTAssertEqual(rows[1].downloadToken, somedayToken)

        rows[2].downloadState = "Downloading"
        rows[2].downloadToken = "existing-transfer"
        store.moveToSomeday(rows[2])
        XCTAssertEqual(rows[2].downloadToken, "existing-transfer")

        store.cancelDownload(rows[0])
        store.cancelDownload(rows[1])
        store.cancelDownload(rows[2])
        store.enqueue(rows[0], first: true)
        XCTAssertNil(rows[0].downloadToken)
    }
    func testMovingToInboxUsesPodcastAutoDownload() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let rows = store.episodes.sorted { $0.title < $1.title }
        rows[0].placement = .history
        rows[1].placement = .history
        rows[0].enclosureURL = "http://127.0.0.1:1/off.mp3"
        rows[1].enclosureURL = "http://127.0.0.1:1/on.mp3"
        store.moveToInbox(rows[0])
        XCTAssertNil(rows[0].downloadToken)
        podcast.autoDownload = true
        store.moveToInbox(rows[1])
        XCTAssertNotNil(rows[1].downloadToken)
        store.cancelDownload(rows[1])
    }
    func testSomedayMovesPersistAndStayOutsideInboxQueueAndRetention() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.published > $1.published }
        let podcast = try XCTUnwrap(store.podcasts.first)
        podcast.inactiveDays = 1
        podcast.episodeLimit = 1
        let transcript = [TranscriptSegment(id: 0, start: 0, end: 60, text: "Editorial speech")]
        let chapters = [Chapter(id: "content", title: "Segment 1", start: 0, end: 60, isAdvertisement: false)]
        for (episode, placement) in zip(rows, [Placement.queued, .inbox, .history, .current]) {
            episode.placement = placement
            episode.localFilename = "\(episode.id).mp3"
            episode.downloadState = "Downloaded"
            episode.progress = 42
            episode.transcript = transcript
            episode.chapters = chapters
            store.moveToSomeday(episode)
            XCTAssertEqual(episode.progress, 42)
            XCTAssertEqual(episode.transcript, transcript)
            XCTAssertEqual(episode.chapters, chapters)
            XCTAssertNotNil(episode.localFilename)
        }
        store.enforceRetention()
        XCTAssertNil(store.current)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertTrue(store.inbox.isEmpty)
        XCTAssertEqual(store.someday.map(\.id), rows.map(\.id))
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertEqual(reloaded.someday.map(\.id), rows.map(\.id))
        XCTAssertTrue(reloaded.inbox.isEmpty)
        XCTAssertTrue(reloaded.queue.isEmpty)

        podcast.inactiveDays = 0
        podcast.episodeLimit = 0
        store.enqueue(rows[0], first: true)
        store.moveToInbox(rows[1])
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id])
        XCTAssertEqual(store.inbox.map(\.id), [rows[1].id])
        XCTAssertEqual(store.someday.map(\.id), [rows[2].id, rows[3].id])
    }
    func testSomedayPreservesInFlightDownloadAndQueuesAnalysisOnCompletion() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.inbox.first)
        let token = UUID().uuidString
        episode.downloadState = "Downloading"
        episode.downloadToken = token
        episode.downloadProgress = 0.5
        store.moveToSomeday(episode)
        XCTAssertEqual(episode.downloadToken, token)
        XCTAssertEqual(episode.downloadProgress, 0.5)
        XCTAssertEqual(episode.downloadState, "Downloading")

        XCTAssertTrue(try store.acceptDownload(id: episode.id, token: token,
                                              filename: "\(token).mp3", duration: 1800))
        XCTAssertTrue(episode.pendingGeneration)
        XCTAssertEqual(episode.placement, .someday)
        XCTAssertTrue(store.queue.isEmpty)
        XCTAssertFalse(store.inbox.contains { $0.id == episode.id })
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertTrue(try XCTUnwrap(reloaded.someday.first).pendingGeneration)
    }
    func testMovingPlayedEpisodeToSomedayResetsProgressWithoutRemovingAudio() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        episode.played = true
        episode.progress = 120
        episode.localFilename = "saved.mp3"
        store.moveToSomeday(episode)
        XCTAssertFalse(episode.played)
        XCTAssertEqual(episode.progress, 0)
        XCTAssertEqual(episode.localFilename, "saved.mp3")
        XCTAssertFalse(store.inbox.contains { $0.id == episode.id })
        XCTAssertEqual(store.someday.map(\.id), [episode.id])
    }
    func testPlayMovesPreviousCurrentToFrontAndPreservesProgress() throws {
        let store = try store()
        try store.subscribe(feed())
        XCTAssertFalse(try XCTUnwrap(store.podcasts.first).autoDownload)
        store.updateNetwork(false)
        let rows = store.episodes.sorted { $0.title < $1.title }
        rows[0].placement = .current
        rows[0].progress = 42
        store.enqueue(rows[1], first: false)
        let audio = DownloadManager.directory.appendingPathComponent(UUID().uuidString + ".wav")
        try UITestFixtures.writeAudio(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        rows[2].localFilename = audio.lastPathComponent
        store.enqueue(rows[2], first: false)
        store.play(rows[2])
        XCTAssertEqual(store.current?.id, rows[2].id)
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id, rows[1].id])
        XCTAssertEqual(rows[0].progress, 42)
        XCTAssertEqual(rows[0].downloadState, "Not downloaded")
        XCTAssertNil(rows[0].downloadToken)
        XCTAssertFalse(rows[0].pendingGeneration)
        store.enqueue(rows[2], first: true)
        XCTAssertEqual(store.current?.id, rows[2].id)
        store.playback.stop()
    }
    func testInactivityAndLimitExemptPausedCurrent() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = store.podcasts[0]
        let rows = store.episodes.sorted { $0.published > $1.published }
        let now = Date(timeIntervalSince1970: 1_000_000)
        for row in rows { row.placement = .inbox; row.arrived = now }
        rows[3].placement = .current
        rows[3].arrived = .distantPast
        podcast.episodeLimit = 1
        store.enforceRetention(now: now)
        XCTAssertEqual(store.inbox.map(\.id), [rows[0].id])
        XCTAssertEqual(rows[1].placement, .history)
        XCTAssertEqual(rows[2].placement, .history)
        XCTAssertEqual(store.current?.id, rows[3].id)
        podcast.inactiveDays = 1
        rows[0].lastActivity = now.addingTimeInterval(-86400)
        store.enforceRetention(now: now)
        XCTAssertTrue(store.inbox.isEmpty)
        XCTAssertEqual(rows[0].placement, .history)
        XCTAssertEqual(store.current?.id, rows[3].id)
    }
    func testQueueingArchivedEpisodePreservesItUnderEpisodeLimit() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
        let rows = store.episodes.sorted { $0.published > $1.published }
        podcast.episodeLimit = 1
        store.enforceRetention()
        XCTAssertEqual(rows[0].placement, .inbox)
        XCTAssertEqual(rows[1].placement, .history)

        store.enqueue(rows[1], first: false)

        XCTAssertEqual(store.queue.map(\.id), [rows[1].id])
        XCTAssertEqual(rows[1].placement, .queued)
        XCTAssertEqual(rows[0].placement, .history)
    }
    func testArchiveDeletesDownloadButPreservesProgressAndChapters() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = store.inbox[0]
        try FileManager.default.createDirectory(at: DownloadManager.directory, withIntermediateDirectories: true)
        let filename = UUID().uuidString + ".mp3"
        let url = DownloadManager.directory.appendingPathComponent(filename)
        try Data("fixture".utf8).write(to: url)
        episode.localFilename = filename
        episode.progress = 60
        episode.chapters = [Chapter(id: "a", title: "Ad", start: 0, end: 30, isAdvertisement: true)]
        store.archive(episode, played: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(episode.localFilename)
        XCTAssertEqual(episode.progress, 60)
        XCTAssertEqual(episode.chapters.count, 1)
        XCTAssertTrue(episode.played)
        XCTAssertEqual(episode.placement, .history)
    }
    func testArchiveActionRemovesEpisodesFromActiveListsAndCanRestoreThem() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.title < $1.title }
        for (episode, placement) in zip(rows, [Placement.inbox, .queued, .someday, .current]) {
            episode.placement = placement
            episode.progress = 42
            EpisodeAction.archive.perform(episode, store: store, inbox: placement == .inbox, onGoToPodcast: nil)
            XCTAssertEqual(episode.placement, .history)
            XCTAssertFalse(episode.played)
            XCTAssertEqual(episode.progress, 42)
            XCTAssertFalse(store.inbox.contains { $0.id == episode.id })
            XCTAssertFalse(store.queue.contains { $0.id == episode.id })
            XCTAssertFalse(store.someday.contains { $0.id == episode.id })
            XCTAssertNotEqual(store.current?.id, episode.id)
            XCTAssertTrue(store.episodes.contains { $0.id == episode.id })
            XCTAssertTrue(EpisodeAction.moveToInbox.isVisible(for: episode, inbox: false, canGoToPodcast: false))
        }
        // Menu actions defer the save until after the interaction.
        XCTAssertTrue(store.context.hasChanges)
        store.finishInteractionWork()
        XCTAssertFalse(store.context.hasChanges)

        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertTrue(reloaded.inbox.isEmpty)
        XCTAssertTrue(reloaded.queue.isEmpty)
        XCTAssertTrue(reloaded.someday.isEmpty)
        XCTAssertNil(reloaded.current)
        let archived = try XCTUnwrap(reloaded.episode(withID: rows[0].id))
        XCTAssertEqual(archived.placement, .history)
        reloaded.moveToInbox(archived)
        XCTAssertEqual(reloaded.inbox.map(\.id), [archived.id])
    }
    func testArchiveActionUnarchivesHistoryEpisode() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        store.archive(episode)

        EpisodeAction.archive.perform(episode, store: store, inbox: false, onGoToPodcast: nil)

        XCTAssertEqual(episode.placement, .inbox)
        XCTAssertTrue(store.inbox.contains { $0.id == episode.id })
    }
    func testDownloadCompletionCannotResurrectCanceledOrSupersededDownload() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = store.inbox[0]
        episode.downloadState = "Downloading"
        episode.downloadToken = "new"
        XCTAssertFalse(try store.acceptDownload(id: episode.id, token: "old", filename: "old.mp3", duration: 100))
        XCTAssertNil(episode.localFilename)
        XCTAssertTrue(try store.acceptDownload(id: episode.id, token: "new", filename: "new.mp3", duration: 100))
        XCTAssertTrue(episode.pendingGeneration)
        XCTAssertEqual(episode.localFilename, "new.mp3")
        episode.localFilename = nil
        episode.downloadState = "Not downloaded"
        episode.downloadToken = nil
        XCTAssertFalse(try store.acceptDownload(id: episode.id, token: "new", filename: "new.mp3", duration: 100))
    }
    func testEveryDownloadQueuesAnalysisDespiteLegacyOptOuts() throws {
        let defaults = testDefaults()
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defaults.set(false, forKey: "chapters.automaticDownloadAnalysis")
        let store = try store(defaults: defaults)
        try store.subscribe(feed(episodeCount: 5))
        let podcast = try XCTUnwrap(store.podcasts.first)
        podcast.automaticDownloadAnalysisOverride = false
        // Subscribing places only the newest episode in Inbox.
        for episode in store.episodes { episode.placement = .inbox }
        let episodes = store.inbox
        XCTAssertEqual(episodes.count, 5)
        guard episodes.count == 5 else { return }

        func startDownload(_ episode: Episode) {
            episode.downloadState = "Downloading"
            episode.downloadToken = episode.identity
        }
        func finishDownload(_ episode: Episode) throws {
            XCTAssertTrue(try store.acceptDownload(id: episode.id, token: episode.identity,
                                                   filename: "\(episode.id).mp3", duration: 100))
        }

        startDownload(episodes[0])
        try finishDownload(episodes[0])
        XCTAssertTrue(episodes[0].pendingGeneration)
        XCTAssertTrue(store.shortcutChapterJobs.contains { $0.episodeID == episodes[0].id })

        podcast.automaticDownloadAnalysisOverride = true
        startDownload(episodes[1])
        try finishDownload(episodes[1])
        XCTAssertTrue(episodes[1].pendingGeneration)

        podcast.automaticDownloadAnalysisOverride = false
        startDownload(episodes[2])
        try finishDownload(episodes[2])
        XCTAssertTrue(episodes[2].pendingGeneration)
        XCTAssertTrue(store.shortcutChapterJobs.contains { $0.episodeID == episodes[2].id })

        startDownload(episodes[3])
        store.generate(episodes[3])
        try finishDownload(episodes[3])
        XCTAssertTrue(episodes[3].pendingGeneration)

        startDownload(episodes[4])
        store.requestShortcutTranscript(episodes[4])
        try finishDownload(episodes[4])
        XCTAssertTrue(episodes[4].pendingGeneration)
        XCTAssertTrue(store.shortcutChapterJobs.contains { $0.episodeID == episodes[4].id && $0.status != .direct })
    }

    func testQueueingUndownloadedEpisodeRequestsChapterGeneration() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.inbox.first)
        store.updateNetwork(false)

        store.enqueue(episode, first: true)

        XCTAssertEqual(episode.placement, .queued)
        XCTAssertTrue(episode.pendingGeneration)
        XCTAssertEqual(episode.downloadState, "Waiting for connection")
    }

    func testPlayingUndownloadedInboxEpisodeRequestsDownloadAndChapters() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.inbox.first)
        XCTAssertFalse(try XCTUnwrap(store.podcasts.first).autoDownload)

        store.preparePlaybackChapters(episode)
        XCTAssertFalse(episode.pendingGeneration)
        XCTAssertEqual(episode.downloadState, "Not downloaded")

        store.performInteraction { store.play(episode) }
        XCTAssertEqual(store.current?.id, episode.id)
        XCTAssertTrue(episode.pendingGeneration)
        store.updateNetwork(false)
        store.finishInteractionWork()
        XCTAssertEqual(episode.downloadState, "Waiting for connection")
        let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
        XCTAssertTrue(try XCTUnwrap(reloaded.episode(withID: episode.id)).pendingGeneration)
        store.cancelDownload(episode)
        store.playback.stop()
    }

    func testResumingRestoredUndownloadedEpisodeRequestsDownloadAndChapters() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.inbox.first)
        episode.placement = .current
        store.playback.restore()
        XCTAssertFalse(episode.pendingGeneration)

        store.performInteraction { store.playback.resume() }
        XCTAssertTrue(episode.pendingGeneration)
        store.updateNetwork(false)
        store.finishInteractionWork()
        XCTAssertEqual(episode.downloadState, "Waiting for connection")
        store.cancelDownload(episode)
        store.playback.stop()
    }

    func testChangingSkipIntervalsRefreshesRemoteControls() throws {
        let store = try store()
        _ = store.playback
        store.rewindInterval = .ten
        store.forwardInterval = .fortyFive
        let center = MPRemoteCommandCenter.shared()
        XCTAssertEqual(center.skipBackwardCommand.preferredIntervals.map(\.intValue), [10])
        XCTAssertEqual(center.skipForwardCommand.preferredIntervals.map(\.intValue), [45])
    }

    func testOfflinePlaybackKeepsQueueAndDefersNetworkWork() async throws {
        let store = try store()
        try store.subscribe(feed())
        // Subscribing places only the newest episode in Inbox.
        for episode in store.episodes { episode.placement = .inbox }
        let rows = Array(store.inbox.prefix(3))
        XCTAssertEqual(rows.count, 3)
        guard rows.count == 3 else { return }
        store.updateNetwork(false)
        rows[0].placement = .current
        rows[0].progress = 3
        store.playback.restore()
        XCTAssertEqual(store.playback.position, 3)
        XCTAssertFalse(store.playback.loading)

        let file = DownloadManager.directory.appendingPathComponent(UUID().uuidString + ".wav")
        try UITestFixtures.writeAudio(to: file)
        defer { store.playback.stop(); try? FileManager.default.removeItem(at: file) }
        rows[2].localFilename = file.lastPathComponent
        store.enqueue(rows[1], first: true)
        store.enqueue(rows[2], first: false)
        store.play(rows[1])
        XCTAssertEqual(store.current?.id, rows[0].id)
        XCTAssertNotNil(store.playbackMessage)
        XCTAssertEqual(rows[1].downloadState, "Waiting for connection")
        await store.refreshFeeds(manual: true) { _ in
            XCTFail("Offline refresh contacted a feed")
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertNil(store.nextRefreshDate)
        XCTAssertNil(store.errorMessage)
        store.completeCurrent()
        XCTAssertEqual(store.current?.id, rows[2].id)
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id])
        XCTAssertFalse(rows[1].played)
    }

    func testCompletedEpisodeAdvancesAndMarksPlayed() throws {
        let store = try store()
        try store.subscribe(feed())
        let current = store.inbox[0]
        current.placement = .current
        let next = store.episodes.first { $0.id != current.id }!
        store.enqueue(next, first: true)
        store.completeCurrent()
        XCTAssertTrue(current.played)
        XCTAssertEqual(current.placement, .history)
        XCTAssertEqual(store.current?.id, next.id)
        store.playback.stop()
    }

    func testCurrentEpisodeActionsAdvanceToNextOfflineDownload() throws {
        for action in [EpisodeAction.markPlayed, .archive] {
            let store = try store()
            try store.subscribe(feed())
            store.updateNetwork(false)
            let rows = store.episodes.sorted { $0.title < $1.title }
            let current = rows[0]
            current.placement = .current
            current.progress = 3
            store.playback.restore()
            let file = DownloadManager.directory.appendingPathComponent(UUID().uuidString + ".wav")
            try UITestFixtures.writeAudio(to: file)
            defer { store.playback.stop(); try? FileManager.default.removeItem(at: file) }
            rows[2].localFilename = file.lastPathComponent
            rows[3].localFilename = file.lastPathComponent
            store.enqueue(Array(rows.dropFirst()), first: false)

            action.perform(current, store: store, inbox: false, onGoToPodcast: nil)

            XCTAssertEqual(current.placement, .history)
            XCTAssertEqual(current.played, action == .markPlayed)
            XCTAssertEqual(current.progress, 3)
            XCTAssertEqual(store.current?.id, rows[2].id)
            XCTAssertTrue(store.playback.isStarting || store.playback.playing)
            XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[3].id])
            store.finishInteractionWork()
            let reloaded = try AppStore(context: ModelContext(store.container), defaults: store.defaults)
            XCTAssertEqual(reloaded.current?.id, rows[2].id)
            XCTAssertEqual(reloaded.queue.map(\.id), [rows[1].id, rows[3].id])
        }
    }

    func testCurrentEpisodeActionsRespectEndOfEpisodeTimer() throws {
        for action in [EpisodeAction.markPlayed, .archive] {
            let store = try store()
            try store.subscribe(feed())
            store.updateNetwork(false)
            let current = store.inbox[0]
            current.placement = .current
            let next = try XCTUnwrap(store.episodes.first { $0.id != current.id })
            let file = DownloadManager.directory.appendingPathComponent(UUID().uuidString + ".wav")
            try UITestFixtures.writeAudio(to: file)
            defer { store.playback.stop(); try? FileManager.default.removeItem(at: file) }
            next.localFilename = file.lastPathComponent
            store.enqueue(next, first: true)
            store.playback.setTimer(minutes: nil, episode: current.id)

            action.perform(current, store: store, inbox: false, onGoToPodcast: nil)

            XCTAssertNil(store.current)
            XCTAssertFalse(store.playback.playing)
            XCTAssertFalse(store.playback.isStarting)
            XCTAssertEqual(store.queue.map(\.id), [next.id])
            XCTAssertFalse(store.playback.consumeEndTimer(for: current.id))
        }
    }

    func testCurrentEpisodeActionsStopWhenNoQueuedAudioIsAvailable() throws {
        for action in [EpisodeAction.markPlayed, .archive] {
            for hasNext in [false, true] {
                let store = try store()
                try store.subscribe(feed())
                store.updateNetwork(false)
                let current = store.inbox[0]
                current.placement = .current
                if hasNext {
                    let next = try XCTUnwrap(store.episodes.first { $0.id != current.id })
                    store.enqueue(next, first: true)
                }
                let queuedIDs = store.queue.map(\.id)

                action.perform(current, store: store, inbox: false, onGoToPodcast: nil)

                XCTAssertEqual(current.placement, .history)
                XCTAssertEqual(current.played, action == .markPlayed)
                XCTAssertNil(store.current)
                XCTAssertFalse(store.playback.playing)
                XCTAssertFalse(store.playback.isStarting)
                XCTAssertEqual(store.queue.map(\.id), queuedIDs)
            }
        }
    }

    func testOfflineCompletionLeavesUndownloadedEpisodesInOrder() throws {
        let store = try store()
        store.updateNetwork(false)
        try store.subscribe(feed())
        let current = store.inbox[0]
        current.placement = .current
        for episode in store.inbox.prefix(2) { store.enqueue(episode, first: false) }
        let queuedIDs = store.queue.map(\.id)

        store.completeCurrent()

        XCTAssertTrue(current.played)
        XCTAssertEqual(current.placement, .history)
        XCTAssertNil(store.current)
        XCTAssertEqual(store.queue.map(\.id), queuedIDs)
    }

    func testChapterControlsAdvanceAndCompleteQueue() async throws {
        for hasNext in [false, true] {
            let store = try store()
            try store.subscribe(feed())
            let current = store.inbox[0]
            current.placement = .current
            let next = try XCTUnwrap(store.episodes.first { $0.id != current.id })
            if hasNext { store.enqueue(next, first: true) }

            let filename = "chapter-navigation-\(UUID().uuidString).wav"
            let url = DownloadManager.directory.appendingPathComponent(filename)
            try FileManager.default.createDirectory(at: DownloadManager.directory, withIntermediateDirectories: true)
            defer {
                store.playback.stop()
                try? FileManager.default.removeItem(at: url)
            }
            try UITestFixtures.writeAudio(to: url)
            current.localFilename = filename
            current.analysisMediaID = filename
            current.chapters = [
                Chapter(id: "first", title: "First", start: 0, end: 5, isAdvertisement: false, imported: true),
                Chapter(id: "last", title: "Last", start: 5, end: 10, isAdvertisement: false, imported: true)
            ]
            store.playback.load(current, autoplay: nil)
            for _ in 0..<100 where store.playback.loading {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertFalse(store.playback.loading)
            current.analysisMediaID = "different.wav"
            XCTAssertFalse(store.playback.canGoToNextChapter)
            store.playback.nextChapter()
            XCTAssertFalse(current.played)
            current.analysisMediaID = filename
            XCTAssertTrue(store.playback.canGoToNextChapter)
            store.playback.nextChapter()
            XCTAssertEqual(store.playback.position, 5)
            XCTAssertFalse(current.played)
            XCTAssertEqual(store.current?.id, current.id)

            store.playback.nextChapter()
            XCTAssertTrue(current.played)
            XCTAssertEqual(current.placement, .history)
            XCTAssertEqual(store.current?.id, hasNext ? next.id : nil)
            if !hasNext { XCTAssertFalse(store.playback.playing) }
        }
    }
    func testFailedDownloadMakesGenerationRetryableAndIgnoresStaleFailure() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = store.inbox[0]
        episode.downloadState = "Downloading"
        episode.downloadToken = "new"
        episode.pendingGeneration = true
        let error = AppFailure.message("Server failed")
        store.downloadFailed(id: episode.id, token: "old", error: error)
        XCTAssertTrue(episode.pendingGeneration)
        XCTAssertEqual(episode.downloadState, "Downloading")
        store.downloadFailed(id: episode.id, token: "new", error: error)
        XCTAssertFalse(episode.pendingGeneration)
        XCTAssertEqual(episode.downloadState, "Download failed")
        XCTAssertEqual(episode.analysisError, "Server failed")
    }
    func testMigrationExposesPreviouslyCheckpointedSpeechWithoutRebindingOldChapters() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ModelConfiguration(url: directory.appendingPathComponent("Library.store"))
        do {
            let old = try ModelContainer(for: Schema(versionedSchema: LibrarySchemaV1.self), configurations: config)
            let episode = LibrarySchemaV1.Episode(podcastID: UUID(), identity: "fixture", title: "Fixture",
                                                   enclosureURL: "https://example.com/audio", published: .now)
            old.mainContext.insert(episode)
            episode.analysisMediaID = "old.mp3"
            episode.localFilename = "new.mp3"
            episode.workingMediaID = episode.localFilename
            episode.workingTranscript = [TranscriptSegment(id: 0, start: 0, end: 2, text: "Saved speech")]
            try old.mainContext.save()
        }
        let new = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                     migrationPlan: LibraryMigration.self, configurations: config)
        let episode = try XCTUnwrap(new.mainContext.fetch(FetchDescriptor<Episode>()).first)
        XCTAssertEqual(episode.savedTranscript.first?.text, "Saved speech")
        XCTAssertEqual(episode.savedTranscriptMediaID, "new.mp3")
        XCTAssertEqual(episode.analysisMediaID, "old.mp3")
    }

    func testMigratedPodcastInheritsAnalysisDefaultWithoutLosingSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = ModelConfiguration(url: directory.appendingPathComponent("Library.store"))
        let id: UUID
        do {
            let old = try ModelContainer(for: Schema(versionedSchema: LibrarySchemaV3.self), configurations: config)
            let podcast = LibrarySchemaV1.Podcast(feedURL: "https://example.com/rss", title: "Show", publisher: "Publisher")
            podcast.autoDownload = true
            podcast.skipAdsOverride = false
            id = podcast.id
            old.mainContext.insert(podcast)
            try old.mainContext.save()
        }
        let new = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                     migrationPlan: LibraryMigration.self, configurations: config)
        let podcast = try XCTUnwrap(new.mainContext.fetch(FetchDescriptor<Podcast>()).first)
        XCTAssertEqual(podcast.id, id)
        XCTAssertTrue(podcast.autoDownload)
        XCTAssertEqual(podcast.skipAdsOverride, false)
        XCTAssertNil(podcast.automaticDownloadAnalysisOverride)
    }

    func testChaptersAndTranscriptSurviveDiskReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = ModelConfiguration(url: directory.appendingPathComponent("Library.store"))
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self, configurations: configuration)
        let store = try AppStore(context: container.mainContext, defaults: isolatedDefaults())
        try store.subscribe(feed())
        let episode = store.inbox[0]
        episode.transcript = [TranscriptSegment(id: 0, start: 1, end: 2, text: "Hello")]
        episode.chapters = [Chapter(id: "0-0", title: "Intro", start: 1, end: 2, isAdvertisement: false)]
        episode.pendingGeneration = true
        try store.save()
        let reopened = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                          migrationPlan: LibraryMigration.self, configurations: configuration)
        let reloaded = try AppStore(context: reopened.mainContext, defaults: store.defaults)
        XCTAssertEqual(reloaded.inbox.first?.transcript, episode.transcript)
        XCTAssertEqual(reloaded.inbox.first?.chapters, episode.chapters)
        XCTAssertEqual(reloaded.inbox.first?.pendingGeneration, true)
    }
}
