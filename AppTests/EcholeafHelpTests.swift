import XCTest
@testable import InkAndEcho

@MainActor
final class EcholeafHelpTests: XCTestCase {
    func testBundledHelpShowsOnlyTheCurrentPlatformsInstructions() throws {
        let source = try XCTUnwrap(EcholeafHelpContent.source)
        let phone = EcholeafHelpContent.blocks(from: source, for: .iOS)
        let pad = EcholeafHelpContent.blocks(from: source, for: .iPadOS)
        let mac = EcholeafHelpContent.blocks(from: source, for: .macOS)

        for page in [phone, pad, mac] {
            XCTAssertEqual(page.first, .heading(level: 1, text: "How to Use Echoleaf"))
            XCTAssertTrue(page.contains(.paragraph("The controls at the top and bottom of the page show each time you open a book.")))
            XCTAssertTrue(page.contains(.paragraph("With VoiceOver or Switch Control on, the controls show by themselves.")))
            XCTAssertFalse(page.contains(.heading(level: 3, text: "Windows and Linux")))
        }

        let tap = EcholeafHelpContent.Block.paragraph("Tap the middle of the page to hide them, and tap it again to bring them back.")
        let click = EcholeafHelpContent.Block.paragraph("Click the middle of the page to hide them, and click it again to bring them back.")
        let mobileKeyboard = EcholeafHelpContent.Block.heading(level: 3, text: "iPhone or iPad with a keyboard")
        let bookmarkShortcut = EcholeafHelpContent.Block.bullet("⌘D: bookmark this page.")
        XCTAssertTrue(phone.contains(tap))
        XCTAssertTrue(pad.contains(tap))
        XCTAssertTrue(mac.contains(click))
        XCTAssertFalse(mac.contains(tap))
        XCTAssertFalse(mac.contains(mobileKeyboard))
        XCTAssertTrue(phone.contains(mobileKeyboard))
        XCTAssertFalse(phone.contains(bookmarkShortcut))
        XCTAssertTrue(pad.contains(bookmarkShortcut))
        XCTAssertTrue(mac.contains(bookmarkShortcut))
    }

    func testFilteringRemovesHiddenSubtreesAndEmptyHeadings() {
        let source = """
            # Help
            Introduction
            ## [macOS] Mac only
            ### [apple] Hidden subsection
            This paragraph is hidden with its parent.
            ## Empty for this platform
            [desktop] This paragraph is hidden by its own tag.
            [touch] ## Touch section
            [iOS][iPadOS] - Touch step. <!-- C1 -->
            """
        XCTAssertEqual(EcholeafHelpContent.blocks(from: source, for: .iOS), [
            .heading(level: 1, text: "Help"),
            .paragraph("Introduction"),
            .heading(level: 2, text: "Touch section"),
            .bullet("Touch step.")
        ])
    }

    func testWelcomeReplayOnlyDismissesTheTour() {
        var actions: [String] = []
        let firstRun = OnboardingView.Mode.firstRun(
            onImport: { actions.append("import") }, onTryDemo: { actions.append("demo") }
        )
        let replay = OnboardingView.Mode.replay(onDone: { actions.append("dismiss") })

        XCTAssertNil(replay.tryDemo)
        replay.finish()
        replay.closeReplay?()
        XCTAssertEqual(actions, ["dismiss", "dismiss"])

        XCTAssertNil(firstRun.closeReplay)
        firstRun.finish()
        firstRun.tryDemo?()
        XCTAssertEqual(actions, ["dismiss", "dismiss", "import", "demo"])
    }
}
