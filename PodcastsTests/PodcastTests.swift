import AVFoundation
import FoundationModels
import SwiftData
import XCTest
@testable import Podcasts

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
        XCTAssertEqual(feed.episodes.first?.notes, "<p>Full notes &amp; links</p>")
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

    private func store() throws -> AppStore {
        let domain = "PodcastsTests.refresh.\(UUID().uuidString)"
        defaultsDomains.append(domain)
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return try AppStore(context: container.mainContext, refreshDefaults: UserDefaults(suiteName: domain)!)
    }
    private func feed() -> PodcastFeed {
        PodcastFeed(url: "https://example.com/rss", title: "Show", publisher: "Publisher", language: "en",
                    episodes: (0..<4).reversed().map {
            FeedEpisode(key: "\($0)", title: "Episode \($0)", enclosureURL: "https://example.com/\($0).mp3",
                        published: Date(timeIntervalSince1970: Double($0) * 86400), notes: "Notes")
        })
    }
    func testSubscriptionSeedsOnlyLatestAndRejectsDuplicate() throws {
        let store = try store()
        try store.subscribe(feed(), catalogID: 123)
        XCTAssertEqual(store.episodes.count, 4)
        XCTAssertEqual(store.inbox.map(\.title), ["Episode 3"])
        XCTAssertThrowsError(try store.subscribe(feed(), catalogID: 123))
        var alias = feed()
        alias.url = "https://example.com/alias"
        XCTAssertThrowsError(try store.subscribe(alias, catalogID: 123))
    }
    func testUnplayedCountAndUnsubscribeRemovePodcastAndEpisodes() throws {
        let store = try store()
        try store.subscribe(feed())
        let podcast = try XCTUnwrap(store.podcasts.first)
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
                                   refreshDefaults: UserDefaults(suiteName: defaultsDomains[0])!)
        reloaded.refresh()
        XCTAssertFalse(reloaded.refreshing)
        await reloaded.refreshFeeds(now: start.addingTimeInterval(3599)) { try await loader.load($0) }
        let throttledCount = await loader.calls
        XCTAssertEqual(throttledCount, 1)
        await reloaded.refreshFeeds(now: start.addingTimeInterval(3600)) { try await loader.load($0) }
        let hourlyCount = await loader.calls
        XCTAssertEqual(hourlyCount, 2)
    }
    func testFailedRefreshIsAlsoThrottledAndClearsBusyState() async throws {
        let store = try store()
        try store.subscribe(feed())
        let loader = RefreshLoader(feed: feed(), fail: true)
        let start = Date()
        await store.refreshFeeds(now: start) { try await loader.load($0) }
        XCTAssertFalse(store.refreshing)
        XCTAssertNotNil(store.errorMessage)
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
        existing.skipAds = false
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
        XCTAssertFalse(preserved.skipAds)
        XCTAssertEqual(store.episodes.count, originalEpisodes + missingFeed.episodes.count)
    }
    func testPodcastAdSettingsAndEpisodeSizePersistIndependently() throws {
        let store = try store()
        var firstFeed = feed()
        firstFeed.episodes[0].fileSize = 4_000_000
        try store.subscribe(firstFeed)
        var secondFeed = feed()
        secondFeed.url = "https://example.com/other"
        try store.subscribe(secondFeed)
        store.podcasts[0].skipAds = false
        store.podcasts[1].skipAds = true
        try store.save()
        let reloaded = try AppStore(context: ModelContext(store.context.container))
        XCTAssertEqual(reloaded.podcasts.first { $0.feedURL == firstFeed.url }?.skipAds, false)
        XCTAssertEqual(reloaded.podcasts.first { $0.feedURL == secondFeed.url }?.skipAds, true)
        XCTAssertEqual(reloaded.episodes.first { $0.identity == store.episodes[0].identity }?.fileSize, 4_000_000)
    }
    func testQueueActionsDeduplicateReorderAndPersist() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.title < $1.title }
        store.enqueue(rows[0], first: false)
        store.enqueue(rows[1], first: false)
        store.enqueue(rows[0], first: false)
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id])
        store.enqueue(rows[2], first: true)
        store.reorder(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(store.queue.map(\.id), [rows[1].id, rows[0].id, rows[2].id])
        let reloaded = try AppStore(context: ModelContext(store.context.container))
        XCTAssertEqual(reloaded.queue.map(\.id), store.queue.map(\.id))
        store.moveToInbox(rows[0])
        XCTAssertFalse(store.queue.contains { $0.id == rows[0].id })
    }
    func testPlayMovesPreviousCurrentToFrontAndPreservesProgress() throws {
        let store = try store()
        try store.subscribe(feed())
        let rows = store.episodes.sorted { $0.title < $1.title }
        rows[0].placement = .current
        rows[0].progress = 42
        store.enqueue(rows[1], first: false)
        store.enqueue(rows[2], first: false)
        store.play(rows[2])
        XCTAssertEqual(store.current?.id, rows[2].id)
        XCTAssertEqual(store.queue.map(\.id), [rows[0].id, rows[1].id])
        XCTAssertEqual(rows[0].progress, 42)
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
        XCTAssertEqual(store.current?.id, rows[3].id)
        podcast.inactiveDays = 1
        rows[0].lastActivity = now.addingTimeInterval(-86400)
        store.enforceRetention(now: now)
        XCTAssertTrue(store.inbox.isEmpty)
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
        XCTAssertEqual(TimeText.listDuration(episode), "18m left")
        XCTAssertEqual(try XCTUnwrap(episode.playbackProgress).fraction, 0.4, accuracy: 0.0001)

        episode.progress = 1900
        XCTAssertEqual(TimeText.listDuration(episode), "0m left")
        XCTAssertEqual(episode.playbackProgress?.fraction, 1)

        episode.progress = .nan
        XCTAssertEqual(TimeText.listDuration(episode), "30m")
        XCTAssertEqual(episode.playbackProgress?.fraction, 0)

        episode.duration = nil
        XCTAssertEqual(TimeText.listDuration(episode), "Duration unknown")
        XCTAssertNil(episode.playbackProgress)
    }

    func testPreviousChapterUsesPreviousBoundary() {
        let chapters = [
            Chapter(id: "0", title: "First", start: 0, end: 30, isAdvertisement: false),
            Chapter(id: "1", title: "Ad", start: 30, end: 60, isAdvertisement: true),
            Chapter(id: "2", title: "Last", start: 60, end: 90, isAdvertisement: false)
        ]
        XCTAssertEqual(EpisodeRules.previousChapter(at: 75, chapters: chapters)?.id, "1")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 60, chapters: chapters)?.id, "1")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 10, chapters: chapters)?.id, "0")
        XCTAssertNil(EpisodeRules.previousChapter(at: 10, chapters: []))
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
    func testRetrySplitPreservesBodyAndProvidesAdjacentContext() throws {
        let segments = body
        let previous = Chapter(id: "prior", title: "Earlier topic", start: 0, end: 5, isAdvertisement: false)
        let chunk = TranscriptChunk(body: segments, context: [], previousChapter: previous)
        let split = try XCTUnwrap(ChapterValidation.split(chunk))
        XCTAssertEqual(split.left.body.map(\.id) + split.right.body.map(\.id), segments.map(\.id))
        XCTAssertEqual(split.left.context.map(\.id), [3, 4])
        XCTAssertEqual(split.right.context.map(\.id), [1, 2])
        XCTAssertEqual(split.left.previousChapter, previous)
        XCTAssertNil(split.right.previousChapter)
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
            func excluded(at time: Double, skipAds: Bool = true, bypass: String? = nil) -> Chapter? {
                EpisodeRules.excludedChapter(at: time, chapters: [chapter], skipAds: skipAds, bypassID: bypass)
            }
            XCTAssertNil(excluded(at: 9.99))
            XCTAssertEqual(excluded(at: 10)?.end, 20)
            XCTAssertNil(excluded(at: 20))
            XCTAssertNil(excluded(at: 15, bypass: chapter.id))
            XCTAssertEqual(excluded(at: 15, skipAds: false) == nil, kind == .advert)
            chapter.inclusionOverride = true
            XCTAssertNil(excluded(at: 15))
            chapter.inclusionOverride = false
            XCTAssertEqual(excluded(at: 15, skipAds: false)?.end, 20)
        }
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
        XCTAssertFalse(oldAd.isIncluded(skipAds: true))
        let marker = Chapter(id: "promo", title: "Promotion", start: 20, end: 30,
                             isAdvertisement: false, marker: .promotion, inclusionOverride: true)
        let decoded = try JSONDecoder().decode(Chapter.self, from: JSONEncoder().encode(marker))
        XCTAssertEqual(decoded.kind, .promotion)
        XCTAssertTrue(decoded.isIncluded(skipAds: true))
    }
    func testSkipOffsetsClampToDurationAndDoNotReapplyOnResume() {
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 20, duration: 100, skipFirst: 30, skipLast: 10), 20)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 30, skipLast: 10), 30)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 150, skipLast: 10), 90)
        XCTAssertEqual(EpisodeRules.completionBoundary(duration: 100, skipLast: 150), 0)
    }
    func testPromptRejectsEmptyAndOversizedInput() {
        XCTAssertThrowsError(try ChapterPrompt.validate(" \n"))
        XCTAssertNoThrow(try ChapterPrompt.validate(String(repeating: "x", count: 5000)))
        XCTAssertThrowsError(try ChapterPrompt.validate(String(repeating: "x", count: 5001)))
        XCTAssertNoThrow(try ChapterPrompt.validate(ChapterPrompt.starter))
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

private struct FixtureAnalysisEngine: AnalysisEngine {
    var fail = false
    var busy = false
    var busyUntil = Date.distantFuture
    var unavailableReason: String? { nil }
    func checkLanguage(_ language: String) throws {}
    func transcribe(_ url: URL, language: String) async throws -> SpeechService.Result {
        SpeechService.Result(segments: (0..<12).map {
            TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10,
                              text: String(repeating: "fixture ", count: 50))
        }, duration: 120)
    }
    func generate(_ chunk: TranscriptChunk, prompt: String, duration: Double) async throws -> [Chapter] {
        let expectedPreviousEnd = chunk.body.first!.id == 0 ? nil : chunk.body.first!.start
        guard chunk.previousChapter?.end == expectedPreviousEnd else {
            throw AppFailure.message("Missing or incorrect chapter continuation")
        }
        if fail, chunk.body.first!.id > 0 { throw AppFailure.message("Fixture model failure") }
        if busy, chunk.body.first!.id > 0, Date.now < busyUntil {
            throw LanguageModelSession.GenerationError.rateLimited(.init(debugDescription: "Fixture rate limit"))
        }
        return [Chapter(id: "\(chunk.body.first!.id)-\(chunk.body.last!.id)", title: "Fixture \(chunk.body.first!.id)",
                        start: chunk.body.first!.start, end: chunk.body.last!.end, isAdvertisement: false)]
    }
}

@MainActor final class AnalysisPipelineTests: XCTestCase {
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
        XCTAssertEqual(episode.transcript.first?.text, "Existing transcript")
        XCTAssertEqual(episode.analysisState, "Generation failed")
        XCTAssertEqual(episode.analysisError, "Fixture model failure")
        XCTAssertEqual(episode.completedChunks, 1)
        XCTAssertFalse(episode.pendingGeneration)
        XCTAssertFalse(episode.workingTranscript.isEmpty)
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
        XCTAssertTrue(declined.isIncluded(skipAds: true))
        let real = Chapter(id: "t", title: "Not classified", start: 20, end: 30, isAdvertisement: false)
        XCTAssertEqual(try ChapterValidation.reconcile([declined, real]).count, 2)
    }
}
