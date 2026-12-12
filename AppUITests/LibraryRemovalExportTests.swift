import XCTest

/// The export a book's removal offers first. Pinned here: the library is
/// hidden from touch and assistive tech while the export is prepared; an
/// alert that comes up meanwhile only delays the exporter; and every way out
/// of the exporter (Cancel, a swipe down, Save then Cancel, Cancel after
/// leaving the app and coming back) leaves the book in place, no alert or
/// progress behind, and the library usable, so a second removal exports
/// again and Remove then deletes the book. An alert that comes while the
/// exporter is up waits behind it. Not run here: a failed export
/// (an error alert) and the Mac's save panel.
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

    // The hosted Mac Catalyst run builds this target too, and
    // XCUIDevice.press is not available there.
    #if !targetEnvironment(macCatalyst)
    func testLeavingTheAppWithTheExportOpenKeepsItUntilCancelled() throws {
        try launchLibrary()
        let picker = try beginExport()
        XCUIDevice.shared.press(.home)
        let left = NSPredicate { _, _ in self.app.state != .runningForeground }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: left, object: nil)], timeout: 10),
                       .completed, "The app should leave the foreground")
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(picker.buttons["Cancel"].waitForExistence(timeout: 10), "The exporter should still show")
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
        try removeAfterAnotherExport()
    }
    #endif

    func testTheLibraryIsHiddenWhileTheExportIsPrepared() throws {
        app.launchEnvironment["ECHOLEAF_TEST_REMOVAL_EXPORT"] = "slow"
        try launchLibrary()
        openRemoval().buttons["Export Backup First"].tap()
        XCTAssertTrue(app.staticTexts["Preparing export…"].waitForExistence(timeout: 5))
        // Hidden from VoiceOver and Full Keyboard Access too, not only from
        // touch: they could otherwise run Remove from Library meanwhile.
        XCTAssertFalse(card.exists, "The book should be out of the accessibility tree while the export is prepared")
        let settings = app.buttons["library.settings"]
        XCTAssertFalse(settings.exists && settings.isEnabled, "The toolbar should not take actions meanwhile")
        let picker = try waitForExporter()
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
    }

    func testAnAlertDuringPreparationOnlyDelaysTheExporter() throws {
        app.launchEnvironment["ECHOLEAF_TEST_REMOVAL_EXPORT"] = "interrupted"
        try launchLibrary()
        openRemoval().buttons["Export Backup First"].tap()
        let alert = app.alerts["Import failed"]
        XCTAssertTrue(alert.waitForExistence(timeout: 15))
        alert.buttons["OK"].tap()
        let picker = try waitForExporter()
        picker.buttons["Cancel"].tap()
        try expectUsableLibrary(bookKept: true)
    }

    func testAnAlertOverTheShownExporterWaitsBehindIt() throws {
        app.launchEnvironment["ECHOLEAF_TEST_REMOVAL_EXPORT"] = "alertWhileShown"
        try launchLibrary()
        for round in 1...3 {
            let picker = try beginExport()
            // The app raises its test alert a second after the exporter shows.
            let raised = app.descendants(matching: .any)["removal.test.alerts.\(round)"]
            XCTAssertTrue(raised.waitForExistence(timeout: 15), "Round \(round): the test alert should be raised")
            XCTAssertTrue(picker.buttons["Cancel"].exists, "Round \(round): the exporter should stay up")
            XCTAssertFalse(app.alerts.firstMatch.exists)
            if round == 3 {
                // Saved: the removal question comes first, the alert after it.
                try save(in: picker)
                let confirmation = app.alerts["Remove from Library?"]
                XCTAssertTrue(confirmation.waitForExistence(timeout: 10), "The removal question should show after Save")
                confirmation.buttons["Cancel"].tap()
            } else {
                picker.buttons["Cancel"].tap()
            }
            let alert = app.alerts["Import failed"]
            XCTAssertTrue(alert.waitForExistence(timeout: 10), "Round \(round): the alert should show once the exporter closes")
            alert.buttons["OK"].tap()
            try expectUsableLibrary(bookKept: true)
        }
        openRemoval().buttons["Remove"].tap()
        try expectUsableLibrary(bookKept: false)
    }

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
        return try waitForExporter()
    }

    /// The removal alert has a Cancel of its own: only once it is gone is a
    /// Cancel the exporter's.
    private func waitForExporter() throws -> XCUIElement {
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 10), "No alert should cover the exporter: \(app.alerts.firstMatch.label)")
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 15), "The exporter should show")
        XCTAssertFalse(app.alerts.firstMatch.exists)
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
