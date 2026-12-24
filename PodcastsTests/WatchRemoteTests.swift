import SwiftData
import XCTest
import UIKit
@testable import Podcasts

@MainActor final class WatchRemoteTests: XCTestCase {
    private func library() throws -> AppStore {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return try AppStore(context: container.mainContext, defaults: isolatedDefaults())
    }

    func testProgressUsesPhoneClockAndStopsAtEnd() throws {
        var player = WatchPlayer()
        player.position = 30
        player.duration = 60
        player.speed = 1.5
        XCTAssertEqual(player.elapsed(at: player.date.addingTimeInterval(-5)), 30)
        XCTAssertEqual(player.elapsed(at: player.date.addingTimeInterval(4)), 36)
        XCTAssertEqual(player.elapsed(at: player.date.addingTimeInterval(30)), 60)
        player.speed = 0
        XCTAssertEqual(player.elapsed(at: player.date.addingTimeInterval(30)), 30)
    }

    func testRejectsStaleDuplicateAndWrongEpisodeCommands() throws {
        let store = try library()
        let bridge = WatchBridge()
        var request = WatchRequest(action: .pause, expectedEpisode: nil)
        request.sent = .now.addingTimeInterval(-60)
        XCTAssertNotNil(bridge.process(request, store: store).message)
        request.sent = .now
        XCTAssertNil(bridge.process(request, store: store).message)
        XCTAssertNotNil(bridge.process(request, store: store).message)
        let wrongEpisode = WatchRequest(action: .play, expectedEpisode: UUID())
        XCTAssertNotNil(bridge.process(wrongEpisode, store: store).message)
    }

    func testQueueArtworkUsesPhonePreferencesAndLoadsUnwarmedCover() async throws {
        let store = try library()
        let bridge = WatchBridge()
        let podcast = Podcast(feedURL: "https://example.org/feed", title: "Show", publisher: "Publisher")
        podcast.artworkOverrideID = UUID()
        store.podcasts.append(podcast)
        let episode = Episode(podcastID: podcast.id, identity: "item", title: "Item",
                              enclosureURL: "", published: .now, duration: 120)
        episode.placement = .queued
        store.episodes.append(episode)
        let key = EpisodeArtworkSetting.key(for: .queue)
        let url = URL(string: "https://example.org/\(UUID()).png")!
        episode.episodeArtworkURL = url.absoluteString
        let custom = try XCTUnwrap(podcast.displayArtworkURL)
        XCTAssertEqual(bridge.artworkURL(episode, surface: .queue, store: store)?.absoluteString, custom)

        store.defaults.set(EpisodeArtworkStyle.episode.rawValue, forKey: key)
        XCTAssertEqual(bridge.artworkURL(episode, surface: .queue, store: store), url)
        XCTAssertEqual(bridge.artworkURL(episode, surface: .nowPlaying, store: store)?.absoluteString, custom)
        let size = CGSize(width: 100, height: 100)
        let bytes = UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        ArtworkCache.shared.replace(bytes, for: url)
        let result = await bridge.queueArtwork(episode.id, store: store)
        let cover = try XCTUnwrap(result)
        XCTAssertNotNil(UIImage(data: cover))
        XCTAssertLessThanOrEqual(cover.count, 3000)

        episode.placement = .current
        episode.episodeArtworkURL = nil
        XCTAssertEqual(bridge.artworkURL(episode, surface: .queue, store: store)?.absoluteString, custom)
        store.defaults.set(EpisodeArtworkStyle.none.rawValue, forKey: key)
        XCTAssertNil(bridge.artworkURL(episode, surface: .queue, store: store))
    }

    func testPagesFollowPhoneQueueAndRejectRemovedItems() throws {
        let store = try library()
        let bridge = WatchBridge()
        for index in 0..<10 {
            let episode = Episode(podcastID: UUID(), identity: String(index), title: "Item \(index)",
                                  enclosureURL: "", published: Date(timeIntervalSince1970: Double(index)), duration: 120)
            episode.placement = .queued
            episode.progress = 30
            store.context.insert(episode)
            store.episodes.append(episode)
        }
        let first = bridge.process(WatchRequest(action: .queue(0), expectedEpisode: nil), store: store)
        let second = bridge.process(WatchRequest(action: .queue(first.rows.count), expectedEpisode: nil), store: store)
        XCTAssertTrue(first.more)
        XCTAssertFalse(second.more)
        XCTAssertEqual((first.rows + second.rows).map(\.id), store.queue.map { $0.id.uuidString })
        XCTAssertEqual(first.rows.first?.seconds, 90)
        let removed = try XCTUnwrap(store.queue.first)
        removed.placement = .history
        let request = WatchRequest(action: .episode(removed.id), expectedEpisode: nil)
        XCTAssertNotNil(bridge.process(request, store: store).message)
        XCTAssertNil(store.current)
    }
}
