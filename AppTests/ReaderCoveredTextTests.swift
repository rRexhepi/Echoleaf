import UIKit
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderCoveredTextTests: XCTestCase {
    func testTextViewReadsOnlyTheLinesAboveThePlayer() {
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
        XCTAssertEqual(view.accessibilityValue, full)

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
        // Two whole lines above the player, the third mostly under it.
        view.accessibleHeight = lines[2].rect.minY + 5
        XCTAssertEqual(view.accessibilityValue, text(throughLine: 1))
        view.accessibleHeight = lines[2].rect.maxY
        XCTAssertEqual(view.accessibilityValue, text(throughLine: 2))
        view.accessibleHeight = 0
        XCTAssertEqual(view.accessibilityValue, "")

        view.accessibleHeight = nil
        XCTAssertEqual(view.accessibilityValue, full)
    }
}
