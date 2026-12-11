import UIKit
import XCTest

@MainActor
final class ReaderLayoutTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
        // Never rotate under a reader a failed test left open: a page
        // controller holding no view controllers aborts when rotated.
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        // A failure stops the test before its own `defer` runs.
        app.terminate()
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
        // Start from the chapter's opening so full pages follow, whatever
        // place an earlier run left the demo at.
        let readingPage = try launchDuoSpread(openLastChapter: true)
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

        // Right-leaf rows the player covers, or runs across. Rows within a
        // few points of the deck's estimated top are left out of both.
        func isCovered(_ row: ParagraphFrame, from top: CGFloat) -> Bool {
            row.frame.midX > viewport.midX && row.frame.minY >= top + 12
        }
        func isCrossing(_ row: ParagraphFrame, at top: CGFloat) -> Bool {
            row.frame.midX > viewport.midX && row.frame.minY < top - 12 && row.frame.maxY > top + 12
        }

        // The controls show when a book opens; the compact player needs
        // them hidden, and with them showing a backward edge tap lands on
        // the rail.
        hideControls(readingPage)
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
            // Generous: each poll reads every text view, and XCUITest polls slowly.
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: nil)], timeout: 20),
                           .completed, "Both leaves should settle with the \(expanded ? "expanded" : "compact") player")
            return previous
        }

        // Find a spread whose right-leaf text runs under the open player:
        // a chapter's short last page leaves room above it.
        var compactRows: [ParagraphFrame] = []
        var expandedRows: [ParagraphFrame] = []
        var deckTop: CGFloat = 0
        var textTap = readingPage.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.4))
        var leftBottom: CGFloat = 0
        var rightBottom: CGFloat = 0
        var readingPosition = ""
        var scrubber: XCUIElement?
        for attempt in 0..<5 {
            if attempt > 0 {
                textTap.tap()
                _ = settledSpread(expanded: false)
                // Toward the middle of the book: its last page is short.
                let percent = Int(progress.label.split(separator: " ").last { $0.hasSuffix("%") }?.dropLast() ?? "0") ?? 0
                turnDuoPage(readingPage, forward: percent < 50)
                Thread.sleep(forTimeInterval: 1.2)
            }
            compactRows = settledSpread(expanded: false)
            for label in ["Play", "Pause", "Back 15 seconds", "Forward 15 seconds", "Show audio controls"] {
                XCTAssertFalse(app.buttons[label].exists, "Collapsed measurement exposed \(label)")
            }
            XCTAssertTrue(progress.waitForExistence(timeout: 5))
            readingPosition = progress.label
            let leftRows = compactRows.filter { $0.frame.midX < viewport.midX }
            leftBottom = try XCTUnwrap(leftRows.map(\.frame.maxY).max())
            rightBottom = try XCTUnwrap(compactRows.filter { $0.frame.midX > viewport.midX }.map(\.frame.maxY).max())
            // The left leaf stays interactive when the player opens over the right.
            let paragraph = try XCTUnwrap(leftRows.last?.frame)
            textTap = readingPage.coordinate(withNormalizedOffset: CGVector(
                dx: (paragraph.midX - viewport.minX) / viewport.width,
                dy: (paragraph.midY - viewport.minY) / viewport.height
            ))
            textTap.tap()
            expandedRows = settledSpread(expanded: true)
            scrubber = scrubbers.allElementsBoundByIndex.first(where: \.isHittable)
            deckTop = (scrubber?.frame.minY ?? 0) - 8 // The stacked panel's top padding.
            let top = deckTop
            print("Overlay attempt \(attempt): \(readingPosition), right leaf to \(rightBottom), deck from \(top)")
            if compactRows.contains(where: { isCovered($0, from: top) || isCrossing($0, at: top) }) { break }
        }
        XCTAssertEqual(app.buttons.matching(identifier: "Play").count, 1)
        XCTAssertFalse(app.buttons["Show audio controls"].exists)
        let player = try XCTUnwrap(scrubber)
        capture("duo-expanded-overlay")
        XCTAssertGreaterThan(player.frame.minX, viewport.midX, "The player should be on the right leaf")
        XCTAssertGreaterThan(leftBottom, deckTop, "Left-leaf text should extend into the deck's vertical range")
        XCTAssertGreaterThan(rightBottom, deckTop, "The deck should overlay right-leaf text")
        // VoiceOver leaves out what the player covers: a row that starts
        // under it disappears, a row that runs under it is read only down to
        // it, and every other row keeps its text and frame.
        let top = deckTop
        let covered = compactRows.filter { isCovered($0, from: top) }
        let crossing = compactRows.filter { isCrossing($0, at: top) }
        let open = compactRows.filter { $0.frame.midX < viewport.midX || $0.frame.maxY < top - 12 }
        XCTAssertFalse(covered.isEmpty && crossing.isEmpty, "Some right-leaf text should run under the player")
        // XCUITest lists every text view, read or not; VoiceOver reads the
        // labelled element inside it, which a covered row no longer has.
        let readable = (readingPage.textViews.allElementsBoundByIndex + readingPage.staticTexts.allElementsBoundByIndex)
            .filter { !$0.label.isEmpty && !$0.frame.isEmpty }.map(\.frame)
        XCTAssertTrue(covered.allSatisfy { row in !readable.contains { row.frame.insetBy(dx: -1, dy: -1).contains($0) } },
                      "Rows under the player are left out of VoiceOver")
        // A row running under the player stops being a text element, so
        // neither the line rotor nor Read All reaches its covered lines; a
        // plain element reads the lines above the player.
        let plainTexts = readingPage.staticTexts.allElementsBoundByIndex.map(\.label)
        // (XCUITest still lists the text view as a container; the hosted
        // ReaderCoveredTextTests check what VoiceOver gets.)
        for row in crossing {
            XCTAssertTrue(plainTexts.contains { $0.count < row.text.count && !$0.isEmpty && row.text.hasPrefix($0) },
                          "A row running under the player is read only down to it")
        }
        XCTAssertTrue(open.allSatisfy { expandedRows.contains($0) }, "Opening the deck must preserve the visible text and frames")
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
        // The controls show on open and the first turn hides them. Hide them
        // first: the open player leaves the text it covers out of VoiceOver.
        hideControls(readingPage)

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

    /// C17: on the Duo spread a full page's last line ends as far above the
    /// collapsed player capsule as its first line sits below the screen top.
    /// Both leaves share the place, and the capsule's showing moves nothing.
    func testDuoSpreadKeepsEqualSpaceAboveAndBelowTheText() throws {
        // Report every size even when one fails.
        continueAfterFailure = true
        // The iPad stands in with an injected Duo spine.
        for size in [UIDevice.current.userInterfaceIdiom == .pad ? 23 : 18, 14, 32] {
            let readingPage = try launchDuoSpread(size: size, openLastChapter: true)
            let footer = app.buttons["reader.progress"]
            XCTAssertTrue(footer.waitForExistence(timeout: 5))
            // A spread needs 32 characters a line (`canUseReaderSpread`), so
            // at 32 points the Duo shows one page (the iPad stand-in, wider,
            // still shows a spread).
            let viewport = readingPage.frame
            if readingPage.textViews.allElementsBoundByIndex.contains(where: { $0.frame.width > viewport.width / 2 }) {
                print("C17 size \(size): one page, too narrow a line for a spread")
                XCTAssertEqual(size, 32, "Only the largest size leaves too narrow a line for a spread")
                app.terminate()
                continue
            }
            // With the controls showing, a backward edge tap lands on the rail.
            hideControls(readingPage)
            turnDuoSpread(toPercent: 90)
            // The page's top: the screen's top on the Duo, below the status bar on iPad.
            let top = readingPage.frame.minY
            let plain = duoSpreadLines(readingPage, spreads: 4)
            let footerGap = footer.frame.minY - plain.lowestBottom
            print("C17 size \(size) capsule hidden: top inset \(plain.firstTop - top) pt, "
                + "smallest gap to the footer \(footerGap) pt, "
                + "first lines \(plain.firstTops), \(footer.label)")
            capture("duo-spread-\(size)-capsule-hidden")
            XCTAssertEqual((plain.bodyTops.max() ?? 0) - (plain.bodyTops.min() ?? 0), 0, accuracy: 0.5, "First lines stay level")
            // No page ends lower than a full one, whose last line leaves the
            // same space below as above (DuoSpreadTextBoxTests measures that
            // page); a page's own shortfall only adds space below. The iPad
            // stand-in draws its page below the status bar, so only the Duo,
            // whose page starts at the screen's top, checks it.
            let phone = UIDevice.current.userInterfaceIdiom == .phone
            // C17 centres the text in its box: it starts lower than a plain
            // page's 16-point margin.
            if phone { XCTAssertGreaterThan(plain.firstTop - top, 16 + 3, "The text sits at the plain page margin") }
            guard !app.buttons["Attach…"].exists else {
                // No audiobook: the footer's top is the reference.
                if phone { XCTAssertGreaterThanOrEqual(footerGap, plain.firstTop - top - 3, "No page ends lower than a full one") }
                app.terminate()
                continue
            }

            showCollapsedCapsule()
            let capsule = app.buttons["Show audio controls"]
            XCTAssertTrue(capsule.waitForExistence(timeout: 5))
            // The capsule draws 3 points of padding around its buttons.
            let capsuleTop = capsule.frame.minY - 3
            let lines = duoSpreadLines(readingPage, spreads: 4)
            let gap = capsuleTop - lines.lowestBottom
            print("C17 size \(size) capsule shown: top inset \(lines.firstTop - top) pt, "
                + "smallest gap to the capsule \(gap) pt (capsule top \(capsuleTop), lowest line \(lines.lowestBottom)), "
                + "first lines \(lines.firstTops), \(footer.label)")
            capture("duo-spread-\(size)-capsule-shown")
            XCTAssertEqual(lines.firstTop, plain.firstTop, accuracy: 0.5, "The capsule moves nothing")
            // The fullest of the spreads leaves as much space below its text as above.
            if phone { XCTAssertEqual(gap, lines.firstTop - top, accuracy: 3, "A full page leaves the same space below as above") }
            app.terminate()
        }
    }

    /// The turn strips beside a clipped spread leave no accessibility element
    /// (an unlabelled stop for Voice Control): pages turn by the page's
    /// scroll action.
    func testDuoSpreadTurnStripsLeaveNoAccessibilityElement() throws {
        defer { app.terminate() }
        let readingPage = try launchDuoSpread()
        let page = readingPage.frame
        let strips = readingPage.descendants(matching: .any).allElementsBoundByIndex.map { ($0.label, $0.frame) }
            .filter { label, frame in
                label.isEmpty && frame.height >= page.height - 2 && frame.width < page.width / 6
                    && (frame.minX <= page.minX + 1 || frame.maxX >= page.maxX - 1)
            }
        XCTAssertTrue(strips.isEmpty, "Unlabelled elements at the page's edge: \(strips.map(\.1))")
    }

    /// C15: the spine ribbon shows exactly while the spread has a bookmark.
    func testDuoSpineRibbonMarksTheSpreadsBookmark() throws {
        defer { app.terminate() }
        let readingPage = try launchDuoSpread()
        // Turn to a spread with text on both leaves: forward from the cover,
        // back from the book's last spread.
        let middle = readingPage.frame.midX
        let texts = readingPage.textViews.allElementsBoundByIndex.map(\.frame)
        let hasLeft = texts.contains { $0.midX < middle }
        if !hasLeft || !texts.contains(where: { $0.midX > middle }) {
            // With the controls showing, a backward edge tap lands on the rail.
            hideControls(readingPage)
            stepSpread(forward: !hasLeft)
        }
        let bookmark = app.buttons["reader.bookmark.page"]
        func ribbonShows() -> Bool {
            hideControls(readingPage)
            Thread.sleep(forTimeInterval: 1)
            let shot = appScreenshot()
            let frame = readingPage.frame
            // The spine is midway between the two leaves' text columns.
            let rows = readingPage.textViews.allElementsBoundByIndex.map(\.frame).filter { !$0.isEmpty }
            let leftEdge = rows.filter { $0.midX < frame.midX }.map(\.maxX).max() ?? frame.midX
            let rightEdge = rows.filter { $0.midX > frame.midX }.map(\.minX).min() ?? frame.midX
            let spine = (leftEdge + rightEdge) / 2
            // Sample the gutter below where the title bar would be.
            let samples = stride(from: frame.minY + 70, to: frame.minY + 130, by: 6).map {
                CGPoint(x: spine, y: $0)
            }
            let window = app.windows.firstMatch.frame.origin
            let local = samples.map { CGPoint(x: $0.x - window.x, y: $0.y - window.y) }
            return Self.accentPixels(in: shot, at: local) >= samples.count / 2
        }
        // An earlier run can leave this spread bookmarked.
        showControls()
        XCTAssertTrue(bookmark.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        if bookmark.label == "Remove bookmark" { bookmark.tap() }
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark this page", timeout: 5))
        XCTAssertFalse(ribbonShows(), "No ribbon without a bookmark")
        capture("duo-spine-no-bookmark")
        showControls()
        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Remove bookmark", timeout: 5))
        capture("duo-spine-bookmark-under-title-bar")
        XCTAssertTrue(ribbonShows(), "The bookmarked spread shows the ribbon")
        capture("duo-spine-bookmark")
        showControls()
        bookmark.tap()
        XCTAssertTrue(bookmark.wait(for: \.label, toEqual: "Bookmark this page", timeout: 5))
        XCTAssertFalse(ribbonShows(), "Removing the last bookmark lifts the ribbon out")
    }

    /// Paper's accent ribbon is a saturated brown, unlike paper, ink or shade.
    private static func accentPixels(in shot: XCUIScreenshot, at points: [CGPoint]) -> Int {
        // The raw pixels keep the device's portrait orientation: draw upright.
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.image.scale
        let upright = UIGraphicsImageRenderer(size: shot.image.size, format: format).image { _ in
            shot.image.draw(in: CGRect(origin: .zero, size: shot.image.size))
        }
        guard let image = upright.cgImage else { return 0 }
        let scale = CGFloat(image.width) / upright.size.width
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return points.filter { point in
            let x = Int(point.x * scale), y = Int(point.y * scale)
            guard x >= 0, y >= 0, x < image.width, y < image.height else { return false }
            let i = (y * image.width + x) * 4
            let (r, g, b) = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
            return r - b > 40 && r < 200
        }.count
    }

    private struct SpreadLines {
        var firstTops: [CGFloat] = []
        var lowestBottom: CGFloat = 0
        var firstTop: CGFloat { firstTops.min() ?? 0 }
        /// First lines of body pages; a chapter opening starts lower.
        var bodyTops: [CGFloat] { firstTops.filter { $0 < firstTop + 40 } }
    }

    /// Text rows on both leaves over a few spreads, stepping back and then
    /// forward again. The lowest last line marks the bottom of the text box;
    /// a page's leftover is above it.
    private func duoSpreadLines(_ readingPage: XCUIElement, spreads: Int) -> SpreadLines {
        var lines = SpreadLines()
        let viewport = readingPage.frame
        for index in 0..<spreads {
            if index > 0 { stepSpread(forward: false) }
            // Hittable rows only: the pager keeps neighboring pages' views.
            let rows = readingPage.textViews.allElementsBoundByIndex.compactMap { row -> CGRect? in
                guard let value = row.value as? String, !value.isEmpty, row.isHittable else { return nil }
                let frame = row.frame
                guard !frame.isEmpty, frame.minX >= viewport.minX, frame.maxX <= viewport.maxX,
                      frame.maxX < viewport.midX || frame.minX > viewport.midX else { return nil }
                return frame
            }
            print("C17 spread \(index) rows", rows.map { "(\(Int($0.minX)),\(Int($0.minY))-\(Int($0.maxY)))" })
            for leaf in [rows.filter { $0.midX < viewport.midX }, rows.filter { $0.midX > viewport.midX }] {
                guard let first = leaf.map(\.minY).min(), let last = leaf.map(\.maxY).max() else { continue }
                lines.firstTops.append(first)
                lines.lowestBottom = max(lines.lowestBottom, last)
            }
        }
        for _ in 1..<spreads { stepSpread(forward: true) }
        XCTAssertFalse(lines.firstTops.isEmpty, "The leaves hold text")
        return lines
    }

    private func stepSpread(forward: Bool) {
        turnDuoPage(app.otherElements["Reading page"], forward: forward)
        // Let the curl land before measuring.
        Thread.sleep(forTimeInterval: 2)
    }

    private func turnDuoSpread(toPercent target: Int) {
        let footer = app.buttons["reader.progress"]
        func percent() -> Int {
            let digits = footer.label.split(separator: " ").last { $0.hasSuffix("%") }?.dropLast() ?? "0"
            return Int(digits) ?? 0
        }
        var last = -1
        for _ in 0..<60 where percent() < target && percent() != last {
            last = percent()
            stepSpread(forward: true)
        }
        print("C17 reached \(footer.label)")
        XCTAssertGreaterThanOrEqual(percent(), target - 10)
    }

    /// Loads the demo audio paused, then hides the controls so the
    /// collapsed capsule shows on the right leaf.
    private func showCollapsedCapsule() {
        showControls()
        let play = app.buttons["Play"]
        if !play.waitForExistence(timeout: 3) {
            print("C17 buttons", app.buttons.allElementsBoundByIndex.map(\.label))
        }
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        hideControls(app.otherElements["Reading page"])
    }

    /// A tap in the left leaf's middle, as a person taps. On the open Duo an
    /// element tap on a text row does not reliably reach the page.
    private func hideControls(_ readingPage: XCUIElement) {
        let options = app.buttons["Reader options"]
        guard options.exists else { return }
        readingPage.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 5), "The middle tap should hide the controls")
    }

    private func launchDuoSpread(size: Int? = nil, openLastChapter: Bool = false) throws -> XCUIElement {
        let injectSpine = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .landscapeLeft
        launchReader(theme: "paper", size: size ?? (injectSpine ? 23 : 18),
                     duoPose: injectSpine ? "book" : nil, openChapter: openLastChapter, readAlongOff: true)
        try XCTSkipUnless(injectSpine || app.windows.firstMatch.frame.width >= 900,
                          "Requires iPhone Duo in landscape on the inner display, or an iPad")
        let readingPage = app.otherElements["Reading page"]
        XCTAssertTrue(readingPage.textViews.firstMatch.waitForExistence(timeout: 10))
        return readingPage
    }

    /// An edge tap on both: on the open Duo the simulator's hardware
    /// keyboard does not reach the inner display.
    private func turnDuoPage(_ readingPage: XCUIElement, forward: Bool) {
        let footer = app.buttons["reader.progress"]
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        let viewport = readingPage.frame
        // The footer follows the right leaf, with 31 points of padding.
        let x = forward ? min(footer.frame.maxX + 20, viewport.maxX - 8) : viewport.minX + 10
        let edge = (x - viewport.minX) / viewport.width
        readingPage.coordinate(withNormalizedOffset: CGVector(dx: edge, dy: 0.38)).tap()
    }

    /// The app's own window: XCUIScreen.main is the Duo's cover display
    /// while the app runs on the inner one.
    private func appScreenshot() -> XCUIScreenshot {
        app.state == .runningForeground ? app.windows.firstMatch.screenshot() : XCUIScreen.main.screenshot()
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
        // Scrolling a quarter screen hides the controls since brief 40 C1.
        showControls()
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
        duoPose: String? = nil, openChapter: Bool = true, readAlongOff: Bool = false
    ) {
        app.launchArguments = [
            "-inkandecho.reader.theme", theme,
            "-inkandecho.theme", "readingTheme",
            "-inkandecho.paginated", paginated ? "YES" : "NO"
        ]
        // Playing the demo must not turn the page to the narration.
        if readAlongOff { app.launchArguments += ["-inkandecho.readAlongMode", "off"] }
        if let size { app.launchArguments += ["-inkandecho.reader.size", String(size)] }
        if narrowMargins { app.launchArguments += ["-inkandecho.reader.margins", "narrow"] }
        if let duoPose { app.launchArguments += ["-debugDuoPose", duoPose] }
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
        let attachment = XCTAttachment(screenshot: screenshot ?? appScreenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
