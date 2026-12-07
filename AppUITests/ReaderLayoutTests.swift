import UIKit
import XCTest

@MainActor
final class ReaderLayoutTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    /// The software keyboard only appears on a simulator that has not received
    /// synthesized hardware keys since it booted. Reboot it before trusting a pass.
    func testPlayerMenusOpenWithoutAKeyboard() throws {
        launchReader(theme: "paper")
        for (menu, item) in [("Playback speed", "1.5×"), ("Read-along", "Sentence"), ("Sleep timer", "End of chapter")] {
            let button = app.buttons[menu]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
            XCTAssertTrue(app.buttons[item].firstMatch.waitForExistence(timeout: 5), menu)
            // The keyboard animates in after the menu, so give it time to arrive.
            XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 3), menu)
            capture("menu-\(menu)")
            if menu != "Sleep timer" {
                app.buttons[item].firstMatch.tap()
                showControls()
            }
        }
        for choice in ["Off", "15 min", "30 min", "45 min", "60 min", "End of chapter"] {
            XCTAssertTrue(app.buttons[choice].isHittable, choice)
        }
    }

    func testExpandedPlayerHidesThePageBehindIt() throws {
        for theme in ["paper", "midnight"] {
            launchReader(theme: theme)
            XCTAssertTrue(app.buttons["Sleep timer"].waitForExistence(timeout: 10))
            capture("player-\(theme)")
            app.terminate()
        }
    }

    func testPageLaysOutBesideTheNotesSidebar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        for size in [14, 19, 30] {
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                XCUIDevice.shared.orientation = orientation
                launchReader(theme: "paper", size: size)
                let noteButtons = addNoteIfNeeded()
                showControls()
                let notes = app.buttons["Notes"].firstMatch
                XCTAssertTrue(notes.waitForExistence(timeout: 5))
                notes.tap()
                let name = "notes-\(size)pt-\(orientation == .portrait ? "portrait" : "landscape")"
                // Repagination follows the sidebar after a short delay.
                Thread.sleep(forTimeInterval: 2)
                capture(name)
                // The 52 pt rail, its rule and the 252 pt sidebar.
                let sidebarEdge: CGFloat = 305
                let pageTexts = app.textViews.allElementsBoundByIndex.filter(\.isHittable)
                XCTAssertFalse(pageTexts.isEmpty, name)
                for text in pageTexts {
                    XCTAssertGreaterThanOrEqual(text.frame.minX, sidebarEdge, name)
                }
                // The sidebar row carries the same label. The margin marker is the small one.
                let markers = noteButtons.allElementsBoundByIndex.filter { $0.frame.width < 40 && $0.isHittable }
                XCTAssertFalse(markers.isEmpty, name)
                for icon in markers {
                    XCTAssertGreaterThanOrEqual(icon.frame.minX, sidebarEdge, name)
                }
                app.terminate()
            }
        }
    }

    private func launchReader(theme: String, size: Int? = nil) {
        app.launchArguments = [
            "-inkandecho.reader.theme", theme,
            "-inkandecho.theme", "readingTheme",
            "-inkandecho.paginated", "YES"
        ]
        if let size { app.launchArguments += ["-inkandecho.reader.size", String(size)] }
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
        openTextPage()
    }

    /// The demo opens on its cover. Layout checks need a page of text.
    private func openTextPage() {
        app.buttons["Contents"].tap()
        let chapter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reader.chapter.'"))
        XCTAssertTrue(chapter.firstMatch.waitForExistence(timeout: 5))
        chapter.element(boundBy: chapter.count - 1).tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        showControls()
        // On iPad the contents are a sidebar that stays open after a jump.
        if chapter.firstMatch.exists { app.buttons["Contents"].tap() }
    }

    private func showControls() {
        let options = app.buttons["Reader options"]
        _ = options.waitForExistence(timeout: 3)
        for _ in 0..<4 {
            if options.isHittable { break }
            // Below the cover, which takes taps itself and is taller on iPad.
            let belowCover = UIDevice.current.userInterfaceIdiom == .pad ? 0.89 : 0.78
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: belowCover)).tap()
            _ = options.waitForExistence(timeout: 2)
        }
        XCTAssertTrue(options.isHittable)
        let switchAudio = app.buttons["Play this audiobook"]
        if switchAudio.exists { switchAudio.tap() }
    }

    /// Returns every button labelled with the note, adding the note on first use.
    private func addNoteIfNeeded() -> XCUIElementQuery {
        let note = "Remember this garden."
        let buttons = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", note))
        if buttons.firstMatch.waitForExistence(timeout: 2) { return buttons }
        // By position: page curl keeps hidden copies of the text views.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.25)).press(forDuration: 0.9)
        let addNote = app.descendants(matching: .any)["Add Note…"].firstMatch
        XCTAssertTrue(addNote.waitForExistence(timeout: 5))
        addNote.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Your note'")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(note)
        app.buttons["Save"].tap()
        XCTAssertTrue(buttons.firstMatch.waitForExistence(timeout: 5))
        return buttons
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
