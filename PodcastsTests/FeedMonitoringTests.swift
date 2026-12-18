import UIKit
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

    func testPublicCaptivateExceptionIsLimitedToTheWholeShow() {
        let feed = "https://feeds.captivate.fm/b293ecf7-a4de-4662-9e5b-3a609afd75b4"
        XCTAssertTrue(FeedService.publicMonitoringCandidate(feed))
        XCTAssertTrue(FeedService.publicMonitoringCandidate(feed + "/"))
        XCTAssertFalse(FeedService.publicMonitoringCandidate(feed + "/?format=rss"))
        XCTAssertFalse(FeedService.publicMonitoringCandidate(feed + "/extra"))
        XCTAssertFalse(FeedService.publicMonitoringCandidate("https://feeds.captivate.fm/00000000-1111-2222-3333-444444444444/"))
    }

    func testPatreonLinksUseOnlyEncryptedMonitoring() {
        for feed in ["https://www.patreon.com/rss/example?auth=fixture",
                     "https://patreon.com/rss?auth=fixture&show=123",
                     "https://www.patreon.com/rss/123?show=123&auth=fixture"] {
            XCTAssertTrue(FeedService.patreonMonitoringFeed(feed))
            XCTAssertTrue(FeedService.privateMonitoringFeed(feed))
            XCTAssertFalse(FeedService.publicMonitoringCandidate(feed))
        }
        for feed in ["http://patreon.com/rss?auth=fixture", "https://patreon.com.example.org/rss?auth=fixture",
                     "https://patreon.com/rss?auth=fixture&auth=other", "https://user@patreon.com/rss?auth=fixture",
                     "https://patreon.com/rss?auth=fixture&show=1&show=2", "https://patreon.com/rss/example"] {
            XCTAssertFalse(FeedService.patreonMonitoringFeed(feed))
        }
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

    func testEpisodeAlertKeepsNotesAndDurationOutOfBanner() {
        let previousBadgeSetting = UserDefaults.standard.object(forKey: NotificationPreferences.showIconBadgeKey)
        UserDefaults.standard.set(true, forKey: NotificationPreferences.showIconBadgeKey)
        let podcast = Podcast(feedURL: "https://example.org/feed", title: "Show", publisher: "Publisher",
                              artworkURL: "https://artwork.example.org/cover.jpg")
        let episode = Episode(podcastID: podcast.id, identity: "episode", title: "Episode",
                              enclosureURL: "https://example.org/audio.mp3", published: .now, duration: 2400,
                              notes: "<p>Full show notes &amp; links.</p>")

        let content = EpisodeAlert.content(for: episode, podcast: podcast)

        XCTAssertEqual(content.title, "Show")
        XCTAssertEqual(content.subtitle, "")
        XCTAssertEqual(content.body, "Episode")
        XCTAssertEqual(content.userInfo["episodeNotes"] as? String, "Full show notes & links.")
        XCTAssertEqual(content.userInfo["episodeDuration"] as? String, "40m")
        XCTAssertEqual(content.categoryIdentifier, EpisodeAlert.categoryIdentifier)
        XCTAssertEqual(content.badge, 1)
        XCTAssertTrue(content.attachments.isEmpty)
        if let previousBadgeSetting {
            UserDefaults.standard.set(previousBadgeSetting, forKey: NotificationPreferences.showIconBadgeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: NotificationPreferences.showIconBadgeKey)
        }
    }

    func testEpisodeAlertHidesAppIconBadgeWhenDisabled() {
        let previousBadgeSetting = UserDefaults.standard.object(forKey: NotificationPreferences.showIconBadgeKey)
        UserDefaults.standard.set(false, forKey: NotificationPreferences.showIconBadgeKey)
        let podcast = Podcast(feedURL: "https://example.org/feed", title: "Show", publisher: "Publisher",
                              artworkURL: "https://artwork.example.org/cover.jpg")
        let episode = Episode(podcastID: podcast.id, identity: "episode", title: "Episode",
                              enclosureURL: "https://example.org/audio.mp3", published: .now, duration: 2400,
                              notes: "")

        XCTAssertNil(EpisodeAlert.content(for: episode, podcast: podcast).badge)

        if let previousBadgeSetting {
            UserDefaults.standard.set(previousBadgeSetting, forKey: NotificationPreferences.showIconBadgeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: NotificationPreferences.showIconBadgeKey)
        }
    }

    func testEpisodeAlertCategoryOrdersDownloadPlaybackQueueAndArchiveActions() {
        let category = EpisodeAlert.category

        XCTAssertEqual(category.identifier, EpisodeAlert.categoryIdentifier)
        for action in category.actions {
            XCTAssertNotNil(action.icon, "Missing notification icon for \(action.identifier)")
        }
        XCTAssertEqual(category.actions.map(\.identifier), [
            EpisodeAlert.downloadActionIdentifier,
            EpisodeAlert.playActionIdentifier,
            EpisodeAlert.nextActionIdentifier,
            EpisodeAlert.lastActionIdentifier,
            EpisodeAlert.archiveActionIdentifier
        ])
        XCTAssertEqual(category.actions.map(\.title), [
            String(localized: "Download"),
            String(localized: "Play Now"),
            String(localized: "Play Next"),
            String(localized: "Play Last"),
            String(localized: "Archive")
        ])
    }

    @MainActor func testAlertUsesIndependentJPEGFromCachedShowCover() async throws {
        let url = try XCTUnwrap(URL(string: "https://artwork.example.org/\(UUID()).png"))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        }
        ArtworkCache.shared.replace(try XCTUnwrap(image.pngData()), for: url)
        let first = await EpisodeAlertArtwork.prepare(url)
        let file = try XCTUnwrap(first)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(file.pathExtension, "jpg")
        XCTAssertNotNil(UIImage(contentsOfFile: file.path))
        XCTAssertNoThrow(try UNNotificationAttachment(identifier: "cover", url: file))
        let second = await EpisodeAlertArtwork.prepare(url)
        let copy = try XCTUnwrap(second)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertNotEqual(file, copy)
    }

    @MainActor func testAlertWithoutSupportedArtworkFallsBackToText() async {
        let missing = await EpisodeAlertArtwork.prepare(nil)
        let unsupported = await EpisodeAlertArtwork.prepare(URL(fileURLWithPath: "/unavailable.png"))
        XCTAssertNil(missing)
        XCTAssertNil(unsupported)
    }
}
