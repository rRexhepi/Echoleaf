import XCTest

/// The export a book's removal offers first. Every way out of the file
/// exporter must leave the library usable: the book still there unless the
/// user removed it, and a second removal able to export again.
@MainActor
final class LibraryRemovalExportTests: XCTestCase {
    private let app = XCUIApplication()
    private let title = "The Selfish Giant"

    override func setUp() {
        continueAfterFailure = false
    }

    func testCancellingTheExportKeepsTheBookAndTheLibraryUsable() throws {
        try launchLibrary()
        let picker = try beginExport()
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
        try removeAfterAnotherExport()
    }

    func testSwipingTheExportAwayKeepsTheBookAndTheLibraryUsable() throws {
        try launchLibrary()
        _ = try beginExport()
        let sheetTop = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        sheetTop.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                       withVelocity: .fast, thenHoldForDuration: 0)
        try expectUsableLibrary(bookKept: true)
        try removeAfterAnotherExport()
    }

    #if !targetEnvironment(macCatalyst)
    func testLeavingTheAppWithTheExportOpenKeepsItUntilCancelled() throws {
        try launchLibrary()
        let picker = try beginExport()
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10))
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(picker.buttons["Cancel"].waitForExistence(timeout: 10), "The exporter should still show")
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
        try removeAfterAnotherExport()
    }
    #endif

    func testCompletingTheExportOffersRemovalAndKeepsTheBookOnCancel() throws {
        try launchLibrary()
        let picker = try beginExport()
        try save(in: picker)
        let confirmation = app.alerts["Remove from Library?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 10))
        XCTAssertTrue(confirmation.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Export saved.'")).firstMatch.exists)
        // An exported book is not offered the export again.
        XCTAssertFalse(confirmation.buttons["Export Backup First"].exists)
        confirmation.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
        try removeAfterAnotherExport()
    }

    // MARK: - Steps

    private func launchLibrary() throws {
        XCUIDevice.shared.orientation = .portrait
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "front_matter_sample", withExtension: "epub"))
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_LIBRARY"] = UUID().uuidString
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_EPUB"] = try Data(contentsOf: epub).base64EncodedString()
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_ALIGNED"] = "1"
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.didMigratePalimpsest", "YES",
            "-inkandecho.lastOpenedBookID", "library",
            "-inkandecho.readAlongMode", "off",
        ]
        app.launch()
        XCTAssertTrue(card.waitForExistence(timeout: 12))
    }

    private var card: XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func openRemoval() -> XCUIElement {
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        let remove = app.buttons["Remove from Library"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let confirmation = app.alerts["Remove from Library?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        return confirmation
    }

    /// Asks for the export and waits for the exporter to show.
    private func beginExport() throws -> XCUIElement {
        let confirmation = openRemoval()
        let export = confirmation.buttons["Export Backup First"]
        XCTAssertTrue(export.exists, "A synced book should offer its sync backup")
        export.tap()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 15), "The exporter should show")
        return app
    }

    private func save(in picker: XCUIElement) throws {
        let names = ["Save", "Move", "Done"]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            for name in names {
                let button = picker.buttons[name]
                if button.exists, button.isEnabled, button.isHittable {
                    button.tap()
                    // Saving over an earlier run's file asks first.
                    let replace = app.buttons["Replace"]
                    if replace.waitForExistence(timeout: 2) { replace.tap() }
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("No save button in the exporter:\n\(app.debugDescription)")
    }

    private func expectUsableLibrary(bookKept: Bool) throws {
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 10), "The exporter should be gone")
        let settings = app.buttons["library.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists, "No alert should be left: \(app.alerts.firstMatch.debugDescription)")
        XCTAssertFalse(app.staticTexts["Preparing export…"].exists, "A finished export must not leave the library waiting")
        let hittable = NSPredicate { _, _ in settings.isHittable && settings.isEnabled }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: nil)], timeout: 10),
                       .completed, "The library's controls should take taps again")
        if bookKept {
            XCTAssertTrue(card.exists, "The book should stay in the library")
        } else {
            XCTAssertTrue(card.waitForNonExistence(timeout: 5), "The book should be gone")
        }
    }

    /// A second removal still exports (the first left nothing stuck), and
    /// Remove then takes the book out.
    private func removeAfterAnotherExport() throws {
        let picker = try beginExport()
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
        openRemoval().buttons["Remove"].tap()
        try expectUsableLibrary(bookKept: false)
    }
}
