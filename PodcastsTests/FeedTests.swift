import AppIntents
import AVFoundation
import FoundationModels
import MediaPlayer
import Observation
import SwiftData
import UIKit
import XCTest
@testable import Podcasts

final class FeedTests: XCTestCase {
    func testAppleEpisodeSharingMatchesGUIDOrAudioWithinTheSameShow() {
        let link = "https://podcasts.apple.com/gb/podcast/example/id123?i=456"
        let result = FeedService.CatalogEpisode(collectionId: 123, trackId: 456,
            episodeGuid: "episode-guid", episodeUrl: "https://example.com/audio.mp3", trackViewUrl: link)
        XCTAssertEqual(FeedService.matchingAppleEpisodeURL([result], catalogID: 123,
            guid: "episode-guid", audioURL: "https://example.com/changed.mp3")?.absoluteString, link)
        XCTAssertEqual(FeedService.matchingAppleEpisodeURL([result], catalogID: 123,
            guid: "different-guid", audioURL: "https://example.com/audio.mp3")?.absoluteString, link)
        XCTAssertNil(FeedService.matchingAppleEpisodeURL([result], catalogID: 789,
            guid: "episode-guid", audioURL: "https://example.com/audio.mp3"))
        XCTAssertNil(FeedService.matchingAppleEpisodeURL([result], catalogID: 123,
            guid: "different-guid", audioURL: "https://example.com/different.mp3"))
    }

    func testAppleEpisodeSharingRejectsShowOnlyAndMismatchedOrUntrustedLinks() {
        for link in ["https://podcasts.apple.com/podcast/id123",
                     "https://podcasts.apple.com/podcast/id123?i=999",
                     "https://podcasts.apple.com/podcast/id789?i=456",
                     "https://example.com/podcast/id123?i=456",
                     "http://podcasts.apple.com/podcast/id123?i=456"] {
            let result = FeedService.CatalogEpisode(collectionId: 123, trackId: 456,
                episodeGuid: "episode-guid", episodeUrl: nil, trackViewUrl: link)
            XCTAssertNil(FeedService.matchingAppleEpisodeURL([result], catalogID: 123,
                guid: "episode-guid", audioURL: "https://example.com/audio.mp3"))
        }
    }

    func testRSSParsesPodcastArtworkAudioDurationNotesAndDates() throws {
        let feed = try RSSReader.parse(Data("""
        <rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" xmlns:content="http://purl.org/rss/1.0/modules/content/">
        <channel><title>Test &amp; Show</title><itunes:author>Publisher</itunes:author>
        <description><![CDATA[<p>Stories &amp; interviews &#8212; weekly.</p>]]></description>
        <itunes:image href="/show.jpg"/><language>en-GB</language>
        <item><title>Older</title><guid>old</guid><pubDate>Fri, 04 Dec 2026 09:00:00 +0000</pubDate>
        <enclosure url="https://example.com/old.mp3" type="audio/mpeg" length="-1"/><itunes:image href="https://example.com/episode.jpg"/></item>
        <item><title>Latest</title><guid>latest</guid><pubDate>Sat, 05 Dec 2026 09:00:00 +0000</pubDate>
        <itunes:duration>1:02:03</itunes:duration><description>Short</description>
        <content:encoded><![CDATA[<p>Full notes &amp; links</p>]]></content:encoded>
        <enclosure url="/latest.mp3" type="audio/mpeg" length="143000000"/></item></channel></rss>
        """.utf8), url: URL(string: "https://example.com/rss.xml")!)
        XCTAssertEqual(feed.title, "Test & Show")
        XCTAssertEqual(feed.artworkURL, "https://example.com/show.jpg")
        XCTAssertEqual(feed.publisher, "Publisher")
        XCTAssertEqual(feed.summary, "Stories & interviews — weekly.")
        XCTAssertEqual(feed.episodes.map(\.key), ["latest", "old"])
        XCTAssertEqual(feed.episodes.first?.duration, 3723)
        XCTAssertEqual(feed.episodes.first?.fileSize, 143_000_000)
        XCTAssertNil(feed.episodes.last?.fileSize)
        XCTAssertEqual(feed.episodes.first?.enclosureURL, "https://example.com/latest.mp3")
        XCTAssertNil(feed.episodes.first?.artworkURL)
        XCTAssertEqual(feed.episodes.last?.artworkURL, "https://example.com/episode.jpg")
        XCTAssertEqual(feed.episodes.first?.notes, "<p>Full notes &amp; links</p>")
    }
    func testRSSParsesMediaThumbnailAndRejectsUnsupportedEpisodeArtwork() throws {
        let feed = try RSSReader.parse(Data("""
        <rss xmlns:media="http://search.yahoo.com/mrss/">
        <channel><title>Show</title>
        <item><title>Media artwork</title><enclosure url="https://example.com/a.mp3" type="audio/mpeg"/>
        <media:thumbnail url="../images/episode.jpg"/></item>
        <item><title>Unsupported artwork</title><enclosure url="https://example.com/b.mp3" type="audio/mpeg"/>
        <itunes:image href="ftp://example.com/episode.jpg"/></item>
        </channel></rss>
        """.utf8), url: URL(string: "https://example.com/feeds/rss.xml")!)

        XCTAssertEqual(feed.episodes.first?.artworkURL, "https://example.com/images/episode.jpg")
        XCTAssertNil(feed.episodes.last?.artworkURL)
    }

    func testEpisodeArtworkOptionsDependOnSurface() {
        XCTAssertEqual(EpisodeArtworkStyle.options(for: .nowPlaying), [.podcast, .episode])
        XCTAssertEqual(EpisodeArtworkStyle.options(for: .miniPlayer), [.podcast, .episode])
        for surface in [EpisodeArtworkSurface.queue, .inbox, .someday, .library] {
            XCTAssertEqual(EpisodeArtworkStyle.options(for: surface), [.podcast, .episode, .none])
        }
    }

    func testPodcastSummaryFallsBackToITunesAndHandlesMissingDescription() throws {
        let episode = "<item><title>Episode</title><enclosure url=\"https://example.com/a.mp3\" type=\"audio/mpeg\"/></item>"
        for (description, expected) in [
            ("<itunes:summary><![CDATA[Ideas &lt;today&gt; &quot;quoted&quot; &#x1F3A7;]]></itunes:summary>",
             "Ideas <today> \"quoted\" 🎧"),
            ("", "")
        ] {
            let xml = """
            <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title>\(description)\(episode)</channel></rss>
            """
            let feed = try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!)
            XCTAssertEqual(feed.summary, expected)
        }
    }
    func testRejectsNonPodcastAndUnsupportedAudio() {
        for xml in [
            "<html><title>Not RSS</title></html>",
            "<rss><channel><title>No Audio</title><item><title>Video</title><enclosure url=\"https://example.com/a.mp4\" type=\"video/mp4\"/></item></channel></rss>",
            "<rss><channel>"
        ] {
            XCTAssertThrowsError(try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!))
        }
    }
    func testRSSParsesHTTPFeedAndAudio() throws {
        let feed = try RSSReader.parse(Data("""
        <rss><channel><title>HTTP Show</title>
        <item><title>Episode</title><enclosure url="/episode.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """.utf8), url: URL(string: "http://example.com/rss.xml")!)
        XCTAssertEqual(feed.url, "http://example.com/rss.xml")
        XCTAssertEqual(feed.episodes.first?.enclosureURL, "http://example.com/episode.mp3")
    }
    func testRSSParsesHTTPArtworkAndFallsBackToValidChannelImage() throws {
        let episode = "<item><title>Episode</title><enclosure url=\"https://example.com/a.mp3\" type=\"audio/mpeg\"/></item>"
        for (images, expected) in [
            ("<itunes:image href=\"http://ichef.bbci.co.uk/images/ic/3000x3000/show.jpg\"/>",
             "http://ichef.bbci.co.uk/images/ic/3000x3000/show.jpg"),
            ("<itunes:image href=\"ftp://example.com/show.jpg\"/><image><url>http://example.com/show.jpg</url></image>",
             "http://example.com/show.jpg"),
            ("<itunes:image href=\"https://user:password@example.com/show.jpg\"/>", nil),
            ("<itunes:image href=\" \"/>", nil)
        ] as [(String, String?)] {
            let xml = """
            <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
            <channel><title>Show</title>\(images)\(episode)</channel></rss>
            """
            let feed = try RSSReader.parse(Data(xml.utf8), url: URL(string: "https://example.com/rss")!)
            XCTAssertEqual(feed.artworkURL, expected)
        }
    }
    func testRSSAllowsFeedsLargerThanPreviousLimit() throws {
        let padding = Data(repeating: 97, count: 8_000_001)
        let data = Data("<rss><!--".utf8) + padding + Data("""
        --><channel><title>Large Feed</title><item><title>Episode</title>
        <enclosure url="https://example.com/episode.mp3" type="audio/mpeg"/>
        </item></channel></rss>
        """.utf8)

        XCTAssertGreaterThan(data.count, 8_000_000)
        let feed = try RSSReader.parse(data, url: URL(string: "https://example.com/rss.xml")!)
        XCTAssertEqual(feed.title, "Large Feed")
    }
    func testSubscriptionLinksPreserveFeedQueriesAndTransport() throws {
        let link = try XCTUnwrap(URL(string: "podium://subscribe?url=https%3A%2F%2FExample.com%2Frss%3Fa%3D1%26token%3Dx%252By"))
        XCTAssertEqual(try FeedService.subscriptionURL(link).absoluteString, "https://example.com/rss?a=1&token=x%2By")
        let feed = try XCTUnwrap(URL(string: "feed://example.com/rss?key=123"))
        XCTAssertEqual(try FeedService.subscriptionURL(feed).absoluteString, "https://example.com/rss?key=123")
        let legacy = try XCTUnwrap(URL(string: "podcast:http://example.com/rss"))
        XCTAssertEqual(try FeedService.subscriptionURL(legacy).absoluteString, "http://example.com/rss")
    }

    func testInvalidSubscriptionLinksAreRejected() throws {
        for input in ["podium://subscribe", "podium://widget?url=https://example.com",
                      "podium://subscribe?url=file:///tmp/feed", "podium://subscribe?url=https://a&url=https://b",
                      "feed://user:password@example.com/rss", "podium://subscribe?url=https://user@example.com/rss",
                      WidgetSnapshot.openPlayerURL.absoluteString] {
            let link = try XCTUnwrap(URL(string: input))
            XCTAssertThrowsError(try FeedService.subscriptionURL(link), input)
        }
    }

    func testCanonicalURLPreservesSchemeAndQueryAndRejectsCredentials() throws {
        XCTAssertEqual(try FeedService.canonicalURL(" HTTPS://Example.COM:443/feed?token=abc#fragment ").absoluteString,
                       "https://example.com/feed?token=abc")
        XCTAssertEqual(try FeedService.canonicalURL(" HTTP://Example.COM:80/feed#fragment ").absoluteString,
                       "http://example.com/feed")
        XCTAssertThrowsError(try FeedService.canonicalURL("https://user:password@example.com/rss"))
        XCTAssertThrowsError(try FeedService.canonicalURL("ftp://example.com/rss"))
        XCTAssertTrue(FeedService.allowsRedirect(from: URL(string: "http://example.com/feed"),
                                                 to: URL(string: "https://example.com/feed")))
        XCTAssertFalse(FeedService.allowsRedirect(from: URL(string: "https://example.com/feed"),
                                                  to: URL(string: "http://example.com/feed")))
        XCTAssertNil(RSSReader.parseDuration("bad:12"))
        XCTAssertNil(RSSReader.parseDuration("-1"))
    }
}
