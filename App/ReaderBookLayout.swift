import SwiftUI
import UIKit
import InkAndEchoCore

struct ReaderChapter: Sendable {
    struct Opening: Sendable {
        let kicker: String?
        let title: String?
        let byline: String?
    }

    let paragraphs: [String]
    let paragraphStarts: [Int]
    let wordCount: Int
    let bookStartWord: Int
    let isCover: Bool
    let opening: Opening?
    let bylineAfterHeading: String?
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
        let cleanedName = name.isEmpty || name == segment.id || normalizedName.hasSuffix(".xhtml")
            || normalizedName.hasSuffix(".html") ? chapter : name
        let namedOpening = cleanedName == chapter
            || ["chapter ", "part ", "book ", "prologue", "epilogue", "introduction", "interlude",
                "preface", "foreword", "afterword", "dedication", "acknowledgment", "acknowledgement"]
                .contains(where: normalizedName.hasPrefix)
        let leadingTitle = paragraphs.first?.caseInsensitiveCompare(cleanedName) == .orderedSame ? 0 : nil
        let next = leadingTitle == nil ? 0 : 1
        let hasAuthor = !author.isEmpty && author.lowercased() != "unknown"
        let leadingByline = hasAuthor && paragraphs.indices.contains(next)
            && [author.lowercased(), "by \(author.lowercased())"].contains(paragraphs[next].lowercased()) ? next : nil
        self.titleParagraph = leadingTitle
        self.bylineParagraph = leadingByline
        self.firstBodyParagraph = leadingByline.map { $0 + 1 } ?? next
        let needsByline = hasAuthor && leadingByline == nil && !self.frontMatter
        self.bylineAfterHeading = needsByline && leadingTitle != nil ? author : nil
        self.opening = self.frontMatter ? nil : Opening(
            kicker: namedOpening ? nil : chapter.uppercased(),
            title: leadingTitle == nil ? cleanedName : nil,
            byline: needsByline && leadingTitle == nil ? author : nil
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

    func byline(after paragraph: Int, fragment: String) -> String? {
        guard paragraph == titleParagraph, paragraphs[paragraph].hasSuffix(fragment) else { return nil }
        return bylineAfterHeading
    }
}

struct ReaderGeometry: Sendable {
    let area: CGSize
    let audioClearance: CGFloat
    let marginFraction: CGFloat
    let typography: ReaderBodyStyle
    let scroll: Bool
    let configuration: String
    /// The Duo spread (brief 40 C17): see `textTop(capsuleHeight:)`.
    var balancesText = false
    /// The most a full spread leaf adds to each paragraph gap (C17b).
    static let maxGapStretch: CGFloat = 8

    /// The room above paragraph `next` when it follows `previous` on a page.
    /// On the Duo spread the indent alone sets two body paragraphs apart
    /// (C17b decision D, as on Flutter), so its leaves fill to the last line
    /// and only the gap stretch opens them; the title, byline, front matter
    /// and the chapter's first paragraph have no indent and keep the
    /// spacing. The spacing comes from the indent setting; the reader has
    /// no paragraph spacing of their own to keep.
    func spacing(between previous: Int, and next: Int, in chapter: ReaderChapter) -> CGFloat {
        guard balancesText, typography.indent, next != chapter.firstBodyParagraph,
              chapter.style(for: previous, using: typography).role == .body,
              chapter.style(for: next, using: typography).role == .body
        else { return typography.paragraphSpacing }
        return 0
    }

    /// The room above each of a page's rows, as the page draws them and
    /// pagination measured them: none above the first, and a full spread
    /// leaf's gap stretch on top of every other.
    func rowSpacings(for page: PageContent, in chapter: ReaderChapter) -> [CGFloat] {
        page.paragraphs.indices.map { index in
            index == 0 ? 0 : spacing(
                between: page.paragraphs[index - 1].originalIndex, and: page.paragraphs[index].originalIndex, in: chapter
            ) + page.gapStretch
        }
    }

    var horizontalMargin: CGFloat { ReaderTextMeasure.horizontalMargin(in: area.width, fraction: marginFraction) }
    var verticalPadding: CGFloat { area.height < 400 ? 8 : 16 }
    var columnWidth: CGFloat {
        max(1, min(area.width - 2 * horizontalMargin, Self.averageCharacterWidth(in: typography.font) * 65))
    }
    var paragraphMenuWidth: CGFloat { min(44, max(0, (area.width - columnWidth) / 2)) }
    /// The height pages are measured to. On the Duo spread only whole lines
    /// of body text: the remainder goes above and below the text, so a page
    /// whose paragraph spacing used it cannot end lower than a full page.
    var availableHeight: CGFloat {
        let box = max(1, area.height - audioClearance - 2 * verticalPadding - 4)
        guard balancesText else { return box }
        return max(typography.lineUnit, (box / typography.lineUnit).rounded(.down) * typography.lineUnit)
    }

    /// Where every page's first line sits, in page points. Elsewhere the
    /// page-mode margin. On the Duo spread the whole lines of body text that
    /// fit the box sit midway between the page top and the collapsed player
    /// capsule (the footer's top without an audiobook), so the space above
    /// the first line equals the space below a full page's last line, the
    /// same on every page and both leaves. Only a page's own shortfall (its
    /// paragraph spacing, a heading) stays at the bottom.
    /// `capsuleHeight` is the capsule's strip with its 6 points of padding.
    func textTop(capsuleHeight: CGFloat?) -> CGFloat {
        guard balancesText else { return verticalPadding }
        let capsuleRise = audioClearance > 0 ? max(0, (capsuleHeight ?? audioClearance) - 6) : 0
        let reference = area.height - capsuleRise
        // Pages hold whole lines here (`availableHeight`), so no page ends
        // lower than a full one. Never above the page-mode margin.
        return max(verticalPadding, ((reference - availableHeight) / 2).rounded())
    }

    static func averageCharacterWidth(in font: UIFont) -> CGFloat {
        let sample = ReaderTextMeasure.characterWidthSample
        return (sample as NSString).size(withAttributes: [.font: font]).width / CGFloat(sample.count)
    }

    struct OpeningMetrics {
        let top: CGFloat
        let bottom: CGFloat
        let kickerHeight: CGFloat
        let titleHeight: CGFloat
        let bylineHeight: CGFloat
        var height: CGFloat { top + bottom + kickerHeight + titleHeight + bylineHeight }
    }

    func openingMetrics(for opening: ReaderChapter.Opening) -> OpeningMetrics {
        let titleHeight = opening.title.map { headingHeight($0, role: .title) } ?? 0
        let bylineHeight = opening.byline.map { headingHeight($0, role: .byline) } ?? 0
        let kickerHeight: CGFloat = opening.kicker == nil ? 0 : 28
        let spaceBeforeText = availableHeight - kickerHeight - titleHeight - bylineHeight - typography.lineUnit * 3
        return OpeningMetrics(
            top: max(0, min(90, availableHeight * 0.13, spaceBeforeText - 18)),
            bottom: min(18, max(4, spaceBeforeText)),
            kickerHeight: kickerHeight,
            titleHeight: titleHeight, bylineHeight: bylineHeight
        )
    }

    func headingHeight(_ text: String, role: ReaderBodyStyle.Role) -> CGFloat {
        var label = typography
        label.role = role
        return label.measuredHeight(text, width: columnWidth, startsParagraph: true, isChapterFirst: false)
    }

    /// Each measurement owns its TextKit stack and draws into no view, so
    /// reflow can run independently of the onscreen TextKit instances.
    func pages(for chapter: ReaderChapter) -> [PageContent] {
        if chapter.isCover { return [PageContent(index: 0, paragraphs: [])] }
        let width = columnWidth
        let openingHeight = chapter.opening.map { openingMetrics(for: $0).height } ?? 0
        return paginateByMeasuredHeight(
            paragraphs: chapter.paragraphs,
            // Brief 40 C17b, on the Duo spread only: a whole first line may
            // end a leaf, a last line never starts one, and a full leaf
            // spreads what is left under its last line into its paragraph
            // gaps (at most 8 points each), so it ends as low as the others.
            geometry: MeasuredPageGeometry(
                availableHeight: availableHeight, openingHeight: openingHeight,
                paragraphSpacing: typography.paragraphSpacing,
                oneLineHeads: balancesText, keepLastLines: balancesText,
                maxGapStretch: balancesText ? Self.maxGapStretch : 0,
                spacingBetween: { spacing(between: $0, and: $1, in: chapter) }
            ),
            lineUnit: typography.lineUnit,
            shouldCancel: { Task.isCancelled }
        ) { text, index, startsParagraph in
            fragmentHeight(text, paragraph: index, startsParagraph: startsParagraph, in: chapter, width: width)
        }
    }

    /// A paragraph fragment's height as a page draws it, with a heading's byline.
    func fragmentHeight(
        _ text: String, paragraph index: Int, startsParagraph: Bool, in chapter: ReaderChapter, width: CGFloat? = nil
    ) -> CGFloat {
        let bodyHeight = chapter.style(for: index, using: typography).measuredHeight(
            text, width: width ?? columnWidth, startsParagraph: startsParagraph,
            isChapterFirst: index == chapter.firstBodyParagraph
        )
        let bylineHeight = chapter.byline(after: index, fragment: text)
            .map { headingHeight($0, role: .byline) } ?? 0
        return bodyHeight + bylineHeight
    }

    /// The height a page's text takes from its first line down, the chapter
    /// opening included.
    func textHeight(of page: PageContent, at pageIndex: Int, in chapter: ReaderChapter) -> CGFloat {
        let opening = pageIndex == 0 ? chapter.opening.map { openingMetrics(for: $0).height } ?? 0 : 0
        let rows = page.paragraphs.map {
            fragmentHeight($0.text, paragraph: $0.originalIndex, startsParagraph: $0.wordOffsetWithinParagraph == 0, in: chapter)
        }
        return opening + rows.reduce(0, +) + rowSpacings(for: page, in: chapter).reduce(0, +)
    }
}

/// A page's rows, each set below the one before by the room pagination
/// measured for that gap (`ReaderGeometry.rowSpacings`), including a full
/// Duo spread leaf's gap stretch (C17b).
struct ReaderPageRows<Row: View>: View {
    let geometry: ReaderGeometry
    let chapter: ReaderChapter
    let page: PageContent
    @ViewBuilder let row: (PagedParagraph) -> Row

    var body: some View {
        let spacings = geometry.rowSpacings(for: page, in: chapter)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(page.paragraphs.enumerated()), id: \.element.id) { index, paragraph in
                row(paragraph)
                    .environment(\.readerRowSpacing, ReaderRowSpacing(
                        above: index == 0 ? nil : spacings[index],
                        below: spacings.indices.contains(index + 1) ? spacings[index + 1] : nil
                    ))
                    .padding(.top, spacings[index])
            }
        }
    }
}

/// The room between a page row and its neighbours, nil where it has none.
struct ReaderRowSpacing: Equatable, Sendable {
    var above: CGFloat?
    var below: CGFloat?
}

extension EnvironmentValues {
    @Entry var readerRowSpacing = ReaderRowSpacing()
}

@Observable
final class ReaderScrollPosition {
    @ObservationIgnored private(set) var segmentID: String?
    @ObservationIgnored private(set) var paragraph: Int?
    @ObservationIgnored private(set) var offset: CGFloat = 0
    @ObservationIgnored private var rowSegmentID: String?
    @ObservationIgnored private var rowFrames: [Int: CGRect] = [:]
    @ObservationIgnored var viewportHeight: CGFloat = 0
    @ObservationIgnored private var topSegmentID: String?
    @ObservationIgnored private var top: CGFloat?
    @ObservationIgnored var chromeTravel: CGFloat = 0
    var progressWord = 0
    private var bookmarkPage: ReaderBookmarkPage?

    func update(segmentID: String, paragraph: Int, offset: CGFloat, word: Int) {
        self.segmentID = segmentID
        self.paragraph = paragraph
        self.offset = offset
        self.progressWord = word
    }

    func updateRows(_ frames: [Int: CGRect], segmentID: String) {
        rowSegmentID = segmentID
        rowFrames = frames
    }

    func movedQuarterScreen(to frames: [Int: CGRect], segmentID: String) -> Bool {
        guard rowSegmentID == segmentID, viewportHeight > 0 else { return false }
        if let index = frames.keys.first(where: { rowFrames[$0] != nil }),
           let old = rowFrames[index], let new = frames[index] {
            // Measure in viewport coordinates so crossing between rows does
            // not reset the distance.
            chromeTravel += old.minY - new.minY
        } else if !frames.isEmpty, !rowFrames.isEmpty {
            // A user scroll can move far enough to recycle all the old rows.
            return true
        }
        return abs(chromeTravel) >= viewportHeight / 4
    }

    func rowFrame(paragraph: Int, segmentID: String) -> CGRect? {
        guard rowSegmentID == segmentID else { return nil }
        return rowFrames[paragraph]
    }

    func updateSegmentTop(_ top: CGFloat?, segmentID: String) {
        topSegmentID = segmentID
        self.top = top
    }

    func segmentTop(for segmentID: String) -> CGFloat? {
        topSegmentID == segmentID ? top : nil
    }

    func hasGeometry(for segmentID: String) -> Bool {
        viewportHeight > 0 && (segmentTop(for: segmentID) != nil || rowSegmentID == segmentID)
    }

    func visibleRows(for segmentID: String) -> [(Int, CGRect)] {
        guard rowSegmentID == segmentID else { return [] }
        return rowFrames.filter { $0.value.maxY > 0 && $0.value.minY < viewportHeight }.sorted { $0.key < $1.key }
    }

    func updateBookmarkPage(segmentID: String, insets: EdgeInsets) {
        guard rowSegmentID == segmentID else { return }
        let bottom = max(insets.top, viewportHeight - insets.bottom)
        let page = ReaderBookmarkPage(segmentID: segmentID, rows: rowFrames, visibleText: insets.top..<bottom)
        if bookmarkPage != page { bookmarkPage = page }
    }

    func bookmarkPage(for segmentID: String) -> ReaderBookmarkPage? {
        // Subscribe even before the new chapter reports its first row frames.
        let page = bookmarkPage
        return rowSegmentID == segmentID ? page : nil
    }

    func reset() {
        segmentID = nil
        paragraph = nil
        offset = 0
        rowSegmentID = nil
        rowFrames = [:]
        topSegmentID = nil
        top = nil
        chromeTravel = 0
        progressWord = 0
        if bookmarkPage != nil { bookmarkPage = nil }
    }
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
                    let percent = ReadingProgress.percent(position: chapter.bookStartWord + word, total: bookWordCount) ?? 0
                    Text(Double(percent) / 100, format: .percent.precision(.fractionLength(0)))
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
        .accessibilityIdentifier("reader.progress")
        .accessibilityHint("Shows or hides the page count")
    }
}
