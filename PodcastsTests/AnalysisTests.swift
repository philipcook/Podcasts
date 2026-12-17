import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

final class AnalysisPolicyTests: XCTestCase {
    func testSpeechRecoveryOnlyHandlesAudioEOF() {
        XCTAssertTrue(SpeechService.isUnexpectedEnd(NSError(domain: NSOSStatusErrorDomain, code: -39)))
        XCTAssertFalse(SpeechService.isUnexpectedEnd(NSError(domain: NSCocoaErrorDomain, code: -39)))
        XCTAssertFalse(SpeechService.isUnexpectedEnd(NSError(domain: NSOSStatusErrorDomain, code: -50)))
    }

    func testSpeechRecoveryAllowsPaddingButRejectsChangedDuration() {
        XCTAssertTrue(SpeechService.matchesPlayback(3600.04, original: 3600))
        XCTAssertFalse(SpeechService.matchesPlayback(3599, original: 3600))
        XCTAssertFalse(SpeechService.matchesPlayback(3601, original: 3600))
        XCTAssertFalse(SpeechService.matchesPlayback(.nan, original: 3600))
        XCTAssertFalse(SpeechService.matchesPlayback(0, original: 0))
    }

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
        XCTAssertEqual(EpisodeRules.previousChapter(at: 54, chapters: chapters)?.id, "e")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 51, chapters: chapters)?.id, "b")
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

    func testMarkerPromptFlagsAdvertCuesInBodyOnly() {
        let body = [
            TranscriptSegment(id: 1, start: 0, end: 5, text: "If you've been sitting on a business idea, now is the time."),
            TranscriptSegment(id: 2, start: 5, end: 9, text: "Go to shopify.co.uk forward slash autoAlex for your free trial."),
            TranscriptSegment(id: 3, start: 9, end: 12, text: "So back to the podcast."),
        ]
        let context = TranscriptSegment(id: 4, start: 12, end: 15, text: "Visit example.com for more.")
        let prompt = ModelAnalysis.markerInput(TranscriptChunk(body: body, context: [context]))
        XCTAssertTrue(prompt.contains("CUES:\n[2] website, offer\n[3] return\nCONTEXT:"))
        XCTAssertEqual(ModelAnalysis.cues(Array(body.prefix(1))), "none")
        let mention = TranscriptSegment(id: 5, start: 15, end: 18, text: "February is one of our sponsors.")
        XCTAssertEqual(ModelAnalysis.cues([mention]), "none")
    }

    func testRejectsAdvertRangesLongerThanThreeMinutes() throws {
        let long = [
            TranscriptSegment(id: 1, start: 0, end: 100, text: "Pitch."),
            TranscriptSegment(id: 2, start: 100, end: 181, text: "Discussion."),
        ]
        let advert = [MarkerRanges.Marker(first: 1, last: 2, kind: .advert)]
        XCTAssertThrowsError(try ChapterValidation.classify(advert, body: long, duration: 200)) { error in
            guard case .overlongBreak = error as? ChapterValidation.InvalidOutput else {
                return XCTFail("Expected overlongBreak, got \(error)")
            }
        }
        let short = [MarkerRanges.Marker(first: 1, last: 1, kind: .promotion)]
        XCTAssertEqual(try ChapterValidation.classify(short, body: long, duration: 200).map(\.kind), [.promotion, .content])
    }

    func testRetrySplitPreservesBodyAndProvidesAdjacentContext() throws {
        let segments = body
        let logID = UUID()
        let chunk = TranscriptChunk(body: segments, context: [], logID: logID)
        let split = try XCTUnwrap(ChapterValidation.split(chunk))
        XCTAssertEqual([split.left.logID, split.right.logID], [logID, logID])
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

    private func episodeFixture(defaults: UserDefaults? = nil) throws -> (AppStore, Episode) {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let store = try AppStore(context: container.mainContext, defaults: defaults ?? isolatedDefaults())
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

    func testChapterDurationDefaultsUseStrictCutoffsAndPreserveSelections() throws {
        let (store, episode) = try episodeFixture()
        store.setChapterRule(.skipUnder(30), kind: .intro)
        store.setChapterRule(.skipUnder(15), kind: .outro)
        store.setChapterRule(.skipUnder(10), kind: .advert)
        func marker(_ kind: ChapterKind, _ length: Double, choice: Bool? = nil) -> Chapter {
            Chapter(id: UUID().uuidString, title: "", start: 100, end: 100 + length,
                    isAdvertisement: false, marker: kind, inclusionOverride: choice)
        }
        let chapters = [marker(.intro, 29.9), marker(.intro, 30), marker(.outro, 14.9),
                        marker(.outro, 15), marker(.outro, 20), marker(.intro, 5, choice: true),
                        marker(.outro, 40, choice: false), marker(.advert, 60), marker(.content, 1)]
        let result = store.applyingChapterDefaults(to: chapters, podcastID: episode.podcastID)
        XCTAssertEqual(result.map(\.isIncluded), [false, true, false, true, true, true, false, false, true])
    }

    func testPodcastChapterRulesPersistAndCanReturnToAppDefaults() throws {
        let defaults = isolatedDefaults()
        defaults.set(["intro"], forKey: AppStore.includedChapterKindsKey)
        let (store, episode) = try episodeFixture(defaults: defaults)
        let id = episode.podcastID
        defaults.set(false, forKey: "chapter.\(id).intro")
        XCTAssertEqual(store.chapterDefault(.intro), .include)
        XCTAssertEqual(store.chapterDefault(.intro, podcastID: id), .skip)
        store.setChapterRule(.skipUnder(30), kind: .intro)
        store.setChapterRule(.skipUnder(10), kind: .intro, podcastID: id)
        store.setChapterRule(.skipUnder(20), kind: .outro)
        store.setChapterRule(.include, kind: .outro, podcastID: id)

        let reopened = try AppStore(context: ModelContext(store.container), defaults: defaults)
        XCTAssertEqual(reopened.chapterDefault(.intro, podcastID: id), .skipUnder(10))
        XCTAssertEqual(reopened.chapterDefault(.intro, podcastID: UUID()), .skipUnder(30))
        XCTAssertEqual(reopened.chapterDefault(.outro, podcastID: id), .include)
        reopened.setChapterRule(nil, kind: .intro, podcastID: id)
        XCTAssertEqual(reopened.chapterDefault(.intro, podcastID: id), .skipUnder(30))
        reopened.setChapterRule(.skip, kind: .outro, podcastID: id)
        XCTAssertEqual(reopened.chapterDefault(.outro, podcastID: id), .skip)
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
        let store = try AppStore(context: container.mainContext, defaults: isolatedDefaults())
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
        let store = try AppStore(context: container.mainContext, defaults: isolatedDefaults())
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
