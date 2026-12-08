import Foundation
import Testing
@testable import InkAndEchoCore

@Test func spreadTurnsExposeTheBackAndNextPageOfOneLeaf() throws {
    let pairing = ReaderPagePairing()
    let forward = try #require(ReaderLeafTurn(spread: 0, forward: true, pairing: pairing, pageCount: 5))
    #expect(forward.source == .right)
    #expect(forward.frontPage == 1)
    #expect(forward.backPage == 2)
    #expect(forward.revealedPage == 3)
    #expect(forward.landingPage == 2)

    let reverse = try #require(ReaderLeafTurn(spread: 1, forward: false, pairing: pairing, pageCount: 5))
    #expect(reverse.source == .left)
    #expect(reverse.frontPage == forward.backPage)
    #expect(reverse.backPage == forward.frontPage)
    #expect(reverse.revealedPage == 0)
    #expect(reverse.landingPage == 0)

    let last = try #require(ReaderLeafTurn(spread: 1, forward: true, pairing: pairing, pageCount: 5))
    #expect(last.backPage == 4)
    #expect(last.revealedPage == 5) // Trailing filler stays on the right.
    #expect(ReaderLeafTurn(spread: 2, forward: true, pairing: pairing, pageCount: 5) == nil)
    #expect(ReaderLeafTurn(spread: 0, forward: false, pairing: pairing, pageCount: 5) == nil)
}

@Test func spreadTurnsKeepTheShiftedUnfoldPairingAndLeadingFiller() throws {
    let pairing = ReaderPagePairing(rightPage: 0)
    let forward = try #require(ReaderLeafTurn(spread: 0, forward: true, pairing: pairing, pageCount: 3))
    #expect(forward.frontPage == 0)
    #expect(forward.backPage == 1)
    #expect(forward.revealedPage == 2)
    #expect(forward.landingPage == 1)

    let reverse = try #require(ReaderLeafTurn(spread: 1, forward: false, pairing: pairing, pageCount: 3))
    #expect(reverse.frontPage == 1)
    #expect(reverse.backPage == 0)
    #expect(reverse.revealedPage == -1)
    #expect(reverse.landingPage == 0)
}

@Test func bothLeafFacesPivotOnTheAsymmetricGutter() throws {
    let bounds = CGRect(x: 0, y: 0, width: 900, height: 600)
    let hinge = ReaderDivision(frame: CGRect(x: 390, y: 0, width: 24, height: 600))
    let leaves = try #require(hinge.split(bounds))
    let pairing = ReaderPagePairing()
    let forward = try #require(ReaderLeafTurn(spread: 0, forward: true, pairing: pairing, pageCount: 4))
    let reverse = try #require(ReaderLeafTurn(spread: 1, forward: false, pairing: pairing, pageCount: 4))

    let start = forward.pose(progress: 0, left: leaves.first, right: leaves.second)
    let end = forward.pose(progress: 1, left: leaves.first, right: leaves.second)
    #expect(start.restFrame == CGRect(x: 414, y: 0, width: 486, height: 600))
    #expect(end.restFrame == CGRect(x: 0, y: 0, width: 390, height: 600))
    #expect(start.angle == 0 && end.angle == 0)
    #expect(!start.showsBack && end.showsBack)

    for progress in [0.0, 0.25, 0.5, 0.75, 1.0] {
        let forwardPose = forward.pose(progress: progress, left: leaves.first, right: leaves.second)
        let reversePose = reverse.pose(progress: progress, left: leaves.first, right: leaves.second)
        #expect(forwardPose.pivotX == 402 && reversePose.pivotX == 402)
        #expect(forwardPose.angle == -reversePose.angle)
    }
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
