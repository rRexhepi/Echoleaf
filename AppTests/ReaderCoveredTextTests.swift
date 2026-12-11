import UIKit
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderCoveredTextTests: XCTestCase {
    func testTextViewReadsOnlyTheLinesAboveThePlayer() throws {
        let view = HighlightableTextView.InnerTextView()
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.font = .systemFont(ofSize: 17)
        view.text = Array(repeating: "Every afternoon the children played in the garden.", count: 8).joined(separator: " ")
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 2_000)
        view.layoutIfNeeded()
        view.layoutManager.ensureLayout(for: view.textContainer)
        let full = view.text ?? ""
        // As with VoiceOver running: the text view is a text element.
        view.isAccessibilityElement = true
        XCTAssertTrue(view.isAccessibilityElement)
        XCTAssertNil(view.visibleAccessibleText)

        var lines: [(rect: CGRect, glyphs: NSRange)] = []
        view.layoutManager.enumerateLineFragments(
            forGlyphRange: view.layoutManager.glyphRange(for: view.textContainer)
        ) { rect, _, _, glyphs, _ in lines.append((rect, glyphs)) }
        XCTAssertGreaterThan(lines.count, 4)
        func text(throughLine index: Int) -> String {
            let characters = view.layoutManager.characterRange(
                forGlyphRange: NSRange(location: 0, length: NSMaxRange(lines[index].glyphs)), actualGlyphRange: nil
            )
            return (full as NSString).substring(with: characters)
        }
        // Two whole lines above the player, the third mostly under it. The
        // text view stops being a text element, so neither the line rotor nor
        // Read All can reach the covered lines: one element reads the rest.
        view.accessibleHeight = lines[2].rect.minY + 5
        XCTAssertFalse(view.isAccessibilityElement)
        let element = try XCTUnwrap(view.accessibilityElements?.first as? UIAccessibilityElement)
        XCTAssertEqual(view.accessibilityElements?.count, 1)
        XCTAssertEqual(element.accessibilityLabel, text(throughLine: 1))
        XCTAssertEqual(element.accessibilityFrameInContainerSpace.height, lines[2].rect.minY + 5)
        view.accessibleHeight = lines[2].rect.maxY
        XCTAssertEqual((view.accessibilityElements?.first as? UIAccessibilityElement)?.accessibilityLabel,
                       text(throughLine: 2))
        // Wholly covered: nothing to read.
        view.accessibleHeight = 0
        XCTAssertEqual(view.accessibilityElements?.count, 0)

        view.accessibleHeight = nil
        XCTAssertTrue(view.isAccessibilityElement)
    }

    func testRowsUnderThePlayerAreHiddenAndCrossingRowsAreTrimmed() {
        XCTAssertEqual(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 0, width: 300, height: 200), coveredFrom: nil), .open)
        XCTAssertEqual(ReaderCoveredRow.coverage(of: nil, coveredFrom: 500), .open)
        // Wholly above the player.
        XCTAssertEqual(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 100, width: 300, height: 200), coveredFrom: 500), .open)
        // Running under it: only the part above is read.
        XCTAssertEqual(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 400, width: 300, height: 200), coveredFrom: 500),
                       .partial(100))
        // Starting at or under it: hidden, never a zero or negative height.
        XCTAssertEqual(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 500, width: 300, height: 80), coveredFrom: 500), .hidden)
        XCTAssertEqual(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 560, width: 300, height: 80), coveredFrom: 500), .hidden)
        XCTAssertNil(ReaderCoveredRow.coverage(of: CGRect(x: 0, y: 560, width: 300, height: 80), coveredFrom: 500).partialHeight)
    }
}
