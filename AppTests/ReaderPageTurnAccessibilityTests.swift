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

    /// VoiceOver's three-finger swipes on the page turn it through the
    /// pager's own flip, as an edge tap does, and then announce the page.
    func testScrollingThePageTurnsItLikeAnEdgeTap() async throws {
        var index = 2
        var announcements = 0
        let pager = PageCurlReaderContainer(
            totalPages: 5, currentIndex: Binding(get: { index }, set: { index = $0 }), useSpread: false,
            paperColor: .white, pageBuilder: { _ in AnyView(Color.white) }, fillerBuilder: { _ in AnyView(Color.white) },
            flipController: .constant(nil), animationsEnabled: false
        )
        let coordinator = pager.makeCoordinator()
        func readingPage(turns: Bool) throws -> NSObject {
            let host = UIHostingController(rootView: Text("Every afternoon").frame(width: 200, height: 200)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Reading page")
                .modifier(ReaderPageScrollAction(
                    turn: turns ? { coordinator.flipPage(forward: $0) } : nil,
                    announcement: {
                        announcements += 1
                        return "Page \(index + 1) of 5"
                    }
                )))
            host.view.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
            host.view.layoutIfNeeded()
            hosts.append(host)
            return try XCTUnwrap(Self.nodes(in: host.view).first { $0.accessibilityLabel == "Reading page" })
        }
        let page = try readingPage(turns: true)
        for (direction, expected) in [(UIAccessibilityScrollDirection.left, 3), (.right, 2), (.up, 3), (.down, 2), (.next, 3)] {
            XCTAssertTrue(page.accessibilityScroll(direction))
            XCTAssertEqual(index, expected, "after scrolling \(direction.rawValue)")
        }
        await Task.yield()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(announcements, 5)

        // Scrolling mode has no page turn: nothing moves or is said.
        XCTAssertTrue(try readingPage(turns: false).accessibilityScroll(.left))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(index, 3)
        XCTAssertEqual(announcements, 5)
    }

    private var hosts: [UIViewController] = []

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
