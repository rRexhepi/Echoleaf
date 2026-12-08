import Foundation
import Testing
@testable import InkAndEchoCore

@Test func nativeCurlSlotsPreserveBothTurnDirectionsAndEndFillers() {
    let ordinary = ReaderPagePairing()
    let onUnfold = ReaderPagePairing(rightPage: 0)
    // Native forward reads slots 1 -> 2 (front and back), revealing slot 3.
    // Native reverse reads slots 2 -> 1, revealing slot 0.
    #expect([1, 2, 3].map(ordinary.page(atCurlSlot:)) == [1, 2, 3])
    #expect([2, 1, 0].map(ordinary.page(atCurlSlot:)) == [2, 1, 0])
    #expect([1, 2, 3].map(onUnfold.page(atCurlSlot:)) == [0, 1, 2])
    #expect([2, 1, 0].map(onUnfold.page(atCurlSlot:)) == [1, 0, -1])
    #expect(onUnfold.curlSlot(forPage: 0) == 1)
    #expect(onUnfold.curlSlot(forPage: 3) == 4)
    #expect(ordinary.page(atCurlSlot: 5) == 5) // Past page 4, a trailing filler.
}

@Test(arguments: [390.0, 486.0])
func nativeCurlExpandsAroundTheHingeWithoutResizingThePaper(foldX: CGFloat) throws {
    let viewport = CGRect(x: 0, y: 0, width: 900, height: 600)
    let hinge = ReaderDivision(frame: CGRect(x: foldX, y: 0, width: 24, height: 600))
    let leaves = try #require(hinge.split(viewport))
    let canvas = ReaderCurlCanvas(viewport: viewport, leftPaper: leaves.first, rightPaper: leaves.second)

    #expect(canvas.frame.midX == hinge.frame.midX)
    #expect(canvas.frame.width == 996)
    #expect(canvas.frame.contains(viewport))
    #expect(canvas.leftPage.offsetBy(dx: canvas.frame.minX, dy: canvas.frame.minY) == leaves.first)
    #expect(canvas.rightPage.offsetBy(dx: canvas.frame.midX, dy: canvas.frame.minY) == leaves.second)
    #expect(canvas.gutter == hinge.frame)

    // The rail is an inset within the unchanged left paper, even when the
    // native half has extra empty space before that paper.
    let rail: CGFloat = 52
    #expect(canvas.leftPage.minX + rail + canvas.frame.minX == rail)
    #expect(canvas.leftPage.width - rail == leaves.first.width - rail)
}

@Test(arguments: [390.0, 486.0])
func nativeCurlUsesTheVisibleEdgesAndRejectsTouchesOnTheCrease(foldX: CGFloat) throws {
    let viewport = CGRect(x: 0, y: 0, width: 900, height: 600)
    let hinge = ReaderDivision(frame: CGRect(x: foldX, y: 0, width: 24, height: 600))
    let leaves = try #require(hinge.split(viewport))
    let canvas = ReaderCurlCanvas(viewport: viewport, leftPaper: leaves.first, rightPaper: leaves.second)
    func point(_ viewportX: CGFloat) -> CGPoint { CGPoint(x: viewportX - canvas.frame.minX, y: 320) }

    #expect(canvas.edgeTurnsForward(at: point(8), width: 24) == false)
    #expect(canvas.edgeTurnsForward(at: point(892), width: 24) == true)
    #expect(canvas.edgeTurnsForward(at: point(280), width: 24) == nil)
    #expect(!canvas.acceptsTouch(at: point(foldX)))
    #expect(!canvas.acceptsTouch(at: point(foldX + 12)))
    #expect(!canvas.acceptsTouch(at: point(foldX + 24)))
    #expect(!canvas.acceptsTouch(at: point(-8)))
    #expect(!canvas.acceptsTouch(at: point(908)))
}

@Test func measuredReaderReflowKeepsTheSameWordAcrossSuccessiveGeometries() throws {
    let paragraphs = [
        "The chapter opens with a short first paragraph.",
        (1...380).map { "word\($0)" }.joined(separator: " "),
        "The chapter ends here."
    ]
    let paragraphStarts = [0, tokenizeWords(paragraphs[0]).count, tokenizeWords(paragraphs[0]).count + 380]

    func paginate(wordsPerLine: Int, height: CGFloat, header: CGFloat) -> [PageContent] {
        paginateByMeasuredHeight(
            paragraphs: paragraphs,
            geometry: MeasuredPageGeometry(availableHeight: height, openingHeight: header, paragraphSpacing: 4),
            lineUnit: 12
        ) { text, _, _ in
            ceil(Double(tokenizeWords(text).count) / Double(wordsPerLine)) * 12
        }
    }

    let original = paginate(wordsPerLine: 9, height: 75, header: 32)
    let originalStarts = original.map { $0.firstWord(paragraphStarts: paragraphStarts) }
    let anchor = originalStarts[4]
    for pages in [
        paginate(wordsPerLine: 4, height: 61, header: 36),
        paginate(wordsPerLine: 13, height: 104, header: 42),
        original
    ] {
        let starts = pages.map { $0.firstWord(paragraphStarts: paragraphStarts) }
        let page = try #require(readerContainerIndex(for: anchor, starts: starts))
        let expectedWord = tokenizeWords(paragraphs.joined(separator: " "))[anchor]
        #expect(pages[page].paragraphs.flatMap { tokenizeWords($0.text) }.contains(expectedWord))
    }
    #expect(readerContainerIndex(for: anchor, starts: originalStarts) == 4)
}

@Test func measuredReaderOpeningUsesOnlyFirstPageSpaceAndKeepsWordOffsets() {
    let paragraph = (0..<40).map { "word\($0)" }.joined(separator: " ")
    let pages = paginateByMeasuredHeight(
        paragraphs: [paragraph],
        geometry: MeasuredPageGeometry(availableHeight: 40, openingHeight: 20, paragraphSpacing: 0),
        lineUnit: 10
    ) { text, _, _ in
        ceil(Double(tokenizeWords(text).count) / 4) * 10
    }
    #expect(pages.map { $0.firstWord(paragraphStarts: [0]) } == [0, 8, 24])
    #expect(pages.flatMap(\.paragraphs).flatMap { tokenizeWords($0.text) } == tokenizeWords(paragraph))
}

@Test func measuredReaderBottomClearanceMovesLinesWithoutDroppingWords() throws {
    let words = (0..<120).map { "word\($0)" }
    let paragraphs = [words.joined(separator: " ")]
    func pages(height: CGFloat) -> [PageContent] {
        paginateByMeasuredHeight(
            paragraphs: paragraphs, geometry: MeasuredPageGeometry(availableHeight: height, paragraphSpacing: 0),
            lineUnit: 10
        ) { text, _, _ in
            ceil(Double(tokenizeWords(text).count) / 5) * 10
        }
    }

    let fullHeight = pages(height: 80)
    let reducedHeight = pages(height: 60)
    #expect(fullHeight[0].paragraphs[0].text == words.prefix(40).joined(separator: " "))
    #expect(reducedHeight[0].paragraphs[0].text == words.prefix(30).joined(separator: " "))
    #expect(reducedHeight.flatMap(\.paragraphs).flatMap { tokenizeWords($0.text) } == words)

    let savedWord = fullHeight[2].firstWord(paragraphStarts: [0])
    let starts = reducedHeight.map { $0.firstWord(paragraphStarts: [0]) }
    let restoredPage = try #require(readerContainerIndex(for: savedWord, starts: starts))
    #expect(reducedHeight[restoredPage].paragraphs.flatMap { tokenizeWords($0.text) }.contains(words[savedWord]))
}

@Test func cancelledReflowDiscardsPartialPages() {
    let paragraphs = Array(repeating: "A short paragraph.", count: 20)
    var measuredFragments = 0
    let pages = paginateByMeasuredHeight(
        paragraphs: paragraphs,
        geometry: MeasuredPageGeometry(availableHeight: 200, paragraphSpacing: 4),
        lineUnit: 12, shouldCancel: { measuredFragments == 2 }
    ) { _, _, _ in
        measuredFragments += 1
        return 12
    }
    #expect(measuredFragments == 2)
    #expect(pages.isEmpty)
}

@Test func readerSplitUsesAnOffsetHingeAndKeepsBothLeavesClear() throws {
    let bounds = CGRect(x: 0, y: 0, width: 951, height: 625)
    let crease = ReaderDivision(frame: CGRect(x: 420, y: -50, width: 24, height: 719))
    let leaves = try #require(crease.split(bounds, minimumGutter: 18))
    #expect(crease.axis == .vertical)
    #expect(leaves.first.width == 420)
    #expect(leaves.second.width == 507)
    #expect(leaves.first.maxX == crease.frame.minX)
    #expect(leaves.second.minX == crease.frame.maxX)

    let flat = ReaderDivision(frame: CGRect(x: 432, y: 0, width: 0, height: 625), isActive: false)
    let flatLeaves = try #require(flat.split(bounds, minimumGutter: 18))
    #expect(flatLeaves.first.maxX == 423)
    #expect(flatLeaves.second.minX == 441)
    #expect(flat.presentationRegion(in: bounds) == bounds)
}

@Test func readerPagesEndAboveAHorizontalCreaseAndContinueInOrder() throws {
    let bounds = CGRect(x: 0, y: 0, width: 669, height: 951)
    let crease = ReaderDivision(frame: CGRect(x: -20, y: 375, width: 709, height: 32))
    let panes = try #require(crease.split(bounds))
    #expect(crease.axis == .horizontal)
    #expect(panes.first.maxY == 375)
    #expect(panes.second.minY == 407)
    #expect(crease.presentationRegion(in: bounds) == panes.second)

    let words = (0..<500).map { "word\($0)" }
    let pages = paginateByMeasuredHeight(
        paragraphs: [words.joined(separator: " ")],
        geometry: MeasuredPageGeometry(availableHeight: panes.first.height, paragraphSpacing: 0),
        lineUnit: 20
    ) { text, _, _ in
        ceil(Double(tokenizeWords(text).count) / 5) * 20
    }
    #expect(pages.count > 1)
    #expect(pages.allSatisfy { page in
        let count = page.paragraphs.flatMap { tokenizeWords($0.text) }.count
        return ceil(Double(count) / 5) * 20 <= panes.first.height
    })
    #expect(pages.flatMap(\.paragraphs).flatMap { tokenizeWords($0.text) } == words)
}

@Test func readerUnfoldRestoresTheNarratedWordOnTheRightLeaf() throws {
    let bounds = CGRect(x: 0, y: 0, width: 951, height: 625)
    let crease = ReaderDivision(frame: CGRect(x: 420, y: 0, width: 24, height: 625))
    let leaves = try #require(crease.split(bounds))
    let words = (0..<1000).map { "word\($0)" }
    let chapter = [words.joined(separator: " ")]
    func pages(width: CGFloat) -> [PageContent] {
        paginateByMeasuredHeight(
            paragraphs: chapter, geometry: MeasuredPageGeometry(availableHeight: 120, paragraphSpacing: 0),
            lineUnit: 20
        ) { text, _, _ in
            ceil(Double(tokenizeWords(text).count) / Double(max(1, Int(width / 40)))) * 20
        }
    }
    let outer = pages(width: 466)
    let spread = pages(width: min(leaves.first.width, leaves.second.width))
    let starts = spread.map { $0.firstWord(paragraphStarts: [0]) }

    for outerPage in outer.dropFirst().prefix(4) {
        let word = outerPage.firstWord(paragraphStarts: [0])
        let page = try #require(readerContainerIndex(for: word, starts: starts))
        let pairing = ReaderPagePairing(rightPage: page)
        let previous = pairing.firstPage(in: pairing.spread(containing: page))
        #expect(previous + 1 == page)
        #expect(spread[page].paragraphs.flatMap { tokenizeWords($0.text) }.contains(words[word]))
        #expect(spread[previous].paragraphs.flatMap { tokenizeWords($0.text) }.last == words[starts[page] - 1])
        #expect(pairing.firstPage(in: pairing.spreadCount(pageCount: spread.count) - 1) < spread.count)
    }
    #expect(ReaderPagePairing(rightPage: 0).firstPage(in: 0) == -1)
}
