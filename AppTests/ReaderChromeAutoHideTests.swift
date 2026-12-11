import Foundation
import XCTest
@testable import InkAndEcho

final class ReaderChromeAutoHideTests: XCTestCase {
    func testHintShowsOnTheFirstOpenOnlyAndGoesOnTheMiddleTap() {
        var first = ReaderChromeAutoHide()
        XCTAssertTrue(first.open(hintAlreadyShown: false))
        XCTAssertTrue(first.showsHint)
        first.tappedMiddle()
        XCTAssertFalse(first.showsHint)
        XCTAssertFalse(first.hasHidden)

        var later = ReaderChromeAutoHide()
        XCTAssertFalse(later.open(hintAlreadyShown: true))
        XCTAssertFalse(later.showsHint)
    }

    func testFirstMoveHidesOnceAndTakesTheHint() {
        // A page turn, a read-along turn and a quarter-screen scroll all
        // arrive as the same move.
        var state = ReaderChromeAutoHide()
        _ = state.open(hintAlreadyShown: false)
        XCTAssertTrue(state.moved(assistiveTechnology: false))
        XCTAssertFalse(state.showsHint)
        XCTAssertFalse(state.moved(assistiveTechnology: false))
    }

    func testAssistiveTechnologyKeepsTheControlsButStillTakesTheHint() {
        var state = ReaderChromeAutoHide()
        _ = state.open(hintAlreadyShown: false)
        XCTAssertFalse(state.moved(assistiveTechnology: true))
        XCTAssertFalse(state.showsHint)
        XCTAssertFalse(state.hasHidden)
        XCTAssertTrue(state.moved(assistiveTechnology: false))
    }

    func testWhichPageChangesAreTurns() {
        // Manual and read-along turns alike.
        for narration in [false, true] {
            XCTAssertTrue(ReaderChromeAutoHide.isTurn(
                didRestoreProgress: true, isOpeningPage: false, isReflow: false, drivenByNarration: narration
            ))
        }
        XCTAssertFalse(ReaderChromeAutoHide.isTurn(
            didRestoreProgress: false, isOpeningPage: false, isReflow: false, drivenByNarration: false
        ))
        XCTAssertFalse(ReaderChromeAutoHide.isTurn(
            didRestoreProgress: true, isOpeningPage: true, isReflow: false, drivenByNarration: false
        ))
        XCTAssertFalse(ReaderChromeAutoHide.isTurn(
            didRestoreProgress: true, isOpeningPage: false, isReflow: true, drivenByNarration: true
        ))
    }

    @MainActor
    func testScrollingAQuarterScreenCountsAsAMove() {
        let position = ReaderScrollPosition()
        position.viewportHeight = 800
        let rows: [Int: CGRect] = [0: CGRect(x: 0, y: 0, width: 300, height: 400), 1: CGRect(x: 0, y: 400, width: 300, height: 400)]
        position.updateRows(rows, segmentID: "one")
        func shifted(_ y: CGFloat) -> [Int: CGRect] { rows.mapValues { $0.offsetBy(dx: 0, dy: -y) } }
        XCTAssertFalse(position.movedQuarterScreen(to: shifted(120), segmentID: "one"))
        position.updateRows(shifted(120), segmentID: "one")
        XCTAssertTrue(position.movedQuarterScreen(to: shifted(200), segmentID: "one"))
        // Another chapter's rows never count.
        XCTAssertFalse(position.movedQuarterScreen(to: shifted(900), segmentID: "two"))
    }
}
