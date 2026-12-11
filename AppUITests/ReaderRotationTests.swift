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

    /// iPhone: the single-page curl, launched in landscape.
    func testPhoneCurlSurvivesRotationDuringAndAfterTheFirstLoad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        try rotateThroughReader(duoPose: nil)
    }

    private func rotateThroughReader(duoPose: String?) throws {
        XCUIDevice.shared.orientation = .landscapeLeft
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
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.orientation = .landscapeLeft
        let readingPage = app.otherElements["Reading page"]
        XCTAssertTrue(readingPage.waitForExistence(timeout: 10))
        assertRunning("after rotating during the first load")
        // Then rotate an open, settled spread both ways, twice.
        for orientation in [UIDeviceOrientation.portrait, .landscapeRight, .portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            Thread.sleep(forTimeInterval: 1.5)
            assertRunning("after rotating to \(orientation.rawValue)")
        }
        // A page turn right after a rotation.
        XCUIDevice.shared.orientation = .portrait
        app.typeKey(XCUIKeyboardKey.rightArrow, modifierFlags: [])
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 1.5)
        assertRunning("after turning while rotating")
        XCTAssertTrue(readingPage.waitForExistence(timeout: 5))
    }

    private func assertRunning(_ moment: String) {
        XCTAssertEqual(app.state, .runningForeground, "The reader crashed \(moment)")
    }
}
