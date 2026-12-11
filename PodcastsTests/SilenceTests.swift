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
}
