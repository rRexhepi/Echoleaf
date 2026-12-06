import Foundation
import Testing
@testable import InkAndEchoCore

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
