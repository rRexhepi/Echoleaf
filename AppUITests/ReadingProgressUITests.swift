import UIKit
import XCTest

@MainActor
final class ReadingProgressUITests: XCTestCase {
    private let app = XCUIApplication()
    private let a = "Harbor Lanterns"
    private let b = "The Selfish Giant"

    override func setUp() {
        continueAfterFailure = false
    }

    func testDemoPageBookmarkAppearsInAnnotationsAndCanBeRemoved() throws {
        try checkDemoPageBookmark(paginated: true)
        try checkDemoPageBookmark(paginated: false)
    }

    func testReaderOpensWithControlsAndHidesThemOnFirstPageTurn() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app.launchEnvironment["ECHOLEAF_TEST_RESET_READER_HINT"] = "1"
        try launchLibrary(theme: "paper", paginated: true)
        open(b)
        let options = app.buttons["Reader options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertTrue(controlsHint.waitForExistence(timeout: 5))
        // Jump into the first chapter so the first turn stays inside it.
        // Choosing a chapter is not a page turn.
        openFirstChapter()
        XCTAssertTrue(options.exists)
        XCTAssertTrue(controlsHint.exists)
        _ = showPageNumber()
        _ = turnPage()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5))
        XCTAssertFalse(controlsHint.exists)
        closeBook()
        open(b)
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        // The hint shows once per device.
        XCTAssertFalse(controlsHint.exists)
    }

    func testScrollingAQuarterScreenHidesTheControlsAndTheHint() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        app.launchEnvironment["ECHOLEAF_TEST_RESET_READER_HINT"] = "1"
        try launchLibrary(theme: "paper", paginated: false)
        open(b)
        let options = app.buttons["Reader options"]
        XCTAssertTrue(options.waitForExistence(timeout: 5))
        XCTAssertTrue(controlsHint.waitForExistence(timeout: 5))
        openFirstChapter()
        XCTAssertTrue(app.otherElements["Reading page"].textViews.firstMatch.waitForExistence(timeout: 5))
        // Let the jump's own scroll settle; it does not count as reading on.
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(options.exists)
        // Hold at the end of each drag so the scroll does not coast on.
        func drag(from start: CGFloat, to end: CGFloat) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: start)).press(
                forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: end)),
                withVelocity: .default, thenHoldForDuration: 0.4
            )
        }
        // A drag scrolls further than the finger travels: keep this one short.
        drag(from: 0.52, to: 0.50)
        XCTAssertTrue(options.exists)
        XCTAssertTrue(controlsHint.exists)
        // Stay above the expanded player, whose scrubber takes drags.
        drag(from: 0.58, to: 0.16)
        XCTAssertTrue(options.waitForNonExistence(timeout: 5))
        XCTAssertFalse(controlsHint.exists)
    }

    // A user-visible smoke test: a paragraph-menu add and remove in scroll
    // mode flips the toolbar's bookmark label. It does not by itself guard
    // the explicit annotationRevision of bbd0a3e: dropping that revision
    // still passes on the iPhone.
    func testDemoScrollBookmarkMenuRefreshesToolbar() throws {
        let readingPage = try openDemoText(paginated: false, preserveOrientation: true)
        let bookmark = app.buttons["reader.bookmark.page"]
        XCTAssertTrue(bookmark.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(bookmark.label, "Bookmark this page")

        let paragraph = readingPage.textViews
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Every afternoon")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5))
        let frame = paragraph.frame
        XCTAssertTrue(app.windows.firstMatch.frame.contains(frame) && frame.minY >= bookmark.frame.maxY + 3,
                      "The paragraph should be on screen below the title bar, at \(frame)")
        let add = paragraphMenuAction("Bookmark", in: paragraph, x: 0.25)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))

        // The menu must have refreshed too: a stale one still offers Bookmark.
        let remove = paragraphMenuAction("Remove Bookmark", in: paragraph, x: 0.45)
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "The paragraph menu should offer Remove Bookmark")
        XCTAssertFalse(add.exists)
        remove.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark this page", timeout: 5))
    }

    private func openDemoText(paginated: Bool, preserveOrientation: Bool = false) throws -> XCUIElement {
        try launchLibrary(theme: "paper", paginated: paginated, preserveOrientation: preserveOrientation)
        open(b)
        let readingPage = app.otherElements["Reading page"]
        if preserveOrientation, !app.buttons["Reader options"].waitForExistence(timeout: 3) {
            // On an open Duo the center of the app can fall on the spine.
            _ = readingPage.textViews.firstMatch.waitForExistence(timeout: 3)
            let text = readingPage.textViews.allElementsBoundByIndex.first { paragraph in
                let frame = paragraph.frame
                return !frame.isEmpty && app.windows.firstMatch.frame.contains(frame)
            }
            let cover = readingPage.images["Cover of \(b)"]
            if let text {
                text.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else if !paginated, cover.exists {
                cover.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        showControls(requireHittable: false)
        app.buttons["Contents"].tap()
        let chapter = app.buttons["reader.chapter.0"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        chapter.tap()
        // A sheet closes on the pick; a sidebar (iPad, open Duo) stays open.
        if !chapter.waitForNonExistence(timeout: 2), chapter.isHittable {
            app.buttons["Contents"].tap()
        }
        XCTAssertTrue(readingPage.textViews.firstMatch.waitForExistence(timeout: 5))
        showControls(requireHittable: false)
        return readingPage
    }

    private func checkDemoPageBookmark(paginated: Bool) throws {
        let readingPage = try openDemoText(paginated: paginated)
        let bookmark = app.buttons["reader.bookmark.page"]
        XCTAssertTrue(bookmark.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(bookmark.label, "Bookmark this page")
        if paginated { capture("page-bookmark-top-bar") }
        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))

        app.buttons["Reader options"].tap()
        let annotations = app.buttons["All annotations"]
        XCTAssertTrue(annotations.waitForExistence(timeout: 5))
        annotations.tap()
        let snippet = app.staticTexts["annotations.snippet.bookmark"]
        XCTAssertTrue(snippet.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()

        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))
        if !paginated {
            // The bookmark marker sits at the paragraph start. XCTest can
            // report a zero-size TextView for the same paragraph offscreen.
            let marker = readingPage.images["Bookmarked"]
            XCTAssertTrue(marker.waitForExistence(timeout: 5))
            let barBottom = bookmark.frame.maxY + 3
            // On a spread the player card covers the text column from about y 0.57.
            let start = spreadPoint(y: 0.5) ?? app.coordinate(withNormalizedOffset: CGVector(dx: 0.57, dy: 0.57))
            let end = spreadPoint(y: 0.16) ?? app.coordinate(withNormalizedOffset: CGVector(dx: 0.57, dy: 0.23))
            func markerIsBelowBar() -> Bool {
                guard marker.exists else { return false }
                let frame = marker.frame
                return !frame.isEmpty && app.windows.firstMatch.frame.contains(frame) && frame.minY >= barBottom
            }
            for _ in 0..<5 {
                if !markerIsBelowBar(), bookmark.label == "Bookmark this page" { break }
                start.press(forDuration: 0.08, thenDragTo: end)
                showControls(requireHittable: false)
            }
            XCTAssertFalse(markerIsBelowBar(), "The marker should scroll above the bar, at \(marker.frame)")
            XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark this page", timeout: 5))
            for _ in 0..<5 {
                if markerIsBelowBar(), bookmark.label == "Remove bookmark" { break }
                end.press(forDuration: 0.08, thenDragTo: start)
            }
            XCTAssertTrue(markerIsBelowBar())
            XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))
        }
        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark this page", timeout: 5))

        app.buttons["Reader options"].tap()
        XCTAssertTrue(annotations.waitForExistence(timeout: 5))
        annotations.tap()
        XCTAssertTrue(app.staticTexts["Nothing marked yet."].waitForExistence(timeout: 5))
    }

    private func paragraphMenuAction(_ label: String, in paragraph: XCUIElement, x: CGFloat) -> XCUIElement {
        paragraph.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.2)).press(forDuration: 0.9)
        let action = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", label)).firstMatch
        let nextPage = app.buttons.matching(NSPredicate(format: "label IN %@", ["Next Page", "Forward"])).firstMatch
        for _ in 0..<3 {
            if action.waitForExistence(timeout: 2) { break }
            guard nextPage.exists else { break }
            nextPage.tap()
        }
        return action
    }

    func testSwitchAndRelaunchKeepBothPlacesWithoutPlayingAudio() throws {
        try checkSwitchAndRelaunch(playing: false, theme: "paper")
        capture("iphone-progress-light")
    }

    func testSwitchAndRelaunchKeepBothPlacesWhilePlayingAudio() throws {
        try checkSwitchAndRelaunch(playing: true, theme: "midnight")
        capture("iphone-progress-dark")
    }

    func testContinuousReaderKeepsScrolledPlaceOnImmediateCloseAndRelaunch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        try launchLibrary(theme: "paper", paginated: false)
        open(a)
        openLaterChapter()
        let chapterStart = showPageNumber()
        // Start the drag in the text when the expanded player overlaps the page.
        let viewport = app.frame
        let scrubber = audioScrubber
        let dragStart = scrubber.isHittable
            ? min(0.69, (scrubber.frame.minY - viewport.minY - 24) / viewport.height)
            : 0.69
        let page = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: dragStart))
        let above = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.27))
        // One drag moves less than a screen. How far past it depends on
        // momentum, so keep going until the page number changes.
        var scrolled = chapterStart
        for _ in 0..<5 where scrolled == chapterStart {
            page.press(forDuration: 0.08, thenDragTo: above)
            scrolled = showPageNumber()
        }
        XCTAssertNotEqual(scrolled, chapterStart)
        closeBook()
        open(a)
        XCTAssertEqual(showPageNumber(), scrolled)
        app.terminate()
        app.launch()
        open(a)
        XCTAssertEqual(showPageNumber(), scrolled)
    }

    func testOnlyVisiblePlayerExposesTransportControls() throws {
        try launchLibrary(theme: "midnight", paginated: true)
        open(a)
        openLaterChapter()
        showControls()

        let play = app.buttons["Play"]
        let pause = app.buttons["Pause"]
        let chevron = app.buttons["Show audio controls"]
        assertTransport(playing: false, floating: false)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(app.buttons["Reader options"].waitForNonExistence(timeout: 5))
        assertTransport(playing: false, floating: false, visible: false)
        showControls()
        XCTAssertTrue(play.isHittable)
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        assertTransport(playing: true, floating: false)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(chevron.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Reader options"].exists)
        assertTransport(playing: true, floating: true)
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        assertTransport(playing: false, floating: true)
        chevron.tap()
        XCTAssertTrue(app.buttons["Reader options"].waitForExistence(timeout: 5))
        assertTransport(playing: false, floating: false)
    }

    /// With another book's audio playing, the reader offers one switch bar in
    /// place of the transport, chrome shown or hidden, and it plays this book.
    func testAnotherBooksAudioOffersOneSwitchBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        try launchLibrary(theme: "paper", paginated: true, backgroundAudio: true)
        open(a)
        _ = showPageNumber()
        _ = turnPage()
        showControls()
        app.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), "Play should switch to Pause")
        waitForAudio(atLeast: 3, "A's audio position should advance")
        let leftA = try XCTUnwrap(settledAudio(), "A's position should be readable")
        closeBook()

        open(b)
        _ = showPageNumber()
        _ = turnPage() // Off the cover, which takes the tap that hides the chrome.
        showControls()
        assertOneSwitchBar(playing: a)
        let enteredB = Date()
        hideControls()
        assertOneSwitchBar(playing: a)
        // Stay a known time in B, longer than the tolerance below.
        Thread.sleep(forTimeInterval: max(0, 6 - Date().timeIntervalSince(enteredB)))
        closeBook()

        // A's playhead must cover all the time since it was read, so a pause
        // while B was open would leave it short by at least the time in B.
        open(a)
        showControls()
        let playheadA = try XCTUnwrap(settledAudio(), "A's position should be readable")
        XCTAssertTrue(app.buttons["Pause"].exists, "A should still be playing")
        let elapsed = playheadA.at.timeIntervalSince(leftA.at)
        XCTAssertGreaterThanOrEqual(Double(playheadA.seconds - leftA.seconds), elapsed - 2,
                                    "A's audio should keep playing while B is open")
        closeBook()

        open(b)
        hideControls()
        assertOneSwitchBar(playing: a)
        let switchBar = app.buttons["Play this audiobook"]
        switchBar.tap()
        XCTAssertTrue(switchBar.waitForNonExistence(timeout: 5), "The switch bar should give way to B's player")
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), "B's audio should be playing")
        // B starts from its own place, well before where A's playhead was.
        // A UI test cannot tell the two books' audio apart: both use demo-book.m4b.
        let startB = try XCTUnwrap(settledAudio(), "B's position should be readable").seconds
        XCTAssertLessThan(startB, playheadA.seconds, "B should play from its own position, not A's")
        waitForAudio(atLeast: startB + 2, "B's audio position should advance")
        closeBook()

        // A now offers the switch bar in turn, naming B as the playing book.
        open(a)
        hideControls()
        assertOneSwitchBar(playing: b)
    }

    private func waitForAudio(atLeast seconds: Int, _ message: String, line: UInt = #line) {
        let reached = NSPredicate { _, _ in (self.audioSeconds() ?? -1) >= seconds }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: reached, object: nil)], timeout: 10),
                       .completed, message, line: line)
    }

    /// Polls the audiobook position until the player has settled: two
    /// readable values that moved no more than 1x playback allows between
    /// the reads, plus a second for the whole-second readout.
    private func settledAudio() -> (seconds: Int, at: Date)? {
        var previous: (seconds: Int, at: Date)?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            let readAt = Date()
            let seconds = audioSeconds()
            if let seconds, let previous {
                let delta = Double(seconds - previous.seconds)
                if delta >= 0, delta <= readAt.timeIntervalSince(previous.at) + 1 { return (seconds, readAt) }
            }
            previous = seconds.map { ($0, readAt) }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    private func hideControls() {
        let options = app.buttons["Reader options"]
        guard options.waitForExistence(timeout: 2) else { return }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5), "The tap should hide the chrome")
    }

    private func assertOneSwitchBar(playing title: String, line: UInt = #line) {
        let switchBar = app.buttons["Play this audiobook"]
        XCTAssertTrue(switchBar.waitForExistence(timeout: 5), line: line)
        XCTAssertEqual(app.buttons.matching(identifier: "Play this audiobook").count, 1, line: line)
        XCTAssertTrue(switchBar.isHittable, line: line)
        XCTAssertTrue(app.frame.contains(switchBar.frame), "The switch bar should be on screen", line: line)
        XCTAssertTrue((switchBar.value as? String ?? "").contains(title), line: line)
        XCTAssertFalse(app.buttons["Pause"].exists, "Another book's transport should not show", line: line)
    }

    private func assertTransport(playing: Bool, floating: Bool, visible: Bool = true, line: UInt = #line) {
        for (label, count) in [("Play", visible && !playing ? 1 : 0), ("Pause", visible && playing ? 1 : 0),
                               ("Back 15 seconds", visible ? 1 : 0), ("Forward 15 seconds", visible ? 1 : 0),
                               ("Show audio controls", floating ? 1 : 0)] {
            XCTAssertEqual(app.buttons.matching(identifier: label).count, count, label, line: line)
        }
    }

    private func launchLibrary(
        theme: String, paginated: Bool, backgroundAudio: Bool = false, preserveOrientation: Bool = false
    ) throws {
        // Keep a near-square screen (a Duo) in the orientation it is in.
        let screen = XCUIScreen.main.screenshot().image.size
        let isSpreadScreen = min(screen.width, screen.height) / max(screen.width, screen.height) > 0.6
        if !preserveOrientation, !isSpreadScreen { XCUIDevice.shared.orientation = .portrait }
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "front_matter_sample", withExtension: "epub"))
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_LIBRARY"] = UUID().uuidString
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_EPUB"] = try Data(contentsOf: epub).base64EncodedString()
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.didMigratePalimpsest", "YES",
            "-inkandecho.lastOpenedBookID", "library",
            "-inkandecho.reader.theme", theme,
            "-inkandecho.theme", "readingTheme",
            "-inkandecho.paginated", paginated ? "YES" : "NO",
            "-inkandecho.readAlongMode", "off",
            // Timing checks assume 1x, whatever rate an earlier run saved.
            "-inkandecho.playbackRate", "1",
            "-inkandecho.backgroundAudio", backgroundAudio ? "YES" : "NO",
        ]
        app.launch()
        XCTAssertTrue(book(named: a).waitForExistence(timeout: 12))
    }

    private func checkSwitchAndRelaunch(playing: Bool, theme: String) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        try launchLibrary(theme: theme, paginated: true)
        XCTAssertFalse(book(named: a).label.contains("percent read"))
        XCTAssertFalse(book(named: b).label.contains("percent read"))
        open(a)
        openLaterChapter()
        _ = showPageNumber()
        let pageA = turnPage()

        var secondsA = 0
        if playing {
            showControls()
            app.buttons["Play"].tap()
            XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5), "Play should switch to Pause")
            let playingPosition = NSPredicate { _, _ in (self.audioSeconds() ?? 0) >= 2 }
            let moved = XCTNSPredicateExpectation(predicate: playingPosition, object: nil)
            XCTAssertEqual(XCTWaiter().wait(for: [moved], timeout: 8), .completed)
            secondsA = try XCTUnwrap(audioSeconds())
        }
        closeBook()

        open(b)
        _ = showPageNumber()
        _ = turnPage()
        let pageB = turnPage()
        closeBook()
        open(a)
        XCTAssertEqual(showPageNumber(), pageA)
        showControls()
        let resumedA = try XCTUnwrap(audioSeconds())
        XCTAssertGreaterThanOrEqual(resumedA, secondsA)
        XCTAssertLessThanOrEqual(resumedA, secondsA + (playing ? 8 : 0))
        closeBook()
        open(b)
        XCTAssertEqual(showPageNumber(), pageB)

        app.terminate()
        app.launch()
        open(a)
        XCTAssertEqual(showPageNumber(), pageA)
        showControls()
        XCTAssertEqual(audioSeconds(), resumedA)
        closeBook()
        open(b)
        XCTAssertEqual(showPageNumber(), pageB)
        closeBook()
        XCTAssertTrue(book(named: a).label.contains("percent read"))
        let lastOpened = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Continue")).firstMatch
        XCTAssertTrue(lastOpened.label.contains(b))
        XCTAssertTrue(lastOpened.label.contains("percent read"))
    }

    private func openLaterChapter() {
        showControls()
        app.buttons["Contents"].tap()
        let laterChapter = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Chapter 2")).firstMatch
        XCTAssertTrue(laterChapter.waitForExistence(timeout: 8))
        if !laterChapter.isHittable { app.swipeUp() }
        laterChapter.tap()
        if UIDevice.current.userInterfaceIdiom == .pad, laterChapter.exists {
            app.buttons["Contents"].tap()
        }
    }

    private var controlsHint: XCUIElement {
        app.staticTexts["Tap the middle of the page to show or hide the controls."]
    }

    private func openFirstChapter() {
        app.buttons["Contents"].tap()
        let chapter = app.buttons["reader.chapter.0"]
        XCTAssertTrue(chapter.waitForExistence(timeout: 5))
        chapter.tap()
        XCTAssertTrue(chapter.waitForNonExistence(timeout: 5))
    }

    private func book(named title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func open(_ title: String) {
        let card = book(named: title)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
    }

    private func showControls(requireHittable: Bool = true) {
        let options = app.buttons["Reader options"]
        let spreadTaps = [0.13, 0.45, 0.79].compactMap { spreadPoint(y: $0) }
        let tapLocations = spreadTaps.isEmpty ? [
            CGVector(dx: 0.5, dy: 0.13), CGVector(dx: 0.5, dy: 0.45),
            CGVector(dx: 0.5, dy: 0.79), CGVector(dx: 0.13, dy: 0.15),
        ].map { app.coordinate(withNormalizedOffset: $0) } : spreadTaps
        for location in tapLocations {
            if options.exists { break }
            location.tap()
            if options.waitForExistence(timeout: 2) { break }
        }
        // Stop tapping once the button exists, since a further tap hides the
        // chrome again, but require it to settle on screen and uncovered.
        let hittable = NSPredicate { _, _ in requireHittable ? options.isHittable : options.exists }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: nil)], timeout: 3),
                       .completed, "Reader options should be available")
    }

    /// A point in the text column of a wide two-pane window (an open Duo in
    /// landscape), nil elsewhere. There the middle is the spine, the left pane
    /// holds the cover or the Contents list, and points normalized on the app
    /// miss the rotated window, so they are taken on the window.
    private func spreadPoint(y: CGFloat) -> XCUICoordinate? {
        let window = app.windows.firstMatch
        let frame = window.frame
        guard frame.width > frame.height, frame.height / frame.width > 0.6 else { return nil }
        return window.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: y))
    }

    private func closeBook() {
        showControls()
        app.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["library.settings"].waitForExistence(timeout: 8))
    }

    private var numberedPage: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Page '")).firstMatch
    }

    private func showPageNumber() -> String {
        let footer = app.buttons.matching(NSPredicate(format: "label CONTAINS 'min left in chapter' OR label BEGINSWITH 'Cover' OR label BEGINSWITH 'Page '")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 12))
        if !numberedPage.exists { footer.tap() }
        XCTAssertTrue(numberedPage.waitForExistence(timeout: 5))
        return pageLabel(numberedPage.label)
    }

    private func turnPage() -> String {
        let before = pageLabel(numberedPage.label)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.48)).tap()
        let advanced = NSPredicate { _, _ in self.numberedPage.exists && self.pageLabel(self.numberedPage.label) != before }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: advanced, object: nil)], timeout: 6), .completed)
        return pageLabel(numberedPage.label)
    }

    private func pageLabel(_ label: String) -> String {
        label.split(separator: " ").prefix(2).joined(separator: " ")
    }

    private var audioScrubber: XCUIElement {
        app.descendants(matching: .any)["Audiobook position"].firstMatch
    }

    private func audioSeconds() -> Int? {
        let scrubber = audioScrubber
        guard scrubber.exists, let value = scrubber.value as? String, let time = value.split(separator: " ").first else { return nil }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        return parts.isEmpty ? nil : parts.reduce(0) { $0 * 60 + $1 }
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
