import UIKit
import XCTest

/// The reader survives rotation while its first spread paginates and after,
/// on the native page curl a person can reach.
@MainActor
final class ReaderRotationTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    /// iPad: a real two-page spread in landscape (no injected hinge).
    func testIPadSpreadSurvivesRotationDuringAndAfterTheFirstLoad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try rotateThroughReader(duoPose: nil)
    }

    /// The Duo's adaptive pager, injected on iPad (debug builds only).
    func testInjectedDuoSpreadSurvivesRotationDuringAndAfterTheFirstLoad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try rotateThroughReader(duoPose: "book")
    }

    /// The same, opened in portrait and rotated into the spread.
    func testInjectedDuoSinglePageRotatesIntoTheSpread() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try rotateThroughReader(duoPose: "book", launch: .portrait)
    }

    /// iPhone: the single-page curl, launched in landscape.
    func testPhoneCurlSurvivesRotationDuringAndAfterTheFirstLoad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        try rotateThroughReader(duoPose: nil)
    }

    private func rotateThroughReader(duoPose: String?, launch: UIDeviceOrientation = .landscapeLeft) throws {
        XCUIDevice.shared.orientation = launch
        app.launchArguments = [
            "-inkandecho.reader.theme", "paper",
            "-inkandecho.paginated", "YES",
            "-inkandecho.readAlongMode", "off",
            // Start in the library, not in the last book.
            "-inkandecho.lastOpenedBookID", "library",
        ]
        if let duoPose { app.launchArguments += ["-debugDuoPose", duoPose] }
        app.launch()
        let demo = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
        let welcome = app.buttons["Continue"]
        if !welcome.waitForExistence(timeout: 3), !demo.waitForExistence(timeout: 5) {
            // Another run removed the demo: the welcome installs it again.
            app.terminate()
            app.launchArguments += ["-inkandecho.hasCompletedOnboarding", "NO"]
            app.launch()
        }
        if welcome.waitForExistence(timeout: 3) {
            for _ in 0..<3 { welcome.tap() }
            app.buttons["Try it with a demo book"].tap()
        } else {
            XCTAssertTrue(demo.waitForExistence(timeout: 10))
            demo.tap()
        }
        // Rotate while the first page is still being measured.
        let other: UIDeviceOrientation = launch == .portrait ? .landscapeLeft : .portrait
        XCUIDevice.shared.orientation = other
        XCUIDevice.shared.orientation = launch
        let readingPage = app.otherElements["Reading page"]
        XCTAssertTrue(readingPage.waitForExistence(timeout: 10))
        assertRunning("after rotating during the first load")
        // Read from the chapter's text, not the cover, then rotate an open,
        // settled page both ways, twice: text shows at the same place.
        openChapter()
        let place = readingPercent()
        for orientation in [other, .landscapeRight, other, launch] {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.5)
            assertRunning("after rotating to \(orientation.rawValue)")
            assertShowsText(readingPage, "after rotating to \(orientation.rawValue)")
            XCTAssertEqual(readingPercent(), place, accuracy: 3, "The reading place moved after rotating to \(orientation.rawValue)")
        }
        // A page turn by a drag right after rotating away and back, read in
        // the same orientation as before. Toward the middle of the book: the
        // opening only turns forward, and the last spread, which can read
        // anywhere from 78% to 90%, only back.
        // Not by an arrow key: XCUITest's keys do not reach the app on the
        // simulator (neither arrows nor Escape; see ReaderThemePickerTests).
        let before = readingPercent()
        let forward = before < 50
        XCUIDevice.shared.orientation = other
        XCUIDevice.shared.orientation = launch
        // A curl that finishes inside the size transition is dropped: let
        // the rotation settle as the loop above does.
        Thread.sleep(forTimeInterval: 1.5)
        let start = readingPage.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.9 : 0.1, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: readingPage.coordinate(withNormalizedOffset: CGVector(dx: forward ? 0.3 : 0.7, dy: 0.5)))
        Thread.sleep(forTimeInterval: 1.5)
        assertRunning("after turning while rotating")
        assertShowsText(readingPage, "after turning while rotating")
        let after = readingPercent()
        XCTAssertTrue(forward ? after > before : after < before, "The page did not turn: \(before)% to \(after)%")
    }

    /// The reader's controls show on open; the chapter list is in Contents,
    /// or already on the other leaf of a Duo showing one page.
    private func openChapter() {
        let contents = app.buttons["Contents"]
        if !contents.waitForExistence(timeout: 3) {
            app.otherElements["Reading page"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(contents.waitForExistence(timeout: 5))
        let chapter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reader.chapter.'"))
        let listIsAPane = chapter.firstMatch.exists
        if !listIsAPane { contents.tap() }
        XCTAssertTrue(chapter.firstMatch.waitForExistence(timeout: 5))
        chapter.element(boundBy: chapter.count - 1).tap()
        if !listIsAPane {
            // A jump closes the sheet as it animates; on iPad the sidebar
            // stays open. Tapping Contents while it still closes opens it again.
            if !chapter.firstMatch.waitForNonExistence(timeout: 2), contents.exists { contents.tap() }
            // Rotate only once it is gone: rotating with the sidebar open in
            // portrait left XCUITest waiting 60 s at a time for an animation
            // that never reported its end.
            XCTAssertTrue(chapter.firstMatch.waitForNonExistence(timeout: 5), "Contents should close before rotating")
        }
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
    }

    /// A blank page after a rotation holds no visible text.
    private func assertShowsText(_ readingPage: XCUIElement, _ moment: String) {
        let visible = readingPage.textViews.allElementsBoundByIndex.contains { row in
            row.isHittable && !((row.value as? String) ?? "").isEmpty
        }
        XCTAssertTrue(visible, "The page shows no text \(moment)")
    }

    private func readingPercent() -> Double {
        let label = app.buttons["reader.progress"].label
        let digits = label.split(separator: " ").last { $0.hasSuffix("%") }?.dropLast() ?? "0"
        return Double(digits) ?? 0
    }

    private func assertRunning(_ moment: String) {
        XCTAssertEqual(app.state, .runningForeground, "The reader crashed \(moment)")
    }
}
