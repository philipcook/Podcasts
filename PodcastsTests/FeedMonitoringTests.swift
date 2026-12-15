import UserNotifications
import XCTest
@testable import Podcasts

final class FeedMonitoringTests: XCTestCase {
    func testAcastDirectoryVerificationOnlyAcceptsBareShowIDs() {
        let id = "00000000-1111-2222-3333-444444444444"
        let access = "https://access.acast.com/rss/" + id
        XCTAssertEqual(FeedService.acastDirectoryURL(for: access)?.absoluteString,
                       "https://feeds.acast.com/public/shows/" + id)
        XCTAssertFalse(FeedService.privateMonitoringFeed(access))
        XCTAssertFalse(FeedService.publicMonitoringCandidate(access))
        for input in [access + "?token=secret", access + "/extra", "https://access.acast.com/rss/secret"] {
            XCTAssertNil(FeedService.acastDirectoryURL(for: input))
            XCTAssertTrue(FeedService.privateMonitoringFeed(input))
        }
        XCTAssertTrue(FeedService.privateMonitoringFeed(access, title: "Example via Patreon"))
    }

    func testDirectMonitoringCandidates() {
        XCTAssertTrue(FeedService.publicMonitoringCandidate("https://podcasts.example.org/show/rss.xml"))
        XCTAssertTrue(FeedService.publicMonitoringCandidate("https://feeds.acast.com/public/shows/00000000-1111-2222-3333-444444444444"))
        XCTAssertTrue(FeedService.publicMonitoringCandidate("https://example.org/a-long-but-public-podcast-title-with-hyphens/rss"))
        XCTAssertTrue(FeedService.publicMonitoringCandidate("https://example.org/show?format=rss"))
        XCTAssertTrue(FeedService.privateMonitoringFeed("https://example.org/show", title: "Example via Patreon"))
        for feed in ["https://www.patreon.com/rss/example", "https://feeds.acast.com/private/shows/123",
                     "https://example.org/00000000-1111-2222-3333-444444444444","https://user:pass@example.org/rss", "https://127.0.0.1/rss", "http://router.local/rss",
                     "https://example.org/private/feed", "https://example.org/rss?key=value",
                     "https://example.org/%70rivate", "file:///tmp/feed"] {
            XCTAssertFalse(FeedService.publicMonitoringCandidate(feed))
        }
    }

    func testEpisodeAlertUsesPlainTextEvenWithPodcastArtwork() {
        let podcast = Podcast(feedURL: "https://example.org/feed", title: "Show", publisher: "Publisher",
                              artworkURL: "https://artwork.example.org/cover.jpg")
        let episode = Episode(podcastID: podcast.id, identity: "episode", title: "Episode",
                              enclosureURL: "https://example.org/audio.mp3", published: .now,
                              notes: "<p>Full show notes &amp; links.</p>")

        let content = EpisodeAlert.content(for: episode, podcast: podcast)

        XCTAssertEqual(content.title, "Show")
        XCTAssertEqual(content.subtitle, "Episode")
        XCTAssertEqual(content.body, "Full show notes & links.")
        XCTAssertEqual(content.categoryIdentifier, EpisodeAlert.categoryIdentifier)
        XCTAssertTrue(content.attachments.isEmpty)
    }

    func testEpisodeAlertCategoryOffersDownloadAndArchiveActions() {
        let category = EpisodeAlert.category

        XCTAssertEqual(category.identifier, EpisodeAlert.categoryIdentifier)
        XCTAssertEqual(category.actions.map(\.identifier), [
            EpisodeAlert.downloadActionIdentifier,
            EpisodeAlert.archiveActionIdentifier
        ])
        XCTAssertEqual(category.actions.map(\.title), [
            String(localized: "Download"),
            String(localized: "Archive")
        ])
    }
}
