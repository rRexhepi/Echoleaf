import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import InkAndEchoCore

@Test(arguments: [
    (leading: CGFloat(0), trailing: CGFloat(80), paperWidth: CGFloat(377), leftEdge: CGFloat(78), railMargin: CGFloat(0)),
    (leading: CGFloat(0), trailing: CGFloat(27), paperWidth: CGFloat(430), leftEdge: CGFloat(25), railMargin: CGFloat(27)),
    (leading: CGFloat(80), trailing: CGFloat(0), paperWidth: CGFloat(375), leftEdge: CGFloat(0), railMargin: CGFloat(0)),
    (leading: CGFloat(0), trailing: CGFloat(0), paperWidth: CGFloat(455), leftEdge: CGFloat(0), railMargin: CGFloat(52)),
])
func duoSpreadFitsSymmetricLeavesAndOpaqueCurlHalves(
    insets: (leading: CGFloat, trailing: CGFloat, paperWidth: CGFloat, leftEdge: CGFloat, railMargin: CGFloat)
) throws {
    // On the open Duo, the window is 951 pt wide with a 39 pt crease.
    // The device can reserve a status column where the simulator has no inset.
    let viewport = CGRect(x: 0, y: 0, width: 951 - insets.leading - insets.trailing, height: 591)
    let crease = ReaderDivision(frame: CGRect(x: 455 - insets.leading, y: 0, width: 39, height: 591))
    let leaves = try #require(crease.spread(in: viewport, minimumGutter: 18, railWidth: 52))
    #expect(leaves.left.width == insets.paperWidth)
    #expect(leaves.right.width == insets.paperWidth)
    #expect(leaves.left.minX == insets.leftEdge)
    #expect(leaves.leftRailMargin == insets.railMargin)
    #expect(leaves.railOnRight == (insets.leading == 80))
    #expect(crease.frame.midX - leaves.left.minX == leaves.right.maxX - crease.frame.midX)
    #expect(viewport.contains(leaves.left) && viewport.contains(leaves.right))

    let canvas = ReaderCurlCanvas(viewport: viewport, leftPaper: leaves.left, rightPaper: leaves.right)
    #expect(canvas.frame.midX == crease.frame.midX)
    #expect(canvas.gutter == crease.frame)
    #expect(canvas.leadingTurnStrip == CGRect(x: 0, y: 0, width: insets.leftEdge, height: viewport.height))
    #expect(canvas.trailingTurnStrip == CGRect(x: leaves.right.maxX, y: 0,
                                             width: viewport.maxX - leaves.right.maxX, height: viewport.height))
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

@Test(arguments: [CGFloat(19), 20], [false, true])
func duoStatusColumnPreservesTheSpreadAtLargerLiterataSizes(size: CGFloat, statusColumnOnLeft: Bool) throws {
    let viewport = CGRect(x: 0, y: 0, width: 871, height: 591)
    let crease = ReaderDivision(frame: CGRect(x: statusColumnOnLeft ? 375 : 455, y: 0, width: 39, height: 591))
    let leaves = try #require(crease.spread(in: viewport, minimumGutter: 18, railWidth: 52))
    #expect(leaves.railOnRight == statusColumnOnLeft)
    #expect(leaves.leftRailMargin == 0)
    #expect(leaves.narrowestWidth == (statusColumnOnLeft ? 375 : 377))
    let columnWidth = ReaderTextMeasure.columnWidth(in: leaves.narrowestWidth, marginFraction: 0.08)
    #expect(columnWidth.rounded(.down) == (statusColumnOnLeft ? 315 : 316))

    let fontURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../App/ReaderFonts/Literata-Variable.ttf").standardizedFileURL
    let provider = try #require(CGDataProvider(url: fontURL as CFURL))
    let bundledFont = try #require(CGFont(provider))
    let font = CTFontCreateWithGraphicsFont(bundledFont, size, nil, nil)
    let sample = ReaderTextMeasure.characterWidthSample
    let text = NSAttributedString(string: sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil)
    let averageCharacterWidth = width / CGFloat(sample.count)
    #expect(columnWidth >= 32 * averageCharacterWidth)
}
