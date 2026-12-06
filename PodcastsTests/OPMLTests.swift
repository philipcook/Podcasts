import Foundation
import XCTest
@testable import Podcasts

final class OPMLTests: XCTestCase {
    func testReadsFeedURLsFromNestedOutlines() throws {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head><title>Subscriptions</title></head>
          <body>
            <outline text="News">
              <outline text="One" type="rss" xmlUrl="https://example.com/one.xml"/>
              <outline text="Two" xmlUrl="https://example.com/two.xml"/>
            </outline>
          </body>
        </opml>
        """.utf8)

        XCTAssertEqual(try OPMLService.feedURLs(from: data), [
            "https://example.com/one.xml", "https://example.com/two.xml"
        ])
    }

    func testRejectsInvalidOrEmptyOPML() {
        XCTAssertThrowsError(try OPMLService.feedURLs(from: Data("<html/>".utf8)))
        XCTAssertThrowsError(try OPMLService.feedURLs(from: Data("<opml><body/></opml>".utf8)))
        XCTAssertThrowsError(try OPMLService.feedURLs(from: Data(repeating: 0, count: OPMLService.maximumFileSize + 1)))
    }

    func testExportEscapesAttributesAndProducesImportableOPML() throws {
        let data = OPMLService.export(subscriptions: [
            (title: #"News & "Views" <Daily>"#, feedURL: "https://example.com/rss?topic=a&format=xml")
        ])
        let xml = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(xml.contains(#"text="News &amp; &quot;Views&quot; &lt;Daily&gt;""#))
        XCTAssertTrue(xml.contains("xmlUrl=\"https://example.com/rss?topic=a&amp;format=xml\""))
        XCTAssertEqual(try OPMLService.feedURLs(from: data), [
            "https://example.com/rss?topic=a&format=xml"
        ])
    }
}
