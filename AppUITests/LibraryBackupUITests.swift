import XCTest

/// Back Up Library, then Restore from Backup in a second library, through
/// the system's save panel and file picker. The restored setting shows in
/// Settings at once, without a relaunch.
@MainActor
final class LibraryBackupUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testBackUpThenRestoreIntoAnotherLibrary() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait

        // Library one: pick a highlight colour, then back up library data.
        launch(library: UUID())
        openSettings()
        openFolder("reading", title: "Reading")
        choose("Plum", in: "settings.highlightColor")
        back()
        openFolder("backup", title: "Backup & Restore")
        control("backup.backUp").tap()
        let start = control("backup.start")
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Library data (small)"].exists)
        XCTAssertTrue(app.staticTexts["Library data plus book and audio files"].exists)
        capture("backup-choice")
        start.tap()
        try save()
        let summary = control("backup.summary")
        XCTAssertTrue(summary.waitForExistence(timeout: 20), "The backup should finish:\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Backed up 2 books."].exists)
        capture("backup-done")
        control("backup.done").tap()
        let last = control("backup.lastBackup")
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertTrue(last.label.hasPrefix("Last backup:"), last.label)
        app.terminate()

        // Library two: another colour, then restore the backup.
        launch(library: UUID())
        openSettings()
        openFolder("reading", title: "Reading")
        choose("Rose", in: "settings.highlightColor")
        back()
        XCTAssertEqual(folder("reading").value as? String, "Rose")
        openFolder("backup", title: "Backup & Restore")
        control("backup.restore").tap()
        try pickNewestBackup()
        let confirm = control("restore.confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 20), "The summary should show:\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["2 books in this backup."].exists)
        XCTAssertTrue(app.staticTexts["2 are already here."].exists)
        let settingsSwitch = control("restore.settings")
        XCTAssertTrue(settingsSwitch.exists)
        XCTAssertEqual(settingsSwitch.value as? String, "1", "Also restore settings and themes is on by default")
        XCTAssertFalse(control("restore.places").exists, "No book is at another place")
        capture("restore-summary")
        confirm.tap()
        XCTAssertTrue(control("backup.summary").waitForExistence(timeout: 30), "The restore should finish:\n\(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Restored 2 books."].exists)
        XCTAssertTrue(app.staticTexts["Settings and themes restored."].exists)
        capture("restore-done")
        control("backup.done").tap()
        back()
        XCTAssertEqual(folder("reading").value as? String, "Plum", "The restored colour should show without a relaunch")
    }

    // MARK: - Steps

    private func launch(library: UUID) {
        let epub = Bundle(for: Self.self).url(forResource: "front_matter_sample", withExtension: "epub")!
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_LIBRARY"] = library.uuidString
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_EPUB"] = (try? Data(contentsOf: epub))?.base64EncodedString()
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_ALIGNED"] = "1"
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.didMigratePalimpsest", "YES",
            "-inkandecho.lastOpenedBookID", "library",
        ]
        app.launch()
    }

    private func openSettings() {
        let settings = control("library.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func folder(_ name: String) -> XCUIElement { control("settings.folder.\(name)") }

    private func openFolder(_ name: String, title: String) {
        folder(name).tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func back() {
        let backButton = app.navigationBars.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Settings", "library.settings")
        ).firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func control(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func choose(_ choice: String, in identifier: String) {
        let picker = control(identifier)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        let option = control(choice)
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    /// The save panel's confirm button, replacing an earlier run's file.
    private func save() throws {
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 30), "The save panel should show:\n\(app.debugDescription)")
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            for name in ["Save", "Move", "Done"] {
                let button = app.buttons[name]
                if button.exists, button.isEnabled, button.isHittable {
                    button.tap()
                    let replace = app.buttons["Replace"]
                    if replace.waitForExistence(timeout: 2) { replace.tap() }
                    return
                }
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("No save button in the save panel:\n\(app.debugDescription)")
    }

    /// Finds the file the save panel just wrote, in Recents or by browsing.
    private func pickNewestBackup() throws {
        let file = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Echoleaf Library'")
        ).firstMatch
        if file.waitForExistence(timeout: 15) {
            file.tap()
            return
        }
        for place in ["Browse", "On My iPhone", "Echoleaf"] {
            let button = app.buttons[place].exists ? app.buttons[place] : app.cells[place]
            if button.waitForExistence(timeout: 5) { button.tap() }
            if file.waitForExistence(timeout: 5) {
                file.tap()
                return
            }
        }
        XCTFail("The saved backup was not in the file picker:\n\(app.debugDescription)")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
