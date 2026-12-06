import AVFoundation
import SwiftData
import XCTest
@testable import Podcasts

final class FeedTests: XCTestCase {
    func testRSSParsesPodcastArtworkAudioDurationNotesAndDates() throws {
        let feed = try RSSReader.parse(Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <channel><title>Test &amp; Show</title><itunes:author>Publisher</itunes:author>
        <itunes:image href="/show.jpg"/><language>en-GB</language>
        <item><title>Older</title><guid>old</guid><pubDate>Fri, 04 Dec 2026 09:00:00 +0000</pubDate>
        <enclosure url="https://example.com/old.mp3" type="audio/mpeg"/><itunes:image href="https://example.com/episode.jpg"/></item>
        <item><title>Latest</title><guid>latest</guid><pubDate>Sat, 05 Dec 2026 09:00:00 +0000</pubDate>
        <itunes:duration>1:02:03</itunes:duration><description>Short</description>
        <content:encoded><![CDATA[<p>Full notes &amp; links</p>]]></content:encoded>
        <enclosure url="/latest.mp3" type="audio/mpeg"/></item></channel></rss>
        """.utf8), url: URL(string: "https://example.com/rss.xml")!)
        XCTAssertEqual(feed.title, "Test & Show")
        XCTAssertEqual(feed.artworkURL, "https://example.com/show.jpg")
        XCTAssertEqual(feed.publisher, "Publisher")
        XCTAssertEqual(feed.episodes.map(\.key), ["latest", "old"])
        XCTAssertEqual(feed.episodes.first?.duration, 3723)
        XCTAssertEqual(feed.episodes.first?.enclosureURL, "https://example.com/latest.mp3")
        XCTAssertEqual(feed.episodes.first?.notes, "<p>Full notes &amp; links</p>")
    }
    func testRejectsNonPodcastAndInsecureAudio() {
        for xml in [
            "<html><title>Not RSS</title></html>",
            "<rss><channel><title>No Audio</title><item><title>Video</title><enclosure url=\"https://example.com/a.mp4\" type=\"video/mp4\"/></item></channel></rss>",
            "<rss><channel><title>Insecure</title><item><title>Audio</title><enclosure url=\"http://example.com/a.mp3\" type=\"audio/mpeg\"/></item></channel></rss>",
            "<rss><channel>"
        ] {
            XCTAssertThrowsError(try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!))
        }
    }
    func testCanonicalURLPreservesQueryAndRejectsCredentials() throws {
        XCTAssertEqual(try FeedService.canonicalURL(" HTTPS://Example.COM:443/feed?token=abc#fragment ").absoluteString,
                       "https://example.com/feed?token=abc")
        XCTAssertThrowsError(try FeedService.canonicalURL("https://user:password@example.com/rss"))
        XCTAssertThrowsError(try FeedService.canonicalURL("http://example.com/rss"))
        XCTAssertNil(RSSReader.parseDuration("bad:12"))
        XCTAssertNil(RSSReader.parseDuration("-1"))
    }
}

@MainActor final class LibraryTests: XCTestCase {
    private func store() throws -> AppStore {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return try AppStore(context: container.mainContext)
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

final class AnalysisPolicyTests: XCTestCase {
    private var body: [TranscriptSegment] {
        (0..<6).map { TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10, text: "Segment \($0)") }
    }
    private func section(_ first: Int, _ last: Int, ad: Bool = false) -> GeneratedSection {
        GeneratedSection(title: ad ? "Sponsor" : "Topic", firstSegment: first, lastSegment: last, isAdvertisement: ad)
    }
    func testBoundariesAreDerivedFromSpeechAndAdChaptersAreSeparate() throws {
        let chapters = try ChapterValidation.validate([section(0, 1), section(2, 3, ad: true), section(4, 5)], body: body, duration: 60)
        XCTAssertEqual(chapters.map(\.start), [0, 20, 40])
        XCTAssertEqual(chapters.map(\.end), [20, 40, 60])
        XCTAssertEqual(chapters.map(\.isAdvertisement), [false, true, false])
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
    func testMergesSplitSponsorIntervalsAndRejectsContradictoryOverlap() throws {
        let a = Chapter(id: "a", title: "Sponsor", start: 10, end: 20, isAdvertisement: true)
        let b = Chapter(id: "b", title: "Sponsor continued", start: 20, end: 30, isAdvertisement: true)
        XCTAssertEqual(try ChapterValidation.reconcile([a, b]).count, 1)
        var conflict = b
        conflict.start = 19
        conflict.isAdvertisement = false
        XCTAssertThrowsError(try ChapterValidation.reconcile([a, conflict]))
    }
    func testAdSkippingHasExactBoundariesAndReplayBypass() {
        let ad = Chapter(id: "ad", title: "Sponsor", start: 10, end: 20, isAdvertisement: true)
        XCTAssertNil(EpisodeRules.ad(at: 9.99, chapters: [ad], enabled: true, bypassID: nil))
        XCTAssertEqual(EpisodeRules.ad(at: 10, chapters: [ad], enabled: true, bypassID: nil)?.end, 20)
        XCTAssertNil(EpisodeRules.ad(at: 20, chapters: [ad], enabled: true, bypassID: nil))
        XCTAssertNil(EpisodeRules.ad(at: 15, chapters: [ad], enabled: false, bypassID: nil))
        XCTAssertNil(EpisodeRules.ad(at: 15, chapters: [ad], enabled: true, bypassID: "ad"))
    }
    func testSkipOffsetsClampToDurationAndDoNotReapplyOnResume() {
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 20, duration: 100, skipFirst: 30, skipLast: 10), 20)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 30, skipLast: 10), 30)
        XCTAssertEqual(EpisodeRules.initialPosition(progress: 0, duration: 100, skipFirst: 150, skipLast: 10), 90)
        XCTAssertEqual(EpisodeRules.completionBoundary(duration: 100, skipLast: 150), 0)
    }
    func testPromptRejectsEmptyAndOversizedInput() {
        XCTAssertThrowsError(try ChapterPrompt.validate(" \n"))
        XCTAssertThrowsError(try ChapterPrompt.validate(String(repeating: "x", count: 1201)))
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
    var unavailableReason: String? { nil }
    func checkLanguage(_ language: String) throws {}
    func transcribe(_ url: URL, language: String) async throws -> SpeechService.Result {
        SpeechService.Result(segments: (0..<12).map {
            TranscriptSegment(id: $0, start: Double($0) * 10, end: Double($0 + 1) * 10,
                              text: String(repeating: "fixture ", count: 50))
        }, duration: 120)
    }
    func generate(_ chunk: TranscriptChunk, prompt: String, duration: Double) async throws -> [Chapter] {
        if fail, chunk.body.first!.id > 0 { throw AppFailure.message("Fixture model failure") }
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
}
