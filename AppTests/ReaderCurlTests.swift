import InkAndEchoCore
import SwiftUI
import UIKit
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderCurlTests: XCTestCase {
    func testAsymmetricDuoCurlHostsPaintBothTurningFaces() throws {
        let viewport = CGRect(x: 0, y: 0, width: 871, height: 591)
        let crease = ReaderDivision(frame: CGRect(x: 455, y: 0, width: 39, height: 591))
        let leaves = try XCTUnwrap(crease.split(viewport))
        let canvas = ReaderCurlCanvas(viewport: viewport, leftPaper: leaves.first, rightPaper: leaves.second)
        let paper = UIColor(red: 0.92, green: 0.88, blue: 0.78, alpha: 1)
        // The native host must cover the whole face even when the SwiftUI
        // content leaves some of its half clear.
        let clearPage = AnyView(Color.clear)
        let pager = PageCurlReaderContainer(
            totalPages: 6, currentIndex: .constant(2), useSpread: true, paperColor: paper,
            pageBuilder: { _ in clearPage }, fillerBuilder: { _ in clearPage },
            flipController: .constant(nil), curlCanvas: canvas
        )
        let coordinator = pager.makeCoordinator()
        let nativePager = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        let left = IndexedHostingController(pageIndex: 2, rootView: clearPage, paperColor: paper)
        let right = IndexedHostingController(pageIndex: 3, rootView: clearPage, paperColor: paper)

        let backward = try XCTUnwrap(coordinator.pageViewController(nativePager, viewControllerBefore: left))
        let forward = try XCTUnwrap(coordinator.pageViewController(nativePager, viewControllerAfter: right))
        for (index, face) in [(1, backward), (4, forward)] {
            XCTAssertEqual((face as? IndexedHostingController)?.pageIndex, index)
            XCTAssertEqual(face.view.backgroundColor, paper, "Native curl face at slot \(index)")
            XCTAssertTrue(face.view.isOpaque)
            XCTAssertTrue(face.view.layer.isOpaque)
        }
    }
}
