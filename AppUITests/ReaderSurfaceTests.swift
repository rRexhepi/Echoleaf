import UIKit
import XCTest

@MainActor
final class ReaderSurfaceTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testProgressReopensFromReaderAndLibraryAndShowsOneResult() throws {
        try launchReader(theme: "midnight", seconds: 30)
        try startAlignment()
        let progress = app.staticTexts["alignment.progress"]
        let background = app.buttons["alignment.background"]
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        background.tap()

        let pill = app.buttons["alignment.readerPill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        capture("flow-reader-pill")
        pill.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        capture("flow-reader-reopened")
        background.tap()
        showControls()
        app.buttons["Library"].tap()

        let badge = app.buttons["alignment.libraryBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        capture("flow-library-badge")
        badge.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        capture("flow-library-reopened")
        background.tap()

        let result = app.descendants(matching: .any).matching(identifier: "alignment.result")
        XCTAssertTrue(result.firstMatch.waitForExistence(timeout: 35))
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(result.firstMatch.label.contains("Alignment complete"))
        XCTAssertFalse(badge.exists)
        capture("flow-finished-notice")
        app.buttons["Dismiss alignment result"].tap()
        XCTAssertFalse(result.firstMatch.exists)
    }

    /// While an alignment runs, the read-along menu keeps its Align entry,
    /// dimmed like the reader options' one.
    func testAlignStaysInTheReadAlongMenuDimmedWhileAligning() throws {
        try launchReader(theme: "paper", seconds: 30)
        try startAlignment()
        defer {
            // Close the menu, then stop the run: left running, it is paused
            // on the next launch, which disables aligning in later tests.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
            cancelAlignment()
        }
        app.buttons["alignment.background"].tap()
        XCTAssertTrue(app.buttons["alignment.readerPill"].waitForExistence(timeout: 5))
        showControls()
        let readAlong = app.buttons["Read-along"]
        XCTAssertTrue(readAlong.waitForExistence(timeout: 5))
        readAlong.tap()
        let align = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Re-align' OR label == 'Align audio'")).firstMatch
        XCTAssertTrue(align.waitForExistence(timeout: 5))
        XCTAssertFalse(align.isEnabled)
        capture("read-along-align-dimmed")
    }

    func testBookSurfacesUseMidnightSageAndCustomPaper() throws {
        for (theme, paper) in [("midnight", 0x14243E), ("sage", 0xE0EADB), ("custom", 0xD9D2F0)] {
            try launchReader(theme: theme, seconds: 60)
            let options = app.buttons["Reader options"]
            options.tap()
            try assertBackground(paper, on: app.buttons["All annotations"])
            capture("\(theme)-overflow")
            app.buttons["All annotations"].tap()
            let annotations = app.staticTexts["Annotations"]
            XCTAssertTrue(annotations.waitForExistence(timeout: 5))
            try assertBackground(paper, on: annotations)
            app.buttons["Done"].tap()

            showControls()
            app.buttons["Contents"].tap()
            try assertBackground(paper, on: app.staticTexts["reader.contents.title"])
            capture("\(theme)-chapters")
            let chapter = app.buttons["reader.chapter.0"]
            XCTAssertTrue(chapter.waitForExistence(timeout: 5))
            chapter.tap()

            XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.38)).press(forDuration: 0.85)
            let addNote = app.descendants(matching: .any)["Add Note…"].firstMatch
            // UIKit can put the note action on a later page on narrow phones.
            // iOS 27 labels the pager "Next Page", earlier releases "Forward".
            let next = app.buttons.matching(NSPredicate(format: "label IN {'Forward', 'Next Page'}")).firstMatch
            for _ in 0..<3 where !addNote.waitForExistence(timeout: 2) {
                XCTAssertTrue(next.waitForExistence(timeout: 5))
                next.tap()
            }
            XCTAssertTrue(addNote.waitForExistence(timeout: 5))
            addNote.tap()
            try assertBackground(paper, on: app.staticTexts["Add Note"])
            capture("\(theme)-add-note")
            app.buttons["Cancel"].tap()

            try startAlignment(expectedPaper: paper)
            try assertBackground(paper, on: app.staticTexts["alignment.progress"])
            capture("\(theme)-alignment")
            app.buttons["alignment.cancel"].tap()
            XCTAssertFalse(app.buttons["alignment.readerPill"].exists)
            app.terminate()
        }
    }

    func testFileActionsOpenFromTheReaderOptions() throws {
        try checkFileActions(appAppearance: "light")
    }

    func testFileActionsOpenWhileMatchingTheReadingTheme() throws {
        try checkFileActions(appAppearance: "readingTheme")
    }

    private func checkFileActions(appAppearance: String) throws {
        try launchReader(theme: "midnight", appAppearance: appAppearance, seconds: 30)
        for action in ["Replace audiobook…", "Import sync backup"] {
            showControls()
            app.buttons["Reader options"].tap()
            let option = app.buttons[action]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            let browse = app.descendants(matching: .any)["Browse"].firstMatch
            XCTAssertTrue(browse.waitForExistence(timeout: 20))
            let panel = action.hasPrefix("Replace") ? "native-audio-import" : "native-sync-import"
            capture("\(panel)-\(appAppearance)")
            let cancel = app.buttons["Cancel"]
            let close = app.buttons["Close"]
            if cancel.isHittable {
                cancel.tap()
            } else {
                XCTAssertTrue(close.isHittable)
                close.tap()
            }
            XCTAssertTrue(browse.waitForNonExistence(timeout: 5))
        }

        showControls()
        app.buttons["Reader options"].tap()
        let export = app.buttons["Export sync backup"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Copy"].firstMatch.waitForExistence(timeout: 20))
        capture("native-sync-export-\(appAppearance)")
    }

    /// The progress covers the reader and the library: VoiceOver and Full
    /// Keyboard Access must not act on what is under it either.
    func testAlignmentProgressHidesWhatItCoversFromAssistiveTech() throws {
        try launchReader(theme: "paper", seconds: 60)
        try startAlignment()
        defer { cancelAlignment() }
        // A pushed reader stays in the accessibility tree, dimmed.
        for control in ["Reader options", "Library", "Play"] {
            let button = app.buttons[control].firstMatch
            XCTAssertFalse(button.exists && button.isEnabled, "\(control) should not take actions under the progress")
        }
        app.buttons["alignment.background"].tap()
        showControls()
        app.buttons["Library"].tap()
        let badge = app.buttons["alignment.libraryBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        badge.tap()
        XCTAssertTrue(app.staticTexts["alignment.progress"].waitForExistence(timeout: 5))
        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
        XCTAssertFalse(card.exists, "The library's books should be hidden under the progress")
        let settings = app.buttons["library.settings"]
        XCTAssertFalse(settings.exists && settings.isEnabled, "The library's toolbar should not take actions under the progress")
        app.buttons["alignment.background"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        showControls()
    }

    private func launchReader(theme: String, appAppearance: String = "light", seconds: Int) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = [
            "-inkandecho.reader.theme", theme,
            "-inkandecho.reader.customColors", "D9D2F0:21173F:513A75",
            "-inkandecho.theme", appAppearance,
            "-inkandecho.paginated", "NO"
        ]
        app.launchEnvironment["ECHOLEAF_TEST_ALIGNMENT_SECONDS"] = String(seconds)
        app.launch()

        let next = app.buttons["Continue"]
        let installedDemo = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
        if !next.waitForExistence(timeout: 3), app.buttons["library.settings"].isHittable,
           !installedDemo.waitForExistence(timeout: 3) {
            // Another run removed the demo: the welcome installs it again.
            app.terminate()
            app.launchArguments += ["-inkandecho.hasCompletedOnboarding", "NO"]
            app.launch()
        }
        if next.waitForExistence(timeout: 3) {
            for _ in 0..<3 { next.tap() }
            let demo = app.buttons["Try it with a demo book"]
            XCTAssertTrue(demo.waitForExistence(timeout: 5))
            demo.tap()
        } else if app.buttons["library.settings"].isHittable {
            let demo = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
            XCTAssertTrue(demo.waitForExistence(timeout: 5))
            demo.tap()
        }
        showControls()
        // An earlier run may have left an alignment paused on the demo.
        cancelAlignment()
    }

    /// Cancels a running or paused alignment from the reader's pill.
    private func cancelAlignment() {
        let pill = app.buttons["alignment.readerPill"]
        guard pill.waitForExistence(timeout: 2) else { return }
        pill.tap()
        let cancel = app.buttons["alignment.cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(pill.waitForNonExistence(timeout: 5), "The alignment should stop")
    }

    private func showControls() {
        let options = app.buttons["Reader options"]
        let hittable = NSPredicate { _, _ in options.isHittable }
        func waitForOptions() -> Bool {
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: nil)], timeout: 2) == .completed
        }
        // The controls show on open. Each tap toggles them, so wait after
        // each one instead of tapping them away again.
        for _ in 0..<3 where !waitForOptions() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.74)).tap()
        }
        XCTAssertTrue(options.isHittable)
    }

    private func startAlignment(expectedPaper: Int? = nil) throws {
        showControls()
        app.buttons["Reader options"].tap()
        let align = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Re-align' OR label == 'Align audio'")).firstMatch
        XCTAssertTrue(align.waitForExistence(timeout: 5))
        align.tap()
        // The fixture simulator never has the Whisper model, so a first
        // align or re-align asks to download it. A cached model asks only
        // before re-aligning.
        let confirmation = app.staticTexts.matching(NSPredicate(
            format: "label == 'Re-align audio?' OR label ENDSWITH 'Download now?'"
        )).firstMatch
        if confirmation.waitForExistence(timeout: 2) {
            if let expectedPaper { try assertBackground(expectedPaper, on: confirmation) }
            app.buttons["reader.dialog.confirm"].tap()
        }
        XCTAssertTrue(app.staticTexts["alignment.progress"].waitForExistence(timeout: 5))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension XCTestCase {
    @MainActor
    func assertBackground(
        _ rgb: Int, on element: XCUIElement, minimumFraction: Double = 0.10,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let image = try XCTUnwrap(UIImage(data: element.screenshot().pngRepresentation)?.cgImage)
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let matches = try pixels.withUnsafeMutableBytes { bytes -> Int in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            let components = [rgb >> 16, (rgb >> 8) & 255, rgb & 255]
            return stride(from: 0, to: bytes.count, by: 4).count { offset in
                components.indices.allSatisfy { abs(Int(bytes[offset + $0]) - components[$0]) <= 3 }
            }
        }
        XCTAssertGreaterThan(
            Double(matches) / Double(size * size), minimumFraction,
            "Expected themed paper behind \(element.label)", file: file, line: line
        )
    }
}
