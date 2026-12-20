import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

extension XCTestCase {
    /// A per-test defaults suite, so tests never read or change the simulator's app settings.
    func isolatedDefaults() -> UserDefaults {
        let domain = "PodcastsTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: domain) }
        return UserDefaults(suiteName: domain)!
    }
}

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

    func testPassageLookupHandlesGapsBoundariesAndOverlaps() async {
        let segments = [
            TranscriptSegment(id: 20, start: 2, end: 10, text: "Long"),
            TranscriptSegment(id: 7, start: 4, end: 6, text: "Short"),
            TranscriptSegment(id: 70, start: 12, end: 13, text: "Last")
        ]
        let presentation = await TranscriptView.prepare(segments)
        XCTAssertNil(presentation.passage(at: 1.99))
        XCTAssertEqual(presentation.passage(at: 2), 0)
        XCTAssertEqual(presentation.passage(at: 4), 1)
        XCTAssertEqual(presentation.passage(at: 6), 0)
        XCTAssertNil(presentation.passage(at: 10))
        XCTAssertEqual(presentation.passage(at: 12), 2)
        XCTAssertNil(presentation.passage(at: 13))
        XCTAssertNil(presentation.passage(at: .nan))
    }

    func testPassageLookupUsesLatestStartEvenWhenInputIsUnordered() async {
        let segments = [
            TranscriptSegment(id: 7, start: 5, end: 6, text: "Later"),
            TranscriptSegment(id: 200, start: 1, end: 10, text: "Earlier"),
            TranscriptSegment(id: 4, start: 6, end: 7, text: "Adjacent")
        ]
        let presentation = await TranscriptView.prepare(segments)
        XCTAssertEqual(presentation.passage(at: 5), 0)
        XCTAssertEqual(presentation.passage(at: 6), 2)
        XCTAssertEqual(presentation.passage(at: 7), 1)
    }

    func testTranscriptSearchFindsUnicodeMatchesWithoutChangingText() async {
        let segments = [
            TranscriptSegment(id: 10, start: 0, end: 1, text: "Café and CAFE"),
            TranscriptSegment(id: 99, start: 1, end: 2, text: "A café.")
        ]
        let results = await TranscriptSearch.find("cafe", in: segments)
        XCTAssertEqual(results.matches.map(\.passage), [0, 0, 1])
        XCTAssertEqual(results.byPassage[0], [0, 1])
        XCTAssertEqual(results.matches.map { String(segments[$0.passage].text[$0.range]) }, ["Café", "CAFE", "café"])
        let empty = await TranscriptSearch.find("", in: segments)
        let missing = await TranscriptSearch.find("absent", in: segments)
        XCTAssertTrue(empty.matches.isEmpty)
        XCTAssertTrue(missing.matches.isEmpty)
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
