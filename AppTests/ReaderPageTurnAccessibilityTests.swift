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
        var announced: [String] = []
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
                .modifier(ReaderPageScrollAction(scroll: turns ? ReaderPageScroll(
                    turn: { coordinator.flipPage(forward: $0) },
                    announcement: { "Page \(index + 1) of 5" },
                    announce: { announced.append($0) }
                ) : nil)))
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
        try await Task.sleep(for: .milliseconds(50))
        // Each turn says the page it shows, read once the turn has moved it.
        XCTAssertEqual(announced, Array(repeating: "Page 4 of 5", count: 5))

        // Scrolling mode has no page turn: nothing moves or is said.
        XCTAssertTrue(try readingPage(turns: false).accessibilityScroll(.left))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(index, 3)
        XCTAssertEqual(announced.count, 5)
    }

    private var hosts: [UIViewController] = []

    /// The spread's turn strips stay out of the accessibility tree: pages
    /// turn by the page's scroll action.
    func testTurnStripsExposeNoAccessibilityElement() throws {
        for forward in [false, true] {
            let host = UIHostingController(rootView: ReaderSpreadTurnStrip(forward: forward) { _ in }
                .frame(width: 40, height: 300))
            host.view.frame = CGRect(x: 0, y: 0, width: 40, height: 300)
            host.view.layoutIfNeeded()
            // Not even an unlabelled node, which VoiceOver stopped on.
            XCTAssertTrue(Self.nodes(in: host.view).allSatisfy { $0 is UIView })
        }
    }

    func testTurnStripsStepAsideForVoiceOverAndSwitchControl() {
        let strip = CGRect(x: 0, y: 0, width: 40, height: 300)
        XCTAssertTrue(ReaderSpreadTurnStrip.isOffered(in: strip, voiceOver: false, switchControl: false))
        XCTAssertFalse(ReaderSpreadTurnStrip.isOffered(in: strip, voiceOver: true, switchControl: false))
        XCTAssertFalse(ReaderSpreadTurnStrip.isOffered(in: strip, voiceOver: false, switchControl: true))
        XCTAssertFalse(ReaderSpreadTurnStrip.isOffered(in: .zero, voiceOver: false, switchControl: false))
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

/// A three-finger swipe starts on the focused paragraph, a text view that
/// never scrolls: it turns its page through the pager's own flip.
@MainActor
final class ReaderParagraphScrollTests: XCTestCase {
    func testAParagraphsScrollTurnsTheSinglePageAndTheSpread() async throws {
        for spread in [false, true] {
            var index = 2
            var announced: [String] = []
            let pager = PageCurlReaderContainer(
                totalPages: 8, currentIndex: Binding(get: { index }, set: { index = $0 }), useSpread: spread,
                paperColor: .white, pageBuilder: { _ in AnyView(Color.white) },
                fillerBuilder: { _ in AnyView(Color.white) }, flipController: .constant(nil), animationsEnabled: false
            )
            let coordinator = pager.makeCoordinator()
            let view = HighlightableTextView.InnerTextView()
            view.isScrollEnabled = false
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.font = .systemFont(ofSize: 17)
            view.text = Array(repeating: "Every afternoon the children played in the garden.", count: 4).joined(separator: " ")
            view.frame = CGRect(x: 0, y: 0, width: 200, height: 400)
            view.layoutIfNeeded()
            view.layoutManager.ensureLayout(for: view.textContainer)
            view.pageScroll = ReaderPageScroll(
                turn: { coordinator.flipPage(forward: $0) },
                announcement: { "Page \(index + 1) of 8" },
                announce: { announced.append($0) }
            )
            let step = spread ? 2 : 1
            XCTAssertTrue(view.accessibilityScroll(.left))
            XCTAssertEqual(index, 2 + step, spread ? "spread" : "single page")
            // A row half under the player reads through its visible lines.
            view.accessibleHeight = 30
            let lines = try XCTUnwrap(view.accessibilityElements?.first as? NSObject)
            XCTAssertTrue(lines.accessibilityScroll(.right))
            XCTAssertEqual(index, 2, spread ? "spread" : "single page")
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(announced.count, 2)
        }
    }

    /// The page shown on opening is built before its pager publishes the
    /// turn, and a pager can be built again under the same page.
    func testAParagraphFindsItsPagersTurnWhenTheScrollComes() {
        func makePager(_ index: Binding<Int>) -> PageCurlReaderContainer.Coordinator {
            PageCurlReaderContainer(
                totalPages: 8, currentIndex: index, useSpread: false, paperColor: .white,
                pageBuilder: { _ in AnyView(Color.white) }, fillerBuilder: { _ in AnyView(Color.white) },
                flipController: .constant(nil), animationsEnabled: false
            ).makeCoordinator()
        }
        var flip: ((Bool) -> Bool)?
        let view = HighlightableTextView.InnerTextView()
        var scroll = ReaderPageScroll.turning(by: { flip }, announcement: { "" })
        scroll.announce = { _ in }
        view.pageScroll = scroll
        XCTAssertFalse(view.accessibilityScroll(.left), "No pager yet")

        var first = 2
        let pager = makePager(Binding(get: { first }, set: { first = $0 }))
        flip = { pager.flipPage(forward: $0) }
        XCTAssertTrue(view.accessibilityScroll(.left))
        XCTAssertEqual(first, 3)

        var second = 5
        let rebuilt = makePager(Binding(get: { second }, set: { second = $0 }))
        flip = { rebuilt.flipPage(forward: $0) }
        XCTAssertTrue(view.accessibilityScroll(.right))
        XCTAssertEqual(second, 4)
        XCTAssertEqual(first, 3, "The old pager does not turn")
    }

    func testAParagraphOutsideThePagerLeavesTheScrollToItsScrollView() {
        let view = HighlightableTextView.InnerTextView()
        view.isScrollEnabled = false
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
        XCTAssertFalse(view.accessibilityScroll(.left))
    }
}
