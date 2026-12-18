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
    func testPlayerToolbarKeepsFourShortcutsAndRecoversMissingActions() {
        let defaults = PlayerAction.ordered("", played: false)
        XCTAssertEqual(Array(defaults.prefix(PlayerAction.visibleCount)),
                       [.share, .episode(.moveToInbox), .episode(.archive), .episode(.markPlayed)])
        let restored = PlayerAction.ordered("timer,obsolete,speed,timer,played,silence", played: true)
        XCTAssertEqual(Array(restored.prefix(PlayerAction.visibleCount)),
                       [.timer, .speed, .episode(.markUnplayed), .silence])
        XCTAssertEqual(Array(restored.dropFirst(PlayerAction.visibleCount)),
                       [.share, .episode(.moveToInbox), .episode(.archive), .episode(.goToPodcast),
                        .episode(.moveToSomeday), .episode(.generateChapters)])
        XCTAssertEqual(restored.map(\.id).sorted(), defaults.map(\.id).sorted())
    }

    @MainActor func testArtworkBackdropDimsHighlightsLocallyAndPreservesDarkColour() async throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
            UIColor(red: 0.2, green: 0.1, blue: 0.05, alpha: 1).setFill()
            context.fill(CGRect(x: 32, y: 0, width: 32, height: 64))
        }
        let prepared = await ArtworkBackdrop.prepare(image)
        let backdrop = try XCTUnwrap(prepared?.cgImage)
        let pixels = try XCTUnwrap(backdrop.dataProvider?.data) as Data
        let row = backdrop.height / 2 * backdrop.bytesPerRow
        let bright = row + (backdrop.width / 4) * 4
        let dark = row + (3 * backdrop.width / 4) * 4

        // Even the lightest area must support the white text on the 14% white selected tab.
        let grey = Double(pixels[bright]) / 255
        let tab = 0.14 + 0.86 * grey
        let luminance = pow((tab + 0.055) / 1.055, 2.4)
        XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 4.5)
        XCTAssertGreaterThan(grey, 0.30)
        XCTAssertEqual(pixels[bright], pixels[bright + 1])
        XCTAssertEqual(pixels[bright], pixels[bright + 2])
        XCTAssertEqual(Double(pixels[dark]) / 255, 0.2, accuracy: 0.02)
        XCTAssertEqual(Double(pixels[dark + 1]) / 255, 0.1, accuracy: 0.01)
        XCTAssertEqual(Double(pixels[dark + 2]) / 255, 0.05, accuracy: 0.01)
    }

    func testMonochromeArtworkUsesNeutralGradient() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32))
        for background in [UIColor.black, .white] {
            let image = renderer.image { context in
                background.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
                (background == .black ? UIColor.white : .black).setFill()
                context.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
            }
            let color = try XCTUnwrap(ArtworkAccent.gradientBackgroundColor(from: image))
            var white: CGFloat = 0
            XCTAssertTrue(color.getWhite(&white, alpha: nil))
            XCTAssertEqual(white, 0.38, accuracy: 0.001)
            XCTAssertNil(ArtworkAccent.backgroundColor(from: image))

            let progress = try XCTUnwrap(ArtworkAccent.progressColor(from: image))
            let appearances: [(UIUserInterfaceStyle, CGFloat)] = [(.light, 0.9), (.dark, 0.24)]
            for (style, expectedWhite) in appearances {
                let resolved = progress.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                XCTAssertTrue(resolved.getWhite(&white, alpha: nil))
                XCTAssertEqual(white, expectedWhite, accuracy: 0.001)
            }
        }
    }

    func testColouredArtworkRetainsGradientHue() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor(hue: 0.3, saturation: 0.8, brightness: 0.7, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let color = try XCTUnwrap(ArtworkAccent.gradientBackgroundColor(from: image))
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        XCTAssertTrue(color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil))
        XCTAssertEqual(hue, 0.3, accuracy: 0.01)
        XCTAssertEqual(saturation, 0.42, accuracy: 0.001)
        XCTAssertEqual(brightness, 0.38, accuracy: 0.001)
    }

    func testProgressColourAdaptsToAppearanceWithoutChangingGradient() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor(hue: 0.3, saturation: 0.8, brightness: 0.7, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        let color = try XCTUnwrap(ArtworkAccent.progressColor(from: image))
        let appearances: [(UIUserInterfaceStyle, CGFloat)] = [(.light, 0.95), (.dark, 0.18)]
        for (style, expectedBrightness) in appearances {
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            XCTAssertTrue(resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil))
            XCTAssertEqual(hue, 0.3, accuracy: 0.01)
            XCTAssertEqual(saturation, 0.2, accuracy: 0.001)
            XCTAssertEqual(brightness, expectedBrightness, accuracy: 0.001)
        }
    }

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
        XCTAssertEqual(FileSizeText.format(nil), "? MB")
        XCTAssertEqual(FileSizeText.format(0), "? MB")
        XCTAssertEqual(FileSizeText.format(-1), "? MB")
    }

    func testListeningStatsDurationUsesLocalizedWholeMinutes() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(TimeText.listeningStatsDuration(3899, locale: locale), "1 hr, 4 min")
        XCTAssertEqual(TimeText.listeningStatsDuration(3599, locale: locale), "59 min")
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
        let restart = EpisodeRules.previousChapter(at: 75, chapters: chapters)
        XCTAssertEqual(restart?.start, 60)
        XCTAssertEqual(EpisodeRules.previousChapter(at: 61, chapters: chapters)?.id, "2")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 61, chapters: chapters, recentStart: restart?.start)?.id, "0")
        XCTAssertEqual(EpisodeRules.previousChapter(at: 61, chapters: chapters, recentStart: 0)?.id, "2")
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

    func testImportedBlankContentTitleHasDisplayFallback() {
        let chapters = [
            Chapter(id: "blank", title: "", start: 0, end: 10, isAdvertisement: false, imported: true),
            Chapter(id: "whitespace", title: " \n", start: 10, end: 20, isAdvertisement: false, imported: true),
            Chapter(id: "named", title: "Discussion", start: 20, end: 30, isAdvertisement: false, imported: true),
            Chapter(id: "intro", title: "", start: 30, end: 40, isAdvertisement: false, marker: .intro, imported: true)
        ]

        XCTAssertEqual(ChapterGroup.groups(for: chapters).map(\.displayTitle),
                       ["Editorial content", "Editorial content", "Discussion", "Intro"])
    }
}
