import UIKit
import XCTest

@MainActor
final class ReaderVoiceOverSweepTests: XCTestCase {
    private let app = XCUIApplication()
    private var readerWindow: XCUIElement { app.windows.firstMatch }

    override func tearDown() {
        // Close the reader before rotating a native page curl controller.
        app.terminate()
        XCUIDevice.shared.orientation = .portrait
    }

    func testExpandedPlayerPortrait() throws {
        try runSweep(orientation: .portrait, player: .stacked)
    }

    func testExpandedPlayerLandscape() throws {
        try runSweep(orientation: .landscapeLeft)
    }

    func testSeatedPlayer() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Uses an iPad to inject seated geometry")
        try runSweep(orientation: .portrait, player: .seated, duoPose: "seated")
    }

    func testFloatingPlayer() throws {
        try runSweep(orientation: .portrait, player: .floating)
    }

    func testDuoSidebarPrecedesThePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Uses an iPad to inject a Duo book posture")
        try runSweep(orientation: .landscapeLeft, player: .stacked, duoPose: "book", twoPages: "Never")
    }

    func testDuoRightRailAndSidebarFollowThePage() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("XCUIVoiceOverService needs iOS 27") }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Uses an iPad to inject a Duo book posture")
        try launchReader(orientation: .landscapeLeft, duoPose: "book")

        let notes = app.buttons["Notes"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        let railCenter = notes.frame.midX
        XCTAssertGreaterThan(railCenter, readerWindow.frame.midX)
        try sweep(player: .stacked, sidebar: .right)

        notes.tap()
        let emptyNotes = app.staticTexts["No notes yet"]
        XCTAssertTrue(emptyNotes.waitForExistence(timeout: 5))
        XCTAssertEqual(notes.frame.midX, railCenter, accuracy: 1, "Expanding should keep the rail at the right edge")
        XCTAssertGreaterThan(emptyNotes.frame.midX, readerWindow.frame.midX, "The sidebar should open on the right")
        let readingPage = app.otherElements["Reading page"]
        XCTAssertLessThanOrEqual(readingPage.frame.maxX, emptyNotes.frame.minX, "The page should stay beside the sidebar")
        try sweep(player: .stacked, sidebar: .rightOpen)
    }

    func testReadingSettingsPopoverRemainsAccessible() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("XCUIVoiceOverService needs iOS 27") }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Uses the anchored iPad popover")
        try launchReader(orientation: .portrait)
        let settings = app.buttons["reader.settings.open"]
        let button = settings.frame
        let window = readerWindow.frame
        readerWindow.coordinate(withNormalizedOffset: CGVector(
            dx: (button.midX - window.minX) / window.width,
            dy: (button.midY - window.minY) / window.height
        )).tap()
        let themes = app.buttons["reader.settings.tab.themes"]
        XCTAssertTrue(themes.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(themes.frame.minY, button.maxY)

        let voiceOver = XCUIDevice.shared.voiceOverService
        try voiceOver.enable()
        defer { try? voiceOver.disable() }
        let speech = try swipeOrder(voiceOver) { $0.contains("Layout") }
        XCTAssertTrue(speech.contains { $0.contains("Themes") }, speech.joined(separator: "\n"))
        XCTAssertTrue(speech.contains { $0.contains("Layout") }, speech.joined(separator: "\n"))
    }

    private enum Player { case stacked, compact, seated, floating }
    private enum SidebarSide { case left, right, rightOpen }

    private func runSweep(
        orientation: UIDeviceOrientation, player: Player? = nil, duoPose: String? = nil, twoPages: String = "Auto"
    ) throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("XCUIVoiceOverService needs iOS 27") }
        try launchReader(orientation: orientation, duoPose: duoPose, twoPages: twoPages)
        if player == .floating { startAndPauseAudio() }
        // In landscape, ordinary phones use compact controls, while iPad
        // and the Duo's inner display can fit the stacked panel.
        try sweep(player: player ?? (readerWindow.frame.height < 520 ? .compact : .stacked),
                  sidebar: duoPose == "book" ? .left : nil)
    }

    private func startAndPauseAudio() {
        let play = app.buttons.matching(NSPredicate(format: "label == %@", "Play")).firstMatch
        let pause = app.buttons.matching(NSPredicate(format: "label == %@", "Pause")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }

    @available(iOS 27.0, *)
    private func sweep(player: Player, sidebar: SidebarSide?) throws {
        let voiceOver = XCUIDevice.shared.voiceOverService
        try voiceOver.enable()
        defer { try? voiceOver.disable() }
        let options = app.buttons["Reader options"]
        let revealPlayer = app.buttons["Show audio controls"]
        if player == .floating {
            XCTAssertTrue(options.waitForExistence(timeout: 5))
            app.typeKey(.escape, modifierFlags: [])
            if !revealPlayer.waitForExistence(timeout: 3) {
                // VoiceOver can intercept Escape. Activate the paper margin.
                let margin = UIDevice.current.userInterfaceIdiom == .pad ? 0.94 : 0.06
                readerWindow.coordinate(withNormalizedOffset: CGVector(dx: margin, dy: 0.5)).doubleTap()
            }
            guard revealPlayer.waitForExistence(timeout: 5) else {
                return XCTFail("Could not hide the reader controls with VoiceOver enabled")
            }
            XCTAssertFalse(options.exists)
        } else {
            XCTAssertTrue(options.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["Sleep timer"].waitForExistence(timeout: 5))
            XCTAssertFalse(revealPlayer.exists)
            if player == .seated {
                XCTAssertGreaterThan(options.frame.midY, readerWindow.frame.height / 3, "The title bar should sit in the lower deck")
            }
        }

        // Use paragraph prefixes so the same book title in the header cannot match.
        let pageText = app.textViews.allElementsBoundByIndex.compactMap {
            ($0.value as? String)?.prefix(32)
        }.filter { $0.count == 32 }
        let stops = try swipeOrder(voiceOver) { $0.contains("min left in chapter") && $0.contains("Button") }
        let order = stops.enumerated().map { "\($0.offset): \($0.element)" }.joined(separator: "\n")
        print("VoiceOver \(player), \(readerWindow.frame)\n\(order)")
        // A stop that only offers actions says nothing about what it is.
        XCTAssertFalse(stops.contains { $0.isEmpty || $0 == "Actions available" }, "Silent VoiceOver stop:\n\(order)")

        func index(of prefix: String) throws -> Int {
            let matches = stops.indices.filter { stops[$0].hasPrefix(prefix) }
            XCTAssertEqual(matches.count, 1, "Expected one \(prefix) stop:\n\(order)")
            return try XCTUnwrap(matches.first, order)
        }

        let back = try index(of: "Back 15 seconds")
        let play = try index(of: "Play Button")
        let forward = try index(of: "Forward 15 seconds")
        let scrubber = try index(of: "Audiobook position")
        XCTAssertLessThan(back, play, order)
        XCTAssertLessThan(play, forward, order)
        if player == .stacked || player == .seated {
            XCTAssertLessThan(scrubber, back, order)
        } else {
            XCTAssertLessThan(forward, scrubber, order)
        }
        let textStops = stops.indices.filter { index in pageText.contains { stops[index].hasPrefix($0) } }
        let firstText = try XCTUnwrap(textStops.first, order)
        let lastText = try XCTUnwrap(textStops.last, order)
        let pageStart = min(firstText, stops.firstIndex { $0.hasPrefix("Reading page") } ?? firstText)
        XCTAssertLessThan(lastText, min(back, scrubber), "The audio controls follow the page content:\n\(order)")
        if player != .floating {
            let library = try index(of: "Library Button")
            let readerOptions = try index(of: "Reader options")
            if player == .seated {
                XCTAssertLessThan(lastText, min(library, readerOptions), "The seated header follows the page:\n\(order)")
            } else {
                XCTAssertLessThan(max(library, readerOptions), pageStart, "The header precedes the page:\n\(order)")
            }
        }
        if sidebar == .left {
            XCTAssertLessThan(try index(of: "Notes Button"), pageStart,
                              "The left sidebar precedes the right page:\n\(order)")
        }
        if sidebar == .right || sidebar == .rightOpen {
            XCTAssertLessThan(lastText, try index(of: "Bookmarks Button"),
                              "Page text precedes the right rail:\n\(order)")
        }
        if sidebar == .rightOpen {
            // The open sidebar takes the right leaf, so the player and
            // footer sit under the left page and are read before it.
            XCTAssertLessThan(max(back, play, forward, scrubber), try index(of: "Bookmarks Button"),
                              "The player precedes the open right sidebar:\n\(order)")
        }
        if player == .floating {
            XCTAssertLessThan(scrubber, try index(of: "Show audio controls"), order)
        }
    }

    /// VoiceOver repeats its speech at the edge. No-speech errors still move
    /// focus, so keep going to distinguish an empty stop from the end.
    @available(iOS 27.0, *)
    private func swipeOrder(_ voiceOver: XCUIVoiceOverService, through landmark: (String) -> Bool) throws -> [String] {
        var first: String?
        var startReached = false
        for _ in 0..<80 {
            let stop = try speech { try voiceOver.moveBackward().utterance }
            if let first, first == stop, !stop.isEmpty {
                startReached = true
                break
            }
            first = stop
        }
        XCTAssertTrue(startReached, "VoiceOver did not reach the start of the reader")

        var stops = [try speech { try voiceOver.currentSpeech().utterance }]
        var reachedLandmark = landmark(stops[0])
        var repeats = 0
        for _ in 0..<80 {
            let stop = try speech { try voiceOver.moveForward().utterance }
            if stop == stops.last {
                repeats += 1
                // The service can repeat stale speech mid-sweep. Only accept
                // a repeated stop once the sweep has reached the footer (or the popover's last tab).
                if repeats >= 3 && reachedLandmark { return stops }
            } else {
                repeats = 0
                stops.append(stop)
                reachedLandmark = reachedLandmark || landmark(stop)
            }
        }
        XCTFail("VoiceOver did not reach the end of the reader")
        return stops
    }

    @available(iOS 27.0, *)
    private func speech(_ utterance: () throws -> String) throws -> String {
        do {
            return try utterance().trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as XCUIVoiceOverService.Error where error.code == .noSpeech {
            return ""
        }
    }

    @available(iOS 27.0, *)
    private func launchReader(orientation: UIDeviceOrientation, duoPose: String? = nil, twoPages: String = "Auto") throws {
        XCUIDevice.shared.orientation = orientation
        let epub = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "front_matter_sample", withExtension: "epub"))
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_LIBRARY"] = UUID().uuidString
        app.launchEnvironment["ECHOLEAF_TEST_PROGRESS_EPUB"] = try Data(contentsOf: epub).base64EncodedString()
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.didMigratePalimpsest", "YES",
            "-inkandecho.lastOpenedBookID", "library",
            "-inkandecho.reader.theme", "paper",
            "-inkandecho.reader.twoPages", twoPages,
            "-inkandecho.paginated", "YES",
        ]
        if let duoPose { app.launchArguments += ["-debugDuoPose", duoPose] }
        app.launch()

        let demo = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 10))
        demo.tap()
        let window = readerWindow.frame.size
        try XCTSkipIf(orientation.isLandscape && window == CGSize(width: 466, height: 678),
                      "The iPhone Duo simulator cover stays in portrait when rotated")
        try XCTSkipIf(orientation == .portrait && window == CGSize(width: 951, height: 669),
                      "The iPhone Duo simulator inner display stays in landscape when XCTest requests portrait")
        XCTAssertEqual(window.width > window.height, orientation.isLandscape, "Reader window is \(window)")

        try showControls()
        let contents = app.buttons["Contents"]
        contents.tap()
        let chapter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "reader.chapter."))
        _ = chapter.firstMatch.waitForExistence(timeout: 5)
        try XCTUnwrap(chapter.allElementsBoundByIndex.last, "The demo must have a chapter in Contents").tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 5))
        if chapter.firstMatch.exists, chapter.firstMatch.isHittable { contents.tap() }
        try showControls()
    }

    @available(iOS 27.0, *)
    private func showControls() throws {
        let options = app.buttons["Reader options"]
        if options.waitForExistence(timeout: 2) { return }
        // Starting VoiceOver reveals the controls on every reader layout.
        let voiceOver = XCUIDevice.shared.voiceOverService
        try voiceOver.enable()
        defer { try? voiceOver.disable() }
        XCTAssertTrue(options.waitForExistence(timeout: 5), "The reader controls should open when VoiceOver starts")
    }
}
