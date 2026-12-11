import Foundation
import Testing
@testable import InkAndEchoCore

@Test(arguments: [
    (leading: CGFloat(0), trailing: CGFloat(80), paperWidth: CGFloat(377), leftEdge: CGFloat(78)),
    (leading: CGFloat(80), trailing: CGFloat(0), paperWidth: CGFloat(375), leftEdge: CGFloat(0)),
    (leading: CGFloat(0), trailing: CGFloat(0), paperWidth: CGFloat(455), leftEdge: CGFloat(0)),
])
func duoSpreadFitsSymmetricLeavesAndOpaqueCurlHalves(
    insets: (leading: CGFloat, trailing: CGFloat, paperWidth: CGFloat, leftEdge: CGFloat)
) throws {
    // On the open Duo, the window is 951 pt wide with a 39 pt crease.
    // The device can reserve a status column where the simulator has no inset.
    let viewport = CGRect(x: 0, y: 0, width: 951 - insets.leading - insets.trailing, height: 591)
    let crease = ReaderDivision(frame: CGRect(x: 455 - insets.leading, y: 0, width: 39, height: 591))
    let leaves = try #require(crease.split(viewport, minimumGutter: 18, symmetric: true))
    #expect(leaves.first.width == insets.paperWidth)
    #expect(leaves.second.width == insets.paperWidth)
    #expect(leaves.first.minX == insets.leftEdge)
    #expect(crease.frame.midX - leaves.first.minX == leaves.second.maxX - crease.frame.midX)
    #expect(viewport.contains(leaves.first) && viewport.contains(leaves.second))

    let canvas = ReaderCurlCanvas(viewport: viewport, leftPaper: leaves.first, rightPaper: leaves.second)
    #expect(canvas.frame.midX == crease.frame.midX)
    #expect(canvas.gutter == crease.frame)
    let halfWidth = canvas.frame.width / 2
    let halfGutter = canvas.gutter.width / 2
    // The hosted pages paint the paper plus half the crease. Neither has an
    // extra strip at its outer edge for UIKit to expose during a turn.
    #expect(canvas.leftPage == CGRect(x: 0, y: 0, width: halfWidth - halfGutter, height: viewport.height))
    #expect(canvas.rightPage == CGRect(x: halfGutter, y: 0, width: halfWidth - halfGutter, height: viewport.height))
    #expect(canvas.edgeTurnsForward(at: CGPoint(x: 8, y: 300), width: 24) == false)
    #expect(canvas.edgeTurnsForward(at: CGPoint(x: canvas.frame.width - 8, y: 300), width: 24) == true)
    #expect(!canvas.acceptsTouch(at: CGPoint(x: -1, y: 300)))
    #expect(!canvas.acceptsTouch(at: CGPoint(x: halfWidth, y: 300)))
}
