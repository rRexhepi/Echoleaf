import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Page bookmarks")
struct ReaderBookmarkPageTests {
    @Test func leadingContinuationDoesNotCountWhenParagraphsStartOnThePage() {
        let page = ReaderBookmarkPage(leaves: [("chapter", leaf([(2, 10), (3, 0), (4, 0)]))])
        #expect(page.firstLocator == "chapter#p3")
        #expect(page.locators == ["chapter#p3", "chapter#p4"])
    }

    @Test func continuationCountsWhenItIsTheOnlyParagraph() {
        let page = ReaderBookmarkPage(leaves: [("chapter", leaf([(2, 10)]))])
        #expect(page.locators == ["chapter#p2"])
    }

    @Test func splitParagraphStartsOnItsFirstPage() throws {
        let pages = paginateByMeasuredHeight(
            paragraphs: ["one two three four five", "six"],
            geometry: MeasuredPageGeometry(availableHeight: 3, paragraphSpacing: 0),
            lineUnit: 1
        ) { text, _, _ in CGFloat(text.split(separator: " ").count) }
        try #require(pages.count == 2)
        #expect(ReaderBookmarkPage(leaves: [("chapter", pages[0])]).locators == ["chapter#p0"])
        #expect(ReaderBookmarkPage(leaves: [("chapter", pages[1])]).locators == ["chapter#p1"])
    }

    @Test func spreadCountsBothLeavesInReadingOrderAcrossChapters() {
        let page = ReaderBookmarkPage(leaves: [
            ("left", leaf([(3, 0), (4, 0)])),
            ("right", leaf([(0, 0), (1, 0)])),
        ])
        #expect(page.firstLocator == "left#p3")
        #expect(page.locators == ["left#p3", "left#p4", "right#p0", "right#p1"])
    }

    @Test func visibleSpreadSelectsBothLeavesFromEitherPage() {
        for current in [2, 3] {
            #expect(ReaderBookmarkPage.visiblePageIndices(
                current: current, pageCount: 5, spreadPairing: ReaderPagePairing(), adaptiveSinglePage: false
            ) == [2, 3])
        }
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 4, pageCount: 5, spreadPairing: ReaderPagePairing(), adaptiveSinglePage: false
        ) == [4])
    }

    @Test func shiftedSpreadCountsOnlyRealPagesAroundTheBlankLeaf() {
        let pairing = ReaderPagePairing(rightPage: 0)
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 0, pageCount: 4, spreadPairing: pairing, adaptiveSinglePage: false
        ) == [0])
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 2, pageCount: 4, spreadPairing: pairing, adaptiveSinglePage: false
        ) == [1, 2])
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 3, pageCount: 4, spreadPairing: pairing, adaptiveSinglePage: false
        ) == [3])
    }

    @Test func singlePageStaysSingleEvenWithCommittedSpreadPagination() {
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 3, pageCount: 5, spreadPairing: ReaderPagePairing(), adaptiveSinglePage: true
        ) == [3])
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 3, pageCount: 5, spreadPairing: nil, adaptiveSinglePage: false
        ) == [3])
        #expect(ReaderBookmarkPage.visiblePageIndices(
            current: 0, pageCount: 0, spreadPairing: nil, adaptiveSinglePage: false
        ).isEmpty)
    }

    @Test func spreadOnlyFallsBackToContinuationWhenNeitherLeafHasAStart() {
        let left = leaf([(2, 20)])
        #expect(ReaderBookmarkPage(leaves: [("chapter", left), ("chapter", leaf([(2, 40)]))])
            .locators == ["chapter#p2"])
        #expect(ReaderBookmarkPage(leaves: [("chapter", left), ("chapter", leaf([(2, 40), (3, 0)]))])
            .locators == ["chapter#p3"])
        #expect(ReaderBookmarkPage(leaves: [("cover", leaf([])), ("chapter", leaf([(0, 0)]))])
            .locators == ["chapter#p0"])
        #expect(ReaderBookmarkPage(leaves: [("cover", leaf([]))]).firstLocator == nil)
    }

    @Test func scrollPrefersTheFirstVisibleStartOverTheParagraphCrossingTheTop() {
        let page = ReaderBookmarkPage(segmentID: "chapter", rows: [
            5: row(top: 90, bottom: 120),
            3: row(top: 0, bottom: 54),
            4: row(top: 56, bottom: 80),
            6: row(top: 100, bottom: 150),
        ], visibleText: 50..<100)
        #expect(page.firstLocator == "chapter#p4")
        #expect(page.locators == ["chapter#p4", "chapter#p5"])

        let atTop = ReaderBookmarkPage(segmentID: "chapter", rows: [
            3: row(top: 20, bottom: 50),
            4: row(top: 50, bottom: 80),
            5: row(top: 90, bottom: 120),
        ], visibleText: 50..<100)
        #expect(atTop.firstLocator == "chapter#p4")

        let crossing = ReaderBookmarkPage(segmentID: "chapter", rows: [
            3: row(top: 5, bottom: 59),
            4: row(top: 61, bottom: 80),
        ], visibleText: 50..<60)
        #expect(crossing.firstLocator == "chapter#p3")
    }

    @Test func scrollIgnoresRowsOutsideTheVisibleText() {
        let page = ReaderBookmarkPage(segmentID: "chapter", rows: [
            1: row(top: 2, bottom: 50),
            2: row(top: 100, bottom: 130),
        ], visibleText: 50..<100)
        #expect(page.firstLocator == nil)
    }

    @Test func removeAllMatchesIncludesImportedDuplicatesAndOtherLeaf() {
        let page = ReaderBookmarkPage(leaves: [
            ("left", leaf([(0, 0)])),
            ("right", leaf([(0, 0)])),
        ])
        let ordinary = Annotation(cfiStart: "left#p0", cfiEnd: "left#p0", kind: .bookmark)
        let imported = Annotation.imported(["import-1", "import-2"].map { id in
            SharedAnnotation(
                id: id, kind: .bookmark, color: .amber, note: nil, quote: "One.",
                segmentId: "left", paragraphIndex: 0, quoteStart: 0, quoteEnd: 4, createdAt: .now
            )
        }, segments: [TextSegment(id: "left", text: "One.")])
        let right = Annotation(cfiStart: "right#p0", cfiEnd: "right#p0", kind: .bookmark)
        let unrelated = Annotation(cfiStart: "left#p1", cfiEnd: "left#p1", kind: .bookmark)
        let note = Annotation(cfiStart: "left#p0", cfiEnd: "left#p0", kind: .note)
        let annotations = [ordinary, unrelated, right, note] + imported

        var deletedIDs: [UUID] = []
        let removed = page.removeBookmarks(in: annotations) { deletedIDs.append($0.id) }
        #expect(removed)
        #expect(deletedIDs == ([ordinary, right] + imported).map(\.id))

        let removedUnrelated = page.removeBookmarks(in: [unrelated, note]) { _ in
            Issue.record("Removing page bookmarks must leave other annotations alone.")
        }
        #expect(!removedUnrelated)
    }

    private func leaf(_ chunks: [(paragraph: Int, offset: Int)]) -> PageContent {
        PageContent(index: 0, paragraphs: chunks.enumerated().map { id, chunk in
            PagedParagraph(originalIndex: chunk.paragraph, text: "", wordOffsetWithinParagraph: chunk.offset, id: id)
        })
    }

    private func row(top: CGFloat, bottom: CGFloat) -> CGRect {
        CGRect(x: 0, y: top, width: 100, height: bottom - top)
    }
}
