import InkAndEchoCore
import SwiftUI
import XCTest
@testable import InkAndEcho

/// Brief 40 C2: VoiceOver's actions follow the paragraph menu's order, and
/// the reader-level controls toggle, which is not a menu item, comes last.
@MainActor
final class ParagraphActionOrderTests: XCTestCase {
    func testVoiceOverActionsFollowTheMenuThenTheControlsToggle() {
        let locator = Annotation.locator(segmentID: "one", paragraphIndex: 0)
        let row = ParagraphRow(
            text: "Every afternoon the children played in the garden.", paragraphIndex: 0, wordOffset: 0,
            chunkWordOffset: 0, hasAudio: true, seekEnabled: true, segmentID: "one",
            activeWordTracker: ActiveWordTracker(), highlightMode: .none,
            annotations: [
                Annotation(cfiStart: locator, cfiEnd: locator, kind: .highlight, color: .amber),
                Annotation(cfiStart: locator, cfiEnd: locator, kind: .bookmark),
                Annotation(cfiStart: locator, cfiEnd: locator, kind: .note, note: "Spring"),
            ],
            palette: ReaderPalette(theme: .paper, scheme: .light),
            typography: ReaderBodyStyle(choice: .literata, size: 18, lineSpacing: 1.5, justify: true, indent: true, dropCap: false),
            menuWidth: 44, startsParagraph: true, isChapterFirst: false,
            onToggleChrome: {}, onPlayFromWord: { _ in }, onHighlight: { _ in }, onBookmark: {}, onAddNote: {},
            onTapNote: { _ in }, onDelete: { _ in }, onToggleWord: { _ in }, onPaintWord: { _ in }, onPaintEnded: {}
        )
        XCTAssertEqual(row.paragraphMenu().children.map(\.title), [
            "Play from Here", "Highlight", "Add Note…", "Remove Bookmark", "Note: Spring", "Copy Paragraph",
        ])
        let otherColors = AnnotationColor.allCases.filter { $0 != .amber }.map { "Highlight \($0.rawValue.capitalized)" }
        XCTAssertEqual(row.accessibilityActions().map(\.name), ["Play from Here"] + otherColors + [
            "Remove Highlight", "Add Note…", "Remove Bookmark", "View Note: Spring", "Delete Note: Spring",
            "Copy Paragraph", "Show or Hide Reader Controls",
        ])
    }
}
