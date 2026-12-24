import XCTest

@MainActor final class NavigationTests: XCTestCase {
    private func launch(language: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        if let language { app.launchArguments += ["-AppleLanguages", "(\(language))"] }
        app.launch()
        return app
    }
    func testDownloadedEpisodePlaysOffline() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_OFFLINE"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 10))
        app.buttons["Play"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Pause"].firstMatch.tap()
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testTabsEpisodeDetailsLibraryAndMiniPlayer() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Now Playing"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Up Next"].exists)
        for name in ["Queue", "Inbox", "Someday", "Library", "History"] {
            XCTAssertTrue(app.tabBars.buttons[name].exists)
        }
        app.tabBars.buttons["Inbox"].tap()
        app.staticTexts["Episode 3"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Show Notes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Example Podcast"].firstMatch.exists)
        app.tabBars.buttons["Library"].tap()
        let podcastCard = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(podcastCard.waitForExistence(timeout: 5))
        podcastCard.tap()
        XCTAssertTrue(app.buttons["Podcast Settings"].waitForExistence(timeout: 5))
        app.buttons["Podcast Settings"].tap()
        XCTAssertTrue(app.switches["Auto-Download"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Swipe Actions"].exists)
        XCTAssertFalse(app.switches["Skip Ads"].exists)
        let limit = app.buttons["Episode Limit"]
        for _ in 0..<3 where !limit.isHittable { app.swipeUp() }
        XCTAssertTrue(limit.isHittable)
        app.buttons["Done"].tap()
        app.tabBars.buttons["Queue"].tap()
        app.cells.containing(.staticText, identifier: "Episode 1").firstMatch.staticTexts["Episode 1"].tap()
        XCTAssertTrue(app.buttons["Chapters"].waitForExistence(timeout: 5))
        let player = app.buttons["Now Playing"]
        XCTAssertTrue(player.isSelected)
        let episodeActions = app.buttons["Episode actions"]
        XCTAssertTrue(episodeActions.isHittable)
        XCTAssertFalse(app.buttons["Close"].exists)
        app.buttons["Chapters"].tap()
        XCTAssertTrue(app.buttons["Chapters"].isSelected)
        XCTAssertFalse(episodeActions.isHittable)
        for title in ["Show Notes", "Transcript"] {
            app.swipeLeft()
            XCTAssertTrue(app.buttons[title].wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertFalse(episodeActions.isHittable)
        }
        XCTAssertTrue(app.buttons["Copy Transcript"].exists)
        for title in ["Show Notes", "Chapters", "Now Playing"] {
            app.swipeRight()
            XCTAssertTrue(app.buttons[title].wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertEqual(episodeActions.isHittable, title == "Now Playing")
        }
        let rewind = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rewind '")).firstMatch
        let forward = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Forward '")).firstMatch
        XCTAssertTrue(rewind.waitForExistence(timeout: 5))
        XCTAssertTrue(forward.exists)
        XCTAssertFalse(app.buttons["Previous chapter"].exists)
        XCTAssertFalse(app.buttons["Next chapter"].exists)
        app.swipeDown()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
        XCTAssertTrue(player.waitForNonExistence(timeout: 5))
        XCTAssertTrue(rewind.isHittable)
        XCTAssertTrue(forward.isHittable)
    }

    func testShowNotesScrollWithEpisodePage() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_LONG_SHOW_NOTES"] = "1"
        app.launch()
        app.tabBars.buttons["Inbox"].tap()
        app.staticTexts["Episode 3"].firstMatch.tap()

        let heading = app.staticTexts["Show Notes"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        if !heading.isHittable { app.swipeUp() }
        XCTAssertTrue(heading.isHittable)
        if heading.frame.midY > app.frame.height * 0.5 { app.swipeUp() }
        let originalY = heading.frame.midY
        let webView = app.webViews.firstMatch
        XCTAssertTrue(webView.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        XCTAssertLessThan(heading.frame.midY, originalY)

        let end = app.staticTexts["End of show notes."]
        for _ in 0..<20 where !end.isHittable { app.swipeUp() }
        XCTAssertTrue(end.isHittable)
    }

    func testTranscriptSearchAndResumeFollowing() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_TRANSCRIPT"] = "1"
        app.launch()
        app.tabBars.buttons["Queue"].tap()
        app.cells.containing(.staticText, identifier: "Episode 1").firstMatch.staticTexts["Episode 1"].tap()
        XCTAssertTrue(app.buttons["Chapters"].waitForExistence(timeout: 5))
        app.buttons["Chapters"].tap()
        app.swipeLeft()
        app.swipeLeft()
        XCTAssertTrue(app.buttons["Copy Transcript"].waitForExistence(timeout: 5))
        let search = app.searchFields["Search Transcript"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        let done = app.buttons["transcript-search-done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        search.tap()
        search.typeText("needle")
        let next = app.buttons["Next Match"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        XCTAssertTrue(next.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "needle")
        next.tap()
        XCTAssertTrue(app.staticTexts["Match 1 of 4"].waitForExistence(timeout: 5))
        let resume = app.buttons["Resume Following"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertEqual(search.value as? String, "needle")
        XCTAssertFalse(resume.exists)
    }

    func testTranscriptManualScrollAndPassageSeek() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_TRANSCRIPT"] = "1"
        app.launch()
        app.tabBars.buttons["Queue"].tap()
        app.cells.containing(.staticText, identifier: "Episode 1").firstMatch.staticTexts["Episode 1"].tap()
        XCTAssertTrue(app.buttons["Chapters"].waitForExistence(timeout: 5))
        app.buttons["Chapters"].tap()
        app.swipeLeft()
        app.swipeLeft()
        XCTAssertTrue(app.buttons["transcript-passage-5"].waitForExistence(timeout: 5))
        let reader = app.scrollViews["transcript-reader"]
        XCTAssertTrue(reader.exists)
        XCTAssertFalse(reader.staticTexts["0:00"].exists)
        expectation(for: NSPredicate { _, _ in
            abs(app.buttons["transcript-passage-5"].frame.midY - reader.frame.midY) < 3
        }, evaluatedWith: reader)
        waitForExpectations(timeout: 5)
        app.swipeUp()
        let resume = app.buttons["Resume Following"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        let passage = app.buttons["transcript-passage-6"]
        XCTAssertTrue(passage.waitForExistence(timeout: 5))
        passage.tap()
        expectation(for: NSPredicate(format: "value == %@", "Current passage"), evaluatedWith: passage)
        expectation(for: NSPredicate { _, _ in
            abs(passage.frame.midY - reader.frame.midY) < 3
        }, evaluatedWith: passage)
        waitForExpectations(timeout: 5)
    }

    func testListSortControls() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_SWIPE_SETTINGS"] = "1"
        app.launch()

        func chooseOrder(_ name: String, in list: String, expected: String) {
            let options = app.navigationBars.buttons["Episode options"]
            XCTAssertTrue(options.waitForExistence(timeout: 5))
            options.tap()
            let order = app.buttons["sort-\(list)"]
            XCTAssertTrue(order.waitForExistence(timeout: 5))
            XCTAssertEqual(order.value as? String, expected)
            order.tap()
            app.buttons[name].tap()
        }

        chooseOrder("Oldest First", in: "queue", expected: "Newest First")
        chooseOrder("Manual", in: "queue", expected: "Oldest First")
        app.tabBars.buttons["Inbox"].tap()
        chooseOrder("Oldest First", in: "inbox", expected: "Newest First")
        app.tabBars.buttons["Someday"].tap()
        chooseOrder("Oldest First", in: "someday", expected: "Newest First")
        app.navigationBars.buttons["Episode options"].tap()
        app.buttons["Group"].tap()
        app.buttons["Podcast"].tap()
        chooseOrder("Newest First", in: "someday", expected: "Oldest First")
        app.tabBars.buttons["Inbox"].tap()
        chooseOrder("Newest First", in: "inbox", expected: "Oldest First")
        app.tabBars.buttons["Queue"].tap()
        chooseOrder("Newest First", in: "queue", expected: "Manual")
    }

    private func openSettings(in app: XCUIApplication) {
        app.tabBars.buttons["Library"].tap()
        app.navigationBars.buttons["Settings"].tap()
    }

    private func openEpisodeFilter(in app: XCUIApplication) {
        app.navigationBars.buttons["Episode options"].tap()
        app.buttons["Filter"].tap()
    }

    func testAutomaticAnalysisLabelUsesPreferredEnglishSpelling() {
        for (language, label) in [("en-GB", "Automatically Analyse Downloads"), ("en-US", "Automatically Analyze Downloads")] {
            let app = launch(language: language)
            openSettings(in: app)
            let chapters = app.buttons["Chapters"]
            XCTAssertTrue(chapters.waitForExistence(timeout: 5))
            chapters.tap()
            let toggle = app.switches[label]
            if !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.waitForExistence(timeout: 5), "Expected \(language) to use \(label)")
            app.terminate()
        }
    }

    func testConfiguredQueueShortSwipeRevealsAndPerformsAction() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_SWIPE_SETTINGS"] = "1"
        app.launch()
        openSettings(in: app)
        let settings = app.buttons["Swipe Actions"]
        if !settings.isHittable { app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        for section in ["queue", "inbox", "someday", "library"] {
            for gesture in ["longRight", "shortRight", "longLeft", "shortLeft"] {
                let option = app.buttons["swipe-\(section)-\(gesture)"]
                for _ in 0..<4 where !option.isHittable { app.swipeUp() }
                XCTAssertTrue(option.isHittable, "Missing \(section) \(gesture)")
            }
        }
        for _ in 0..<4 { app.swipeDown() }
        let picker = app.buttons["swipe-queue-shortRight"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Archive"].firstMatch.tap()

        app.tabBars.buttons["Queue"].tap()
        let row = app.cells.containing(.staticText, identifier: "Episode 2").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)))
        let archive = app.buttons["Archive"].firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 5))
        archive.tap()
        XCTAssertFalse(row.waitForExistence(timeout: 2))
    }

    func testEpisodeRowsShowPodcastTitleAndPlaybackMetadata() {
        let app = launch()

        func assertRow(_ number: Int, duration: String) {
            let title = "Episode \(number)"
            let row = app.cells.containing(.staticText, identifier: title).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            let date = Date(timeIntervalSince1970: Double(number - 1) * 86400)
                .formatted(date: .abbreviated, time: .omitted)
            let podcast = row.staticTexts["Example Podcast"]
            let episode = row.staticTexts[title]
            let metadata = row.staticTexts["\(date) • \(duration)"]
            XCTAssertTrue(podcast.exists)
            XCTAssertTrue(metadata.exists)
            XCTAssertLessThan(podcast.frame.midY, episode.frame.midY)
            XCTAssertLessThan(episode.frame.midY, metadata.frame.midY)
        }

        assertRow(1, duration: "18m remaining • 4 MB")
        assertRow(2, duration: "30m • 4 MB")
        app.tabBars.buttons["Inbox"].tap()
        assertRow(3, duration: "30m • 4 MB")
    }

    func testInboxRowsHaveEqualHeightAndCenteredContent() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING"]
        app.launchEnvironment["UI_TEST_ROW_HEIGHTS"] = "1"
        app.launch()
        app.tabBars.buttons["Inbox"].tap()

        let shortRow = app.cells.containing(.staticText, identifier: "Episode 3").firstMatch
        let longTitle = "A very long episode title that wraps across two lines to check the height and alignment of episode rows"
        let longRow = app.cells.containing(.staticText, identifier: longTitle).firstMatch
        XCTAssertTrue(shortRow.waitForExistence(timeout: 5))
        XCTAssertTrue(longRow.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(longRow.staticTexts[longTitle].frame.height, shortRow.staticTexts["Episode 3"].frame.height)
        XCTAssertEqual(shortRow.frame.height, longRow.frame.height, accuracy: 1)

        for row in [shortRow, longRow] {
            let podcast = row.staticTexts["Example Podcast"]
            let metadata = row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "30m")).firstMatch
            XCTAssertTrue(podcast.exists)
            XCTAssertTrue(metadata.exists)
            XCTAssertEqual((podcast.frame.minY + metadata.frame.maxY) / 2, row.frame.midY, accuracy: 2)
        }
    }

    func testPodcastEpisodeRowsOmitRedundantPodcastName() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let search = app.textFields["podcast-episode-search"]
        if !search.isHittable { app.swipeUp() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Episode 3")
        let row = app.cells.containing(.staticText, identifier: "Episode 3").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let podcast = row.staticTexts["Example Podcast"]
        let title = row.staticTexts["Episode 3"]
        let date = Date(timeIntervalSince1970: 2 * 86400).formatted(date: .abbreviated, time: .omitted)
        let metadata = row.staticTexts["\(date) • 30m • 4 MB"]
        XCTAssertFalse(podcast.exists)
        XCTAssertTrue(metadata.exists)
        XCTAssertLessThan(title.frame.midY, metadata.frame.midY)
    }

    func testQueueContextMenuAndMoveToInbox() {
        let app = launch()
        let episode = app.staticTexts["Episode 2"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1.2)
        for action in ["Podcast", "Play", "Play Next", "Play Last", "Archive", "Move to Inbox", "Move to Someday", "Mark Played"] {
            XCTAssertTrue(app.buttons[action].firstMatch.exists, "Missing \(action)")
        }

        XCTAssertFalse(app.buttons["Generate Chapters"].exists)
        app.buttons["Move to Inbox"].tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Episode 2"].waitForExistence(timeout: 5))
        app.staticTexts["Episode 3"].firstMatch.press(forDuration: 1.2)
        XCTAssertFalse(app.buttons["Generate Chapters"].exists)
        XCTAssertTrue(app.buttons["Download"].firstMatch.exists)
    }

    func testEpisodeDetailActionsAndPodcastNavigation() {
        let app = launch()
        app.tabBars.buttons["Inbox"].tap()
        let episode = app.staticTexts["Episode 3"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.tap()
        XCTAssertTrue(app.buttons["Download"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Archive"].exists)
        app.buttons["Episode actions"].tap()
        XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Generate Chapters"].exists)
        app.buttons["Podcast"].tap()
        XCTAssertTrue(app.navigationBars.buttons["Episode options"].waitForExistence(timeout: 5))
    }

    func testArchiveFromInboxKeepsEpisodeInLibrary() {
        let app = launch()
        app.tabBars.buttons["Inbox"].tap()
        let episode = app.staticTexts["Episode 3"].firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 10))
        episode.press(forDuration: 1.2)
        app.buttons["Archive"].firstMatch.tap()
        XCTAssertFalse(episode.waitForExistence(timeout: 2))
        app.tabBars.buttons["Queue"].tap()
        XCTAssertFalse(app.staticTexts["Episode 3"].exists)
        app.tabBars.buttons["Someday"].tap()
        XCTAssertFalse(app.staticTexts["Episode 3"].exists)
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("2 unplayed episodes"))
        card.tap()
        openEpisodeFilter(in: app)
        app.buttons["Archive"].tap()
        let archived = app.staticTexts["Episode 3"].firstMatch
        if !archived.isHittable { app.swipeUp() }
        XCTAssertTrue(archived.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Episode 4"].exists)
        XCTAssertFalse(app.staticTexts["Episode 2"].exists)
        archived.press(forDuration: 1.2)
        app.buttons["Move to Inbox"].firstMatch.tap()
        XCTAssertFalse(archived.exists)
        app.navigationBars.buttons["Library"].tap()
        XCTAssertTrue(card.label.contains("3 unplayed episodes"))
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Episode 3"].waitForExistence(timeout: 5))
    }

    func testQueueAndSomedayEpisodeDetailsUseNavigation() {
        let app = launch()
        let queued = app.cells.containing(.staticText, identifier: "Episode 2").firstMatch.staticTexts["Episode 2"]
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        queued.tap()
        let detail = app.navigationBars["Episode"]
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Queue"].exists)
        XCTAssertFalse(detail.buttons["Done"].exists)
        detail.buttons["Queue"].tap()
        XCTAssertTrue(app.navigationBars["Queue"].waitForExistence(timeout: 5))

        queued.press(forDuration: 1.2)
        app.buttons["Move to Someday"].firstMatch.tap()
        app.tabBars.buttons["Someday"].tap()
        let saved = app.cells.containing(.staticText, identifier: "Episode 2").firstMatch.staticTexts["Episode 2"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        XCTAssertTrue(detail.waitForExistence(timeout: 5))
        XCTAssertTrue(app.tabBars.buttons["Someday"].exists)
        XCTAssertFalse(detail.buttons["Done"].exists)
        detail.buttons["Someday"].tap()
        XCTAssertTrue(app.navigationBars["Someday"].waitForExistence(timeout: 5))
    }

    func testTouchAndDragReordersUpNext() {
        let app = launch()
        app.tabBars.buttons["Inbox"].tap()
        let inboxEpisode = app.staticTexts["Episode 3"].firstMatch
        XCTAssertTrue(inboxEpisode.waitForExistence(timeout: 5))
        inboxEpisode.press(forDuration: 1.2)
        app.buttons["Play Last"].firstMatch.tap()

        app.tabBars.buttons["Queue"].tap()
        let first = app.cells.containing(.staticText, identifier: "Episode 2").firstMatch
        let last = app.cells.containing(.staticText, identifier: "Episode 3").firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.midY, last.frame.midY)

        last.staticTexts["Episode 3"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(
            forDuration: 0.3,
            thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        )

        let reordered = NSPredicate { _, _ in
            guard first.exists, last.exists else { return false }
            return last.frame.midY < first.frame.midY
        }
        expectation(for: reordered, evaluatedWith: app)
        waitForExpectations(timeout: 5)
    }

    func testLibraryToolbarOpensExistingSearch() {
        let app = launch()
        XCTAssertFalse(app.tabBars.buttons["Search"].exists)
        app.tabBars.buttons["Library"].tap()
        app.navigationBars["Library"].buttons["Add Podcast"].tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Search podcasts"].exists)
        app.navigationBars["Search"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
    }

    func testMoveToSomedayFromQueueAndInboxAndReturnToQueue() {
        let app = launch()
        for (tab, title) in [("Queue", "Episode 2"), ("Inbox", "Episode 3")] {
            app.tabBars.buttons[tab].tap()
            let episode = app.cells.containing(.staticText, identifier: title).firstMatch.staticTexts[title]
            XCTAssertTrue(episode.waitForExistence(timeout: 5))
            episode.press(forDuration: 1.2)
            app.buttons["Move to Someday"].firstMatch.tap()
            XCTAssertFalse(app.staticTexts[title].exists)
            app.tabBars.buttons["Inbox"].tap()
            XCTAssertFalse(app.staticTexts[title].exists)
            app.tabBars.buttons["Someday"].tap()
            let saved = app.staticTexts[title].firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 5))
            saved.press(forDuration: 1.2)
            for action in ["Podcast", "Play", "Play Next", "Play Last", "Archive",
                           "Move to Inbox", "Mark Played"] {
                XCTAssertTrue(app.buttons[action].firstMatch.exists, "Missing \(action)")
            }
            XCTAssertFalse(app.buttons["Generate Chapters"].exists)
            XCTAssertFalse(app.buttons["Download"].exists)
            app.buttons["Play Last"].firstMatch.tap()
            XCTAssertFalse(app.staticTexts[title].exists)
            app.tabBars.buttons["Queue"].tap()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 5))
        }
    }

    func testMoveToSomedayFromLibraryEpisodeMenu() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        openEpisodeFilter(in: app)
        app.buttons["Played"].tap()
        let episode = app.cells.containing(.staticText, identifier: "Episode 4").firstMatch
        if !episode.isHittable { app.swipeUp() }
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.press(forDuration: 1.2)
        app.buttons["Move to Someday"].firstMatch.tap()
        app.tabBars.buttons["Someday"].tap()
        XCTAssertTrue(app.staticTexts["Episode 4"].waitForExistence(timeout: 5))
    }

    private func dismissConfirmation(in app: XCUIApplication) {
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.exists {
            cancel.tap()
        } else {
            // Compact popovers dismiss with a tap outside the presented actions.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.85)).tap()
        }
    }

    func testLibraryContextMenuMarksAllPlayedAndConfirmsUnsubscribe() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Unsubscribe"].firstMatch.exists)
        app.buttons["Mark All as Played"].tap()
        XCTAssertFalse(card.label.contains("unplayed episodes"))

        card.press(forDuration: 1.2)
        app.buttons["Unsubscribe"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["This removes the podcast and its episodes from your library, including downloaded audio."].waitForExistence(timeout: 5))
        dismissConfirmation(in: app)
        XCTAssertTrue(app.buttons["Unsubscribe"].firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.isHittable)
    }

    func testPodcastShareMenuContainsOnlySharingActions() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.navigationBars.buttons["Podcast Settings"].waitForExistence(timeout: 5))
        app.navigationBars.buttons["Episode options"].tap()
        XCTAssertTrue(app.buttons["Filter"].exists)
        XCTAssertTrue(app.buttons["Select"].exists)
        XCTAssertFalse(app.buttons["Mark All as Played"].exists)
        XCTAssertFalse(app.buttons["Archive All"].exists)
        app.buttons["Share"].tap()
        XCTAssertTrue(app.buttons["Share Podcast"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy URL"].exists)
        XCTAssertFalse(app.buttons["Mark All as Played"].exists)
        XCTAssertFalse(app.buttons["Archive All"].exists)
    }

    func testPodcastSelectAllRespectsFilter() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        openEpisodeFilter(in: app)
        app.buttons["Played"].tap()
        app.navigationBars.buttons["Episode options"].tap()
        app.buttons["Select"].tap()
        app.buttons["Select All"].tap()
        let actions = app.navigationBars.buttons["Actions (1)"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        XCTAssertTrue(app.buttons["Mark Unplayed (1)"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Mark Played (1)"].exists)
    }

    func testPlayedEpisodeContextMenuMarksUnplayed() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        openEpisodeFilter(in: app)
        app.buttons["Played"].tap()
        let episode = app.cells.containing(.staticText, identifier: "Episode 4").firstMatch
        if !episode.isHittable { app.swipeUp() }
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        episode.press(forDuration: 1.2)
        for action in ["Play", "Play Next", "Play Last", "Unarchive",
                       "Move to Inbox", "Move to Someday", "Mark Unplayed"] {
            XCTAssertTrue(app.buttons[action].firstMatch.exists, "Missing \(action)")
        }
        XCTAssertFalse(app.buttons["Generate Chapters"].exists)
        XCTAssertTrue(app.buttons["Mark Unplayed"].firstMatch.exists)
        XCTAssertFalse(app.buttons["Mark Played"].exists)
        app.buttons["Mark Unplayed"].tap()
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Episode 4"].waitForExistence(timeout: 5))
    }

    func testPodcastDescriptionSearchAndPlayedFilters() {
        let app = launch()
        app.tabBars.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcast-card-")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(app.staticTexts["Example Publisher"].waitForExistence(timeout: 5))
        let toggle = app.buttons["podcast-description-toggle"]
        XCTAssertTrue(toggle.exists)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Show less description")
        toggle.tap()
        XCTAssertEqual(toggle.label, "Show full description")

        let search = app.textFields["podcast-episode-search"]
        if !search.isHittable { app.swipeUp() }
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Episode 4")
        XCTAssertTrue(app.staticTexts["Episode 4"].exists)
        XCTAssertFalse(app.staticTexts["Episode 3"].exists)

        openEpisodeFilter(in: app)
        app.buttons["Unplayed"].tap()
        XCTAssertTrue(app.staticTexts["No Matching Episodes"].waitForExistence(timeout: 5))
        openEpisodeFilter(in: app)
        app.buttons["Played"].tap()
        XCTAssertTrue(app.staticTexts["Episode 4"].waitForExistence(timeout: 5))
        app.buttons["Clear episode search"].tap()
        XCTAssertFalse(app.staticTexts["Episode 3"].exists)
        openEpisodeFilter(in: app)
        app.buttons["All"].tap()
        XCTAssertTrue(app.staticTexts["Episode 3"].waitForExistence(timeout: 5))
        app.staticTexts["Episode 3"].tap()
        XCTAssertTrue(app.staticTexts["Show Notes"].waitForExistence(timeout: 5))
    }

    func testNowPlayingUsesSavedToolbarOrderAcrossTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["UI_TESTING", "-AppleLanguages", "(en-GB)",
                               "-player.toolbarOrder", "timer,speed,silence,goToPodcast"]
        app.launch()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 10))
        app.buttons["Open player"].tap()
        let more = app.buttons["Episode actions"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        let buttons = ["Sleep Timer", "Playback Speed", "Trim Silence", "Podcast", "Episode actions"]
            .map { app.buttons[$0] }
        for button in buttons {
            XCTAssertTrue(button.isHittable)
            XCTAssertEqual(button.frame.midY, more.frame.midY, accuracy: 2)
        }
        XCTAssertEqual(buttons.map { $0.frame.midX }, buttons.map { $0.frame.midX }.sorted())
        XCTAssertGreaterThan(more.frame.midY, app.sliders["Playback position"].frame.maxY)
        XCTAssertFalse(app.buttons["Archive"].exists)
        app.buttons["Chapters"].tap()
        XCTAssertFalse(app.buttons["Sleep Timer"].isHittable)
        XCTAssertFalse(more.isHittable)
        app.buttons["Now Playing"].tap()
        more.tap()
        XCTAssertTrue(app.buttons["Archive"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Generate Chapters"].exists)
        app.buttons["Customise Toolbar"].tap()
        XCTAssertTrue(app.navigationBars["Customise Toolbar"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["Podcast"].tap()
        XCTAssertTrue(app.navigationBars["Example Podcast"].waitForExistence(timeout: 5))
    }

    func testNowPlayingOpensPodcastFromShowNameAndMenu() {
        let app = launch()
        let player = app.buttons["Open player"]
        XCTAssertTrue(player.waitForExistence(timeout: 10))
        player.tap()

        let showName = app.buttons["Example Podcast"]
        XCTAssertTrue(showName.waitForExistence(timeout: 5))
        showName.tap()
        let podcast = app.navigationBars["Example Podcast"]
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(podcast.waitForNonExistence(timeout: 5))

        app.buttons["Episode actions"].tap()
        app.buttons["Podcast"].tap()
        XCTAssertTrue(podcast.waitForExistence(timeout: 5))
    }

    func testGoToPodcastFromQueueAndInbox() {
        let app = launch()
        for (tab, title) in [("Queue", "Episode 1"), ("Queue", "Episode 2"), ("Inbox", "Episode 3")] {
            app.tabBars.buttons[tab].tap()
            let episode = app.cells.containing(.staticText, identifier: title).firstMatch.staticTexts[title]
            XCTAssertTrue(episode.waitForExistence(timeout: 5))
            episode.press(forDuration: 1.2)

            let action = app.buttons["Podcast"].firstMatch
            XCTAssertTrue(action.waitForExistence(timeout: 5), "Missing Podcast for \(title)")
            action.tap()

            let podcast = app.navigationBars["Example Podcast"]
            XCTAssertTrue(podcast.waitForExistence(timeout: 5))
            XCTAssertTrue(podcast.buttons["Podcast Settings"].exists)
            podcast.buttons[tab].tap()
            XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 5))
        }
    }

    func testMiniPlayerFollowsNowPlayingEpisode() {
        let app = launch()
        let miniPlayer = app.buttons["Open player"]
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 10))

        let libraryTab = app.tabBars.buttons["Library"]
        openSettings(in: app)
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 5))
        XCTAssertEqual(miniPlayer.frame.height, 62, accuracy: 1)
        XCTAssertLessThanOrEqual(miniPlayer.frame.maxY, libraryTab.frame.minY)

        miniPlayer.tap()
        XCTAssertTrue(app.buttons["Move to Inbox"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Generate Chapters"].exists)
        app.buttons["Move to Inbox"].tap()
        app.buttons["Close"].tap()
        XCTAssertTrue(miniPlayer.waitForNonExistence(timeout: 5))
    }
}
