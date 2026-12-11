import Foundation

public enum ReaderTextMeasure {
    public static let characterWidthSample = "It was a large lovely garden, with soft green grass and flowers."

    public static func horizontalMargin(in width: CGFloat, fraction: CGFloat) -> CGFloat {
        // A bookmark and note can share the margin beside the same paragraph.
        max(24, width * fraction)
    }

    public static func columnWidth(in width: CGFloat, marginFraction: CGFloat) -> CGFloat {
        width - 2 * horizontalMargin(in: width, fraction: marginFraction)
    }
}

public struct MeasuredPageGeometry {
    public let availableHeight: CGFloat
    public let openingHeight: CGFloat
    public let paragraphSpacing: CGFloat
    /// The leaves of a Duo spread (brief 40 C17b) take three rules every
    /// other layout leaves off. A paragraph's first line may end a page when
    /// it fits whole, instead of the 1.5-line guard.
    public let oneLineHeads: Bool
    /// A paragraph's last line never starts the next page alone: the split
    /// moves one line back, or the whole paragraph moves on.
    public let keepLastLines: Bool
    /// When above 0, a page that does not end its chapter and has a paragraph
    /// gap spreads the room left under its last line into those gaps, when
    /// that takes at most this much per gap (`PageContent.gapStretch`).
    /// `availableHeight` is then the level line every full page ends on.
    public let maxGapStretch: CGFloat
    /// The room between two paragraphs on a page, by their indexes, when it
    /// is not `paragraphSpacing` for every gap.
    public let spacingBetween: ((_ previous: Int, _ next: Int) -> CGFloat)?

    public init(
        availableHeight: CGFloat, openingHeight: CGFloat = 0, paragraphSpacing: CGFloat,
        oneLineHeads: Bool = false, keepLastLines: Bool = false, maxGapStretch: CGFloat = 0,
        spacingBetween: ((_ previous: Int, _ next: Int) -> CGFloat)? = nil
    ) {
        self.availableHeight = availableHeight
        self.openingHeight = openingHeight
        self.paragraphSpacing = paragraphSpacing
        self.oneLineHeads = oneLineHeads
        self.keepLastLines = keepLastLines
        self.maxGapStretch = maxGapStretch
        self.spacingBetween = spacingBetween
    }
}

public struct PageContent: Sendable {
    public let index: Int
    public let paragraphs: [PagedParagraph]
    /// Extra room under every paragraph but the page's last
    /// (`MeasuredPageGeometry.maxGapStretch`). 0 everywhere else.
    public let gapStretch: CGFloat

    public init(index: Int, paragraphs: [PagedParagraph], gapStretch: CGFloat = 0) {
        self.index = index
        self.paragraphs = paragraphs
        self.gapStretch = gapStretch
    }
}

public struct PagedParagraph: Identifiable, Sendable {
    public let originalIndex: Int
    public let text: String
    public let wordOffsetWithinParagraph: Int
    public let id: Int
}

/// Measures the same paragraph fragments the reader will draw. Prefix probes
/// grow from one word so a very long paragraph is never measured in full on
/// each of the many pages it spans.
public func paginateByMeasuredHeight(
    paragraphs: [String],
    geometry: MeasuredPageGeometry,
    lineUnit: CGFloat,
    shouldCancel: () -> Bool = { false },
    measure: (_ text: String, _ paragraphIndex: Int, _ startsParagraph: Bool) -> CGFloat
) -> [PageContent] {
    var pages: [PageContent] = []
    var current: [PagedParagraph] = []
    var used: CGFloat = 0
    var chunkID = 0

    // Any head of one word or more is at least one whole line tall.
    let minimumHead = geometry.oneLineHeads ? 0.5 * lineUnit : 1.5 * lineUnit

    func gapStretch() -> CGFloat {
        guard geometry.maxGapStretch > 0, current.count > 1 else { return 0 }
        let opening = pages.isEmpty ? geometry.openingHeight : 0
        let leftover = geometry.availableHeight - opening - used
        guard leftover > 0 else { return 0 }
        let perGap = leftover / CGFloat(current.count - 1)
        return perGap <= geometry.maxGapStretch ? perGap : 0
    }

    func flush(endsChapter: Bool = false) {
        pages.append(PageContent(
            index: pages.count, paragraphs: current, gapStretch: endsChapter ? 0 : gapStretch()
        ))
        current = []
        used = 0
    }

    for (index, paragraph) in paragraphs.enumerated() {
        guard !shouldCancel() else { return [] }
        // Keep the publisher's line breaks inside each fragment while using
        // the aligner's exact word-boundary rules.
        let scalars = paragraph.unicodeScalars
        var words: [Range<String.Index>] = []
        var wordStart: String.Index?
        for position in scalars.indices {
            if wordSeparators.contains(scalars[position]) {
                if let start = wordStart {
                    words.append(start..<position)
                    wordStart = nil
                }
            } else if wordStart == nil {
                wordStart = position
            }
        }
        if let wordStart { words.append(wordStart..<paragraph.endIndex) }
        var start = 0
        while start < words.count {
            guard !shouldCancel() else { return [] }
            let spacing = current.last.map {
                geometry.spacingBetween?($0.originalIndex, index) ?? geometry.paragraphSpacing
            } ?? 0
            let opening = pages.isEmpty ? geometry.openingHeight : 0
            let available = geometry.availableHeight - opening - used - spacing
            let remaining = words.count - start

            func fragment(_ count: Int) -> String {
                if start == 0, count == words.count { return paragraph }
                return String(paragraph[words[start].lowerBound..<words[start + count - 1].upperBound])
            }

            func height(_ count: Int) -> CGFloat {
                measure(fragment(count), index, start == 0)
            }

            var upper = min(remaining, 8)
            var upperHeight = height(upper)
            var fitting = 0
            var fittingHeight: CGFloat = 0
            while upperHeight <= available {
                fitting = upper
                fittingHeight = upperHeight
                if upper == remaining { break }
                upper = min(remaining, upper * 2)
                upperHeight = height(upper)
            }
            while fitting + 1 < upper {
                let probe = (fitting + upper) / 2
                let probeHeight = height(probe)
                if probeHeight <= available {
                    fitting = probe
                    fittingHeight = probeHeight
                } else {
                    upper = probe
                }
            }

            // Keep a paragraph's last line off the top of the next page: when
            // the rest is one line, end this page a line earlier.
            if geometry.keepLastLines, fitting >= 1, fitting < remaining {
                // One line never holds this many words, so a longer rest is
                // measured only that far.
                let tailEnd = min(words.count, start + fitting + 64)
                let tail = String(paragraph[words[start + fitting].lowerBound..<words[tailEnd - 1].upperBound])
                if measure(tail, index, false) < 1.5 * lineUnit {
                    let limit = fittingHeight - 0.5 * lineUnit
                    var shorter = 0
                    var shorterHeight: CGFloat = 0
                    var low = 1
                    var high = fitting - 1
                    while low <= high {
                        let probe = (low + high) / 2
                        let probeHeight = height(probe)
                        if probeHeight <= limit {
                            shorter = probe
                            shorterHeight = probeHeight
                            low = probe + 1
                        } else {
                            high = probe - 1
                        }
                    }
                    if shorter >= 1 {
                        fitting = shorter
                        fittingHeight = shorterHeight
                    } else if !current.isEmpty {
                        // A two-line paragraph moves on whole.
                        fitting = 0
                        fittingHeight = 0
                    }
                }
            }

            if !current.isEmpty, fitting < remaining, fittingHeight < minimumHead {
                flush()
                continue
            }
            // A single overlong token must still advance on a fresh page.
            let count = max(1, fitting)
            current.append(PagedParagraph(
                originalIndex: index,
                text: fragment(count),
                wordOffsetWithinParagraph: start,
                id: chunkID
            ))
            chunkID += 1
            start += count
            used += spacing + fittingHeight
            if start < words.count || fitting == 0 { flush() }
        }
    }

    if !current.isEmpty || pages.isEmpty { flush(endsChapter: true) }
    return pages
}

/// Page and paragraph tables both use chapter-global word offsets.
public func readerContainerIndex(for word: Int, starts: [Int]) -> Int? {
    guard !starts.isEmpty else { return nil }
    var lower = 0
    var upper = starts.count
    while lower < upper {
        let middle = (lower + upper) / 2
        if starts[middle] <= word {
            lower = middle + 1
        } else {
            upper = middle
        }
    }
    return max(0, lower - 1)
}

public extension PageContent {
    func firstWord(paragraphStarts: [Int]) -> Int {
        guard let first = paragraphs.first, paragraphStarts.indices.contains(first.originalIndex) else { return 0 }
        return paragraphStarts[first.originalIndex] + first.wordOffsetWithinParagraph
    }
}
