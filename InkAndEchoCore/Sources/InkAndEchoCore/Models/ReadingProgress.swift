import Foundation
import SwiftData

/// Live model — the V3 class, re-exported under its plain name. See
/// SchemaVersions.swift for the versioning rules before changing anything.
public typealias ReadingProgress = InkAndEchoSchemaV3.ReadingProgress

extension InkAndEchoSchemaV3 {
    @Model
    public final class ReadingProgress {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        /// Last visible position in the ebook, expressed as an EPUB CFI.
        public var currentCFI: String
        /// Last audio position in seconds. Stays in sync with currentCFI through
        /// the AlignmentMap so resuming on either side picks up the other side.
        public var currentAudioSeconds: TimeInterval
        /// Page index inside the chapter at last view. In spread mode this is
        /// the left-page index; the reader rounds it to the spread on restore.
        /// Defaulted so existing rows migrate to 0 transparently.
        public var currentPageIndex: Int = 0
        /// Chapter-global index of the first word on the saved page (V2).
        /// Page indices are only meaningful at the pagination budget they
        /// were computed under; this is the budget-independent anchor the
        /// reader restores from. -1 = unknown (pre-V2 row or scroll mode):
        /// fall back to `currentPageIndex` as-is.
        public var firstWordIndex: Int = -1
        public var lastReadAt: Date
        /// The book-global first word of the visible page, and its denominator.
        public var bookWordIndex: Int?
        public var bookWordCount: Int?
        /// Separate from library recency. Legacy rows use their last-read date.
        public var positionUpdatedAt: Date?
        /// Legacy rows can only distinguish a recorded playhead above zero.
        public var audioPositionRecorded: Bool?
        public var audioPositionIsImported: Bool?

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            currentCFI: String = "",
            currentAudioSeconds: TimeInterval = 0,
            currentPageIndex: Int = 0,
            firstWordIndex: Int = -1,
            lastReadAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.currentCFI = currentCFI
            self.currentAudioSeconds = currentAudioSeconds
            self.currentPageIndex = currentPageIndex
            self.firstWordIndex = firstWordIndex
            self.lastReadAt = lastReadAt
        }
    }
}

public extension ReadingProgress {
    var savedAudioSeconds: TimeInterval? {
        (audioPositionRecorded ?? (currentAudioSeconds > 0)) ? currentAudioSeconds : nil
    }

    var savedPositionDate: Date? {
        if let positionUpdatedAt { return positionUpdatedAt }
        // V2 stored a text anchor and recency together. V3 backfills its
        // denominator on open, even when all the reader did was show page one.
        if savedAudioSeconds != nil || (!currentCFI.isEmpty && bookWordCount == nil) { return lastReadAt }
        return nil
    }

    func recordReadingPosition(
        segmentID: String, page: Int, word: Int?, visibleBookWord: Int?, wordCount: Int?, opening: Bool, at date: Date = .now
    ) {
        let anchorChanged = currentCFI != segmentID || firstWordIndex != (word ?? -1)
            || (word == nil && currentPageIndex != page)
        positionUpdatedAt = !opening && anchorChanged ? date : savedPositionDate
        if opening || anchorChanged { lastReadAt = date }
        currentCFI = segmentID
        currentPageIndex = page
        firstWordIndex = word ?? -1
        bookWordIndex = visibleBookWord
        bookWordCount = wordCount
    }

    var readingPercent: Int? {
        guard let bookWordCount, let bookWordIndex else { return nil }
        return Self.percent(position: bookWordIndex, total: bookWordCount)
    }

    static func percent(position: Int, total: Int) -> Int? {
        guard total > 0 else { return nil }
        let clamped = UInt(min(max(0, position), total))
        return Int(UInt(total).dividingFullWidth(clamped.multipliedFullWidth(by: 100)).quotient)
    }
}
