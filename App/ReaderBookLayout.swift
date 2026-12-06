import SwiftUI
import UIKit
import InkAndEchoCore

struct ReaderChapter {
    struct Opening {
        let kicker: String
        let title: String?
        let byline: String?
    }

    let paragraphs: [String]
    let paragraphStarts: [Int]
    let wordCount: Int
    let bookStartWord: Int
    let isCover: Bool
    let opening: Opening?
    let firstBodyParagraph: Int
    private let titleParagraph: Int?
    private let bylineParagraph: Int?
    private let frontMatter: Bool
    private let language: String?
    private let presentation: [Int: ReaderParagraphPresentation]

    init(
        segment: TextSegment, number: Int, author: String, bookStartWord: Int,
        hasCover: Bool, presentation: ReaderSectionPresentation? = nil
    ) {
        let hints = presentation?.paragraphs ?? [:]
        let paragraphs = ReadAlongText.paragraphs(in: segment.text).enumerated().map { index, text in
            guard let offsets = hints[index]?.lineBreakOffsets, !offsets.isEmpty else { return text }
            let restored = NSMutableString(string: text)
            for offset in offsets where offset >= 0 && offset < restored.length && restored.character(at: offset) == 32 {
                restored.replaceCharacters(in: NSRange(location: offset, length: 1), with: "\n")
            }
            return restored as String
        }
        var count = 0
        self.paragraphStarts = paragraphs.map { paragraph in
            let start = count
            count += tokenizeWords(paragraph).count
            return start
        }
        self.paragraphs = paragraphs
        self.wordCount = count
        self.bookStartWord = bookStartWord
        self.language = presentation?.language
        self.presentation = hints

        let name = segment.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedName = name.lowercased()
        let explicitCover = normalizedName == "cover" && (paragraphs.isEmpty
            || (paragraphs.count == 1 && paragraphs[0].caseInsensitiveCompare("cover") == .orderedSame))
        self.isCover = hasCover && (presentation?.kind == .cover || explicitCover)
        self.frontMatter = presentation?.kind == .frontMatter || presentation?.kind == .cover || explicitCover
        let chapter = "Chapter \(number)"
        let cleanedName = name.isEmpty || name == segment.id || name.lowercased().hasSuffix(".xhtml")
            || name.lowercased().hasSuffix(".html") ? chapter : name
        let leadingTitle = paragraphs.first?.caseInsensitiveCompare(cleanedName) == .orderedSame ? 0 : nil
        let next = leadingTitle == nil ? 0 : 1
        let hasAuthor = !author.isEmpty && author.lowercased() != "unknown"
        let leadingByline = hasAuthor && paragraphs.indices.contains(next)
            && [author.lowercased(), "by \(author.lowercased())"].contains(paragraphs[next].lowercased()) ? next : nil
        self.titleParagraph = leadingTitle
        self.bylineParagraph = leadingByline
        self.firstBodyParagraph = leadingByline.map { $0 + 1 } ?? next
        self.opening = self.frontMatter ? nil : Opening(
            kicker: chapter.uppercased(),
            title: leadingTitle == nil && cleanedName != chapter ? cleanedName : nil,
            byline: hasAuthor && leadingByline == nil ? author : nil
        )
    }

    func paragraphIndex(for word: Int) -> Int? {
        readerContainerIndex(for: word, starts: paragraphStarts)
    }

    func style(for paragraph: Int, using base: ReaderBodyStyle) -> ReaderBodyStyle {
        var style = base
        style.language = language
        if frontMatter {
            style.role = .frontMatter
            style.presentation = presentation[paragraph]
        } else if paragraph == titleParagraph {
            style.role = .title
        } else if paragraph == bylineParagraph {
            style.role = .byline
        }
        return style
    }
}

struct ReaderGeometry {
    let area: CGSize
    let marginFraction: CGFloat
    let typography: ReaderBodyStyle
    let scroll: Bool
    let configuration: String

    var horizontalMargin: CGFloat { area.width * marginFraction }
    var verticalPadding: CGFloat { area.height < 400 ? 8 : 16 }
    var columnWidth: CGFloat {
        max(1, min(area.width - 2 * horizontalMargin, Self.averageCharacterWidth(in: typography.font) * 65))
    }
    var availableHeight: CGFloat { max(1, area.height - 2 * verticalPadding - 4) }

    static func averageCharacterWidth(in font: UIFont) -> CGFloat {
        let sample = "It was a large lovely garden, with soft green grass and flowers."
        return (sample as NSString).size(withAttributes: [.font: font]).width / CGFloat(sample.count)
    }

    struct OpeningMetrics {
        let top: CGFloat
        let bottom: CGFloat
        let titleHeight: CGFloat
        let bylineHeight: CGFloat
        var height: CGFloat { top + bottom + 28 + titleHeight + bylineHeight }
    }

    func openingMetrics(for opening: ReaderChapter.Opening) -> OpeningMetrics {
        func height(_ text: String?, role: ReaderBodyStyle.Role) -> CGFloat {
            guard let text else { return 0 }
            var label = typography
            label.role = role
            return label.measuredHeight(text, width: columnWidth, startsParagraph: true, isChapterFirst: false)
        }
        let titleHeight = height(opening.title, role: .title)
        let bylineHeight = height(opening.byline, role: .byline)
        let spaceBeforeText = availableHeight - 28 - titleHeight - bylineHeight - typography.lineUnit * 3
        return OpeningMetrics(
            top: max(0, min(90, availableHeight * 0.13, spaceBeforeText - 18)),
            bottom: min(18, max(4, spaceBeforeText)),
            titleHeight: titleHeight, bylineHeight: bylineHeight
        )
    }
}

@Observable
final class ReaderScrollPosition {
    @ObservationIgnored var segmentID: String?
    @ObservationIgnored var paragraph: Int?
    @ObservationIgnored var offset: CGFloat = 0
    var progressWord = 0
}

struct ReaderProgressFooter: View {
    let palette: ReaderPalette
    let bookWordCount: Int
    let chapter: ReaderChapter
    let pageWord: Int
    let chapterStartsOnPage: Int
    let pageStarts: [Int]
    let totalPages: Int
    let scrollPosition: ReaderScrollPosition?
    let engine: AudioEngine?
    let narrationStart: (Int) -> Double?
    let narrationEnd: Double?
    @State private var showPage = false

    private var word: Int { scrollPosition?.progressWord ?? pageWord }
    private var progress: Double {
        guard bookWordCount > 0 else { return 0 }
        return min(1, Double(chapter.bookStartWord + word) / Double(bookWordCount))
    }

    private var minutesLeft: Int {
        if let start = narrationStart(word), let end = narrationEnd, end > start {
            let time = engine?.audibleTime ?? start
            let position = time >= start && time < end ? time : start
            return Int(ceil((end - position) / 60 / max(0.5, Double(engine?.rate ?? 1))))
        }
        return Int(ceil(Double(max(0, chapter.wordCount - word)) / 230))
    }

    private var label: String {
        if showPage {
            let page = chapterStartsOnPage + (readerContainerIndex(for: word, starts: pageStarts) ?? 0)
            return "Page \(page) of \(max(totalPages, 1))"
        }
        if chapter.isCover { return "Cover" }
        return "\(minutesLeft) min left in chapter"
    }

    var body: some View {
        Button {
            showPage.toggle()
        } label: {
            VStack(spacing: 6) {
                HStack {
                    Text(label)
                    Spacer(minLength: 8)
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                }
                .lineLimit(1)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(palette.muted)

                GeometryReader { track in
                    Capsule().fill(palette.line)
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.accent)
                                .frame(width: track.size.width * progress)
                        }
                }
                .frame(height: 2)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 31)
        .accessibilityHint("Shows or hides the page count")
    }
}
