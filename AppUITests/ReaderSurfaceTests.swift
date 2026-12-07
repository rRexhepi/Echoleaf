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
        pill.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        background.tap()
        showControls()
        app.buttons["Library"].tap()

        let badge = app.buttons["alignment.libraryBadge"]
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        badge.tap()
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        background.tap()

        let result = app.descendants(matching: .any).matching(identifier: "alignment.result")
        XCTAssertTrue(result.firstMatch.waitForExistence(timeout: 35))
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(result.firstMatch.label.contains("Alignment complete"))
        XCTAssertFalse(badge.exists)
        app.buttons["Dismiss alignment result"].tap()
        XCTAssertFalse(result.firstMatch.exists)
    }

    func testBookSurfacesUseMidnightSageAndCustomPaper() throws {
        for (theme, paper) in [("midnight", 0x14243E), ("sage", 0xE0EADB), ("custom", 0xD9D2F0)] {
            try launchReader(theme: theme, seconds: 60)
            let options = app.buttons["Reader options"]
            options.tap()
            try assertBackground(paper, on: app.buttons["All annotations"])
            app.buttons["All annotations"].tap()
            let annotations = app.staticTexts["Annotations"]
            XCTAssertTrue(annotations.waitForExistence(timeout: 5))
            try assertBackground(paper, on: annotations)
            app.buttons["Done"].tap()

            showControls()
            app.buttons["Contents"].tap()
            try assertBackground(paper, on: app.staticTexts["reader.contents.title"])
            let chapter = app.buttons["reader.chapter.0"]
            XCTAssertTrue(chapter.waitForExistence(timeout: 5))
            chapter.tap()

            XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.38)).press(forDuration: 0.85)
            let addNote = app.descendants(matching: .any)["Add Note…"].firstMatch
            let nextPage = app.buttons["Next Page"].firstMatch
            for _ in 0..<3 {
                if addNote.isHittable { break }
                if nextPage.waitForExistence(timeout: 2) { nextPage.tap() }
            }
            XCTAssertTrue(addNote.waitForExistence(timeout: 5))
            addNote.tap()
            try assertBackground(paper, on: app.staticTexts["Add Note"])
            app.buttons["Cancel"].tap()

            try startAlignment(expectedPaper: paper)
            try assertBackground(paper, on: app.staticTexts["alignment.progress"])
            app.buttons["alignment.cancel"].tap()
            XCTAssertFalse(app.buttons["alignment.readerPill"].exists)
            app.terminate()
        }
    }

    func testFileActionsOpenFromTheReaderOptions() throws {
        try launchReader(theme: "midnight", seconds: 30)
        for action in ["Replace audiobook…", "Import sync backup"] {
            showControls()
            app.buttons["Reader options"].tap()
            let option = app.buttons[action]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            let cancel = app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 5))
            cancel.tap()
        }

        showControls()
        app.buttons["Reader options"].tap()
        let export = app.buttons["Export sync backup"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()
        XCTAssertTrue(app.descendants(matching: .any)["Copy"].firstMatch.waitForExistence(timeout: 10))
    }

    private func launchReader(theme: String, seconds: Int) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = [
            "-inkandecho.reader.theme", theme,
            "-inkandecho.reader.customColors", "D9D2F0:21173F:513A75",
            "-inkandecho.theme", "light",
            "-inkandecho.reader.paginated", "NO"
        ]
        app.launchEnvironment["ECHOLEAF_TEST_ALIGNMENT_SECONDS"] = String(seconds)
        app.launch()

        let next = app.buttons["Continue"]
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
    }

    private func showControls() {
        let options = app.buttons["Reader options"]
        for _ in 0..<4 {
            if options.isHittable { break }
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
        let confirmation = app.staticTexts["Re-align audio?"]
        if confirmation.waitForExistence(timeout: 2) {
            if let expectedPaper { try assertBackground(expectedPaper, on: confirmation) }
            app.buttons["reader.dialog.confirm"].tap()
        }
        XCTAssertTrue(app.staticTexts["alignment.progress"].waitForExistence(timeout: 5))
    }

    private func assertBackground(_ rgb: Int, on element: XCUIElement) throws {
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
        XCTAssertGreaterThan(matches, size * size / 10, "Expected themed paper behind \(element.label)")
    }
}
