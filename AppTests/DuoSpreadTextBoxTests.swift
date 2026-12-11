import InkAndEchoCore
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

    /// The space above the first line and below a full page's last line.
    private func gaps(_ page: ReaderGeometry, top: CGFloat, reference: CGFloat) -> (above: CGFloat, below: CGFloat) {
        (top, reference - (top + page.availableHeight))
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
            // Pages hold whole lines only, so none ends lower than a full one.
            let lineUnit = page.typography.lineUnit
            XCTAssertEqual(page.availableHeight.truncatingRemainder(dividingBy: lineUnit), 0, accuracy: 0.001)
            let box = geometry(height: 625, clearance: 62, size: size, balances: false).availableHeight
            XCTAssertLessThanOrEqual(page.availableHeight, box)
            XCTAssertGreaterThan(page.availableHeight, box - lineUnit)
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

    /// A full plain page, measured as the reader draws it: one long
    /// paragraph's second page fills the box with whole lines, so the space
    /// below its last line equals the space above its first, within 1 pt.
    /// The 32-point case is a geometry check only: the Duo's leaves are too
    /// narrow for a spread at that size, so it shows one page instead.
    func testAFullPlainPageHasEqualSpaceAboveAndBelow() throws {
        let text = Array(repeating: "The children came back and played in the Giant's garden every afternoon.",
                         count: 120).joined(separator: " ")
        let chapter = ReaderChapter(
            segment: TextSegment(id: "one", title: "The Selfish Giant", text: text), number: 1,
            author: "Oscar Wilde", bookStartWord: 0, hasCover: false
        )
        for size: CGFloat in [14, 18, 32] {
            for (clearance, capsule) in [(CGFloat(62), CGFloat(62)), (0, 0)] {
                let page = geometry(height: 625, clearance: clearance, size: size)
                let pages = page.pages(for: chapter)
                XCTAssertGreaterThan(pages.count, 2, "size \(size)")
                let plain = pages[1]
                let content = plain.paragraphs.enumerated().map { offset, paragraph in
                    chapter.style(for: paragraph.originalIndex, using: page.typography).measuredHeight(
                        paragraph.text, width: page.columnWidth, startsParagraph: paragraph.wordOffsetWithinParagraph == 0,
                        isChapterFirst: paragraph.originalIndex == chapter.firstBodyParagraph
                    ) + (offset > 0 ? page.typography.paragraphSpacing : 0)
                }.reduce(0, +)
                let top = page.textTop(capsuleHeight: capsule)
                let reference = clearance > 0 ? 625 - (capsule - 6) : 625
                XCTAssertEqual(reference - (top + content), top, accuracy: 1, "size \(size), clearance \(clearance)")
            }
        }
    }
}
