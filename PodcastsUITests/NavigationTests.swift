import XCTest

final class NavigationTests: XCTestCase {
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launch()
        return app
    }
    func testTabsEpisodeDetailsLibraryAndMiniPlayer() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Now Playing"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Up Next"].exists)
        for name in ["Queue", "Inbox", "Library", "Search", "Settings"] {
            XCTAssertTrue(app.tabBars.buttons[name].exists)
        }
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["30m"].exists)
        XCTAssertTrue(app.staticTexts["4 MB"].exists)
        app.staticTexts["Episode 3"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Show Notes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Example Podcast"].firstMatch.exists)
        app.tabBars.buttons["Library"].tap()
        let podcastCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(podcastCard.waitForExistence(timeout: 5))
        podcastCard.tap()
        XCTAssertTrue(app.buttons["Podcast Settings"].waitForExistence(timeout: 5))
        app.buttons["Podcast Settings"].tap()
        XCTAssertTrue(app.switches["Auto Download"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Skip Ads"].exists)
        XCTAssertTrue(app.staticTexts["Episode Limit"].exists)
        app.buttons["Done"].tap()
        app.tabBars.buttons["Queue"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Episode 1")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Chapters"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Skip Ads"].exists)
        XCTAssertTrue(app.buttons["Previous chapter"].exists)
    }
    func testQueueContextMenuAndMoveToInbox() {
        let app = launch()
        let episode = app.staticTexts["Episode 2"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1.2)
        for action in ["Play", "Play Next", "Play Last", "Archive", "Move to Inbox", "Mark as Played", "Generate Chapters"] {
            XCTAssertTrue(app.buttons[action].firstMatch.exists, "Missing \(action)")
        }
        app.buttons["Move to Inbox"].tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Episode 2"].waitForExistence(timeout: 5))
        app.staticTexts["Episode 3"].firstMatch.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Download"].firstMatch.exists)
    }
}
