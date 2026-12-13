import InkAndEchoCore
import SwiftUI
import XCTest
@testable import InkAndEcho

/// The theme's bookmark style reaches what the reader draws.
@MainActor
final class ReaderBookmarkDrawingTests: XCTestCase {
    private let leaves = ReaderLeaves(
        left: CGRect(x: 0, y: 0, width: 190, height: 400), right: CGRect(x: 210, y: 0, width: 190, height: 400)
    )

    func testHingeRibbonDrawsTheThemesColourAndTip() throws {
        // Amber Night: a flat copper ribbon cut straight, not the amber accent's forked silk.
        let amber = try renderRibbon(.amberNight)
        XCTAssertTrue(amber.matches(0xD08A3E, x: 200, y: 80), "copper body, got \(amber.hex(x: 200, y: 80))")
        XCTAssertTrue(amber.matches(0xD08A3E, x: 200, y: 156), "a straight end is filled across its middle")
        XCTAssertTrue(amber.matches(0xD08A3E, x: 193, y: 158), "a straight end is filled to its corners")

        // Pale Sage: a forest leaf, whose tip fills the middle where a fork is notched.
        let sage = try renderRibbon(.sage)
        XCTAssertTrue(sage.isGreen(x: 200, y: 80), "forest body, got \(sage.hex(x: 200, y: 80))")
        XCTAssertTrue(sage.isGreen(x: 204, y: 150), "leaf tip, got \(sage.hex(x: 204, y: 150))")
        // The leaf narrows to its point: the bottom corners are page.
        XCTAssertTrue(sage.matches(0xE0EADB, x: 192, y: 158), "leaf corner, got \(sage.hex(x: 192, y: 158))")
    }

    func testIncreaseContrastDrawsSilkFlat() throws {
        let style = ReaderPalette(theme: .paper, scheme: .light).bookmark
        XCTAssertEqual(style.finish, .silk)
        let normal = try host(ReaderBookmarkRibbon(style: style), size: CGSize(width: 40, height: 100), contrast: .normal)
        let high = try host(ReaderBookmarkRibbon(style: style), size: CGSize(width: 40, height: 100), contrast: .high)
        // Silk's dark edge and its sheen, 0.05 and 0.40 across.
        XCTAssertGreaterThan(normal.distance(x: 2, y: 30, x2: 16, y2: 30), 30)
        XCTAssertLessThan(high.distance(x: 2, y: 30, x2: 16, y2: 30), 4)
        XCTAssertTrue(high.matches(style.color, x: 16, y: 30), "flat oxblood, got \(high.hex(x: 16, y: 30))")

        XCTAssertTrue(ReaderBookmarkRibbon.drawsFlat(contrast: .increased, reduceTransparency: false))
        XCTAssertTrue(ReaderBookmarkRibbon.drawsFlat(contrast: .standard, reduceTransparency: true))
        XCTAssertFalse(ReaderBookmarkRibbon.drawsFlat(contrast: .standard, reduceTransparency: false))
    }

    /// The booted simulator decides the window's safe area: on a phone with a Dynamic Island the hosted
    /// view was shifted and squashed and the pixels moved. The hosted view must ignore it.
    func testHostedDrawingIgnoresTheDevicesSafeArea() throws {
        let style = ReaderPalette(theme: .paper, scheme: .light).bookmark
        let ribbon = ReaderBookmarkRibbon(style: style)
        let size = CGSize(width: 40, height: 100)
        let island = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let bare = try host(ribbon, size: size, contrast: .high)
        let inset = try host(ribbon, size: size, contrast: .high, safeArea: island)
        XCTAssertTrue(inset.matches(style.color, x: 16, y: 30), "flat oxblood, got \(inset.hex(x: 16, y: 30))")
        XCTAssertTrue(inset.matches(style.color, x: 16, y: 70), "the ribbon is not squashed, got \(inset.hex(x: 16, y: 70))")
        XCTAssertEqual(inset.bytes, bare.bytes, "the safe area moved the drawing")
    }

    func testParagraphMarginMarkIsTheThemesShape() throws {
        // Amber Night's copper differs from its accent, which the system glyph drew in.
        let palette = ReaderPalette(theme: .amberNight, scheme: .dark)
        let locator = "one#p0"
        let row = ParagraphRow(
            text: "Every afternoon, as they were coming from school, the children used to go and play.",
            paragraphIndex: 0, wordOffset: 0, chunkWordOffset: 0, hasAudio: false, seekEnabled: false,
            segmentID: "one", activeWordTracker: ActiveWordTracker(), highlightMode: .none,
            annotations: [Annotation(cfiStart: locator, cfiEnd: locator, kind: .bookmark)],
            palette: palette,
            typography: ReaderBodyStyle(choice: .literata, size: 18, lineSpacing: 1.5, justify: false, indent: false, dropCap: false),
            menuWidth: 30, startsParagraph: true, isChapterFirst: false,
            onToggleChrome: {}, onPlayFromWord: { _ in }, onHighlight: { _ in }, onBookmark: {}, onAddNote: {},
            onTapNote: { _ in }, onDelete: { _ in }, onToggleWord: { _ in }, onPaintWord: { _ in }, onPaintEnded: {}
        )
        .padding(.leading, 40)
        .frame(width: 360, height: 160, alignment: .topLeading)
        .background(palette.paper)
        let pixels = try host(row, size: CGSize(width: 360, height: 160))
        let margin = (20..<40).flatMap { x in (0..<24).map { (x, $0) } }
        XCTAssertTrue(margin.contains { pixels.matches(0xD08A3E, x: $0.0, y: $0.1) }, "the copper mark in the margin")
        XCTAssertFalse(margin.contains { pixels.matches(0xF9CB7D, x: $0.0, y: $0.1) }, "no accent glyph in the margin")
    }

    // MARK: Rendering

    private func renderRibbon(_ theme: ReaderTheme) throws -> Pixels {
        let palette = ReaderPalette(theme: theme, scheme: .light)
        let ribbon = ReaderHingeRibbon(
            leaves: leaves, palette: palette, revealTop: 0, mark: .init(page: ["one#p0"], bookmarked: true)
        )
        .frame(width: 400, height: 400)
        // ImageRenderer can hand back the previous render's pixels when nothing is drawn.
        .background(palette.paper)
        let renderer = ImageRenderer(content: ribbon)
        renderer.scale = 1
        return Pixels(try XCTUnwrap(renderer.cgImage))
    }

    /// Hosts the view in a window so traits and UIKit-backed rows draw as in the app.
    private func host(
        _ view: some View, size: CGSize, contrast: UIAccessibilityContrast = .unspecified,
        safeArea: UIEdgeInsets = .zero
    ) throws -> Pixels {
        let controller = UIHostingController(rootView: view.frame(width: size.width, height: size.height))
        controller.traitOverrides.accessibilityContrast = contrast
        controller.additionalSafeAreaInsets = safeArea
        // Drawn at the size asked for, wherever the device puts its status bar or home indicator.
        controller.safeAreaRegions = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        controller.view.frame = window.bounds
        for _ in 0..<10 {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            controller.view.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        return Pixels(try XCTUnwrap(image.cgImage))
    }

    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) {
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            self.bytes = bytes
        }

        func rgb(x: Int, y: Int) -> (Int, Int, Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }

        func hex(x: Int, y: Int) -> String {
            let (r, g, b) = rgb(x: x, y: y)
            return String(format: "%02X%02X%02X", r, g, b)
        }

        func matches(_ expected: UInt32, x: Int, y: Int, tolerance: Int = 8) -> Bool {
            let (r, g, b) = rgb(x: x, y: y)
            return abs(r - Int(expected >> 16 & 0xFF)) <= tolerance
                && abs(g - Int(expected >> 8 & 0xFF)) <= tolerance
                && abs(b - Int(expected & 0xFF)) <= tolerance
        }

        /// A forest green, darker than the sage page.
        func isGreen(x: Int, y: Int) -> Bool {
            let (r, g, b) = rgb(x: x, y: y)
            return g > r + 12 && g > b + 12 && g < 170
        }

        func distance(x: Int, y: Int, x2: Int, y2: Int) -> Int {
            let a = rgb(x: x, y: y)
            let b = rgb(x: x2, y: y2)
            return abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
        }
    }
}
