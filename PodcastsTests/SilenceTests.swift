import XCTest
@testable import Podcasts

final class SilenceTests: XCTestCase {
    func testExplicitOffAndInheritance() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let id = UUID()
        XCTAssertEqual(SilenceLevel.effective(for: id, in: defaults), .off)
        defaults.set("medium", forKey: SilenceLevel.key)
        defaults.set("off", forKey: SilenceLevel.key(for: id))
        XCTAssertEqual(SilenceLevel.effective(for: id, in: defaults), .off)
        XCTAssertEqual(SilenceLevel.effective(for: UUID(), in: defaults), .medium)
        defaults.removeObject(forKey: SilenceLevel.key(for: id))
        XCTAssertEqual(SilenceLevel.effective(for: id, in: defaults), .medium)
    }

    func testLevelsAndFastPlayback() {
        let pauses = [1.0..<1.5, 2..<2.8, 4..<5.2, 8..<10]
        for (level, count, retained) in [(SilenceLevel.off, 0, 2.0), (.mild, 2, 0.7),
                                         (.medium, 3, 0.4), (.max, 4, 0.25)] {
            let map = SilenceTimeline(pauses: pauses, level: level)
            XCTAssertEqual(map.cuts.count, count)
            XCTAssertEqual(map.playback(10) - map.playback(8), retained, accuracy: 0.0001)
        }
        let fast = SilenceTimeline(pauses: pauses, level: .max, speed: 3)
        XCTAssertGreaterThanOrEqual((fast.playback(10) - fast.playback(8)) / 3, 0.14999)
    }

    func testSeekAcrossMultipleCutsAndIntoRemovedSilence() {
        let map = SilenceTimeline(pauses: [2..<4, 6..<8], level: .medium)
        XCTAssertEqual(map.playback(3), 2.2, accuracy: 1e-6)
        XCTAssertEqual(map.original(map.playback(3)), 3.8, accuracy: 1e-6)
        XCTAssertEqual(map.playback(10), 6.8, accuracy: 1e-6)
        for time in [0.0, 1, 4, 5, 8, 10, 3600] {
            XCTAssertEqual(map.original(map.playback(time)), time, accuracy: 1e-6)
        }
    }

    func testAdjacentPausesRemainMonotonicAcrossJoins() {
        let map = SilenceTimeline(pauses: [1..<2, 2..<3], level: .max)
        XCTAssertEqual(map.cuts.count, 2)
        var previous: Int64 = -1
        for tick in 0...2400 {
            let position = SilenceTimeline.seconds(Int64(tick))
            let playback = map.playbackTime(position).value
            XCTAssertGreaterThanOrEqual(playback, previous)
            if !map.cuts.contains(where: { Int64(tick) >= $0.start && Int64(tick) < $0.end }) {
                XCTAssertEqual(map.original(SilenceTimeline.seconds(playback)), position, accuracy: 1.0 / 600)
            }
            previous = playback
        }
    }

    func testChapterBoundaryInsideCutLandsAfterRemovedSilence() throws {
        let map = SilenceTimeline(pauses: [2..<4], level: .medium)
        let cut = try XCTUnwrap(map.cuts.first)
        let target = 3.0
        let playback = map.playbackTime(target, rounding: .up)
        XCTAssertEqual(playback.value, cut.join)
        let landing = map.original(playback.seconds)
        XCTAssertEqual(landing, SilenceTimeline.seconds(cut.end))
        XCTAssertGreaterThanOrEqual(landing, target)
    }
}

extension SilenceTests {
    @MainActor func testThousandsOfCutsRemainOrderedAndMonotonicAtEverySpeed() {
        let pauses = (0..<3_000).map { index in
            let start = Double(index) * 3 + 1
            return start..<(start + 1)
        }
        for speed in PlaybackController.speeds {
            let timeline = SilenceTimeline(pauses: pauses, level: .max, speed: speed)
            XCTAssertEqual(timeline.cuts.count, pauses.count)
            var previous: Int64 = -1
            for cut in timeline.cuts {
                XCTAssertGreaterThan(cut.start, previous)
                XCTAssertGreaterThan(cut.end, cut.start)
                XCTAssertEqual(timeline.playbackTime(SilenceTimeline.seconds(cut.start)).value, cut.join)
                XCTAssertEqual(timeline.playbackTime(SilenceTimeline.seconds(cut.end)).value, cut.join)
                XCTAssertEqual(timeline.original(SilenceTimeline.seconds(cut.join)), SilenceTimeline.seconds(cut.end))
                previous = cut.end
            }
            for index in stride(from: 0, to: pauses.count, by: 37) {
                let position = pauses[index].upperBound + 0.25
                XCTAssertEqual(timeline.original(timeline.playback(position)), position, accuracy: 1.0 / 600)
            }
        }
    }

    func testConvertedChapterDoesNotReenterAdvert() throws {
        let timeline = SilenceTimeline(pauses: [6.2..<8.4], level: .medium)
        let chapters = [
            Chapter(id: "ad", title: "Advert", start: 1, end: 10, isAdvertisement: true),
            Chapter(id: "show", title: "Show", start: 10, end: 90, isAdvertisement: false)
        ]
        let target = try XCTUnwrap(EpisodeRules.chapterSkip(at: 1, chapters: chapters, bypassIDs: [])?.target)
        let time = timeline.playbackTime(target, rounding: .up)
        XCTAssertEqual(time.value, 4920)
        let landing = timeline.original(time.seconds)
        XCTAssertEqual(landing, 10)
        XCTAssertNil(EpisodeRules.chapterSkip(at: landing, chapters: chapters, bypassIDs: []))
    }

    func testChapterSeeksAfterHundredsOfCuts() throws {
        let pauses = (0..<800).map { index -> Range<Double> in
            let start = Double(index * 5) + 1.02
            return start..<(start + 1.51)
        }
        let timeline = SilenceTimeline(pauses: pauses, level: .medium)
        XCTAssertEqual(timeline.cuts.count, 800)
        for (index, pause) in pauses.enumerated() {
            let target = pause.upperBound + 0.1234
            let time = timeline.playbackTime(target, rounding: .up)
            let landing = timeline.original(time.seconds)
            XCTAssertGreaterThanOrEqual(landing, target)
            XCTAssertLessThan(landing - target, 1.0 / 600)
            XCTAssertEqual(timeline.playbackTime(landing, rounding: .up).value, time.value)
            let cut = timeline.cuts[index]
            let inside = timeline.playbackTime(pause.lowerBound + 0.5)
            XCTAssertEqual(inside.value, cut.join)
            XCTAssertEqual(timeline.original(inside.seconds), SilenceTimeline.seconds(cut.end))
            XCTAssertEqual(timeline.removedBefore(time.seconds), Double(index + 1) * 1.11, accuracy: 1e-9)
        }
    }

    func testAutomaticSkipRequiresProgressBeforeRepeating() {
        var guardState = ChapterSkipGuard()
        XCTAssertEqual(guardState.request(10), 10)
        for _ in 0..<50 {
            XCTAssertEqual(guardState.observe(9.999999999999998), 10)
            XCTAssertNil(guardState.request(10))
        }
        XCTAssertEqual(guardState.observe(10.25), 10.25)
        XCTAssertNil(guardState.retryPosition)
        XCTAssertEqual(guardState.request(10), 10)
        for _ in 0..<50 {
            XCTAssertEqual(guardState.observe(4), 4)
            XCTAssertNil(guardState.request(10))
        }
        _ = guardState.observe(4.25)
        XCTAssertEqual(guardState.request(10), 10)
        XCTAssertEqual(guardState.request(20), 20)
    }
}
