import SwiftData
import XCTest
@testable import Podcasts

@MainActor final class PushRefreshTests: XCTestCase {
    func testWorkerIdentifiersMatchCatalogPublicAndPersonalFeeds() {
        XCTAssertEqual(FeedMonitor.workerID("123", device: "device"), 123)
        XCTAssertEqual(FeedMonitor.workerID("https://example.org/rss", device: "device"), -967037880711841)
        let personal = "https://www.patreon.com/rss/example?auth=fixture&show=123"
        XCTAssertEqual(FeedMonitor.workerID(personal, device: "device"), -4609899641406412)
    }

    func testPushTargetsOnlyChangedShowsAndPreservesHourlyAllowance() async throws {
        let container = try ModelContainer(for: Schema(versionedSchema: LibrarySchema.self),
                                           migrationPlan: LibraryMigration.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let defaults = isolatedDefaults()
        let store = try AppStore(context: container.mainContext, defaults: defaults)
        let feed = PodcastFeed(url: "https://example.org/a", title: "A", publisher: "Publisher",
                               language: "en", episodes: [])
        var other = feed
        other.url = "https://example.org/b"
        other.title = "B"
        try store.subscribe(feed)
        try store.subscribe(other)
        let podcast = try XCTUnwrap(store.podcasts.first { $0.feedURL == feed.url })
        let start = Date()
        defaults.set(start, forKey: AppStore.refreshAttemptKey)
        defaults.set("cursor", forKey: "library.nextRefreshPodcast")
        let changes = [podcast.id: 123]
        await store.refreshChangedFeeds(changes) { url in
            XCTAssertEqual(url, feed.url)
            throw URLError(.timedOut)
        }
        let update = PodcastFeed(url: feed.url, title: "Updated", publisher: "Publisher",
                                 language: "en", episodes: [])
        await store.refreshChangedFeeds(changes) { url in
            XCTAssertEqual(url, feed.url)
            return update
        }
        XCTAssertEqual(podcast.title, "Updated")
        await store.refreshChangedFeeds(changes) { _ in
            XCTFail("A successfully imported change should not be fetched twice")
            return feed
        }
        XCTAssertEqual(store.nextRefreshDate, start.addingTimeInterval(3600))
        XCTAssertEqual(defaults.string(forKey: "library.nextRefreshPodcast"), "cursor")
        XCTAssertFalse(store.refreshing)
    }
}
