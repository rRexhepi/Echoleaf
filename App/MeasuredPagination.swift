import SwiftUI
import UIKit
import CoreText
import InkAndEchoCore

struct ReaderDropCap: Equatable {
    let initial: String
    let font: UIFont
    let height: CGFloat
    let textWidth: CGFloat
    let gap: CGFloat

    var range: NSRange { NSRange(location: 0, length: initial.utf16.count) }

    var labelFrame: CGRect {
        let top = (height - font.capHeight) / 2 - (font.ascender - font.capHeight)
        return CGRect(x: 0, y: top, width: textWidth, height: font.lineHeight)
    }

    static func apply(_ cap: Self?, to container: NSTextContainer) {
        container.exclusionPaths = cap.map { cap in
            [UIBezierPath(rect: CGRect(x: 0, y: 0, width: cap.textWidth + cap.gap, height: cap.height - 1))]
        } ?? []
    }
}

/// The renderer and paginator apply the same attributes to the same text.
/// Keep paragraph indents inside TextKit so continuation lines retain the
/// full column width and split fragments never acquire a false indent.
struct ReaderBodyStyle: Sendable {
    let choice: ReaderFont
    let size: CGFloat
    let lineSpacing: CGFloat
    let justify: Bool
    let indent: Bool
    let dropCap: Bool
    var language: String?
    var role: Role = .body
    var presentation: ReaderParagraphPresentation?

    enum Role: Sendable {
        case body, title, byline, frontMatter
    }

    var font: UIFont { font(for: role) }

    func font(for role: Role) -> UIFont {
        switch role {
        case .body: choice.uiFont(size: size)
        case .frontMatter:
            choice.uiFont(size: presentation?.isHeading == true ? size * 1.5 : size,
                          italic: presentation?.isItalic == true)
        case .title: choice.uiFont(size: size * 1.85)
        case .byline: choice.uiFont(size: size * 0.95, italic: true)
        }
    }

    var lineUnit: CGFloat { ceil(max(font.lineHeight, font.pointSize * lineSpacing)) }
    var paragraphSpacing: CGFloat { (indent ? 0.25 : 0.75) * size }

    func makeParagraphStyle(startsParagraph: Bool, isChapterFirst: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(0, lineUnit - font.lineHeight)
        if role == .body {
            style.alignment = justify ? .justified : .natural
            style.hyphenationFactor = justify ? 1 : 0
            if indent && startsParagraph && !isChapterFirst {
                style.firstLineHeadIndent = 1.3 * font.pointSize
            }
        } else if presentation?.isCentered == true {
            style.alignment = .center
        }
        return style
    }

    func apply(to text: NSMutableAttributedString, startsParagraph: Bool, isChapterFirst: Bool) {
        let range = NSRange(location: 0, length: text.length)
        text.addAttributes([
            .font: font,
            .paragraphStyle: makeParagraphStyle(startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        ], range: range)
        if let language {
            text.addAttribute(NSAttributedString.Key(kCTLanguageAttributeName as String), value: language, range: range)
        }
        if let cap = initialCap(in: text.string, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst) {
            // The label draws the initial in the reserved space. Keep its
            // original character in TextKit for word ranges and selection.
            text.addAttributes([.font: UIFont.systemFont(ofSize: 0.25), .foregroundColor: UIColor.clear],
                               range: cap.range)
        }
    }

    func initialCap(in text: String, startsParagraph: Bool, isChapterFirst: Bool) -> ReaderDropCap? {
        guard role == .body, dropCap, startsParagraph, isChapterFirst,
              let first = text.first, first.isLetter,
              NSParagraphStyle.defaultWritingDirection(forLanguage: language) != .rightToLeft else { return nil }
        let font = choice.uiFont(size: size * 3.1)
        let initial = String(first)
        return ReaderDropCap(
            initial: initial, font: font, height: lineUnit * 2,
            textWidth: ceil((initial as NSString).size(withAttributes: [.font: font]).width) + 1,
            gap: size * 0.28
        )
    }

    func measuredHeight(_ text: String, width: CGFloat, startsParagraph: Bool, isChapterFirst: Bool) -> CGFloat {
        let layout = layout(for: text, width: width, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        return ceil(max(layout.manager.usedRect(for: layout.container).height, layout.capHeight))
    }

    func firstVisibleWord(in text: String, width: CGFloat, offset: CGFloat, isChapterFirst: Bool) -> Int {
        guard offset > 0, !text.isEmpty else { return 0 }
        let layout = layout(for: text, width: width, startsParagraph: true, isChapterFirst: isChapterFirst)
        let glyph = layout.manager.glyphIndex(for: CGPoint(x: width / 2, y: offset), in: layout.container)
        guard glyph < layout.manager.numberOfGlyphs else { return 0 }
        var line = NSRange()
        layout.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line)
        let character = layout.manager.characterIndexForGlyph(at: line.location)
        return tokenizeWords((text as NSString).substring(to: character)).count
    }

    func lineOffset(in text: String, width: CGFloat, word: Int, isChapterFirst: Bool) -> CGFloat {
        guard word > 0 else { return 0 }
        let ranges = readerWordRanges(in: text)
        guard ranges.indices.contains(word) else { return 0 }
        let layout = layout(for: text, width: width, startsParagraph: true, isChapterFirst: isChapterFirst)
        let glyph = layout.manager.glyphIndexForCharacter(at: ranges[word].location)
        return layout.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
    }

    func wordLineRects(in text: String, width: CGFloat, isChapterFirst: Bool) -> [CGRect] {
        let layout = layout(for: text, width: width, startsParagraph: true, isChapterFirst: isChapterFirst)
        return readerWordRanges(in: text).map { range in
            let glyphs = layout.manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return .zero }
            let first = layout.manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = layout.manager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            return first.union(last)
        }
    }

    private func layout(
        for text: String, width: CGFloat, startsParagraph: Bool, isChapterFirst: Bool
    ) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer, capHeight: CGFloat) {
        let storage = NSTextStorage(string: text)
        apply(to: storage, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let cap = initialCap(in: text, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        if let cap { ReaderDropCap.apply(cap, to: container) }
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return (storage, manager, container, cap?.height ?? 0)
    }
}

func readerWordRanges(in text: String) -> [NSRange] {
    let source = text as NSString
    var start = 0
    var ranges: [NSRange] = []
    for word in tokenizeWords(text) {
        // Use the aligner's separator set, including zero-width spaces.
        let search = NSRange(location: start, length: source.length - start)
        let range = source.range(of: word, options: .literal, range: search)
        guard range.location != NSNotFound else { break }
        start = NSMaxRange(range)
        ranges.append(range)
    }
    return ranges
}

struct ReaderScrollRowsKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct ReaderScrollTopKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let top = nextValue() { value = top }
    }
}

extension View {
    @ViewBuilder
    func readerScrollInteraction(_ action: @escaping () -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in
                if phase == .interacting || phase == .decelerating { action() }
            }
        } else {
            self
        }
    }
}

/// iOS 17 has no scroll-phase callback. Observe the existing scroll view's
/// pan, which handles both touch drags and pointer scroll input.
struct ReaderLegacyScrollObserver: UIViewRepresentable {
    let onInteraction: () -> Void

    func makeUIView(context: Context) -> Observer {
        let view = Observer()
        view.isUserInteractionEnabled = false
        view.onInteraction = onInteraction
        return view
    }

    func updateUIView(_ view: Observer, context: Context) {
        view.onInteraction = onInteraction
    }

    static func dismantleUIView(_ view: Observer, coordinator: ()) {
        view.detach()
    }

    final class Observer: UIView {
        var onInteraction: (() -> Void)?
        private weak var scrollView: UIScrollView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard window != nil else { return }
            var parent = superview
            while let view = parent {
                if let scroll = view as? UIScrollView {
                    scrollView = scroll
                    scroll.panGestureRecognizer.addTarget(self, action: #selector(scrolled(_:)))
                    return
                }
                parent = view.superview
            }
        }

        func detach() {
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(scrolled(_:)))
            scrollView = nil
        }

        @objc private func scrolled(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began || gesture.state == .changed { onInteraction?() }
        }
    }
}
