import XCTest
@testable import InkAndEcho

final class DuoSpreadTextBoxTests: XCTestCase {
    private func geometry(height: CGFloat, clearance: CGFloat) -> ReaderGeometry {
        ReaderGeometry(
            area: CGSize(width: 440, height: height), audioClearance: clearance, marginFraction: 0.08,
            typography: ReaderBodyStyle(choice: .literata, size: 18, lineSpacing: 1.5, justify: true, indent: true, dropCap: false),
            scroll: false, configuration: "test"
        )
    }

    func testBoxHasEqualSpaceAboveAndBelowTheCapsule() {
        // A 62 pt strip whose capsule rises 56 pt above the page bottom.
        let page = geometry(height: 380, clearance: 62)
        let reference: CGFloat = 380 - 56
        let top = page.balancedTextTop(bottomReference: reference)
        XCTAssertEqual(top, reference - (top + page.availableHeight), accuracy: 0.5)
        XCTAssertGreaterThan(top, page.verticalPadding)
        // The pages are not measured again: only the box moves.
        XCTAssertEqual(page.availableHeight, 380 - 62 - 2 * 8 - 4)
        XCTAssertLessThanOrEqual(top + page.availableHeight, 380 - 62)
    }

    func testWithoutAudioTheFooterTopIsTheReference() {
        let page = geometry(height: 800, clearance: 0)
        let top = page.balancedTextTop(bottomReference: 800)
        XCTAssertEqual(top, 800 - (top + page.availableHeight), accuracy: 0.5)
    }

    func testBoxNeverRisesAboveTheMarginOrSinksIntoTheClearance() {
        let page = geometry(height: 800, clearance: 120)
        XCTAssertEqual(page.balancedTextTop(bottomReference: 0), page.verticalPadding)
        XCTAssertEqual(page.balancedTextTop(bottomReference: 2_000), 800 - 120 - page.availableHeight)
    }
}
