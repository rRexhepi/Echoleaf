#if targetEnvironment(simulator)
import UIKit
import XCTest

@MainActor
final class WatchRemovalUITests: XCTestCase {
    func testSheetConfirmsAndCancelsOfflineRemovalAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["ECHOLEAF_TEST_WATCH_TRANSFER"] = UUID().uuidString
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES", "-inkandecho.didMigratePalimpsest", "YES",
            "-inkandecho.lastOpenedBookID", "library",
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue
        ]
        app.launch()
        let remove = app.buttons["Remove from Apple Watch"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Send Again"].exists)
        XCTAssertTrue(remove.isHittable)
        assertLabelFits(remove)
        remove.tap()
        XCTAssertTrue(app.staticTexts["Remove from Apple Watch?"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        app.buttons["Remove Download"].tap()
        let pending = app.staticTexts["Removing from Apple Watch"]
        XCTAssertTrue(pending.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Send Again"].exists)
        assertLabelFits(pending)
        assertLabelFits(app.buttons["Cancel Removal"])
        app.terminate()
        app.launch()
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        app.buttons["Cancel Removal"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(pending.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertFalse(pending.exists)
    }

    // Check the removal controls at the actual largest text size. The system
    // audit also flags unrelated SwiftUI labels that visibly fit at this size.
    private func assertLabelFits(_ element: XCUIElement, line: UInt = #line) {
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let frame = element.frame
        let required = (element.label as NSString).boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: [.font: font], context: nil
        )
        XCTAssertGreaterThanOrEqual(frame.height + 1, required.height, element.label, line: line)
    }
}
#endif
