import InkAndEchoCore
import SwiftUI
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderHingeRibbonTests: XCTestCase {
    private let leaves = ReaderLeaves(
        left: CGRect(x: 0, y: 0, width: 190, height: 400), right: CGRect(x: 210, y: 0, width: 190, height: 400)
    )

    func testRibbonMarksABookmarkOnEitherLeafOnly() throws {
        // Four paragraphs, two to a leaf: p0 and p1 left, p2 and p3 right.
        let pages = paginateByMeasuredHeight(
            paragraphs: ["a", "b", "c", "d", "e"],
            geometry: MeasuredPageGeometry(availableHeight: 250, paragraphSpacing: 0), lineUnit: 10
        ) { _, _, _ in 100 }
        XCTAssertGreaterThanOrEqual(pages.count, 3)
        let spread = ReaderBookmarkPage(leaves: [("one", pages[0]), ("one", pages[1])])
        func bookmark(_ paragraph: Int, kind: AnnotationKind = .bookmark) -> Annotation {
            let locator = "one#p\(paragraph)"
            return Annotation(cfiStart: locator, cfiEnd: locator, kind: kind)
        }
        func mark(_ annotations: [Annotation]) -> ReaderHingeRibbon.Mark {
            ReaderHingeRibbon.mark(for: spread, in: annotations)
        }
        XCTAssertTrue(mark([bookmark(0)]).bookmarked)
        XCTAssertTrue(mark([bookmark(3)]).bookmarked)
        XCTAssertFalse(mark([]).bookmarked)
        XCTAssertFalse(mark([bookmark(4)]).bookmarked)
        XCTAssertFalse(mark([bookmark(1, kind: .highlight)]).bookmarked)
        XCTAssertFalse(ReaderHingeRibbon.mark(for: nil, in: [bookmark(0)]).bookmarked)
        XCTAssertEqual(mark([]).page, spread.locators)

        // Drawn at the spine only while marked, below the title bar.
        let plain = try render(bookmarked: false, revealTop: 50)
        XCTAssertFalse(plain.isRibbon(x: 200, y: 90))
        let marked = try render(bookmarked: true, revealTop: 50)
        XCTAssertTrue(marked.isRibbon(x: 200, y: 90))
        XCTAssertFalse(marked.isRibbon(x: 200, y: 30))
        XCTAssertFalse(marked.isRibbon(x: 120, y: 90))
        let plainAgain = try render(bookmarked: false, revealTop: 50)
        XCTAssertFalse(plainAgain.isRibbon(x: 200, y: 90))
        let flat = try render(bookmarked: true, revealTop: 0)
        XCTAssertTrue(flat.isRibbon(x: 200, y: 20))
    }

    private func render(bookmarked: Bool, revealTop: CGFloat) throws -> Pixels {
        let ribbon = ReaderHingeRibbon(
            leaves: leaves, palette: ReaderPalette(theme: .paper, scheme: .light), revealTop: revealTop,
            mark: .init(page: ["one#p0"], bookmarked: bookmarked)
        )
        .frame(width: 400, height: 400)
        // ImageRenderer can hand back the previous render's pixels when
        // nothing is drawn, so paint the page behind the ribbon.
        .background(Color.white)
        let renderer = ImageRenderer(content: ribbon)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        return Pixels(image)
    }

    private struct Pixels {
        let width: Int
        let bytes: [UInt8]

        init(_ image: CGImage) {
            width = image.width
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            self.bytes = bytes
        }

        /// The accent ribbon: opaque and dark, unlike a clear or paper pixel.
        func isRibbon(x: Int, y: Int) -> Bool {
            let i = (y * width + x) * 4
            let luminance = (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255
            return Double(bytes[i + 3]) / 255 > 0.9 && luminance < 0.6
        }
    }
}
