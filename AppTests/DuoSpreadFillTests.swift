@testable import InkAndEchoCore
import SwiftUI
import XCTest
@testable import InkAndEcho

/// Brief 40 C17b, on the Duo spread only: a paragraph's first line may end a
/// leaf, a paragraph's last line never starts one alone, and a full leaf
/// spreads what is left under its last line into its paragraph gaps (at
/// most 8 points each), so the space below its text equals the space above.
@MainActor
final class DuoSpreadFillTests: XCTestCase {
    struct Leaf {
        let chapter: Int
        let page: Int
        let top: CGFloat
        let bottom: CGFloat
        let gaps: Int
        let endsChapter: Bool
    }

    /// The open Duo's leaf: 371 points wide (a 311.7-point column), 591 tall, with a 62-point
    /// player strip whose capsule starts 6 points inside it.
    static func duoLeaf(size: CGFloat, indent: Bool = true, balances: Bool = true) -> ReaderGeometry {
        ReaderGeometry(
            area: CGSize(width: 371, height: 591), audioClearance: 62, marginFraction: 0.08,
            typography: ReaderBodyStyle(choice: .literata, size: size, lineSpacing: 1.5, justify: false, indent: indent, dropCap: false),
            scroll: false, configuration: "c17b", balancesText: balances
        )
    }

    static func sampleChapters() async throws -> [ReaderChapter] {
        let epub = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "epub"))
        let imported = try await EPUBImporter().importBook(from: epub)
        var number = 1
        var words = 0
        return imported.segments.map { segment in
            let chapter = ReaderChapter(
                segment: segment, number: number, author: imported.author, bookStartWord: words,
                hasCover: imported.coverImageData != nil, presentation: imported.readerPresentation[segment.id]
            )
            words += chapter.wordCount
            if chapter.opening != nil { number += 1 }
            return chapter
        }.filter { !$0.isCover }
    }

    static func leaves(_ geometry: ReaderGeometry, _ chapters: [ReaderChapter]) -> [Leaf] {
        let top = geometry.textTop(capsuleHeight: 62)
        let reference = geometry.area.height - 56
        return chapters.enumerated().flatMap { chapterIndex, chapter in
            let pages = geometry.pages(for: chapter)
            return pages.enumerated().map { index, page in
                Leaf(
                    chapter: chapterIndex, page: index, top: top,
                    bottom: reference - top - geometry.textHeight(of: page, at: index, in: chapter),
                    gaps: max(0, page.paragraphs.count - 1), endsChapter: index == pages.count - 1
                )
            }
        }
    }

    /// Every leaf of the sample book ends level with as much space below its
    /// text as above, unless the rule exempts it: it ends its chapter, it
    /// has no paragraph gap, or what is left would need more than 8 points
    /// a gap. Exempt leaves are listed, and each reason is checked.
    func testEveryFullLeafOfTheSampleBookEndsLevel() async throws {
        let chapters = try await Self.sampleChapters()
        // The leaves each style exempts, by index and reason. Indented text
        // keeps room only where a paragraph's last line could not start the
        // next leaf alone and the line left over needs more than 8 points a
        // gap; with indents off the paragraph spacing leaves some leaves a
        // line short (accepted, as on Flutter).
        // 18 points is the Duo's default and 21 the largest Literata size it
        // shows as a spread (a spread needs 32 average characters a line);
        // 32 points checks the algorithm only.
        let expected: [String: [String]] = [
            "18 indented": ["4 no gap", "11 gap"],
            "21 indented": ["19 gap", "20 end"],
            "32 indented": ["0 gap", "17 no gap", "36 no gap", "48 end"],
            "18 indents off": ["1 gap", "3 gap", "6 gap", "8 no gap", "15 end"],
            "21 indents off": ["1 gap", "4 gap", "8 gap", "9 no gap", "10 gap", "12 gap", "13 gap", "17 gap", "19 gap",
                               "21 gap", "22 end"],
            "32 indents off": ["1 gap", "3 gap", "5 gap", "6 gap", "7 gap", "8 gap", "15 no gap", "16 gap", "17 gap",
                               "19 gap", "28 gap", "30 gap", "35 gap", "36 gap", "38 gap", "40 gap", "42 gap", "43 gap",
                               "45 gap", "46 no gap", "48 gap", "49 gap", "50 end"],
        ]
        for (size, indent) in [(CGFloat(18), true), (21, true), (32, true), (18, false), (21, false), (32, false)] {
            let geometry = Self.duoLeaf(size: size, indent: indent)
            let leaves = Self.leaves(geometry, chapters)
            let top = geometry.textTop(capsuleHeight: 62)
            // Where a leaf filled to its last whole line ends.
            let level = geometry.area.height - 56 - top - geometry.availableHeight
            var exempt: [String] = []
            var kinds: [String] = []
            for leaf in leaves {
                let leftover = leaf.bottom - level
                let name = "size \(Int(size))\(indent ? "" : " indents off") chapter \(leaf.chapter) leaf \(leaf.page)"
                // Level: as much space below the text as above it.
                if abs(leaf.bottom - leaf.top) <= 3 { continue }
                let reason: String
                if leaf.endsChapter {
                    reason = "ends the chapter"
                    kinds.append("\(leaf.page) end")
                } else if leaf.gaps == 0 {
                    reason = "no paragraph gap"
                    kinds.append("\(leaf.page) no gap")
                } else {
                    kinds.append("\(leaf.page) gap")
                    XCTAssertGreaterThan(leftover / CGFloat(leaf.gaps), ReaderGeometry.maxGapStretch,
                                         "\(name) should spread its \(leftover) points")
                    reason = String(format: "%.1f points a gap", leftover / CGFloat(leaf.gaps))
                }
                exempt.append(String(format: "%@: %.1f above, %.1f below (%@)", name, leaf.top, leaf.bottom, reason))
            }
            // A spread's two leaves end level when neither is exempt.
            for (left, right) in zip(leaves, leaves.dropFirst()) where left.page % 2 == 1 {
                if abs(left.bottom - left.top) <= 3, abs(right.bottom - right.top) <= 3 {
                    XCTAssertEqual(left.bottom, right.bottom, accuracy: 1, "size \(Int(size)) leaves \(left.page), \(right.page)")
                }
            }
            let style = "\(Int(size)) \(indent ? "indented" : "indents off")"
            XCTAssertEqual(kinds, expected[style], "Exempt leaves at \(style)")
            print("C17b size \(Int(size))\(indent ? "" : " indents off"): \(leaves.count) leaves, \(exempt.count) exempt\n"
                + exempt.joined(separator: "\n"))
        }
    }

    /// Single pages and scroll mode keep their layout: the same pages as
    /// the paginator without the spread's rules, and the indent setting's
    /// paragraph spacing.
    func testSinglePagesAndScrollModeKeepTheirLayout() async throws {
        let chapters = try await Self.sampleChapters()
        for size: CGFloat in [18, 32] {
            for indent in [true, false] {
                let single = Self.duoLeaf(size: size, indent: indent, balances: false)
                let scroll = ReaderGeometry(
                    area: single.area, audioClearance: single.audioClearance, marginFraction: single.marginFraction,
                    typography: single.typography, scroll: true, configuration: "c17b"
                )
                for chapter in chapters {
                    // Every gap keeps the indent setting's spacing.
                    for geometry in [single, scroll] {
                        for previous in chapter.paragraphs.indices.dropLast() {
                            XCTAssertEqual(geometry.spacing(between: previous, and: previous + 1, in: chapter),
                                           single.typography.paragraphSpacing)
                        }
                    }
                    let plain = paginateByMeasuredHeight(
                        paragraphs: chapter.paragraphs,
                        geometry: MeasuredPageGeometry(
                            availableHeight: single.availableHeight,
                            openingHeight: chapter.opening.map { single.openingMetrics(for: $0).height } ?? 0,
                            paragraphSpacing: single.typography.paragraphSpacing
                        ),
                        lineUnit: single.typography.lineUnit
                    ) { text, index, startsParagraph in
                        single.fragmentHeight(text, paragraph: index, startsParagraph: startsParagraph, in: chapter)
                    }
                    func key(_ pages: [PageContent]) -> [String] {
                        pages.map { page in
                            page.paragraphs.map { "\($0.originalIndex)+\($0.wordOffsetWithinParagraph):\($0.text.count)" }
                                .joined(separator: " ") + " stretch \(page.gapStretch)"
                        }
                    }
                    XCTAssertEqual(key(single.pages(for: chapter)), key(plain), "size \(size), indent \(indent)")
                }
            }
        }
    }

    /// Decision D drops the spacing only where an indent sets two body
    /// paragraphs apart: front matter, the title, the byline and the
    /// chapter's first paragraph keep it, and the leaf still ends level.
    func testOnlyIndentedBodyParagraphsLoseTheirSpacing() {
        let geometry = Self.duoLeaf(size: 18)
        let spacing = geometry.typography.paragraphSpacing
        let body = (1...6).map { _ in
            "The children came back and played in the Giant's garden every afternoon, and the trees were glad."
        }
        let story = ReaderChapter(
            segment: TextSegment(id: "giant", title: "The Selfish Giant", text: (["The Selfish Giant", "Oscar Wilde"] + body)
                .joined(separator: "\n\n")),
            number: 1, author: "Oscar Wilde", bookStartWord: 0, hasCover: false
        )
        let page = PageContent(index: 0, paragraphs: (0..<5).map {
            PagedParagraph(originalIndex: $0, text: story.paragraphs[$0], wordOffsetWithinParagraph: 0, id: $0)
        })
        // Title, byline, the first body paragraph, then two indented ones.
        XCTAssertEqual(geometry.rowSpacings(for: page, in: story), [0, spacing, spacing, 0, 0])

        let notes = ReaderChapter(
            segment: TextSegment(id: "dedication", title: "Dedication", text: (1...12).map { "To reader \($0)." }
                .joined(separator: "\n\n")),
            number: 1, author: "Oscar Wilde", bookStartWord: 0, hasCover: false,
            presentation: ReaderSectionPresentation(kind: .frontMatter)
        )
        let frontPages = geometry.pages(for: notes)
        XCTAssertTrue(geometry.rowSpacings(for: frontPages[0], in: notes).dropFirst()
            .allSatisfy { $0 >= spacing }, "Front matter keeps its spacing")
        for chapter in [story, notes] {
            let leaves = Self.leaves(geometry, [chapter])
            let level = geometry.area.height - 56 - geometry.textTop(capsuleHeight: 62) - geometry.availableHeight
            for leaf in leaves where !leaf.endsChapter && leaf.gaps > 0 {
                let leftover = leaf.bottom - level
                if leftover >= 0.5 {
                    XCTAssertGreaterThan(leftover / CGFloat(leaf.gaps), ReaderGeometry.maxGapStretch)
                } else {
                    XCTAssertEqual(leaf.bottom, leaf.top, accuracy: 3)
                }
            }
        }
    }

    /// A page draws its rows with the spacing pagination measured, so every
    /// leaf's rows stack exactly to its measured height.
    func testThePageDrawsTheSpacingItWasMeasuredWith() async throws {
        let chapters = try await Self.sampleChapters()
        let chapter = try XCTUnwrap(chapters.first)
        for geometry in [Self.duoLeaf(size: 18), Self.duoLeaf(size: 18, balances: false)] {
            for (index, page) in geometry.pages(for: chapter).enumerated() where page.paragraphs.count > 1 {
                let rows = ReaderPageRows(geometry: geometry, chapter: chapter, page: page) { paragraph in
                    Color.clear.frame(height: geometry.fragmentHeight(
                        paragraph.text, paragraph: paragraph.originalIndex,
                        startsParagraph: paragraph.wordOffsetWithinParagraph == 0, in: chapter
                    ))
                }
                let drawn = UIHostingController(rootView: rows)
                    .sizeThatFits(in: CGSize(width: geometry.columnWidth, height: .greatestFiniteMagnitude)).height
                let opening = index == 0 ? chapter.opening.map { geometry.openingMetrics(for: $0).height } ?? 0 : 0
                XCTAssertEqual(drawn, geometry.textHeight(of: page, at: index, in: chapter) - opening, accuracy: 0.5,
                               "leaf \(index), spread \(geometry.balancesText)")
            }
        }
    }
}
