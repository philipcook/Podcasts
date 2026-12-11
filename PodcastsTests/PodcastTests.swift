import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

final class PodcastBackgroundSettingTests: XCTestCase {
    func testMigratesPerSurfaceAccentWithoutChangingOtherSelections() throws {
        let domain = "PodcastBackgroundSettingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("accent", forKey: PodcastArtworkBackgroundSetting.key(for: .episode))
        defaults.set("gradient", forKey: PodcastArtworkBackgroundSetting.key(for: .podcast))
        defaults.set("artwork", forKey: PodcastArtworkBackgroundSetting.key(for: .miniPlayer))

        PodcastArtworkBackgroundSetting.migrateLegacyValue(in: defaults)
        PodcastArtworkBackgroundSetting.migrateLegacyValue(in: defaults)

        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .episode)), "colourWash")
        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .podcast)), "gradient")
        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .miniPlayer)), "artwork")
        XCTAssertNil(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .nowPlaying)))
    }

    func testMigratesLegacyAccentAndPreservesExistingSurfaceSetting() throws {
        let domain = "PodcastBackgroundSettingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("accent", forKey: "appearance.backgroundStyle")
        defaults.set("episode,miniPlayer", forKey: "appearance.backgroundSurfaces")
        defaults.set("gradient", forKey: PodcastArtworkBackgroundSetting.key(for: .episode))

        PodcastArtworkBackgroundSetting.migrateLegacyValue(in: defaults)

        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .episode)), "gradient")
        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .miniPlayer)), "colourWash")
        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .podcast)), "none")
        XCTAssertEqual(defaults.string(forKey: PodcastArtworkBackgroundSetting.key(for: .nowPlaying)), "none")
        XCTAssertNil(defaults.string(forKey: "appearance.backgroundStyle"))
    }
}

final class AutoArchiveFilterTests: XCTestCase {
    func testMatchesEachModeIgnoringCaseAndAccents() {
        func matches(_ title: String, _ match: TitleMatch, _ text: String) -> Bool {
            EpisodeRules.matchesAutoArchiveFilter(title, filters: [AutoArchiveFilter(match: match, text: text)])
        }
        XCTAssertTrue(matches("Bonus: Café Talk", .beginsWith, "bonus"))
        XCTAssertFalse(matches("The Bonus Episode", .beginsWith, "bonus"))
        XCTAssertTrue(matches("Weekly Recap (Rerun)", .endsWith, "(rerun) "))
        XCTAssertFalse(matches("Rerun: Weekly Recap", .endsWith, "rerun"))
        XCTAssertTrue(matches("Episode 4 – cafe trailer", .contains, "CAFÉ"))
        XCTAssertTrue(matches("  Trailer ", .exact, "trailer"))
        XCTAssertFalse(matches("Trailer 2", .exact, "trailer"))
        XCTAssertFalse(matches("Anything", .contains, "   "))
        XCTAssertFalse(EpisodeRules.matchesAutoArchiveFilter("Anything", filters: []))
    }
}

final class InboxDateGroupTests: XCTestCase {
    func testGroupsDatesByRollingSevenDayWindow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US")
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z"))
        let yesterday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-08T12:00:00Z"))
        let monday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-07T12:00:00Z"))
        let sunday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T12:00:00Z"))
        let friday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-04T12:00:00Z"))
        let oneWeekAgo = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-02T12:00:00Z"))

        XCTAssertEqual(InboxDateGroup.group(for: now, now: now, calendar: calendar), .today)
        XCTAssertEqual(InboxDateGroup.group(for: yesterday, now: now, calendar: calendar), .yesterday)
        XCTAssertEqual(InboxDateGroup.group(for: monday, now: now, calendar: calendar), .pastWeek)
        XCTAssertEqual(InboxDateGroup.group(for: sunday, now: now, calendar: calendar), .pastWeek)
        XCTAssertEqual(InboxDateGroup.group(for: friday, now: now, calendar: calendar), .pastWeek)
        XCTAssertEqual(InboxDateGroup.group(for: oneWeekAgo, now: now, calendar: calendar), .earlier)
        XCTAssertEqual(InboxDateGroup.publishDate(for: now, now: now, calendar: calendar), "Today")
        XCTAssertEqual(InboxDateGroup.publishDate(for: yesterday, now: now, calendar: calendar), "Yesterday")
        XCTAssertEqual(InboxDateGroup.publishDate(for: monday, now: now, calendar: calendar), "Monday")
        XCTAssertEqual(InboxDateGroup.publishDate(for: friday, now: now, calendar: calendar), "Friday")
    }

    func testQueueDatesBecomeAbsoluteOnTheDayOneWeekAgo() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.locale = Locale(identifier: "en_US")
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-09T12:00:00Z"))
        let sixDaysAgo = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z"))
        let oneWeekAgo = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-02T12:00:00Z"))

        XCTAssertEqual(EpisodePublishDate.recentWeek(for: sixDaysAgo, now: now, calendar: calendar), "Thursday")
        XCTAssertEqual(
            EpisodePublishDate.recentWeek(for: oneWeekAgo, now: now, calendar: calendar),
            oneWeekAgo.formatted(date: .abbreviated, time: .omitted)
        )
    }
}

final class FeedTests: XCTestCase {
    func testRSSParsesPodcastArtworkAudioDurationNotesAndDates() throws {
        let feed = try RSSReader.parse(Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <channel><title>Test &amp; Show</title><itunes:author>Publisher</itunes:author>
        <description><![CDATA[<p>Stories &amp; interviews &#8212; weekly.</p>]]></description>
        <itunes:image href="/show.jpg"/><language>en-GB</language>
        <item><title>Older</title><guid>old</guid><pubDate>Fri, 04 Dec 2026 09:00:00 +0000</pubDate>
        <enclosure url="https://example.com/old.mp3" type="audio/mpeg" length="-1"/><itunes:image href="https://example.com/episode.jpg"/></item>
        <item><title>Latest</title><guid>latest</guid><pubDate>Sat, 05 Dec 2026 09:00:00 +0000</pubDate>
        <itunes:duration>1:02:03</itunes:duration><description>Short</description>
        <content:encoded><![CDATA[<p>Full notes &amp; links</p>]]></content:encoded>
        <enclosure url="/latest.mp3" type="audio/mpeg" length="143000000"/></item></channel></rss>
        """.utf8), url: URL(string: "https://example.com/rss.xml")!)
        XCTAssertEqual(feed.title, "Test & Show")
        XCTAssertEqual(feed.artworkURL, "https://example.com/show.jpg")
        XCTAssertEqual(feed.publisher, "Publisher")
        XCTAssertEqual(feed.summary, "Stories & interviews — weekly.")
        XCTAssertEqual(feed.episodes.map(\.key), ["latest", "old"])
        XCTAssertEqual(feed.episodes.first?.duration, 3723)
        XCTAssertEqual(feed.episodes.first?.fileSize, 143_000_000)
        XCTAssertNil(feed.episodes.last?.fileSize)
        XCTAssertEqual(feed.episodes.first?.enclosureURL, "https://example.com/latest.mp3")
        XCTAssertNil(feed.episodes.first?.artworkURL)
        XCTAssertEqual(feed.episodes.last?.artworkURL, "https://example.com/episode.jpg")
        XCTAssertEqual(feed.episodes.first?.notes, "<p>Full notes &amp; links</p>")
    }
    func testRSSParsesMediaThumbnailAndRejectsUnsupportedEpisodeArtwork() throws {
        let feed = try RSSReader.parse(Data("""
        <rss xmlns:media="http://search.yahoo.com/mrss/">
        <channel><title>Show</title>
        <item><title>Media artwork</title><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/>
        <media:thumbnail url="../images/episode.jpg"/></item>
        <item><title>Unsupported artwork</title><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/>
        <itunes:image href="ftp://example.com/episode.jpg"/></item>
        </channel></rss>
        """.utf8), url: URL(string: "https://example.com/feeds/rss.xml")!)

        XCTAssertEqual(feed.episodes.first?.artworkURL, "https://example.com/images/episode.jpg")
        XCTAssertNil(feed.episodes.last?.artworkURL)
    }

    func testEpisodeArtworkOptionsDependOnSurface() {
        XCTAssertEqual(EpisodeArtworkStyle.options(for: .nowPlaying), [.podcast, .episode])
        XCTAssertEqual(EpisodeArtworkStyle.options(for: .miniPlayer), [.podcast, .episode])
        for surface in [EpisodeArtworkSurface.queue, .inbox, .someday, .library] {
            XCTAssertEqual(EpisodeArtworkStyle.options(for: surface), [.podcast, .episode, .none])
        }
    }

    func testPodcastSummaryFallsBackToITunesAndHandlesMissingDescription() throws {
        let episode = "<item><title>Episode</title><enclosure url=\"https://example.com/a.mp3\" type=\"audio/mpeg\"/></item>"
        for (description, expected) in [
            ("<itunes:summary><![CDATA[Ideas &lt;today&gt; &quot;quoted&quot; &#x1F3A7;]]></itunes:summary>",
             "Ideas <today> \"quoted\" 🎧"),
            ("", "")
        ] {
            let xml = """
            <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title>\(description)\(episode)</channel></rss>
            """
            let feed = try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!)
            XCTAssertEqual(feed.summary, expected)
        }
    }
    func testRejectsNonPodcastAndUnsupportedAudio() {
        for xml in [
            "<html><title>Not RSS</title></html>",
            "<rss><channel><title>No Audio</title><item><title>Video</title><enclosure url=\"https://example.com/a.mp4\" type=\"video/mp4\"/></item></channel></rss>",
            "<rss><channel>"
        ] {
            XCTAssertThrowsError(try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!))
        }
    }
    func testRSSParsesHTTPFeedAndAudio() throws {
        let feed = try RSSReader.parse(Data("""
        <rss><channel><title>HTTP Show</title>
        <item><title>Episode</title><enclosure url="/episode.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8), url: URL(string: "http://example.com/rss.xml")!)
        XCTAssertEqual(feed.url, "http://example.com/rss.xml")
        XCTAssertEqual(feed.episodes.first?.enclosureURL, "http://example.com/episode.mp3")
    }
    func testRSSParsesHTTPArtworkAndFallsBackToValidChannelImage() throws {
        let episode = "<item><title>Episode</title><enclosure url=\"https://example.com/a.mp3\" type=\"audio/mpeg\"/></item>"
        for (images, expected) in [
            ("<itunes:image href=\"http://ichef.bbci.co.uk/images/ic/3000x3000/show.jpg\"/>",
             "http://ichef.bbci.co.uk/images/ic/3000x3000/show.jpg"),
            ("<itunes:image href=\"ftp://example.com/show.jpg\"/><image><url>http://example.com/show.jpg</url></image>",
             "http://example.com/show.jpg"),
            ("<itunes:image href=\"https://user:password@example.com/show.jpg\"/>", nil),
            ("<itunes:image href=\" \"/>", nil)
        ] as [(String, String?)] {
            let xml = """
            <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title>\(images)\(episode)</channel></rss>
            """
            let feed = try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!)
            XCTAssertEqual(feed.artworkURL, expected)
        }
    }
    func testRSSAllowsFeedsLargerThanPreviousLimit() throws {
        let padding = Data(repeating: 97, count: 8_000_001)
        let data = Data("<rss><!--".utf8) + padding + Data("""
        --><channel><title>Large Feed</title><item><title>Episode</title>
        <enclosure url="https://example.com/episode.mp3" type="audio/mpeg"/>
        </item></channel></rss>
        """.utf8)

        XCTAssertGreaterThan(data.count, 8_000_000)
        let feed = try RSSReader.parse(data, url: URL(string: "https://example.com/rss.xml")!)
        XCTAssertEqual(feed.title, "Large Feed")
    }
    func testSubscriptionLinksPreserveFeedQueriesAndTransport() throws {
        let link = try XCTUnwrap(URL(string: "podium://subscribe?url=https%3A%2F%2FExample.com%2Frss%3Fa%3D1%26token%3Dx%252By"))
        XCTAssertEqual(try FeedService.subscriptionURL(link).absoluteString, "https://example.com/rss?a=1&token=x%2By")
        let feed = try XCTUnwrap(URL(string: "feed://example.com/rss?key=123"))
        XCTAssertEqual(try FeedService.subscriptionURL(feed).absoluteString, "https://example.com/rss?key=123")
        let legacy = try XCTUnwrap(URL(string: "podcast:http://example.com/rss"))
        XCTAssertEqual(try FeedService.subscriptionURL(legacy).absoluteString, "http://example.com/rss")
    }

    func testInvalidSubscriptionLinksAreRejected() throws {
        for input in ["podium://subscribe", "podium://widget?url=https://example.com",
                      "podium://subscribe?url=file:///tmp/feed", "podium://subscribe?url=https://a&url=https://b",
                      "feed://user:password@example.com/rss", "podium://subscribe?url=https://user@example.com/rss",
                      WidgetSnapshot.openPlayerURL.absoluteString] {
            let link = try XCTUnwrap(URL(string: input))
            XCTAssertThrowsError(try FeedService.subscriptionURL(link), input)
        }
    }

    func testCanonicalURLPreservesSchemeAndQueryAndRejectsCredentials() throws {
        XCTAssertEqual(try FeedService.canonicalURL(" HTTPS://Example.COM:443/feed?token=abc#fragment ").absoluteString,
                       "https://example.com/feed?token=abc")
        XCTAssertEqual(try FeedService.canonicalURL(" HTTP://Example.COM:80/feed#fragment ").absoluteString,
                       "http://example.com/feed")
        XCTAssertThrowsError(try FeedService.canonicalURL("https://user:password@example.com/rss"))
        XCTAssertThrowsError(try FeedService.canonicalURL("ftp://example.com/rss"))
        XCTAssertTrue(FeedService.allowsRedirect(from: URL(string: "http://example.com/feed"),
                                                 to: URL(string: "https://example.com/feed")))
        XCTAssertFalse(FeedService.allowsRedirect(from: URL(string: "https://example.com/feed"),
                                                  to: URL(string: "http://example.com/feed")))
        XCTAssertNil(RSSReader.parseDuration("bad:12"))
        XCTAssertNil(RSSReader.parseDuration("-1"))
    }
}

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
    private var defaultsDomains: [String] = []

    override func tearDown() {
        for domain in defaultsDomains { UserDefaults.standard.removePersistentDomain(forName: domain) }
        defaultsDomains = []
        super.tearDown()
    }

    private func testDefaults() -> UserDefaults {
        let domain = "PodcastsTests.refresh.\(UUID().uuidString)"
        defaultsDomains.append(domain)
        return UserDefaults(suiteName: domain)!
    }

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
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: ChapterAutomation.settingKey)
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defer {
            if let old { defaults.set(old, forKey: ChapterAutomation.settingKey) }
            else { defaults.removeObject(forKey: ChapterAutomation.settingKey) }
        }
        let store = try store()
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
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: ChapterAutomation.settingKey)
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defer {
            if let old { defaults.set(old, forKey: ChapterAutomation.settingKey) }
            else { defaults.removeObject(forKey: ChapterAutomation.settingKey) }
        }
        let store = try store()
        store.shortcutNotifier = { _ in }
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.episodes.first)
        episode.localFilename = "persisted.mp3"
        episode.transcriptMediaID = episode.localFilename
        episode.transcript = [TranscriptSegment(id: 1, start: 0, end: 5, text: "Hello")]
        store.enqueueShortcutChapters(episode)
        let reloaded = try AppStore(context: store.container.mainContext)
        XCTAssertEqual(reloaded.shortcutChapterJobs.count, 1)
        XCTAssertEqual(reloaded.shortcutChapterJobs.first?.state, "Processing")
        reloaded.dispatchShortcutChapters()
        XCTAssertEqual(reloaded.shortcutChapterJobs.first?.state, "Processing")
    }

    func testShortcutQueueWaitsForTranscriptAndSkipsChangedDownloads() throws {
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: ChapterAutomation.settingKey)
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defer {
            if let old { defaults.set(old, forKey: ChapterAutomation.settingKey) }
            else { defaults.removeObject(forKey: ChapterAutomation.settingKey) }
        }
        let store = try store()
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
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: ChapterAutomation.settingKey)
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defer {
            if let old { defaults.set(old, forKey: ChapterAutomation.settingKey) }
            else { defaults.removeObject(forKey: ChapterAutomation.settingKey) }
        }
        let store = try store()
        try UITestFixtures.seed(store)
        let episode = try XCTUnwrap(store.episodes.first)
        let request = ShortcutChapterJob(episodeID: episode.id, mediaID: "", order: 1)
        request.state = "Direct"
        store.context.insert(request)
        try store.save()
        let reloaded = try AppStore(context: store.container.mainContext)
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
        store.playback.load(first, autoplay: false)
        XCTAssertTrue(store.playback.canUseTimeline(for: first))
        let changed = expectation(description: "Timeline eligibility changes with the loaded episode")
        withObservationTracking {
            XCTAssertFalse(store.playback.canUseTimeline(for: second))
        } onChange: {
            changed.fulfill()
        }
        store.playback.load(second, autoplay: false)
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
            TranscriptSegment(id: 0, start: 1.2, end: 29, text: "Sponsor"),
            TranscriptSegment(id: 1, start: 30.4, end: 75, text: "Welcome"),
            TranscriptSegment(id: 2, start: 75.5, end: 3700, text: "Story"),
            TranscriptSegment(id: 3, start: 3725.9, end: 3790, text: "Bye")
        ]
        let text = """
        Here are the chapters:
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
    func testShortcutChapterImportRequiresMatchingTranscriptAndPersists() throws {
        let store = try store()
        try store.subscribe(feed())
        let episode = try XCTUnwrap(store.episodes.first)
        XCTAssertIdentical(try store.shortcutEpisode(for: URL(string: episode.enclosureURL)), episode)
        episode.localFilename = "new.mp3"
        episode.transcript = [TranscriptSegment(id: 0, start: 3.42, end: 60, text: "Hello"),
                              TranscriptSegment(id: 1, start: 60, end: 120, text: "Sponsor")]
        episode.transcriptMediaID = "old.mp3"
        XCTAssertNil(store.shortcutTranscript(for: episode))
        XCTAssertThrowsError(try store.importShortcutChapters("00:00 Topic", into: episode))
        episode.transcriptMediaID = "new.mp3"
        XCTAssertEqual(store.shortcutTranscript(for: episode), "00:03.420 Hello\n01:00.000 Sponsor")
        try store.importShortcutChapters("00:03.420 Intro\n00:26.100 Topic\n01:00 Advert: Brand\n01:45 Outro", into: episode)
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsDomains[0]))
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
                TranscriptSegment(id: $0, start: Double($0 * 10), end: Double(($0 + 1) * 10), text: "Speech")
            }
        }
        let text = "00:00 Intro\n00:10 Advert: Brand\n00:20 Topic\n00:30 Promotion: Show\n00:40 Outro"
        try store.importShortcutChapters(text, into: existing)
        store.setChapterIncludedByDefault(true, kind: .intro)
        store.setChapterIncludedByDefault(true, kind: .advert)
        store.setChapterIncludedByDefault(true, kind: .promotion)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsDomains[0]))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container))
        XCTAssertEqual(reloaded.unplayedEpisodeCount(for: podcast), 0)
        XCTAssertEqual(reloaded.unplayedEpisodeCount(for: otherPodcast), 1)
    }
    func testPodcastDescriptionPersistsAndUpdatesOnRefresh() async throws {
        let store = try store()
        var original = feed()
        original.summary = "Original description"
        try store.subscribe(original)
        let reloaded = try AppStore(context: ModelContext(store.container))
        XCTAssertEqual(reloaded.podcasts.first?.summary, original.summary)

        original.summary = "Updated description"
        let loader = RefreshLoader(feed: original)
        await store.refreshFeeds { try await loader.load($0) }
        let refreshed = try AppStore(context: ModelContext(store.container))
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
        let reloaded = try AppStore(context: ModelContext(store.container),
                                   defaults: UserDefaults(suiteName: defaultsDomains[0])!)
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
            if uiTurns == 1 { store.enqueue(existing, first: true) }
        }
        await work.value
        XCTAssertGreaterThan(uiTurns, 5)
        XCTAssertEqual(store.episodes.count, 1004)
        XCTAssertEqual(store.queue.map(\.id), [existing.id])
        XCTAssertEqual(existing.progress, 42)
        XCTAssertNil(store.errorMessage)
        let reloaded = try AppStore(context: ModelContext(store.container))
        XCTAssertEqual(reloaded.episodes.count, 1004)
        XCTAssertEqual(reloaded.queue.map(\.id), [existing.id])
    }
    func testReimportingOPMLSkipsExistingFeedsAndPreservesTheirState() async throws {
        let store = try store()
        try store.subscribe(feed())
        let existing = try XCTUnwrap(store.podcasts.first)
        existing.title = "My Show Name"
        store.setAutomaticDownloadAnalysisOverride(false, for: existing)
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
        store.setAutomaticDownloadAnalysisOverride(false, for: store.podcasts[0])
        store.setAutomaticDownloadAnalysisOverride(true, for: store.podcasts[1])
        let reloaded = try AppStore(context: ModelContext(store.context.container))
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
        store.context.insert(added)
        store.episodes.append(added)
        check(inbox: [added, rows[0], rows[2]])
        store.episodes.removeAll { $0.id == added.id }
        store.context.delete(added)
        check(inbox: [rows[0], rows[2]])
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
        reloaded.setSort(for: .queue, oldestFirst: false)
        XCTAssertFalse(reloaded.queueUsesCustomOrder)
        XCTAssertEqual(reloaded.queue.map(\.id), [rows[1].id, rows[2].id, rows[3].id])
        reloaded.useManualQueueOrder()
        XCTAssertTrue(reloaded.queueUsesCustomOrder)
        reloaded.completeCurrent()
        XCTAssertEqual(reloaded.current?.id, rows[1].id)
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
        let reloaded = try AppStore(context: ModelContext(store.container))
        XCTAssertEqual(reloaded.someday.map(\.id), rows.map(\.id))
        XCTAssertTrue(reloaded.inbox.isEmpty)
        XCTAssertTrue(reloaded.queue.isEmpty)

        podcast.inactiveDays = 0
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
        let reloaded = try AppStore(context: ModelContext(store.container))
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
        let rows = store.episodes.sorted { $0.title < $1.title }
        rows[0].placement = .current
        rows[0].progress = 42
        rows[0].enclosureURL = "http://127.0.0.1:1/previous.mp3"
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
        XCTAssertNotNil(rows[0].downloadToken)
        store.cancelDownload(rows[0])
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

        let reloaded = try AppStore(context: ModelContext(store.container))
        XCTAssertTrue(reloaded.inbox.isEmpty)
        XCTAssertTrue(reloaded.queue.isEmpty)
        XCTAssertTrue(reloaded.someday.isEmpty)
        XCTAssertNil(reloaded.current)
        let archived = try XCTUnwrap(reloaded.episode(withID: rows[0].id))
        XCTAssertEqual(archived.placement, .history)
        reloaded.moveToInbox(archived)
        XCTAssertEqual(reloaded.inbox.map(\.id), [archived.id])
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
    func testDownloadAnalysisUsesPodcastOverrideAndPreservesExplicitRequests() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: ChapterAutomation.settingKey)
        defaults.set(true, forKey: ChapterAutomation.settingKey)
        defer { defaults.set(previous, forKey: ChapterAutomation.settingKey) }
        let store = try store()
        try store.subscribe(feed(episodeCount: 5))
        let podcast = try XCTUnwrap(store.podcasts.first)
        let episodes = store.inbox

        func startDownload(_ episode: Episode) {
            episode.downloadState = "Downloading"
            episode.downloadToken = episode.identity
        }
        func finishDownload(_ episode: Episode) throws {
            XCTAssertTrue(try store.acceptDownload(id: episode.id, token: episode.identity,
                                                   filename: "\(episode.id).mp3", duration: 100))
        }

        store.automaticallyAnalyzeDownloads = false
        startDownload(episodes[0])
        try finishDownload(episodes[0])
        XCTAssertFalse(episodes[0].pendingGeneration)
        XCTAssertFalse(store.shortcutChapterJobs.contains { $0.episodeID == episodes[0].id })

        store.setAutomaticDownloadAnalysisOverride(true, for: podcast)
        startDownload(episodes[1])
        try finishDownload(episodes[1])
        XCTAssertTrue(episodes[1].pendingGeneration)

        store.automaticallyAnalyzeDownloads = true
        store.setAutomaticDownloadAnalysisOverride(false, for: podcast)
        startDownload(episodes[2])
        try finishDownload(episodes[2])
        XCTAssertFalse(episodes[2].pendingGeneration)
        XCTAssertFalse(store.shortcutChapterJobs.contains { $0.episodeID == episodes[2].id })

        startDownload(episodes[3])
        store.generate(episodes[3])
        try finishDownload(episodes[3])
        XCTAssertTrue(episodes[3].pendingGeneration)

        startDownload(episodes[4])
        store.requestShortcutTranscript(episodes[4])
        try finishDownload(episodes[4])
        XCTAssertTrue(episodes[4].pendingGeneration)
        XCTAssertFalse(store.shortcutChapterJobs.contains { $0.episodeID == episodes[4].id })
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
            store.playback.load(current, autoplay: false)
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
        let store = try AppStore(context: container.mainContext)
        try store.subscribe(feed())
        let episode = store.inbox[0]
        episode.transcript = [TranscriptSegment(id: 0, start: 1, end: 2, text: "Hello")]
        episode.chapters = [Chapter(id: "0-0", title: "Intro", start: 1, end: 2, isAdvertisement: false)]
        episode.pendingGeneration = true
        try store.save()
        let reopened = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                          migrationPlan: LibraryMigration.self, configurations: configuration)
        let reloaded = try AppStore(context: reopened.mainContext)
        XCTAssertEqual(reloaded.inbox.first?.transcript, episode.transcript)
        XCTAssertEqual(reloaded.inbox.first?.chapters, episode.chapters)
        XCTAssertEqual(reloaded.inbox.first?.pendingGeneration, true)
    }
}

final class DisplayAndChapterTests: XCTestCase {
    @MainActor func testArtworkRefreshInvalidatesCachedSizes() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/\(UUID().uuidString).png"))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128))
        func imageData(_ color: UIColor) -> Data {
            renderer.pngData { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            }
        }
        let cache = ArtworkCache.shared
        cache.replace(imageData(.red), for: url)
        let first = await cache.image(for: url, pixelSize: 64)
        let larger = await cache.image(for: url, pixelSize: 128)
        XCTAssertNotNil(first)
        XCTAssertNotNil(larger)
        cache.replace(imageData(.blue), for: url)
        XCTAssertNil(cache.cachedImage(for: url, pixelSize: 64))
        XCTAssertNil(cache.cachedImage(for: url, pixelSize: 128))
        let refreshed = await cache.image(for: url, pixelSize: 64)
        XCTAssertNotEqual(first?.pngData(), refreshed?.pngData())
    }

    func testArtworkIsDownsampledToDisplayedPixelSize() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 3000), format: format)
            .jpegData(withCompressionQuality: 0.8) { context in
                UIColor.red.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 3000, height: 3000))
            })
        let pixelSize = ArtworkCache.pixelSize(for: 110, scale: 3)
        XCTAssertEqual(pixelSize, 384)
        let image = try XCTUnwrap(ArtworkCache.downsample(data, pixelSize: pixelSize))
        XCTAssertEqual(image.cgImage?.width, 384)
        XCTAssertEqual(image.cgImage?.height, 384)
    }
    func testRoundedDuration() {
        XCTAssertEqual(TimeText.roundedDuration(7919), "2h 12m")
        XCTAssertEqual(TimeText.roundedDuration(2009), "33m")
        XCTAssertEqual(TimeText.roundedDuration(2010), "34m")
        XCTAssertEqual(TimeText.roundedDuration(3599), "1h")
        XCTAssertEqual(TimeText.roundedDuration(nil), "Duration unknown")
        XCTAssertEqual(TimeText.roundedDuration(.infinity), "Duration unknown")
        XCTAssertEqual(FileSizeText.format(143_400_000), "143 MB")
        XCTAssertEqual(FileSizeText.format(4_600_000), "5 MB")
    }

    func testEpisodeListDurationAndPlaybackFraction() throws {
        let episode = Episode(podcastID: UUID(), identity: "display", title: "Episode", enclosureURL: "",
                              published: .now, duration: 1800)
        XCTAssertEqual(TimeText.listDuration(episode), "30m")

        episode.progress = 720
        XCTAssertEqual(TimeText.listDuration(episode), "18m remaining")
        XCTAssertEqual(try XCTUnwrap(episode.playbackProgress).fraction, 0.4, accuracy: 0.0001)

        episode.progress = 1900
        XCTAssertEqual(TimeText.listDuration(episode), "0m remaining")
        XCTAssertEqual(episode.playbackProgress?.fraction, 1)

        episode.progress = .nan
        XCTAssertEqual(TimeText.listDuration(episode), "30m")
        XCTAssertEqual(episode.playbackProgress?.fraction, 0)

        episode.duration = nil
        XCTAssertEqual(TimeText.listDuration(episode), "Duration unknown")
        XCTAssertNil(episode.playbackProgress)
    }

    func testQueueRemainingFormatting() {
        XCTAssertEqual(TimeText.queueRemaining(2760), "46m remaining")
        XCTAssertEqual(TimeText.queueRemaining(3720), "1h 2m remaining")
        XCTAssertEqual(TimeText.queueRemaining(3600), "1h remaining")
    }

    func testChapterNavigationUsesSelectedGroups() {
        let chapters = [
            Chapter(id: "0", title: "First", start: 0, end: 30, isAdvertisement: false, imported: true),
            Chapter(id: "1", title: "Ad", start: 30, end: 60, isAdvertisement: true),
            Chapter(id: "2", title: "Last", start: 60, end: 90, isAdvertisement: false, imported: true)
        ]
        XCTAssertEqual(EpisodeRules.previousChapter(at: 75, chapters: chapters)?.id, "0")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 60, chapters: chapters)?.id, "0")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 45, chapters: chapters)?.id, "0")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 10, chapters: chapters)?.id, "0")
        XCTAssertNil(EpisodeRules.previousChapter(at: 10, chapters: []))

        guard case .seek(let next)? = EpisodeRules.nextChapter(at: 10, chapters: chapters) else {
            return XCTFail("Expected to seek to the next selected chapter")
        }
        XCTAssertEqual(next.id, "2")
        guard case .seek(let afterAd)? = EpisodeRules.nextChapter(at: 45, chapters: chapters) else {
            return XCTFail("Expected to seek past the deselected advert")
        }
        XCTAssertEqual(afterAd.id, "2")
        guard case .complete? = EpisodeRules.nextChapter(at: 60, chapters: chapters) else {
            return XCTFail("Expected completion in the final selected chapter")
        }
        XCTAssertNil(EpisodeRules.nextChapter(at: 90, chapters: chapters))
        XCTAssertNil(EpisodeRules.nextChapter(at: 0, chapters: [chapters[1]]))
        XCTAssertNil(EpisodeRules.nextChapter(at: .nan, chapters: chapters))
    }

    func testFinalGroupedChapterDoesNotCompleteInSpeechGaps() {
        let chapters = [
            Chapter(id: "first", title: "First", start: 10, end: 20, isAdvertisement: false),
            Chapter(id: "second", title: "Second", start: 25, end: 30, isAdvertisement: false)
        ]
        guard case .seek(let first)? = EpisodeRules.nextChapter(at: 5, chapters: chapters) else {
            return XCTFail("Expected the first chapter before its start")
        }
        XCTAssertEqual(first.id, "first")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 5, chapters: chapters)?.id, "first")
        guard case .complete? = EpisodeRules.nextChapter(at: 25, chapters: chapters) else {
            return XCTFail("Expected completion inside the final group")
        }
        XCTAssertNil(EpisodeRules.nextChapter(at: 22, chapters: chapters))
        XCTAssertNil(EpisodeRules.nextChapter(at: 30, chapters: chapters))
    }

    func testChapterPlaybackStateTracksBoundariesGapsAndSeeking() {
        let groups = ChapterGroup.groups(for: [
            Chapter(id: "first", title: "First", start: 0, end: 10, isAdvertisement: false, imported: true),
            Chapter(id: "second", title: "Second", start: 10, end: 20, isAdvertisement: false, imported: true),
            Chapter(id: "third", title: "Third", start: 25, end: 30, isAdvertisement: false, imported: true)
        ])
        func check(_ position: Double?, past: [String], current: String?) {
            let state = ChapterPlaybackState(chapters: groups, position: position)
            XCTAssertEqual(groups.filter { state.isPast($0) }.map(\.id), past)
            XCTAssertEqual(groups.filter { state.isCurrent($0) }.map(\.id), current.map { [$0] } ?? [])
        }
        check(nil, past: [], current: nil)
        check(.nan, past: [], current: nil)
        check(0, past: [], current: "first")
        check(10, past: ["first"], current: "second")
        check(22, past: ["first", "second"], current: nil)
        check(25, past: ["first", "second"], current: "third")
        check(30, past: ["first", "second", "third"], current: nil)
        check(5, past: [], current: "first")

        let halfway = ChapterPlaybackState(chapters: groups, position: 15)
        XCTAssertEqual(groups.map { halfway.progress(for: $0) }, [1, 0.5, 0])
        XCTAssertEqual(groups.map { halfway.remainingTime(for: $0) }, [10, 5, 5])
        XCTAssertEqual(ChapterPlaybackState(chapters: groups, position: nil).remainingTime(for: groups[0]), 10)
        XCTAssertEqual(ChapterPlaybackState(chapters: groups, position: nil).progress(for: groups[0]), 0)
        XCTAssertEqual(ChapterPlaybackState(chapters: groups, position: .nan).progress(for: groups[0]), 0)
        XCTAssertEqual(ChapterPlaybackState(chapters: groups, position: .nan).remainingTime(for: groups[0]), 10)
        let emptyChapter = ChapterGroup.groups(for: [
            Chapter(id: "empty", title: "Empty", start: 10, end: 10, isAdvertisement: false)
        ])[0]
        XCTAssertEqual(halfway.progress(for: emptyChapter), 0)
        XCTAssertEqual(halfway.remainingTime(for: emptyChapter), 0)
    }

    func testCurrentChapterTitleUsesGroupedBoundariesAndGaps() {
        let groups = ChapterGroup.groups(for: [
            Chapter(id: "first", title: "First", start: 0, end: 10, isAdvertisement: false, imported: true),
            Chapter(id: "second", title: "Second", start: 10, end: 20, isAdvertisement: false, imported: true),
            Chapter(id: "third", title: "Third", start: 25, end: 30, isAdvertisement: false, imported: true)
        ])
        XCTAssertEqual(ChapterGroup.current(in: groups, at: 0)?.displayTitle, "First")
        XCTAssertEqual(ChapterGroup.current(in: groups, at: 10)?.displayTitle, "Second")
        XCTAssertNil(ChapterGroup.current(in: groups, at: 22))
        XCTAssertEqual(ChapterGroup.current(in: groups, at: 25)?.displayTitle, "Third")
        XCTAssertNil(ChapterGroup.current(in: groups, at: 30))
        XCTAssertNil(ChapterGroup.current(in: groups, at: .nan))
    }
}

final class AnalysisPolicyTests: XCTestCase {
    private var body: [TranscriptSegment] {
        (0..<6).map { TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10, text: "Segment \($0)") }
    }
    private func section(_ first: Int, _ last: Int, kind: ChapterKind = .content) -> GeneratedSection {
        GeneratedSection(title: "Topic", firstSegment: first, lastSegment: last, kind: kind)
    }
    func testMarkersUseSpeechBoundariesAndCanonicalLabels() throws {
        var segments = body
        segments[1].id = 50
        let chapters = try ChapterValidation.validate([
            section(0, 50, kind: .intro), section(2, 2, kind: .advert), section(3, 3, kind: .promotion),
            section(4, 4), section(5, 5, kind: .outro)
        ], body: segments, duration: 60)
        XCTAssertEqual(chapters.map(\.start), [0, 20, 30, 40, 50])
        XCTAssertEqual(chapters.map(\.end), [20, 30, 40, 50, 60])
        XCTAssertEqual(chapters.map(\.displayTitle), ["Intro", "Advert", "Promotion", "Topic", "Outro"])
    }
    func testRejectsInventedIDsMissingCoverageAndOutOfBoundsTimes() {
        for sections in [[section(0, 9)], [section(1, 5)], [section(0, 2), section(4, 5)], [section(3, 0)], []] {
            XCTAssertThrowsError(try ChapterValidation.validate(sections, body: body, duration: 60))
        }
        XCTAssertThrowsError(try ChapterValidation.validate([section(0, 5)], body: body, duration: 30))
    }
    func testChunkingCoversLongTranscriptExactlyOnceWithBoundaryContext() throws {
        let segments = (0..<300).map {
            TranscriptSegment(id: $0, start: Double($0), end: Double($0 + 1), text: String(repeating: "word ", count: 8))
        }
        let chunks = try ChapterValidation.chunks(segments, budget: 300)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertEqual(chunks.flatMap(\.body).map(\.id), segments.map(\.id))
        XCTAssertFalse(chunks[1].context.isEmpty)
        XCTAssertThrowsError(try ChapterValidation.chunks([TranscriptSegment(id: 0, start: 0, end: 1, text: String(repeating: "x", count: 3000))]))
    }
    func testChunkWideIntroAndOutroPredictionsKeepInterviewPlayable() throws {
        let speech = [
            TranscriptSegment(id: 12, start: 73, end: 78, text: "Hello, this is Urgent Questions."),
            TranscriptSegment(id: 24, start: 614, end: 621, text: "We were talking about the interview."),
            TranscriptSegment(id: 39, start: 2723, end: 2729, text: "But for now, that was Urgent Questions.")
        ]
        let edges = EpisodeBookends(speech: speech, show: "Urgent Questions", duration: 2730)
        let chapters = try ChapterValidation.classify([.init(first: 12, last: 24, kind: .intro),
                                                       .init(first: 39, last: 39, kind: .outro)],
                                                      body: speech, duration: 2730, bookends: edges)
        XCTAssertEqual(chapters.map(\.kind), [.intro, .content, .outro])
        var old = chapters
        old[1].marker = .outro
        let repaired = try XCTUnwrap(edges.repairing(old))
        XCTAssertEqual(repaired.map(\.kind), [.intro, .content, .outro])
        XCTAssertNil(edges.repairing(repaired))
    }

    func testNavigationSeparatesEditorialAndDeclinedSpeechAcrossChunkBoundaries() {
        let chapters = [
            Chapter(id: "a", title: "Opening story", start: 0, end: 20, isAdvertisement: false),
            Chapter(id: "b", title: "Not classified", start: 24, end: 40, isAdvertisement: false, unclassified: true),
            Chapter(id: "c", title: "Sponsor", start: 40, end: 45, isAdvertisement: true),
            Chapter(id: "d", title: "Sponsor", start: 45.5, end: 50, isAdvertisement: true),
            Chapter(id: "e", title: "Interview", start: 51, end: 90, isAdvertisement: false)
        ]
        let groups = ChapterGroup.groups(for: chapters)
        XCTAssertEqual(groups.map(\.displayTitle), ["Segment 1", "Segment 2", "Advert", "Segment 3"])
        XCTAssertFalse(groups[0].containsUnclassifiedSpeech)
        XCTAssertTrue(groups[1].containsUnclassifiedSpeech)
        XCTAssertEqual(groups[2].memberIDs, ["c", "d"])
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 40, chapters: chapters, bypassIDs: [])?.target, 51)
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 40, chapters: chapters, bypassIDs: ["d"])?.target, 45.5)
        XCTAssertNil(EpisodeRules.chapterSkip(at: 45.25, chapters: chapters, bypassIDs: []))
        XCTAssertEqual(EpisodeRules.previousChapter(at: 54, chapters: chapters)?.id, "b")
    }

    func testSparseMarkersPreserveEditorialAndUntranscribedGaps() throws {
        var transcript = body
        transcript[3].start += 1
        let markers = [MarkerRanges.Marker(first: 2, last: 3, kind: .advert)]
        let chapters = try ChapterValidation.classify(markers, body: transcript, duration: 60)
        XCTAssertEqual(chapters.map(\.kind), [.content, .advert, .advert, .content])
        XCTAssertEqual(chapters.map(\.isIncluded), [true, false, false, true])
        XCTAssertNil(EpisodeRules.chapterSkip(at: 30.5, chapters: chapters, bypassIDs: []))
        XCTAssertThrowsError(try ChapterValidation.classify(markers + markers, body: transcript, duration: 60))
        XCTAssertEqual(try ChapterValidation.classify([], body: transcript, duration: 60).map(\.kind), [.content])
    }

    func testMarkerPromptOnlyExposesSelectableSegmentIDs() {
        let opening = TranscriptSegment(id: 26, start: 70, end: 72, text: "Opening.")
        let neighbour = TranscriptSegment(id: 27, start: 72, end: 78, text: "The interview follows.")
        var chunk = TranscriptChunk(body: [opening], context: [neighbour])
        chunk.bookends.intro = 26
        chunk.bookends.outro = 813
        let prompt = ModelAnalysis.markerInput(chunk)
        XCTAssertTrue(prompt.contains("[26] Opening."))
        XCTAssertTrue(prompt.contains(neighbour.text))
        XCTAssertFalse(prompt.contains("27"))
        XCTAssertFalse(prompt.contains("813"))
    }

    func testRetrySplitPreservesBodyAndProvidesAdjacentContext() throws {
        let segments = body
        let chunk = TranscriptChunk(body: segments, context: [])
        let split = try XCTUnwrap(ChapterValidation.split(chunk))
        XCTAssertEqual(split.left.body.map(\.id) + split.right.body.map(\.id), segments.map(\.id))
        XCTAssertEqual(split.left.context.map(\.id), [3, 4])
        XCTAssertEqual(split.right.context.map(\.id), [1, 2])
        XCTAssertNil(ChapterValidation.split(TranscriptChunk(body: [segments[0]], context: [])))
    }
    func testMergesSplitSponsorIntervalsAndRejectsContradictoryOverlap() throws {
        let a = Chapter(id: "a", title: "Sponsor", start: 10, end: 20, isAdvertisement: true)
        let b = Chapter(id: "b", title: "Sponsor continued", start: 20, end: 30, isAdvertisement: true)
        XCTAssertEqual(try ChapterValidation.reconcile([a, b]).count, 1)
        var conflict = b
        conflict.start = 19
        conflict.isAdvertisement = false
        XCTAssertThrowsError(try ChapterValidation.reconcile([a, conflict]))
    }
    func testMarkerSkippingRespectsBoundariesSelectionAndReplayBypass() {
        for kind in [ChapterKind.intro, .advert, .promotion, .outro] {
            var chapter = Chapter(id: "marker", title: "Marker", start: 10, end: 20,
                                  isAdvertisement: kind == .advert, marker: kind)
            let following = Chapter(id: "next", title: "Next", start: 25, end: 40, isAdvertisement: false)
            func skip(at time: Double, bypass: Set<String> = []) -> EpisodeRules.ChapterSkip? {
                EpisodeRules.chapterSkip(at: time, chapters: [chapter, following], bypassIDs: bypass)
            }
            XCTAssertFalse(chapter.isIncluded)
            XCTAssertNil(skip(at: 9.99))
            XCTAssertEqual(skip(at: 10)?.target, 25)
            XCTAssertNil(skip(at: 20))
            XCTAssertNil(skip(at: 15, bypass: [chapter.id]))
            chapter.inclusionOverride = true
            XCTAssertNil(skip(at: 15))
            chapter.inclusionOverride = false
            XCTAssertEqual(skip(at: 15)?.target, 25)
        }
    }
    func testExcludedChaptersSkipToNextSelectedChapterOrComplete() {
        var chapters = [
            Chapter(id: "a", title: "Topic", start: 0, end: 30, isAdvertisement: false),
            Chapter(id: "b", title: "Sponsor", start: 32, end: 40, isAdvertisement: true),
            Chapter(id: "c", title: "Topic", start: 45, end: 60, isAdvertisement: false),
            Chapter(id: "d", title: "Outro", start: 60, end: 70, isAdvertisement: false, marker: .outro)
        ]
        chapters[0].inclusionOverride = false
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 7, chapters: chapters, bypassIDs: [])?.target, 45)
        XCTAssertEqual(EpisodeRules.chapterSkip(at: 7, chapters: chapters, bypassIDs: [])?.chapter.id, "a")
        XCTAssertNil(EpisodeRules.chapterSkip(at: 31, chapters: chapters, bypassIDs: []))
        let final = EpisodeRules.chapterSkip(at: 60, chapters: chapters, bypassIDs: [])
        XCTAssertEqual(final?.chapter.id, "d")
        XCTAssertNil(final?.target)
        XCTAssertEqual(EpisodeRules.skipBoundaries(chapters: chapters), [0, 32, 60])
    }
    func testReconciliationProtectsEditorialSpeechFromSmallTimingOverlap() throws {
        let intro = Chapter(id: "intro", title: "Intro", start: 0, end: 10.03, isAdvertisement: false, marker: .intro)
        let content = Chapter(id: "topic", title: "Topic", start: 10, end: 20.03, isAdvertisement: false)
        let outro = Chapter(id: "outro", title: "Outro", start: 20, end: 30, isAdvertisement: false, marker: .outro)
        let chapters = try ChapterValidation.reconcile([intro, content, outro])
        XCTAssertEqual(chapters.map(\.start), [0, 10, 20.03])
        XCTAssertEqual(chapters.map(\.end), [10, 20.03, 30])
    }
    func testLegacyAdDecodesAndMarkerSelectionRoundTrips() throws {
        let data = Data(#"{"id":"ad","title":"Old title","start":10,"end":20,"isAdvertisement":true}"#.utf8)
        let oldAd = try JSONDecoder().decode(Chapter.self, from: data)
        XCTAssertEqual(oldAd.kind, .advert)
        XCTAssertFalse(oldAd.isIncluded)
        let marker = Chapter(id: "promo", title: "Promotion", start: 20, end: 30,
                             isAdvertisement: false, marker: .promotion, inclusionOverride: true)
        let decoded = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(marker))
        XCTAssertEqual(decoded.kind, .promotion)
        XCTAssertTrue(decoded.isIncluded)
    }
    func testSkipOffsetsClampToDurationAndDoNotReapplyOnResume() {
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 20, duration: 100, skipFirst: 30, skipLast: 10), 20)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 30, skipLast: 10), 30)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 150, skipLast: 10), 90)
        XCTAssertEqual(EpisodeRules.completionBoundary(duration: 100, skipLast: 150), 0)
    }
    func testSpeechPassagesRetainExactWordEndpoints() throws {
        let words = [
            TranscriptSegment(id: 0, start: 1.25, end: 1.6, text: "Hello"),
            TranscriptSegment(id: 1, start: 1.6, end: 2.1, text: "world."),
            TranscriptSegment(id: 2, start: 2.3, end: 3, text: "Next")
        ]
        let passages = try SpeechService.passages(words)
        XCTAssertEqual(passages.map(\.text), ["Hello world.", "Next"])
        XCTAssertEqual(passages.map(\.start), [1.25, 2.3])
        XCTAssertEqual(passages.map(\.end), [2.1, 3])
    }
}

@MainActor
final class TranscriptViewTests: XCTestCase {
    func testEmptyTranscriptHasNoParagraphs() {
        XCTAssertTrue(TranscriptView.paragraphs(from: []).isEmpty)
    }

    func testPreparedTranscriptUsesMatchingParagraphsAndCopyTimestamps() async {
        let original = (0..<31).map {
            TranscriptSegment(id: $0, start: Double($0 * 2), end: Double($0 * 2 + 1), text: "Word")
        }
        let prepared = await TranscriptView.prepare(original)
        XCTAssertEqual(prepared.paragraphs.map(\.start), [0, 60])
        XCTAssertTrue(prepared.copyText.hasSuffix("\n\n1:00\nWord"))

        var replacement = original
        replacement[30].text = "Replaced"
        let updated = await TranscriptView.prepare(replacement)
        XCTAssertEqual(updated.paragraphs.last?.text, "Replaced")
        XCTAssertTrue(updated.copyText.hasSuffix("\n\n1:00\nReplaced"))
    }

    func testParagraphsPreserveSpeechAndTimestampsAcrossSliceBoundaries() {
        for count in [1, 30, 31, 60, 61, 95] {
            let transcript = (0..<count).map {
                TranscriptSegment(id: $0 + 100, start: Double($0) * 2, end: Double($0) * 2 + 1,
                                  text: "Speech \($0).")
            }
            let paragraphs = TranscriptView.paragraphs(from: transcript)
            let starts = Array(stride(from: 0, to: count, by: 30))
            XCTAssertEqual(paragraphs.map(\.id), starts)
            XCTAssertEqual(paragraphs.map(\.start), starts.map { Double($0) * 2 })
            XCTAssertEqual(paragraphs.map(\.end), starts.map { Double(min($0 + 30, count) - 1) * 2 + 1 })
            XCTAssertEqual(paragraphs.map(\.text).joined(separator: " "),
                           transcript.map(\.text).joined(separator: " "))
        }
    }
}

final class WidgetPublicationTests: XCTestCase {
    func testStoppedSnapshotUsesAvailableArtworkAndReplacesPlayingSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let artwork = directory.appendingPathComponent("Artwork")
        try FileManager.default.createDirectory(at: artwork, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Widget.json")
        let image = artwork.appendingPathComponent("current.jpg")
        let obsolete = artwork.appendingPathComponent("obsolete.jpg")
        try Data([1]).write(to: image)
        try Data([2]).write(to: obsolete)

        let id = UUID()
        let nextID = UUID()
        let item = WidgetSnapshot.Item(id: id, title: "Current", podcastTitle: "Show",
                                       published: .now, artworkFile: nil, position: 15, duration: 120)
        let next = WidgetSnapshot.Item(id: nextID, title: "Next", podcastTitle: "Show",
                                       published: .now, artworkFile: nil, position: 0, duration: 60)
        let requests = [
            id: WidgetPublisher.WidgetArtworkRequest(url: image, name: "current.jpg"),
            nextID: WidgetPublisher.WidgetArtworkRequest(url: obsolete, name: "obsolete.jpg")
        ]
        let writer = WidgetPublisher.WidgetFiles()
        var snapshot = WidgetSnapshot(generated: .now,
                                      player: .init(episode: item, isCurrent: true, playing: true, advancing: true, speed: 1),
                                      upNext: [next], upNextCount: 1, rewindSeconds: 30, forwardSeconds: 60, accent: nil)
        let playing = WidgetPublisher.WidgetFiles.attachArtwork(requests, available: ["current.jpg"], to: snapshot)
        try await writer.commit(playing, to: url, in: artwork, keeping: ["current.jpg"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: obsolete.path))

        snapshot.player?.playing = false
        snapshot.player?.advancing = false
        snapshot.player?.episode.position = 22
        try writer.commitStopped(snapshot, artwork: requests, to: url, in: artwork)
        let saved = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(contentsOf: url))
        XCTAssertEqual(saved.player?.episode.artworkFile, "current.jpg")
        XCTAssertEqual(saved.player?.episode.position, 22)
        XCTAssertEqual(saved.player?.advancing, false)
        XCTAssertEqual(saved.player?.playing, false)
        XCTAssertNil(saved.upNext.first?.artworkFile)
    }
}

private struct FixtureAnalysisEngine: AnalysisEngine {
    var fail = false
    var busy = false
    var busyUntil = Date.distantFuture
    var unavailableReason: String?
    var refuseIDs: Set<Int> = []
    var invalidIDs: Set<Int> = []
    var expectedRetryIDs: [Int]?
    var markers: [Int: MarkerRanges.Kind] = [:]
    func checkLanguage(_ language: String) throws {}
    func transcribe(_ url: URL, language: String) async throws -> SpeechService.Result {
        if expectedRetryIDs != nil { throw AppFailure.message("Unexpected retranscription") }
        return SpeechService.Result(segments: (0..<12).map {
            TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10,
                              text: String(repeating: "fixture ", count: 50))
        }, duration: 120)
    }
    func generate(_ chunk: TranscriptChunk, duration: Double) async throws -> [Chapter] {
        if fail, chunk.body.first!.id > 0 { throw AppFailure.message("Fixture model failure") }
        if busy, chunk.body.first!.id > 0, Date.now < busyUntil {
            throw LanguageModelSession.GenerationError.rateLimited(.init(debugDescription: "Fixture rate limit"))
        }
        if let expectedRetryIDs, chunk.body.map(\.id) != expectedRetryIDs {
            throw AppFailure.message("Retried a previously classified segment")
        }
        return try await ModelAnalysis.classify(chunk, duration: duration) { part, _ in
            if part.body.contains(where: { invalidIDs.contains($0.id) }) {
                let invented = MarkerRanges.Marker(first: part.body[0].id, last: 999, kind: .advert)
                return try ChapterValidation.classify([invented], body: part.body, duration: duration)
            }
            if part.body.contains(where: { refuseIDs.contains($0.id) }) {
                throw LanguageModelSession.GenerationError.refusal(.init(transcriptEntries: []),
                                                                  .init(debugDescription: "Fixture refusal"))
            }
            let ranges = part.body.compactMap { segment in
                markers[segment.id].map { MarkerRanges.Marker(first: segment.id, last: segment.id, kind: $0) }
            }
            if !ranges.isEmpty {
                return try ChapterValidation.classify(ranges, body: part.body, duration: duration, bookends: part.bookends)
            }
            return [Chapter(id: "\(part.body.first!.id)-\(part.body.last!.id)", title: "Fixture \(part.body.first!.id)",
                            start: part.body.first!.start, end: part.body.last!.end, isAdvertisement: false)]
        }
    }
}

@MainActor final class AnalysisPipelineTests: XCTestCase {
    func testCancelledPreparationDoesNotReturnChunksForPublication() async {
        let speech = [TranscriptSegment(id: 0, start: 0, end: 1, text: "Fixture speech")]
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ChapterValidation.prepare(speech, show: "Fixture", duration: 1)
        }
        do {
            _ = try await work.value
            XCTFail("Cancelled preparation returned chapter input")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected cancellation, got \(error)")
        }
    }

    private func episodeFixture(defaults: UserDefaults = .standard) throws -> (AppStore, Episode) {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = try AppStore(context: container.mainContext, defaults: defaults)
        let podcast = Podcast(feedURL: "https://example.com/feed", title: "Show", publisher: "Publisher")
        container.mainContext.insert(podcast)
        store.podcasts.append(podcast)
        let episode = Episode(podcastID: podcast.id, identity: "chapter-fixture", title: "Fixture",
                              enclosureURL: "https://example.com/audio.mp3", published: .now)
        container.mainContext.insert(episode)
        store.episodes.append(episode)
        episode.localFilename = "fixture.mp3"
        episode.pendingGeneration = true
        return (store, episode)
    }

    func testTranscriptIsSavedWhileChaptersWaitForModel() async throws {
        let (store, episode) = try episodeFixture()
        let coordinator = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(unavailableReason: "Model preparing"))
        await coordinator.waitForPending()
        let reader = ModelContext(store.container)
        let saved = try XCTUnwrap(reader.fetch(FetchDescriptor<Episode>()).first)
        XCTAssertEqual(saved.transcript.count, 12)
        XCTAssertEqual(saved.savedTranscriptMediaID, episode.localFilename)
        XCTAssertTrue(saved.chapters.isEmpty)
        XCTAssertTrue(saved.pendingGeneration)
        XCTAssertEqual(saved.analysisState, "Waiting for Apple Intelligence")
    }

    func testRefusalAllowsLaterChunksAndRetriesOnlyDeclinedSpeech() async throws {
        let (store, episode) = try episodeFixture()
        let coordinator = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(refuseIDs: [5]))
        await coordinator.waitForPending()
        XCTAssertEqual(episode.analysisState, "Partially classified")
        XCTAssertEqual(episode.chapters.filter { $0.unclassified == true }.map(\.id), ["5-5"])
        XCTAssertEqual(episode.chapters.last?.end, 120)
        XCTAssertTrue(episode.chapters.allSatisfy(\.isIncluded))
        episode.pendingGeneration = true
        let retry = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(expectedRetryIDs: [5]))
        await retry.waitForPending()
        XCTAssertEqual(episode.analysisState, "Chapters ready")
        XCTAssertFalse(episode.chapters.contains { $0.unclassified == true })
    }

    func testChapterDefaultsApplyToNewMarkersWithoutChangingUnchangedMarkersOnRetry() async throws {
        let domain = "PodcastsTests.chapterDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let (store, episode) = try episodeFixture(defaults: defaults)
        store.setChapterIncludedByDefault(true, kind: .advert)
        let initial = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(
            refuseIDs: [5], markers: [2: .advert, 8: .promotion]
        ))
        await initial.waitForPending()
        XCTAssertEqual(episode.chapters.filter { $0.kind == .advert }.map(\.isIncluded), [true])
        XCTAssertEqual(episode.chapters.filter { $0.kind == .promotion }.map(\.isIncluded), [false])

        store.setChapterIncludedByDefault(false, kind: .advert)
        store.setChapterIncludedByDefault(true, kind: .promotion)
        episode.pendingGeneration = true
        let retry = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(
            expectedRetryIDs: [5], markers: [5: .promotion]
        ))
        await retry.waitForPending()
        XCTAssertEqual(episode.analysisState, "Chapters ready")
        XCTAssertEqual(episode.chapters.filter { $0.kind == .advert }.map(\.isIncluded), [true])
        XCTAssertEqual(episode.chapters.filter { $0.kind == .promotion }.map(\.isIncluded), [true, false])
    }

    func testInvalidMarkerInFirstChunkLeavesSpeechPlayableAndCanBeRetried() async throws {
        let (store, episode) = try episodeFixture()
        let coordinator = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(invalidIDs: [0]))
        await coordinator.waitForPending()
        XCTAssertEqual(episode.analysisState, "Partially classified")
        XCTAssertEqual(episode.completedChunks, 3)
        let unresolved = episode.chapters.filter { $0.unclassified == true }
        XCTAssertEqual(unresolved.map(\.id), ["0-0"])
        XCTAssertEqual(unresolved.first?.unclassifiedReason, .invalidBoundaries)
        XCTAssertTrue(episode.analysisError?.contains("invalid marker boundaries") == true)
        XCTAssertFalse(episode.analysisError?.contains("declined") == true)
        XCTAssertEqual(episode.chapters.last?.end, 120)
        XCTAssertTrue(episode.chapters.allSatisfy(\.isIncluded))

        episode.pendingGeneration = true
        let retry = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(expectedRetryIDs: [0]))
        await retry.waitForPending()
        XCTAssertEqual(episode.analysisState, "Chapters ready")
        XCTAssertNil(episode.analysisError)
        XCTAssertFalse(episode.chapters.contains { $0.unclassified == true })
    }

    func testAllDeclinedPreservesPublishedChaptersForSameAudio() async throws {
        let (store, episode) = try episodeFixture()
        let good = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine())
        await good.waitForPending()
        let previous = episode.chapters
        episode.pendingGeneration = true
        episode.workingChapters = []
        episode.completedChunks = 0
        let declined = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(refuseIDs: Set(0..<12)))
        await declined.waitForPending()
        XCTAssertEqual(episode.analysisState, "No sections classified")
        XCTAssertEqual(episode.chapters, previous)
        XCTAssertEqual(episode.transcript.count, 12)
    }

    func testFailedRegenerationPreservesPublishedResultsAndResumesCheckpoint() async throws {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = try AppStore(context: container.mainContext)
        let podcast = Podcast(feedURL: "https://example.com/feed", title: "Show", publisher: "Publisher")
        container.mainContext.insert(podcast)
        store.podcasts.append(podcast)
        let episode = Episode(podcastID: podcast.id, identity: "analysis-fixture", title: "Fixture",
                              enclosureURL: "https://example.com/audio.mp3", published: .now)
        container.mainContext.insert(episode)
        store.episodes.append(episode)
        episode.localFilename = "fixture.mp3"
        episode.pendingGeneration = true
        let previous = [Chapter(id: "previous", title: "Existing", start: 0, end: 5, isAdvertisement: false)]
        episode.chapters = previous
        episode.transcript = [TranscriptSegment(id: 0, start: 0, end: 5, text: "Existing transcript")]
        let failed = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine(fail: true))
        await failed.waitForPending()
        XCTAssertEqual(episode.chapters, previous)
        XCTAssertEqual(episode.transcript.count, 12)
        XCTAssertEqual(episode.transcriptMediaID, episode.localFilename)
        XCTAssertNil(episode.analysisMediaID)
        XCTAssertEqual(episode.analysisState, "Generation failed")
        XCTAssertEqual(episode.analysisError, "Generating chapters 2 of 3: Fixture model failure")
        XCTAssertEqual(episode.completedChunks, 1)
        XCTAssertFalse(episode.pendingGeneration)
        XCTAssertTrue(episode.workingTranscript.isEmpty)
        episode.pendingGeneration = true
        let successful = AnalysisCoordinator(store: store, engine: FixtureAnalysisEngine())
        await successful.waitForPending()
        XCTAssertEqual(episode.analysisState, "Chapters ready")
        XCTAssertEqual(episode.analysisMediaID, "fixture.mp3")
        XCTAssertNil(episode.analysisError)
        XCTAssertEqual(episode.chapters.first?.start, 0)
        XCTAssertEqual(episode.chapters.last?.end, 120)
        XCTAssertEqual(episode.transcript.count, 12)
    }

    func testRateLimitKeepsCheckpointThenResumesAutomatically() async throws {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = try AppStore(context: container.mainContext)
        let podcast = Podcast(feedURL: "https://example.com/feed", title: "Show", publisher: "Publisher")
        container.mainContext.insert(podcast)
        store.podcasts.append(podcast)
        let episode = Episode(podcastID: podcast.id, identity: "busy-fixture", title: "Fixture",
                              enclosureURL: "https://example.com/audio.mp3", published: .now)
        container.mainContext.insert(episode)
        store.episodes.append(episode)
        episode.localFilename = "fixture.mp3"
        episode.pendingGeneration = true
        let coordinator = AnalysisCoordinator(
            store: store, engine: FixtureAnalysisEngine(busy: true, busyUntil: .now.addingTimeInterval(0.3)), busyDelay: 0.5)
        await coordinator.waitForPending()
        XCTAssertTrue(episode.pendingGeneration)
        XCTAssertEqual(episode.analysisState, "Waiting for Apple Intelligence")
        XCTAssertEqual(episode.completedChunks, 1)
        XCTAssertTrue(episode.chapters.isEmpty)
        let deadline = Date.now.addingTimeInterval(5)
        while episode.analysisState != "Chapters ready", Date.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(episode.analysisState, "Chapters ready")
        XCTAssertFalse(episode.pendingGeneration)
        XCTAssertNil(episode.analysisError)
        XCTAssertEqual(episode.chapters.last?.end, 120)
    }
}

final class DeclinedAnalysisTests: XCTestCase {
    func testDeclinedSpanStaysPlayableAndSeparateFromContent() throws {
        let body = (0..<2).map { TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10, text: "x") }
        let declined = ModelAnalysis.unclassified(body, duration: 20)
        XCTAssertEqual(declined.kind, .content)
        XCTAssertTrue(declined.isIncluded)
        let real = Chapter(id: "t", title: "Not classified", start: 20, end: 30, isAdvertisement: false)
        XCTAssertEqual(try ChapterValidation.reconcile([declined, real]).count, 2)
    }
}
