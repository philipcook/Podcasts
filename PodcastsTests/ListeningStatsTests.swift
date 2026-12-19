import XCTest
@testable import Podcasts

final class ListeningStatsTests: XCTestCase {
    @MainActor func testManualAndChapterJumpsDoNotCountAsSilenceSavings() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        let timeline = SilenceTimeline(pauses: [2..<4, 6..<8], level: .medium)
        let id = UUID()
        func listen(from start: Double, to end: Double) {
            stats.begin(at: timeline.playback(start), rate: 1, id: id, title: "Show")
            stats.advance(to: timeline.playback(end), timeline: timeline)
            stats.end()
        }
        listen(from: 0, to: 1)
        listen(from: 5, to: 5.5)
        listen(from: 9, to: 9.5)
        let afterJumps = try await stats.summary(.all)
        XCTAssertEqual(afterJumps.skipped, 0)
        listen(from: 1, to: 4.5)
        let afterPlayback = try await stats.summary(.all)
        XCTAssertEqual(afterPlayback.skipped, 1.6, accuracy: 0.0001)
    }

    @MainActor func testAutoArchivedCountPersistsAcrossActiveAndPastDays() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        let timeline = SilenceTimeline(pauses: [], level: .medium, speed: 1)
        stats.begin(at: 0, rate: 1, id: UUID(), title: "Show")
        stats.advance(to: 1, timeline: timeline)
        stats.recordAutoArchived(2)
        stats.recordAutoArchived(1, now: .now.addingTimeInterval(-3 * 86400))
        let live = try await stats.summary(.all)
        XCTAssertEqual(live.autoArchived, 3)
        stats.end()
        let saved = ListeningStats(defaults: defaults)
        let all = try await saved.summary(.all)
        let today = try await saved.summary(.today)
        XCTAssertEqual(all.autoArchived, 3)
        XCTAssertEqual(today.autoArchived, 2)
    }

    @MainActor func testPlaybackExcludesSeeksAndBufferingAndPersistsSavings() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        let timeline = SilenceTimeline(pauses: [2..<4, 6..<8], level: .medium, speed: 2)
        let id = UUID()
        stats.begin(at: 0, rate: 2, id: id, title: "Show")
        stats.advance(to: 3, timeline: timeline)
        stats.advance(to: 3, timeline: timeline)
        let live = try await stats.summary(.all)
        XCTAssertEqual(live.total, 1.5)
        stats.end()
        stats.advance(to: 9, timeline: timeline)
        stats.begin(at: 10, rate: 1, id: id, title: "Show")
        stats.advance(to: 12, timeline: timeline)
        stats.end()
        let saved = try await ListeningStats(defaults: defaults).summary(.all)
        XCTAssertEqual(saved.total, 3.5)
        XCTAssertEqual(saved.skipped, 0.8, accuracy: 0.0001)
        XCTAssertEqual(saved.podcasts.map(\.id), [id])
    }

    @MainActor func testCalendarPeriodsAndDescendingOrder() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        calendar.firstWeekday = 2
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 12)))
        let first = UUID(), second = UUID()
        for days in [400, 60, 6, 1, 0] {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: now))
            stats.begin(at: 0, rate: 1, id: days == 0 ? first : second, title: days == 0 ? "A" : "B")
            stats.advance(to: 10, timeline: SilenceTimeline(), now: date, calendar: calendar)
            stats.end()
        }
        for (index, period) in ListeningPeriod.allCases.enumerated() {
            let summary = try await stats.summary(period, now: now, calendar: calendar)
            XCTAssertEqual(summary.total, Double(index + 1) * 10)
        }
        let allTime = try await stats.summary(.all, now: now, calendar: calendar)
        XCTAssertEqual(allTime.podcasts.map(\.id), [second, first])
    }

    @MainActor func testHistoryCacheIncludesLiveChangesAndSurvivesDayRollover() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: now))
        stats.begin(at: 0, rate: 1, id: UUID(), title: "Show")
        stats.advance(to: 5, timeline: SilenceTimeline(), now: yesterday)
        let before = try await stats.summary(.all, now: now)
        XCTAssertEqual(before.total, 5)
        stats.advance(to: 8, timeline: SilenceTimeline(), now: now)
        let after = try await stats.summary(.all, now: now)
        XCTAssertEqual(after.total, 8)
        stats.advance(to: 12, timeline: SilenceTimeline(), now: now.addingTimeInterval(4))
        let live = try await stats.summary(.all, now: now.addingTimeInterval(4))
        XCTAssertEqual(live.total, 12)
    }

    @MainActor func testMidnightSplitsTimeAndAttributesCutToCorrectDay() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stats = ListeningStats(defaults: defaults)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 1, second: 2)))
        stats.begin(at: 0, rate: 1, id: UUID(), title: "Show")
        stats.advance(to: 4, timeline: SilenceTimeline(pauses: [3..<5], level: .medium), now: now, calendar: calendar)
        stats.end()
        let today = try await stats.summary(.today, now: now, calendar: calendar)
        XCTAssertEqual(today.total, 2)
        XCTAssertEqual(today.skipped, 1.6, accuracy: 0.0001)
        let month = try await stats.summary(.month, now: now, calendar: calendar)
        XCTAssertEqual(month.total, 2)
        let allTime = try await stats.summary(.all, now: now, calendar: calendar)
        XCTAssertEqual(allTime.total, 4)
    }
}
