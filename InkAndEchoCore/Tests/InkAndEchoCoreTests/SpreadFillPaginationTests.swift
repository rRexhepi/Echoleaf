import Foundation
import Testing
@testable import InkAndEchoCore

/// Brief 40 C17b: the Duo spread's leaves. Five words make a line of 10
/// points; a page holds six lines; paragraphs are 2 points apart.
private func paginate(_ wordCounts: [Int], spread: Bool, maxGapStretch: CGFloat = 8) -> [PageContent] {
    let paragraphs = wordCounts.enumerated().map { index, count in
        (0..<count).map { "p\(index)w\($0)" }.joined(separator: " ")
    }
    return paginateByMeasuredHeight(
        paragraphs: paragraphs,
        geometry: MeasuredPageGeometry(
            availableHeight: 60, paragraphSpacing: 2,
            oneLineHeads: spread, keepLastLines: spread, maxGapStretch: spread ? maxGapStretch : 0
        ),
        lineUnit: 10
    ) { text, _, _ in
        CGFloat((text.split(separator: " ").count + 4) / 5) * 10
    }
}

private func shape(_ pages: [PageContent]) -> [[String]] {
    pages.map { page in
        page.paragraphs.map { "\($0.originalIndex)+\($0.wordOffsetWithinParagraph):\($0.text.split(separator: " ").count)" }
    }
}

@Test func aWholeFirstLineMayEndASpreadLeaf() {
    // Four lines and a gap leave room for one line of the next paragraph.
    #expect(shape(paginate([20, 15], spread: true)) == [["0+0:20", "1+0:5"], ["1+5:10"]])
    // Elsewhere the 1.5-line guard moves the paragraph on.
    #expect(shape(paginate([20, 15], spread: false)) == [["0+0:20"], ["1+0:15"]])
}

@Test func aParagraphsLastLineNeverStartsASpreadLeafAlone() {
    // A two-line paragraph moves on whole rather than split one and one.
    #expect(shape(paginate([20, 10], spread: true)) == [["0+0:20"], ["1+0:10"]])
    // Three lines with room for two: one stays, two move on.
    #expect(shape(paginate([15, 15], spread: true)) == [["0+0:15", "1+0:5"], ["1+5:10"]])
}

@Test func aFullSpreadLeafSpreadsItsLeftoverIntoItsGaps() throws {
    // Two two-line paragraphs and one line of a third: 54 of 60 points, so
    // 6 points over two gaps. The chapter's last leaf keeps its leftover.
    let pages = paginate([10, 10, 20], spread: true)
    #expect(shape(pages) == [["0+0:10", "1+0:10", "2+0:5"], ["2+5:15"]])
    #expect(pages[0].gapStretch == 3)
    #expect(pages[1].gapStretch == 0)
    // More than the cap per gap: the leftover stays at the bottom.
    #expect(paginate([10, 10, 20], spread: true, maxGapStretch: 2)[0].gapStretch == 0)
    // Elsewhere nothing stretches.
    #expect(paginate([10, 10, 20], spread: false).allSatisfy { $0.gapStretch == 0 })
}

@Test func aChaptersLastLeafKeepsItsLeftoverAtTheBottom() {
    // Three paragraphs end the chapter with 6 points to spare over two
    // gaps, under the cap, and still nothing stretches.
    let pages = paginate([10, 10, 5], spread: true)
    #expect(shape(pages) == [["0+0:10", "1+0:10", "2+0:5"]])
    #expect(pages[0].gapStretch == 0)
}
