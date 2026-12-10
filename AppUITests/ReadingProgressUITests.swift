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

    func testSwitchAndRelaunchKeepBothPlacesWithoutPlayingAudio() throws {
        try checkSwitchAndRelaunch(playing: false, theme: "paper")
        capture("iphone-progress-light")
    }

    func testSwitchAndRelaunchKeepBothPlacesWhilePlayingAudio() throws {
        try checkSwitchAndRelaunch(playing: true, theme: "midnight")
        capture("iphone-progress-dark")
    }

    func testContinuousReaderKeepsScrolledPlaceOnImmediateCloseAndRelaunch() throws {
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

    private func launchLibrary(theme: String, paginated: Bool) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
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
            "-inkandecho.backgroundAudio", "NO",
        ]
        app.launch()
        XCTAssertTrue(book(named: a).waitForExistence(timeout: 12))
    }

    private func checkSwitchAndRelaunch(playing: Bool, theme: String) throws {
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
            // The hidden floating player also exposes a Play button to XCTest.
            let play = try XCTUnwrap(app.buttons.matching(identifier: "Play")
                .allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled })
            play.tap()
            let pause = NSPredicate { _, _ in
                self.app.buttons.matching(identifier: "Pause").allElementsBoundByIndex.contains(where: \.isHittable)
            }
            XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: pause, object: nil)], timeout: 5),
                           .completed, "Play should switch to Pause")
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
    }

    private func book(named title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func open(_ title: String) {
        let card = book(named: title)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
    }

    private func showControls() {
        let options = app.buttons["Reader options"]
        let tapLocations = [
            CGVector(dx: 0.5, dy: 0.13), CGVector(dx: 0.5, dy: 0.45),
            CGVector(dx: 0.5, dy: 0.79), CGVector(dx: 0.13, dy: 0.15),
        ]
        for offset in tapLocations {
            if options.isHittable { break }
            app.coordinate(withNormalizedOffset: offset).tap()
        }
        XCTAssertTrue(options.isHittable)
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
