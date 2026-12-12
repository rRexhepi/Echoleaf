import Foundation

/// One highlight, note or bookmark in the JSON shape both platforms exchange.
public struct SharedAnnotation: Codable, Sendable, Equatable {
    public var id: String
    public var kind: AnnotationKind
    public var color: AnnotationColor
    public var note: String?
    public var quote: String
    public var segmentId: String
    public var paragraphIndex: Int
    /// UTF-16 offsets inside the source paragraph. Both nil means all of it.
    public var quoteStart: Int?
    public var quoteEnd: Int?
    public var createdAt: Date

    public init(
        id: String, kind: AnnotationKind, color: AnnotationColor, note: String?, quote: String,
        segmentId: String, paragraphIndex: Int, quoteStart: Int?, quoteEnd: Int?, createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.note = note?.isEmpty == true ? nil : note
        self.quote = quote
        self.segmentId = segmentId
        self.paragraphIndex = paragraphIndex
        self.quoteStart = quoteStart
        self.quoteEnd = quoteEnd
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, color, note, quote, segmentId, paragraphIndex, quoteStart, quoteEnd, createdAt
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let createdAt = WireDate.parse(try values.decode(String.self, forKey: .createdAt)) else {
            throw DecodingError.dataCorruptedError(
                forKey: .createdAt, in: values, debugDescription: "Not an ISO 8601 date."
            )
        }
        self.init(
            id: try values.decode(String.self, forKey: .id),
            kind: (try? values.decode(String.self, forKey: .kind)).flatMap(AnnotationKind.init) ?? .highlight,
            color: (try? values.decode(String.self, forKey: .color)).flatMap(AnnotationColor.init) ?? .amber,
            note: try values.decodeIfPresent(String.self, forKey: .note),
            quote: try values.decode(String.self, forKey: .quote),
            segmentId: try values.decode(String.self, forKey: .segmentId),
            paragraphIndex: try values.decode(Int.self, forKey: .paragraphIndex),
            quoteStart: try values.decodeIfPresent(Int.self, forKey: .quoteStart),
            quoteEnd: try values.decodeIfPresent(Int.self, forKey: .quoteEnd),
            createdAt: createdAt
        )
        let wholeParagraph = quoteStart == nil && quoteEnd == nil
        let range = quoteStart.flatMap { start in quoteEnd.map { start >= 0 && start < $0 } } ?? false
        guard !id.isEmpty, paragraphIndex >= 0, wholeParagraph || range else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Not a usable annotation anchor.")
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        // `encode`, not `encodeIfPresent`: empty values are written as null.
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(kind.rawValue, forKey: .kind)
        try values.encode(color.rawValue, forKey: .color)
        try values.encode(note, forKey: .note)
        try values.encode(quote, forKey: .quote)
        try values.encode(segmentId, forKey: .segmentId)
        try values.encode(paragraphIndex, forKey: .paragraphIndex)
        try values.encode(quoteStart, forKey: .quoteStart)
        try values.encode(quoteEnd, forKey: .quoteEnd)
        try values.encode(WireDate.string(createdAt), forKey: .createdAt)
    }
}

/// An `annotations` array in which one bad item is counted and never fatal.
public struct SharedAnnotationList: Codable, Sendable, Equatable {
    public var items: [SharedAnnotation]
    public var malformedCount: Int

    public init(_ items: [SharedAnnotation], malformedCount: Int = 0) {
        self.items = items
        self.malformedCount = malformedCount
    }

    public var isEmpty: Bool { items.isEmpty && malformedCount == 0 }

    private struct Element: Decodable {
        let item: SharedAnnotation?
        init(from decoder: any Decoder) { item = try? SharedAnnotation(from: decoder) }
    }

    public init(from decoder: any Decoder) throws {
        let elements = try decoder.singleValueContainer().decode([Element].self)
        items = elements.compactMap(\.item)
        malformedCount = elements.count - items.count
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.singleValueContainer()
        try values.encode(items)
    }
}

/// The standalone `<title> annotations.json` file.
public struct AnnotationFile: Encodable, Sendable {
    public let format = 1
    public let exportedAt: Date
    public let app: SyncBackup.App
    public let book: SyncBackup.Book
    public let annotations: [SharedAnnotation]

    public init(
        app: SyncBackup.App, title: String, author: String, segments: [TextSegment],
        annotations: [SharedAnnotation], exportedAt: Date = .now
    ) {
        self.exportedAt = exportedAt
        self.app = app
        self.book = SyncBackup.Book(
            title: title, author: author, wordListSha256: SyncBackup.wordListSHA256(segments)
        )
        self.annotations = annotations
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func fileName(for title: String) -> String {
        "\(SyncBackup.fileStem(for: title)) annotations.json"
    }

    /// What an import needs from a standalone file or a sync backup.
    public struct Contents: Sendable {
        public let wordListSha256: String?
        public let annotations: SharedAnnotationList

        /// Whether the file's anchors were made against exactly these words.
        public func isSameBook(as segments: [TextSegment]) -> Bool {
            wordListSha256 == SyncBackup.wordListSHA256(segments)
        }
    }

    public static func read(_ data: Data) throws -> Contents {
        struct Header: Decodable {
            let format: Int
        }
        struct Body: Decodable {
            struct Book: Decodable { let wordListSha256: String? }
            let book: Book?
            let annotations: SharedAnnotationList?
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data) else {
            throw AnnotationFileError.notAnnotations
        }
        guard header.format == 1 else { throw AnnotationFileError.unsupportedFormat(header.format) }
        guard let body = try? decoder.decode(Body.self, from: data), let annotations = body.annotations else {
            throw AnnotationFileError.noAnnotations
        }
        return Contents(wordListSha256: body.book?.wordListSha256, annotations: annotations)
    }
}

public enum AnnotationFileError: LocalizedError, Equatable {
    case notAnnotations
    case unsupportedFormat(Int)
    case noAnnotations

    public var errorDescription: String? {
        switch self {
        case .notAnnotations:
            return "The selected file is not an annotations export or a sync backup."
        case .unsupportedFormat(let version):
            return "This app does not support annotations format \(version)."
        case .noAnnotations:
            return "The selected file has no bookmarks, highlights or notes."
        }
    }
}

public struct AnnotationImportSummary: Sendable, Equatable {
    public var added: Int
    public var alreadyHere: Int
    public var unplaced: Int

    public init(added: Int, alreadyHere: Int, unplaced: Int) {
        self.added = added
        self.alreadyHere = alreadyHere
        self.unplaced = unplaced
    }

    /// The one line both platforms show, word for word.
    public var message: String {
        var line = added == 1 ? "Added 1 highlight or note" : "Added \(added) highlights and notes"
        if alreadyHere > 0 {
            line += alreadyHere == 1 ? ", 1 was already here" : ", \(alreadyHere) were already here"
        }
        if unplaced > 0 { line += ", \(unplaced) could not be placed" }
        return line
    }
}

/// Decides what an import adds. It never removes or changes a local item.
public enum AnnotationMerge {
    public struct Plan: Sendable {
        /// Items to add, with offsets already moved to where the quote is here.
        public let additions: [SharedAnnotation]
        public let summary: AnnotationImportSummary
    }

    private struct Anchor: Hashable {
        let kind: AnnotationKind
        let segmentId: String
        let paragraphIndex: Int
        let quoteStart: Int?
        let quoteEnd: Int?
        let note: String?

        init(_ item: SharedAnnotation) {
            kind = item.kind
            segmentId = item.segmentId
            paragraphIndex = item.paragraphIndex
            quoteStart = item.quoteStart
            quoteEnd = item.quoteEnd
            note = item.note?.isEmpty == true ? nil : item.note
        }
    }

    /// - Parameter existingIDs: every local id, including items that have no
    ///   portable form and so are missing from `existing`.
    public static func plan(
        _ incoming: SharedAnnotationList, existing: [SharedAnnotation], existingIDs: Set<String>,
        segments: [TextSegment], sameBook: Bool
    ) -> Plan {
        var ids = existingIDs
        var anchors = Set(existing.map(Anchor.init))
        let paragraphs = AnnotationParagraphs(segments)
        var additions: [SharedAnnotation] = []
        var alreadyHere = 0
        var unplaced = incoming.malformedCount
        for item in incoming.items {
            if ids.contains(item.id) {
                alreadyHere += 1
            } else if let placed = place(item, in: paragraphs.collapsed(item.segmentId), sameBook: sameBook) {
                // Seen even when its anchor is already here, so a later item
                // reusing the id is not added somewhere else.
                ids.insert(placed.id)
                if anchors.insert(Anchor(placed)).inserted {
                    additions.append(placed)
                } else {
                    alreadyHere += 1
                }
            } else {
                unplaced += 1
            }
        }
        return Plan(
            additions: additions,
            summary: AnnotationImportSummary(added: additions.count, alreadyHere: alreadyHere, unplaced: unplaced)
        )
    }

    /// The platforms can split paragraphs differently around unusual blank
    /// lines, so the quote decides and `paragraphIndex` only says where to
    /// look first. Then outward to the closest paragraph that holds it.
    static func place(
        _ item: SharedAnnotation, in paragraphs: [CollapsedText], sameBook: Bool
    ) -> SharedAnnotation? {
        let wanted = CollapsedText(item.quote).units
        // An index past the end searches back from the last paragraph.
        let pivot = min(item.paragraphIndex, paragraphs.count)
        for distance in 0...paragraphs.count {
            // The lower index first, so it wins a tie.
            for index in distance == 0 ? [pivot] : [pivot - distance, pivot + distance]
            where paragraphs.indices.contains(index) {
                if var placed = matching(item, wanted: wanted, in: paragraphs[index]) {
                    placed.paragraphIndex = index
                    return placed
                }
            }
        }
        // The same words, and a whole paragraph: trust the anchor.
        let wholeParagraph = item.quoteStart == nil
        return sameBook && wholeParagraph && paragraphs.indices.contains(item.paragraphIndex) ? item : nil
    }

    /// The item as it sits in this paragraph, or nil when its quote is not here.
    private static func matching(
        _ item: SharedAnnotation, wanted: [UInt16], in paragraph: CollapsedText
    ) -> SharedAnnotation? {
        guard let start = item.quoteStart, let end = item.quoteEnd else {
            return paragraph.units == wanted ? item : nil
        }
        // A quote without a word has nothing to anchor to.
        guard wanted.contains(where: { $0 != 32 }) else { return nil }
        // Offsets that already hold the quote stay as they came, unsearched.
        if end <= paragraph.source.count,
           CollapsedText(Array(paragraph.source[start..<end])).units == wanted { return item }
        guard paragraph.units.count >= wanted.count else { return nil }
        var closest: Int?
        for offset in 0...(paragraph.units.count - wanted.count) where paragraph.units[offset] == wanted[0] {
            guard paragraph.units[offset..<(offset + wanted.count)].elementsEqual(wanted) else { continue }
            if closest.map({ abs(paragraph.starts[offset] - start) < abs(paragraph.starts[$0] - start) }) != false {
                closest = offset
            }
        }
        guard let closest else { return nil }
        var moved = item
        moved.quoteStart = paragraph.starts[closest]
        moved.quoteEnd = paragraph.ends[closest + wanted.count - 1]
        return moved
    }
}

/// Splits only the segments that annotations actually point into, once each.
final class AnnotationParagraphs {
    private let text: [String: String]
    private var split: [String: [String]] = [:]
    private var collapsedSplit: [String: [CollapsedText]] = [:]

    init(_ segments: [TextSegment]) {
        text = Dictionary(segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
    }

    func of(_ segmentID: String) -> [String] {
        if let paragraphs = split[segmentID] { return paragraphs }
        let paragraphs = text[segmentID].map(ReadAlongText.paragraphs) ?? []
        split[segmentID] = paragraphs
        return paragraphs
    }

    /// Collapsed once per merge, however many items search the segment.
    func collapsed(_ segmentID: String) -> [CollapsedText] {
        if let paragraphs = collapsedSplit[segmentID] { return paragraphs }
        let paragraphs = of(segmentID).map(CollapsedText.init)
        collapsedSplit[segmentID] = paragraphs
        return paragraphs
    }
}

/// Text with every whitespace run turned into one space, keeping the source
/// range of each unit.
struct CollapsedText {
    let source: [UInt16]
    private(set) var units: [UInt16] = []
    private(set) var starts: [Int] = []
    private(set) var ends: [Int] = []

    init(_ text: String) { self.init(Array(text.utf16)) }

    init(_ source: [UInt16]) {
        self.source = source
        var inRun = false
        for (offset, unit) in source.enumerated() {
            let space = isWordSeparator(unit)
            if space, inRun {
                ends[ends.count - 1] = offset + 1
            } else {
                units.append(space ? 32 : unit)
                starts.append(offset)
                ends.append(offset + 1)
            }
            inRun = space
        }
    }
}

private func isWordSeparator(_ unit: UInt16) -> Bool {
    Unicode.Scalar(unit).map(wordSeparators.contains) ?? false
}

/// UTF-16 ranges of a paragraph's words, in the reader's word-index order.
func paragraphWordRanges(_ paragraph: String) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    var start: Int?
    var offset = 0
    for unit in paragraph.utf16 {
        if isWordSeparator(unit) {
            if let first = start { ranges.append(first..<offset) }
            start = nil
        } else if start == nil {
            start = offset
        }
        offset += 1
    }
    if let first = start { ranges.append(first..<offset) }
    return ranges
}

// MARK: - The stored model

public extension Annotation {
    /// The id this item carries between devices.
    var exchangeID: String { sharedID ?? id.uuidString }

    /// The words a word-level anchor covers, `cfiStart` through `cfiEnd`.
    var wordSpan: (segmentID: String, paragraphIndex: Int, words: ClosedRange<Int>)? {
        guard let first = wordLocation else { return nil }
        var last = first.wordIndex
        if let end = Self.wordLocation(of: cfiEnd),
           end.segmentID == first.segmentID, end.paragraphIndex == first.paragraphIndex {
            last = max(last, end.wordIndex)
        }
        return (first.segmentID, first.paragraphIndex, first.wordIndex...last)
    }

    /// The highlight shown on each word of a paragraph, which is also the one
    /// a removal there takes. The narrowest wins, so a single-word mark sits
    /// on top of a range over it. Newest breaks a tie.
    static func wordHighlights(
        in annotations: [Annotation], segmentID: String, paragraphIndex: Int
    ) -> [Int: Annotation] {
        let marks = annotations.compactMap { annotation -> (row: Annotation, words: ClosedRange<Int>)? in
            guard annotation.kind == .highlight, let span = annotation.wordSpan,
                  span.segmentID == segmentID, span.paragraphIndex == paragraphIndex else { return nil }
            return (annotation, span.words)
        }
        // Painted widest and oldest first, so the winner lands last.
        .sorted {
            ($1.words.count, $0.row.createdAt, $0.row.id.uuidString)
                < ($0.words.count, $1.row.createdAt, $1.row.id.uuidString)
        }
        var shown: [Int: Annotation] = [:]
        for mark in marks {
            for word in mark.words { shown[word] = mark.row }
        }
        return shown
    }

    /// Every bookmark at these paragraphs, duplicates included.
    static func bookmarks(in annotations: [Annotation], at locators: Set<String>) -> [Annotation] {
        annotations.filter { $0.kind == .bookmark && locators.contains($0.cfiStart) }
    }

    /// Send every bookmark at these paragraphs to the caller's deletion
    /// action, duplicates from an import or restore included, so the ribbon
    /// goes with one removal (Flutter C3). False when there was none.
    static func removeBookmarks(
        in annotations: [Annotation], at locators: Set<String>, delete: (Annotation) -> Void
    ) -> Bool {
        let bookmarks = bookmarks(in: annotations, at: locators)
        bookmarks.forEach(delete)
        return !bookmarks.isEmpty
    }

    /// A paragraph's Bookmark / Remove Bookmark: removes every bookmark at
    /// the paragraph, or adds one when it had none.
    static func toggleBookmark(
        in annotations: [Annotation], at locator: String, delete: (Annotation) -> Void, add: () -> Void
    ) {
        if !removeBookmarks(in: annotations, at: [locator], delete: delete) { add() }
    }

    /// Nil when the anchor does not resolve in these segments.
    private func shared(in paragraphs: AnnotationParagraphs) -> SharedAnnotation? {
        guard let location = paragraphLocation else { return nil }
        let split = paragraphs.of(location.segmentID)
        guard split.indices.contains(location.paragraphIndex) else { return nil }
        let paragraph = split[location.paragraphIndex]
        let length = paragraph.utf16.count
        var range: Range<Int>?
        if let quoteStart, let quoteEnd, quoteStart >= 0, quoteStart < quoteEnd, quoteEnd <= length {
            range = quoteStart..<quoteEnd
        } else if let span = wordSpan {
            let words = paragraphWordRanges(paragraph)
            guard words.indices.contains(span.words.lowerBound) else { return nil }
            let last = words[min(span.words.upperBound, words.count - 1)]
            range = words[span.words.lowerBound].lowerBound..<last.upperBound
        }
        return SharedAnnotation(
            id: exchangeID, kind: kind, color: color, note: note,
            quote: range.map { (paragraph as NSString).substring(with: NSRange($0)) } ?? paragraph,
            segmentId: location.segmentID, paragraphIndex: location.paragraphIndex,
            quoteStart: range?.lowerBound, quoteEnd: range?.upperBound, createdAt: createdAt
        )
    }

    /// Portable items in reading order.
    static func shared(_ annotations: [Annotation], segments: [TextSegment]) -> [SharedAnnotation] {
        let paragraphs = AnnotationParagraphs(segments)
        let order = Dictionary(
            segments.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }
        )
        return annotations.compactMap { $0.shared(in: paragraphs) }.sorted {
            (order[$0.segmentId] ?? .max, $0.paragraphIndex, $0.createdAt, $0.id)
                < (order[$1.segmentId] ?? .max, $1.paragraphIndex, $1.createdAt, $1.id)
        }
    }

    /// New local rows for placed items. Highlights with a range anchor to the
    /// words they touch. Notes and bookmarks stay on their paragraph.
    static func imported(_ items: [SharedAnnotation], segments: [TextSegment]) -> [Annotation] {
        let paragraphs = AnnotationParagraphs(segments)
        return items.map { imported($0, in: paragraphs.of($0.segmentId)) }
    }

    private static func imported(_ item: SharedAnnotation, in paragraphs: [String]) -> Annotation {
        var start = locator(segmentID: item.segmentId, paragraphIndex: item.paragraphIndex)
        var end = start
        if item.kind == .highlight, let quoteStart = item.quoteStart, let quoteEnd = item.quoteEnd,
           paragraphs.indices.contains(item.paragraphIndex) {
            let words = paragraphWordRanges(paragraphs[item.paragraphIndex]).enumerated()
                .filter { $0.element.overlaps(quoteStart..<quoteEnd) }.map(\.offset)
            if let first = words.first, let last = words.last {
                start = locator(segmentID: item.segmentId, paragraphIndex: item.paragraphIndex, wordIndex: first)
                end = locator(segmentID: item.segmentId, paragraphIndex: item.paragraphIndex, wordIndex: last)
            }
        }
        // The local id is always new: it is unique across the whole library,
        // so reusing an incoming one could take over another book's row.
        let annotation = Annotation(
            cfiStart: start, cfiEnd: end, kind: item.kind, color: item.color,
            note: item.note ?? "", createdAt: item.createdAt
        )
        annotation.sharedID = item.id
        annotation.quoteStart = item.quoteStart
        annotation.quoteEnd = item.quoteEnd
        return annotation
    }
}

/// The interchange files write dates in UTC with exactly three fraction digits.
public enum WireDate {
    public static func milliseconds(_ date: Date) -> Int64 {
        // Allow one floating-point step for a parsed millisecond that lands
        // just below its integer when Date converts to the Unix epoch.
        Int64((date.timeIntervalSince1970 * 1000).nextUp.rounded(.down))
    }

    public static func string(_ date: Date) -> String {
        let total = milliseconds(date)
        let fraction = (total % 1000 + 1000) % 1000
        let whole = Date(timeIntervalSince1970: Double((total - fraction) / 1000)).formatted(.iso8601)
        return String(whole.dropLast()) + String(format: ".%03dZ", Int32(fraction))
    }

    public static func parse(_ timestamp: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
            ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
    }
}
