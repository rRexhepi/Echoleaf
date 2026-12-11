import XCTest
@testable import InkAndEcho

/// Brief 40 C17: on the Duo spread the whole lines of body text sit midway
/// between the page top and the collapsed player capsule.
final class DuoSpreadTextBoxTests: XCTestCase {
    private func geometry(
        height: CGFloat, clearance: CGFloat, size: CGFloat = 18, balances: Bool = true
    ) -> ReaderGeometry {
        ReaderGeometry(
            area: CGSize(width: 440, height: height), audioClearance: clearance, marginFraction: 0.08,
            typography: ReaderBodyStyle(choice: .literata, size: size, lineSpacing: 1.5, justify: true, indent: true, dropCap: false),
            scroll: false, configuration: "test", balancesText: balances
        )
    }

    /// The space above the first line and below the last whole line.
    private func gaps(_ page: ReaderGeometry, top: CGFloat, reference: CGFloat) -> (above: CGFloat, below: CGFloat) {
        let lines = (page.availableHeight / page.typography.lineUnit).rounded(.down) * page.typography.lineUnit
        return (top, reference - (top + lines))
    }

    func testWholeLinesSitMidwayBetweenThePageTopAndTheCapsule() {
        // The Duo's inner leaf: 625 pt of page, a 62 pt strip whose capsule
        // starts 6 pt inside it.
        for size: CGFloat in [14, 18, 32] {
            let page = geometry(height: 625, clearance: 62, size: size)
            let top = page.textTop(capsuleHeight: 62)
            let (above, below) = gaps(page, top: top, reference: 625 - 56)
            XCTAssertEqual(above, below, accuracy: 1, "size \(size)")
            XCTAssertGreaterThan(top, page.verticalPadding)
            // Even a page that fills the whole box ends at most 3 pt past the capsule's edge.
            XCTAssertLessThanOrEqual(top + page.availableHeight, 625 - 56 + 3, "size \(size)")
            // The pages are measured as before: only the text moves.
            XCTAssertEqual(page.availableHeight, geometry(height: 625, clearance: 62, size: size, balances: false).availableHeight)
        }
    }

    func testTheCapsuleIsTheReferenceAndTheStripFallsBack() {
        let page = geometry(height: 625, clearance: 70)
        // A taller strip (the switch bar) does not move the capsule's top.
        let measured = page.textTop(capsuleHeight: 62)
        XCTAssertEqual(gaps(page, top: measured, reference: 625 - 56).above,
                       gaps(page, top: measured, reference: 625 - 56).below, accuracy: 1)
        // Before the capsule is measured, the reserved strip stands in.
        let unmeasured = page.textTop(capsuleHeight: nil)
        XCTAssertEqual(gaps(page, top: unmeasured, reference: 625 - 64).above,
                       gaps(page, top: unmeasured, reference: 625 - 64).below, accuracy: 1)
    }

    func testWithoutAudioTheFooterTopIsTheReference() {
        let page = geometry(height: 625, clearance: 0)
        let top = page.textTop(capsuleHeight: 62)
        let (above, below) = gaps(page, top: top, reference: 625)
        XCTAssertEqual(above, below, accuracy: 1)
    }

    func testEveryOtherLayoutKeepsThePageModeMargin() {
        let page = geometry(height: 625, clearance: 62, balances: false)
        XCTAssertEqual(page.textTop(capsuleHeight: 62), page.verticalPadding)
    }
}
