import Foundation

/// Paragraphs that count as belonging to the visible page, in reading order.
public struct ReaderBookmarkPage: Equatable, Sendable {
    public let locators: [String]
    public var firstLocator: String? { locators.first }

    /// Pass the visible leaves from left to right. A spread's continuation
    /// counts only if neither leaf starts a paragraph.
    public init(leaves: [(segmentID: String, page: PageContent)]) {
        var starts: [String] = []
        var top: String?
        for (segmentID, page) in leaves {
            for paragraph in page.paragraphs {
                let locator = Annotation.locator(segmentID: segmentID, paragraphIndex: paragraph.originalIndex)
                if top == nil { top = locator }
                if paragraph.wordOffsetWithinParagraph == 0 { starts.append(locator) }
            }
        }
        locators = starts.isEmpty ? (top.map { [$0] } ?? []) : starts
    }

    public init(segmentID: String, rows: [Int: CGRect], visibleText: Range<CGFloat>) {
        let visible = rows.filter { _, frame in
            !visibleText.isEmpty && frame.maxY > visibleText.lowerBound && frame.minY < visibleText.upperBound
        }.sorted { ($0.value.minY, $0.key) < ($1.value.minY, $1.key) }
        let starts = visible.filter { $0.value.minY >= visibleText.lowerBound }.map(\.key)
        let paragraphs = starts.isEmpty ? visible.prefix(1).map(\.key) : starts
        locators = paragraphs.map { Annotation.locator(segmentID: segmentID, paragraphIndex: $0) }
    }

    public func bookmarks(in annotations: [Annotation]) -> [Annotation] {
        let locations = Set(locators)
        return annotations.filter { $0.kind == .bookmark && locations.contains($0.cfiStart) }
    }
}
