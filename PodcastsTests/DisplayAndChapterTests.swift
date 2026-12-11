import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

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
