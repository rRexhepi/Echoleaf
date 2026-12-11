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

    public init(availableHeight: CGFloat, openingHeight: CGFloat = 0, paragraphSpacing: CGFloat) {
        self.availableHeight = availableHeight
        self.openingHeight = openingHeight
        self.paragraphSpacing = paragraphSpacing
    }
}

public struct PageContent: Sendable {
    public let index: Int
    public let paragraphs: [PagedParagraph]

    public init(index: Int, paragraphs: [PagedParagraph]) {
        self.index = index
        self.paragraphs = paragraphs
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

    func flush() {
        pages.append(PageContent(index: pages.count, paragraphs: current))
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
            let spacing = current.isEmpty ? 0 : geometry.paragraphSpacing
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

            if !current.isEmpty, fitting < remaining, fittingHeight < 1.5 * lineUnit {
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

    if !current.isEmpty || pages.isEmpty { flush() }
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
