import UIKit
import XCTest

@MainActor
final class ReaderLayoutTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    func testLargeLibraryTitleIsDrawnOnColdLaunch() throws {
        for (appearance, theme) in [("readingTheme", "paper"), ("readingTheme", "midnight"),
                                    ("light", "paper"), ("dark", "paper"), ("matchDevice", "paper")] {
            app.launchArguments = [
                "-inkandecho.hasCompletedOnboarding", "YES",
                "-inkandecho.didMigratePalimpsest", "YES",
                "-inkandecho.lastOpenedBookID", "library",
                "-inkandecho.theme", appearance,
                "-inkandecho.reader.theme", theme,
            ]
            app.launch()
            let title = app.navigationBars.staticTexts["Library"]
            XCTAssertTrue(title.waitForExistence(timeout: 8))
            XCTAssertGreaterThan(title.frame.height, 30, "The Library should open with a large title")
            let screenshot = XCUIScreen.main.screenshot()
            let titleInk = try colorVariation(in: title.frame.insetBy(dx: 2, dy: 4), image: screenshot.image)
            XCTAssertGreaterThan(titleInk, 60, "Library title must be drawn for \(appearance)/\(theme)")
            app.terminate()
        }
    }

    func testPlayerMenusOpenWithoutAKeyboard() throws {
        launchReader(theme: "paper")
        try requireSoftwareKeyboard()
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
            try assertBlankBesideTransport()
            app.terminate()
        }
    }

    func testDuoExpandedPlayerOverlaysTheSpreadWithoutRepaginating() throws {
        defer { app.terminate() }
        let readingPage = try launchDuoSpread()
        let sleep = app.buttons["Sleep timer"]
        let scrubbers = app.descendants(matching: .any).matching(identifier: "Audiobook position")
        let progress = app.buttons["reader.progress"]
        let viewport = readingPage.frame

        func paragraphs() -> [ParagraphFrame] {
            readingPage.textViews.allElementsBoundByIndex.compactMap { textView in
                guard let value = textView.value as? String, !value.isEmpty else { return nil }
                let frame = textView.frame
                guard !frame.isEmpty, frame.minX >= viewport.minX, frame.maxX <= viewport.maxX,
                      frame.maxX < viewport.midX || frame.minX > viewport.midX else { return nil }
                return ParagraphFrame(text: value, frame: frame)
            }
        }

        // A cover or end filler can leave one leaf without text.
        let initial = paragraphs()
        let hasLeft = initial.contains { $0.frame.midX < viewport.midX }
        let hasRight = initial.contains { $0.frame.midX > viewport.midX }
        if !hasLeft || !hasRight {
            turnDuoPage(readingPage, forward: !hasLeft)
        }

        func settledSpread(expanded: Bool) -> [ParagraphFrame] {
            // UIKit can expose the incoming text before the page turn finishes.
            var previous: [ParagraphFrame] = []
            let settled = NSPredicate { _, _ in
                guard sleep.exists == expanded, !expanded || sleep.isHittable else {
                    previous = []
                    return false
                }
                let current = paragraphs()
                defer { previous = current }
                return current == previous
                    && current.contains { $0.frame.midX < viewport.midX }
                    && current.contains { $0.frame.midX > viewport.midX }
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 8),
                           .completed, "Both leaves should settle with the \(expanded ? "expanded" : "compact") player")
            return previous
        }

        let compactRows = settledSpread(expanded: false)
        for label in ["Play", "Pause", "Back 15 seconds", "Forward 15 seconds", "Show audio controls"] {
            XCTAssertFalse(app.buttons[label].exists, "Collapsed measurement exposed \(label)")
        }
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        let readingPosition = progress.label
        let leftRows = compactRows.filter { $0.frame.midX < viewport.midX }
        let leftBottom = try XCTUnwrap(leftRows.map(\.frame.maxY).max())
        let rightBottom = try XCTUnwrap(compactRows.filter { $0.frame.midX > viewport.midX }.map(\.frame.maxY).max())
        for bottom in [leftBottom, rightBottom] {
            XCTAssertLessThan(viewport.maxY - bottom, 125, "Text should extend near the bottom of each leaf")
        }
        // The left leaf stays interactive when the player opens over the right.
        let paragraph = try XCTUnwrap(leftRows.last?.frame)
        let textTap = readingPage.coordinate(withNormalizedOffset: CGVector(
            dx: (paragraph.midX - viewport.minX) / viewport.width,
            dy: (paragraph.midY - viewport.minY) / viewport.height
        ))
        textTap.tap()
        let expandedRows = settledSpread(expanded: true)
        XCTAssertEqual(app.buttons.matching(identifier: "Play").count, 1)
        XCTAssertFalse(app.buttons["Show audio controls"].exists)
        let scrubber = try XCTUnwrap(scrubbers.allElementsBoundByIndex.first(where: \.isHittable))
        let deckTop = scrubber.frame.minY - 8 // The stacked panel's top padding.
        capture("duo-expanded-overlay")
        XCTAssertGreaterThan(scrubber.frame.minX, viewport.midX, "The player should be on the right leaf")
        XCTAssertGreaterThan(rightBottom, deckTop, "The deck should overlay right-leaf text")
        XCTAssertEqual(expandedRows, compactRows, "Opening the deck must preserve both leaves' text and frames")
        XCTAssertEqual(progress.label, readingPosition)
        textTap.tap()
        let restoredRows = settledSpread(expanded: false)
        XCTAssertEqual(restoredRows, compactRows, "Closing the player must preserve both leaves' text and frames")
        XCTAssertEqual(progress.label, readingPosition)
        capture("duo-collapsed-clearance")
    }

    func testDuoCurlsInBothDirections() throws {
        defer { app.terminate() }
        let readingPage = try launchDuoSpread()

        func visibleText() -> [String] {
            readingPage.textViews.allElementsBoundByIndex.compactMap { $0.value as? String }
        }

        let original = visibleText()
        let changed = NSPredicate { _, _ in
            let next = visibleText()
            return !next.isEmpty && next != original
        }
        func waitsForNewSpread() -> Bool {
            XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 5) == .completed
        }
        turnDuoPage(readingPage, forward: true)
        let turnedForward = waitsForNewSpread()
        if !turnedForward {
            // The demo may have been left on its last spread on a prior run.
            turnDuoPage(readingPage, forward: false)
            XCTAssertTrue(waitsForNewSpread(), "A curl should reveal the neighboring spread")
        }
        capture(turnedForward ? "duo-forward-curl-landing" : "duo-backward-curl-landing")

        turnDuoPage(readingPage, forward: !turnedForward)
        let restored = NSPredicate { _, _ in visibleText() == original }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: nil)], timeout: 8),
                       .completed, "Turning in the opposite direction should restore the original spread")
        capture(turnedForward ? "duo-backward-curl-landing" : "duo-forward-curl-landing")
    }

    private func launchDuoSpread() throws -> XCUIElement {
        let injectSpine = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .landscapeLeft
        launchReader(theme: "paper", size: injectSpine ? 23 : 18,
                     duoPose: injectSpine ? "book" : nil, openChapter: false)
        try XCTSkipUnless(injectSpine || app.windows.firstMatch.frame.width >= 900,
                          "Requires iPhone Duo in landscape on the inner display, or an iPad")
        let readingPage = app.otherElements["Reading page"]
        XCTAssertTrue(readingPage.textViews.firstMatch.waitForExistence(timeout: 10))
        return readingPage
    }

    private func turnDuoPage(_ readingPage: XCUIElement, forward: Bool) {
        if UIDevice.current.userInterfaceIdiom == .pad {
            let footer = app.buttons["reader.progress"]
            XCTAssertTrue(footer.waitForExistence(timeout: 5))
            let viewport = readingPage.frame
            // The footer follows the right leaf, with 31 points of padding.
            let x = forward ? footer.frame.maxX + 20 : viewport.minX + 10
            let edge = (x - viewport.minX) / viewport.width
            readingPage.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.38)).tap()
        } else {
            app.typeKey(forward ? XCUIKeyboardKey.rightArrow : .leftArrow, modifierFlags: [])
        }
    }

    private struct ParagraphFrame: Equatable {
        let text: String
        let frame: CGRect
    }

    func testParchmentTitleBarHidesScrolledText() throws {
        try assertTitleBarHidesScrolledText(theme: "paper")
    }

    func testMidnightTitleBarHidesScrolledText() throws {
        try assertTitleBarHidesScrolledText(theme: "midnight")
    }

    func testParchmentCollapsedRailHidesPageText() throws {
        try assertCollapsedRailHidesPageText(theme: "paper")
    }

    func testMidnightCollapsedRailHidesPageText() throws {
        try assertCollapsedRailHidesPageText(theme: "midnight")
    }

    private func assertCollapsedRailHidesPageText(theme: String) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        // A spread with narrow margins places the left leaf under the rail.
        launchReader(theme: theme, size: 24, narrowMargins: true)
        let notes = app.buttons.matching(NSPredicate(format: "label == 'Notes'")).firstMatch
        XCTAssertTrue(notes.isHittable)
        let icon = notes.frame
        // The rail ends four points past its 44 pt buttons. Stay clear of its
        // divider and the icons, which can add contrast independently of text.
        let strip = CGRect(x: icon.maxX - 12, y: icon.maxY + 8, width: 14, height: 240)
        func paragraphUnderRail() -> XCUIElement? {
            app.textViews.allElementsBoundByIndex.first { $0.isHittable && $0.frame.intersects(strip) }
        }
        if paragraphUnderRail() == nil {
            // The first spread has the cover on the left.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.985, dy: 0.46)).tap()
        }
        // UIKit can expose the incoming leaf before the curl finishes drawing.
        var previousParagraph: (String, CGRect)?
        let settled = NSPredicate { _, _ in
            guard let paragraph = paragraphUnderRail() else {
                previousParagraph = nil
                return false
            }
            let current = (paragraph.label, paragraph.frame)
            defer { previousParagraph = current }
            return previousParagraph.map { $0 == current } ?? false
        }
        let settledExpectation = XCTNSPredicateExpectation(predicate: settled, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settledExpectation], timeout: 5), .completed,
                       "The page under the collapsed rail should finish turning")
        let paragraph = try XCTUnwrap(paragraphUnderRail(), "A page paragraph must extend under the collapsed rail")
        let paragraphFrame = paragraph.frame
        let covered = XCUIScreen.main.screenshot()
        capture("rail-\(theme)", screenshot: covered)

        paragraph.tap()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 3))
        XCTAssertEqual(paragraph.frame, paragraphFrame, "Hiding the rail should keep the text in place")
        let exposed = XCUIScreen.main.screenshot()
        capture("rail-\(theme)-uncovered", screenshot: exposed)
        XCTAssertGreaterThan(try colorVariation(in: strip, image: exposed.image), 100,
                             "The uncovered reference must show text beneath the sampled strip")
        XCTAssertLessThanOrEqual(try colorVariation(in: strip, image: covered.image), 3,
                                 "Page text shows through the collapsed rail")
    }

    private func assertTitleBarHidesScrolledText(theme: String) throws {
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Open a chapter in paginated mode so a clean iPad resumes on text.
            launchReader(theme: theme)
        }
        launchReader(theme: theme, paginated: false)
        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.exists)
        let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.67))
        let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        let options = app.buttons["Reader options"]
        XCTAssertTrue(options.isHittable)
        let bar = options.frame
        let width = scroll.frame.width
        // Sample above and below the centered title and buttons, inside the text column.
        let strips = [bar.minY + 1, bar.maxY - 9].map { y in
            CGRect(x: width / 4, y: y, width: width / 2, height: 8)
        }
        let covered = XCUIScreen.main.screenshot()
        capture("titlebar-\(theme)", screenshot: covered)

        let paragraph = try XCTUnwrap(scroll.textViews.allElementsBoundByIndex.first(where: \.isHittable))
        let paragraphFrame = paragraph.frame
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 3))
        XCTAssertEqual(paragraph.frame, paragraphFrame, "Hiding the controls should keep the text in place")
        let exposed = XCUIScreen.main.screenshot()
        capture("titlebar-\(theme)-uncovered", screenshot: exposed)
        // At 5% bleed-through, this contrast exceeds the 3-point tolerance.
        let stripsWithText = try strips.filter { try colorVariation(in: $0, image: exposed.image) > 100 }
        XCTAssertFalse(stripsWithText.isEmpty, "The uncovered reference must show text beneath a sampled strip")
        for strip in stripsWithText {
            XCTAssertLessThanOrEqual(try colorVariation(in: strip, image: covered.image), 3,
                                     "Page text shows through the title bar")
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
                // The 52 pt rail, its rule and the 252 pt sidebar.
                let sidebarEdge: CGFloat = 305
                assertPageBesideSidebar(edge: sidebarEdge, name: name)

                // The new page boundaries can move the note off the current page.
                let sidebarNote = try XCTUnwrap(noteButtons.allElementsBoundByIndex.first {
                    $0.frame.width >= 40 && $0.isHittable
                }, name)
                sidebarNote.tap()
                let marginNotes = noteButtons.matching(NSPredicate(format: "label BEGINSWITH 'Note: '"))
                XCTAssertTrue(marginNotes.firstMatch.waitForExistence(timeout: 5), name)
                let markers = marginNotes.allElementsBoundByIndex.filter { $0.frame.width < 40 && $0.isHittable }
                XCTAssertFalse(markers.isEmpty, name)
                for icon in markers {
                    XCTAssertGreaterThanOrEqual(icon.frame.minX, sidebarEdge, name)
                }
                assertPageBesideSidebar(edge: sidebarEdge, name: name)
                capture(name)
                if orientation == .landscapeLeft {
                    let progress = app.buttons.matching(NSPredicate(format: "label CONTAINS 'min left in chapter'")).firstMatch
                    let beforeTurn = progress.label
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.4))
                        .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.4)))
                    Thread.sleep(forTimeInterval: 2)
                    XCTAssertNotEqual(progress.label, beforeTurn, name)
                    capture(name + "-turned")
                    assertPageBesideSidebar(edge: sidebarEdge, name: name + "-turned")
                }
                app.terminate()
            }
        }
    }

    private func assertPageBesideSidebar(edge: CGFloat, name: String) {
        let pageTexts = app.textViews.allElementsBoundByIndex.filter(\.isHittable)
        XCTAssertFalse(pageTexts.isEmpty, name)
        for text in pageTexts {
            XCTAssertGreaterThanOrEqual(text.frame.minX, edge, name)
        }
    }

    private func launchReader(
        theme: String, size: Int? = nil, paginated: Bool = true, narrowMargins: Bool = false,
        duoPose: String? = nil, openChapter: Bool = true
    ) {
        app.launchArguments = [
            "-inkandecho.reader.theme", theme,
            "-inkandecho.theme", "readingTheme",
            "-inkandecho.paginated", paginated ? "YES" : "NO"
        ]
        if let size { app.launchArguments += ["-inkandecho.reader.size", String(size)] }
        if narrowMargins { app.launchArguments += ["-inkandecho.reader.margins", "narrow"] }
        if let duoPose { app.launchArguments += ["-debugDuoPose", duoPose] }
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
        if openChapter {
            showControls()
            openTextPage()
        }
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
        let audioControls = app.buttons["Show audio controls"]
        // Only the expanded player has a Sleep timer. On iPad its Play button
        // sits where the below-cover tap lands.
        let expandedPlayer = app.buttons["Sleep timer"]
        _ = options.waitForExistence(timeout: 3)
        for _ in 0..<4 {
            if options.isHittable { break }
            if expandedPlayer.exists {
                // The player expands with the controls, so another tap would
                // only hide them again. A seated player stays up without them.
                if !options.exists, let paragraph = app.textViews.allElementsBoundByIndex.first(where: \.isHittable) {
                    paragraph.tap()
                }
            } else if audioControls.isHittable {
                audioControls.tap()
            } else if let paragraph = app.textViews.allElementsBoundByIndex.first(where: \.isHittable) {
                paragraph.tap()
            } else if let belowCover = clearTapBelowCover(options: options, expandedPlayer: expandedPlayer) {
                belowCover.tap()
            }
            let hittable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: options)
            _ = XCTWaiter.wait(for: [hittable], timeout: 2)
        }
        XCTAssertTrue(options.isHittable)
        let switchAudio = app.buttons["Play this audiobook"]
        if !expandedPlayer.exists && switchAudio.exists && switchAudio.isHittable {
            switchAudio.tap()
        }
    }

    /// The point below the cover, which takes taps itself and is taller on iPad,
    /// or nil unless the snapshot shows that no player control is there. The
    /// player expands only with the controls, or stays up while seated.
    private func clearTapBelowCover(options: XCUIElement, expandedPlayer: XCUIElement) -> XCUICoordinate? {
        let readingPage = app.otherElements["Reading page"]
        // An incomplete snapshot can drop the controls too, so require the page's content.
        guard readingPage.exists, readingPage.images.count + readingPage.textViews.count > 0,
              !options.exists, !expandedPlayer.exists else { return nil }
        let below = UIDevice.current.userInterfaceIdiom == .pad ? 0.89 : 0.78
        let frame = app.frame
        let point = CGPoint(x: frame.minX + frame.width * 0.5, y: frame.minY + frame.height * below)
        let scrubbers = app.descendants(matching: .any).matching(identifier: "Audiobook position")
        let controls = app.buttons.allElementsBoundByIndex + scrubbers.allElementsBoundByIndex
        guard !controls.contains(where: { $0.frame.contains(point) }) else { return nil }
        return app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: below))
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

    /// A simulator that has received hardware keys never shows the software
    /// keyboard, which would let the menu checks pass for the wrong reason.
    private func requireSoftwareKeyboard() throws {
        // A body paragraph, below the chapter's heading and byline.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45)).press(forDuration: 0.9)
        let addNote = app.descendants(matching: .any)["Add Note…"].firstMatch
        // The iPhone edit menu is paged: its arrow sits just past the last item shown.
        let highlight = app.descendants(matching: .any)["Highlight"].firstMatch
        if !addNote.waitForExistence(timeout: 3), highlight.exists {
            highlight.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: 24, dy: 0)).tap()
        }
        XCTAssertTrue(addNote.waitForExistence(timeout: 5))
        addNote.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "placeholderValue == 'Your note'")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        let appeared = app.keyboards.firstMatch.waitForExistence(timeout: 5)
        app.buttons["Cancel"].tap()
        try XCTSkipUnless(appeared, "No software keyboard here. Reboot the simulator and run again.")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        showControls()
    }

    /// The strip left of the transport buttons holds no controls, so page text
    /// showing through the player is the only thing that could vary there.
    private func assertBlankBesideTransport() throws {
        let back = app.buttons["Back 15 seconds"]
        XCTAssertTrue(back.isHittable)
        let area = CGRect(x: 4, y: back.frame.minY, width: back.frame.minX - 12, height: back.frame.height)
        XCTAssertLessThanOrEqual(try colorVariation(in: area, image: XCUIScreen.main.screenshot().image), 3,
                                 "Page text shows through the player")
    }

    private func colorVariation(in area: CGRect, image: UIImage) throws -> Int {
        let scale = image.scale
        let raster: UIImage
        if image.imageOrientation == .up {
            raster = image
        } else {
            // Landscape screenshots can store portrait pixels with an orientation tag.
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            raster = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                image.draw(at: .zero)
            }
        }
        let crop = try XCTUnwrap(raster.cgImage?.cropping(to: area.applying(.init(scaleX: scale, y: scale))))
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: crop.width, height: crop.height, bitsPerComponent: 8,
                bytesPerRow: crop.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        }
        let ranges = (0..<3).map { channel in
            let values = stride(from: channel, to: pixels.count, by: 4).map { Int(pixels[$0]) }
            return values.max()! - values.min()!
        }
        return ranges.max()!
    }

    private func capture(_ name: String, screenshot: XCUIScreenshot? = nil) {
        let attachment = XCTAttachment(screenshot: screenshot ?? XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
