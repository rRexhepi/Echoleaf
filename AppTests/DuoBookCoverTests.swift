#if os(iOS) && !targetEnvironment(macCatalyst)
import InkAndEchoCore
import SwiftUI
import XCTest
@testable import InkAndEcho

@MainActor
final class DuoBookCoverTests: XCTestCase {
    func testRendersIllustratedAndPaperCoversAtOuterDisplaySize() async throws {
        guard #available(iOS 27.1, *) else { throw XCTSkip("Duo cover requires iOS 27.1") }

        let epub = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "epub"))
        let demo = try await EPUBImporter().importBook(from: epub)
        let art = try downsampledCoverData(XCTUnwrap(demo.coverImageData))
        try render(Book(title: demo.title, author: demo.author, coverImageData: art), named: "cover-A")
        try render(Book(title: demo.title, author: demo.author), named: "cover-C")

        let longTitle = "The Strange Case of Dr Jekyll and Mr Hyde"
        let longTitleAuthor = "Robert Louis Stevenson"
        try render(Book(title: longTitle, author: longTitleAuthor, coverImageData: art), named: "cover-A-long")
        try render(Book(title: longTitle, author: longTitleAuthor), named: "cover-C-long")
    }

    @available(iOS 27.1, *)
    private func render(_ book: Book, named name: String) throws {
        let renderer = ImageRenderer(content: DuoBookCover(book: book).frame(width: 466, height: 678))
        renderer.scale = 3
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 1398)
        XCTAssertEqual(image.height, 2034)

        let png = try XCTUnwrap(UIImage(cgImage: image).pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
