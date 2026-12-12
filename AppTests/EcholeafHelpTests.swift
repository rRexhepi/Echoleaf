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

    /// The sync and sleep timer lines say what each platform's code does:
    /// AlignmentBackgroundRun for leaving the app, ReaderSleepTimerActions
    /// for the presets.
    func testSyncAndSleepTimerLinesMatchEachPlatform() throws {
        let source = try XCTUnwrap(EcholeafHelpContent.source)
        let phone = EcholeafHelpContent.blocks(from: source, for: .iOS)
        let pad = EcholeafHelpContent.blocks(from: source, for: .iPadOS)
        let mac = EcholeafHelpContent.blocks(from: source, for: .macOS)
        let leaveTouch = EcholeafHelpContent.Block.paragraph(
            "On iOS and iPadOS 26 or later, it can keep going when you leave Echoleaf, with its progress shown by the system. "
                + "On earlier versions it pauses soon after you leave. "
                + "If the system pauses or stops it, or Echoleaf is force quit, it continues from its last saved point "
                + "when you open Echoleaf again, or after you choose Resume alignment in its progress."
        )
        let leaveMac = EcholeafHelpContent.Block.paragraph(
            "Keep Echoleaf open while it runs. If you quit, the sync stops, and Align audio starts it again from the beginning."
        )
        let sleep = EcholeafHelpContent.Block.paragraph(
            "The sleep timer pauses the audiobook after 15, 30, 45 or 60 minutes. "
                + "It can also stop at the end of the chapter, when the end of the current chapter is known and still ahead."
        )
        let macSleep = EcholeafHelpContent.Block.paragraph(
            "You can also set it with Playback › Sleep Timer…, which offers the same choices."
        )
        for page in [phone, pad] {
            XCTAssertTrue(page.contains(leaveTouch))
            XCTAssertFalse(page.contains(leaveMac))
            XCTAssertFalse(page.contains(macSleep))
        }
        XCTAssertTrue(mac.contains(leaveMac))
        XCTAssertFalse(mac.contains(leaveTouch))
        XCTAssertTrue(mac.contains(macSleep))
        for page in [phone, pad, mac] {
            XCTAssertTrue(page.contains(sleep))
            let text = page.map { block -> String in
                switch block {
                case let .heading(_, text), let .paragraph(text), let .bullet(text): text
                }
            }
            XCTAssertTrue(text.filter { $0.contains("5, 15") || $0.contains("Android") || $0.contains("notification") }.isEmpty)
        }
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
