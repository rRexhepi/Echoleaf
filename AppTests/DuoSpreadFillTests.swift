import InkAndEchoCore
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

    /// The open Duo's leaf: 391 points wide, 591 tall, with a 62-point
    /// player strip whose capsule starts 6 points inside it.
    static func duoLeaf(size: CGFloat, balances: Bool = true) -> ReaderGeometry {
        ReaderGeometry(
            area: CGSize(width: 391, height: 591), audioClearance: 62, marginFraction: 0.08,
            typography: ReaderBodyStyle(choice: .literata, size: size, lineSpacing: 1.5, justify: false, indent: true, dropCap: false),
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
        for size: CGFloat in [18, 32] {
            let geometry = Self.duoLeaf(size: size)
            let leaves = Self.leaves(geometry, chapters)
            let top = geometry.textTop(capsuleHeight: 62)
            // Where a leaf filled to its last whole line ends.
            let level = geometry.area.height - 56 - top - geometry.availableHeight
            var exempt: [String] = []
            for leaf in leaves {
                let leftover = leaf.bottom - level
                let name = "size \(Int(size)) chapter \(leaf.chapter) leaf \(leaf.page)"
                if leftover < 0.5 {
                    XCTAssertEqual(leaf.bottom, leaf.top, accuracy: 3, name)
                    continue
                }
                let reason: String
                if leaf.endsChapter {
                    reason = "ends the chapter"
                } else if leaf.gaps == 0 {
                    reason = "no paragraph gap"
                } else {
                    XCTAssertGreaterThan(leftover / CGFloat(leaf.gaps), ReaderGeometry.maxGapStretch,
                                         "\(name) should spread its \(leftover) points")
                    reason = String(format: "%.1f points a gap", leftover / CGFloat(leaf.gaps))
                }
                exempt.append(String(format: "%@: %.1f above, %.1f below (%@)", name, leaf.top, leaf.bottom, reason))
            }
            // A spread's two leaves end level when neither is exempt.
            for (left, right) in zip(leaves, leaves.dropFirst()) where left.page % 2 == 1 {
                if left.bottom - level < 0.5, right.bottom - level < 0.5 {
                    XCTAssertEqual(left.bottom, right.bottom, accuracy: 1, "size \(Int(size)) leaves \(left.page), \(right.page)")
                }
            }
            print("C17b size \(Int(size)): \(leaves.count) leaves, \(exempt.count) exempt\n" + exempt.joined(separator: "\n"))
        }
    }
}
