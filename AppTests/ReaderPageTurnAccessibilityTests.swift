import SwiftUI
import UIKit
import XCTest
@testable import InkAndEcho

/// Without a running assistive client, iOS builds none of SwiftUI's
/// accessibility nodes for a hosted view; the Mac builds them.
@MainActor
final class ReaderPageTurnAccessibilityTests: XCTestCase {
    override func setUpWithError() throws {
        #if !targetEnvironment(macCatalyst)
        throw XCTSkip("Runs on Mac Catalyst")
        #endif
    }

    /// Switch Control and Voice Control reach the spread's turn strips as
    /// labelled buttons that turn the page.
    func testTurnStripsAreLabelledButtons() throws {
        for forward in [false, true] {
            var turns: [Bool] = []
            let host = UIHostingController(rootView: ReaderSpreadTurnStrip(forward: forward) { turns.append($0) }
                .frame(width: 40, height: 300))
            host.view.frame = CGRect(x: 0, y: 0, width: 40, height: 300)
            host.view.layoutIfNeeded()
            let strip = try XCTUnwrap(Self.nodes(in: host.view).first { $0.isAccessibilityElement })
            XCTAssertEqual(strip.accessibilityLabel, forward ? "Next Page" : "Previous Page")
            XCTAssertTrue(strip.accessibilityTraits.contains(.button))
            XCTAssertTrue(strip.accessibilityActivate())
            XCTAssertEqual(turns, [forward])
        }
    }

    /// Every accessibility node under `object`, containers included.
    static func nodes(in object: NSObject) -> [NSObject] {
        if object.isAccessibilityElement { return [object] }
        let count = object.accessibilityElementCount()
        var children = (object.accessibilityElements as? [NSObject]) ?? (0..<(count == NSNotFound ? 0 : max(0, count)))
            .compactMap { object.accessibilityElement(at: $0) as? NSObject }
        if children.isEmpty, let view = object as? UIView { children = view.subviews }
        return [object] + children.flatMap { nodes(in: $0) }
    }
}
