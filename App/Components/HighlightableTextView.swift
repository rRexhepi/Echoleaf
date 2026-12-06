#if os(iOS)
import CoreText
import SwiftUI
import UIKit

/// Selectable TextKit 1 view that uses the same container geometry as the paginator.
struct HighlightableTextView: UIViewRepresentable {
    let attributedString: NSAttributedString
    let wordRanges: [(localIndex: Int, range: NSRange)]
    let wordBackgrounds: [(range: NSRange, color: UIColor)]
    let highlightedWords: Set<Int>
    let activeWord: NSRange?
    let sentence: NSRange?
    let palette: ReaderPalette
    let paintPreviewColor: UIColor
    let paragraphMenu: () -> UIMenu
    let paragraphActions: () -> [UIAccessibilityCustomAction]
    let onToggleWord: (Int) -> Void
    let onPaintWord: (Int) -> Void
    let onPaintEnded: () -> Void
    let onToggleChrome: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> InnerTextView {
        let view = InnerTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.dataDetectorTypes = []
        view.setContentCompressionResistancePriority(.required, for: .vertical)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.delegate = context.coordinator
        #if targetEnvironment(macCatalyst)
        view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
        #endif
        return view
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: InnerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.measureHeight(width: width))
    }

    func updateUIView(_ view: InnerTextView, context: Context) {
        view.wordRanges = wordRanges
        view.highlightedWords = highlightedWords
        view.onToggleWord = onToggleWord
        view.onPaintWord = onPaintWord
        view.onPaintEnded = onPaintEnded
        view.onToggleChrome = onToggleChrome
        view.paragraphMenu = paragraphMenu
        view.accessibilityCustomActions = paragraphActions()
        view.tintColor = UIColor(palette.ink)
        view.paintPreviewColor = paintPreviewColor
        view.apply(
            attributedString, backgrounds: wordBackgrounds, activeWord: activeWord,
            wordTint: palette.wordTint, wordInk: palette.wordInk,
            sentence: sentence, sentenceColor: palette.sentenceUnderline
        )
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIContextMenuInteractionDelegate {
        // Let UITextView drive the loupe and selection handles. The same
        // long press presents paragraph actions alongside the native selection menu.
        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            guard let view = textView as? InnerTextView, let paragraph = view.paragraphMenu?() else { return nil }
            let selection = view.selectionHighlightAction(for: range).map { [$0] } ?? []
            return UIMenu(children: paragraph.children + selection + suggestedActions)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let view = interaction.view as? InnerTextView else { return nil }
            // Catalyst uses a native context menu for secondary clicks, even
            // when the pointer is over whitespace and there is no selection.
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak view] suggested in
                guard let view, let paragraph = view.paragraphMenu?() else { return nil }
                let selection = view.selectionHighlightAction(for: view.selectedRange).map { [$0] } ?? []
                return UIMenu(children: paragraph.children + selection + suggested)
            }
        }
    }

    final class InnerTextView: UITextView {
        var wordRanges: [(localIndex: Int, range: NSRange)] = []
        var highlightedWords: Set<Int> = []
        var paragraphMenu: (() -> UIMenu)?
        var onToggleWord: ((Int) -> Void)?
        var onPaintWord: ((Int) -> Void)?
        var onPaintEnded: (() -> Void)?
        var onToggleChrome: (() -> Void)?
        var paintPreviewColor: UIColor = .clear

        private let storage: NSTextStorage
        private var baseText: NSAttributedString?
        private var wordBackgrounds: [(range: NSRange, color: UIColor)] = []
        private var activeWord: NSRange?
        private var wordTint: UIColor?
        private var wordInk: UIColor?

        private let moveThresholdSquared: CGFloat = 64
        private let tapDuration: TimeInterval = 0.3
        private var touchStart: CGPoint?
        private var touchTimestamp: TimeInterval = 0
        private var startWord: Int?
        private var visited: Set<Int> = []
        private var inDragSession = false

        init() {
            let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let layoutManager = SentenceLayoutManager()
            layoutManager.addTextContainer(container)
            storage = NSTextStorage()
            storage.addLayoutManager(layoutManager)
            super.init(frame: .zero, textContainer: container)
            container.widthTracksTextView = false
            container.heightTracksTextView = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            if bounds.width > 0 { setContainerWidth(bounds.width) }
            super.layoutSubviews()
        }

        func measureHeight(width: CGFloat) -> CGFloat {
            setContainerWidth(width)
            layoutManager.ensureLayout(for: textContainer)
            return ceil(layoutManager.usedRect(for: textContainer).height)
        }

        private func setContainerWidth(_ width: CGFloat) {
            let size = CGSize(width: width, height: .greatestFiniteMagnitude)
            if textContainer.size != size { textContainer.size = size }
        }

        func apply(
            _ base: NSAttributedString, backgrounds: [(range: NSRange, color: UIColor)],
            activeWord newWord: NSRange?, wordTint newTint: UIColor, wordInk newInk: UIColor?,
            sentence: NSRange?, sentenceColor: UIColor
        ) {
            let changedText = baseText?.isEqual(to: base) != true
            if changedText {
                let selection = selectedRange
                let preserveSelection = storage.string == base.string && selection.length > 0
                storage.setAttributedString(base)
                baseText = base
                if preserveSelection { selectedRange = selection }
                invalidateIntrinsicContentSize()
            }
            let changedBackgrounds = !wordBackgrounds.elementsEqual(backgrounds) {
                $0.range == $1.range && $0.color == $1.color
            }
            if changedText || changedBackgrounds || activeWord != newWord || wordTint != newTint || wordInk != newInk {
                // Edit only the affected color attributes during playback. The
                // text and style stay in place, so playback keeps selection intact.
                storage.beginEditing()
                if !changedText {
                    if changedBackgrounds {
                        for background in wordBackgrounds {
                            storage.removeAttribute(.backgroundColor, range: background.range)
                        }
                    }
                    if let activeWord {
                        storage.removeAttribute(.backgroundColor, range: activeWord)
                        if wordInk != nil {
                            base.enumerateAttribute(.foregroundColor, in: activeWord) { ink, range, _ in
                                if let ink { self.storage.addAttribute(.foregroundColor, value: ink, range: range) }
                            }
                        }
                    }
                }
                for background in backgrounds where changedText || changedBackgrounds || background.range == activeWord {
                    storage.addAttribute(.backgroundColor, value: background.color, range: background.range)
                }
                wordBackgrounds = backgrounds
                activeWord = newWord
                wordTint = newTint
                wordInk = newInk
                for index in visited { previewPaint(at: index) }
                if let newWord {
                    storage.addAttribute(.backgroundColor, value: newTint, range: newWord)
                    if let newInk {
                        storage.addAttribute(.foregroundColor, value: newInk, range: newWord)
                    }
                }
                storage.endEditing()
            }
            (layoutManager as? SentenceLayoutManager)?.setSentence(sentence, color: sentenceColor)
        }

        func selectionHighlightAction(for range: NSRange) -> UIAction? {
            guard range.length > 0, range.location != NSNotFound else { return nil }
            let words = wordRanges.filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.localIndex)
            guard let first = words.first else { return nil }
            let remove = words.count == 1 && highlightedWords.contains(first)
            return UIAction(title: remove ? "Remove Word Highlight" : "Highlight Selection") { [weak self] _ in
                guard let self else { return }
                selectedTextRange = nil
                if words.count == 1 {
                    onToggleWord?(first)
                } else {
                    for word in words { onPaintWord?(word) }
                    onPaintEnded?()
                }
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if touches.count == 1, let touch = touches.first, selectedRange.length == 0,
               event?.buttonMask.contains(.secondary) != true,
               event?.modifierFlags.contains(.control) != true {
                let location = touch.location(in: self)
                touchStart = location
                touchTimestamp = touch.timestamp
                // A desktop drag selects text. Holding Option activates the
                // same word painting gesture used by direct touch on iOS.
                #if targetEnvironment(macCatalyst)
                let canPaint = event?.modifierFlags.contains(.alternate) == true
                #else
                let canPaint = touch.type == .direct
                #endif
                startWord = canPaint ? wordIndex(at: location) : nil
            }
            super.touchesBegan(touches, with: event)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            if let start = touchStart, let startWord, let touch = touches.first, selectedRange.length == 0 {
                let location = touch.location(in: self)
                if !inDragSession, touch.timestamp - touchTimestamp < tapDuration,
                   distanceSquared(start, location) >= moveThresholdSquared {
                    inDragSession = true
                    paintWordDuringDrag(startWord)
                }
                if inDragSession, let word = wordIndex(at: location) {
                    paintWordDuringDrag(word)
                }
            }
            super.touchesMoved(touches, with: event)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            let tap = if let start = touchStart, let touch = touches.first {
                !inDragSession && selectedRange.length == 0 && touch.tapCount == 1
                    && touch.timestamp - touchTimestamp < tapDuration
                    && distanceSquared(start, touch.location(in: self)) < moveThresholdSquared
            } else {
                false
            }
            super.touchesEnded(touches, with: event)
            finishTouch()
            if tap { onToggleChrome?() }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            finishTouch()
        }

        private func finishTouch() {
            let didPaint = !visited.isEmpty
            touchStart = nil
            startWord = nil
            visited.removeAll()
            inDragSession = false
            if didPaint { onPaintEnded?() }
        }

        private func distanceSquared(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = a.x - b.x, dy = a.y - b.y
            return dx * dx + dy * dy
        }

        private func paintWordDuringDrag(_ index: Int) {
            guard visited.insert(index).inserted else { return }
            onPaintWord?(index)
            // Retain the immediate preview until the annotation revision
            // redraws the page after the gesture has finished.
            previewPaint(at: index)
        }

        private func previewPaint(at index: Int) {
            guard let range = wordRanges.first(where: { $0.localIndex == index })?.range,
                  range != activeWord else { return }
            storage.addAttribute(.backgroundColor, value: paintPreviewColor, range: range)
        }

        private func wordIndex(at point: CGPoint) -> Int? {
            guard let position = closestPosition(to: point) else { return nil }
            let offset = self.offset(from: beginningOfDocument, to: position)
            if let word = wordRanges.first(where: { NSLocationInRange(offset, $0.range) }) {
                return word.localIndex
            }
            return wordRanges.min {
                abs($0.range.location + $0.range.length / 2 - offset)
                    < abs($1.range.location + $1.range.length / 2 - offset)
            }?.localIndex
        }
    }
}

/// Draws a 2-point underline through the whitespace between descenders.
/// TextKit supplies the line geometry and the same positioned glyphs and
/// fallback fonts it used to paint the text.
private final class SentenceLayoutManager: NSLayoutManager {
    private let thickness: CGFloat = 2
    private var sentence: NSRange?
    private var color: UIColor = .clear
    private var capturedInk: [CGRect]?

    func setSentence(_ range: NSRange?, color: UIColor) {
        guard sentence != range || self.color != color else { return }
        let previous = sentence
        sentence = range
        self.color = color
        let full = NSRange(location: 0, length: textStorage?.length ?? 0)
        if let previous, previous != range {
            invalidateDisplay(forCharacterRange: NSIntersectionRange(previous, full))
        }
        if let range { invalidateDisplay(forCharacterRange: NSIntersectionRange(range, full)) }
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard let sentence else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        let range = NSIntersectionRange(glyphRange(forCharacterRange: sentence, actualCharacterRange: nil), glyphsToShow)
        guard range.length > 0, let context = UIGraphicsGetCurrentContext() else {
            super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
            return
        }
        var strokes: [CGRect] = []
        enumerateLineFragments(forGlyphRange: range) { line, used, container, lineRange, _ in
            // An offset drop cap shares a line with body text. Place the
            // stroke relative to a glyph on the line's ordinary baseline.
            let baselineGlyph = (lineRange.location..<NSMaxRange(lineRange)).first { glyph in
                let character = self.characterIndexForGlyph(at: glyph)
                return self.textStorage?.attribute(.baselineOffset, at: character, effectiveRange: nil) == nil
            } ?? lineRange.location
            let baseline = line.minY + self.location(forGlyphAt: baselineGlyph).y
            let y = min(baseline + 4, used.maxY - self.thickness)
            let linePart = NSIntersectionRange(lineRange, range)
            self.enumerateEnclosingRects(
                forGlyphRange: linePart, withinSelectedGlyphRange: linePart, in: container
            ) { rect, _ in
                let start = max(rect.minX, used.minX)
                let end = min(rect.maxX, used.maxX)
                if start < end {
                    strokes.append(CGRect(
                        x: origin.x + start, y: origin.y + y, width: end - start, height: self.thickness
                    ))
                }
            }
        }
        capturedInk = []
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        let ink = (capturedInk ?? []).sorted { $0.minX < $1.minX }
        capturedInk = nil

        context.saveGState()
        context.setFillColor(color.cgColor)
        for stroke in strokes {
            var start = stroke.minX
            for glyph in ink where glyph.maxY > stroke.minY && glyph.minY < stroke.maxY {
                let gapStart = glyph.minX - 1
                let gapEnd = glyph.maxX + 1
                if gapEnd <= start || gapStart >= stroke.maxX { continue }
                if gapStart > start {
                    context.fill(CGRect(x: start, y: stroke.minY, width: gapStart - start, height: thickness))
                }
                start = gapEnd
            }
            if start < stroke.maxX {
                context.fill(CGRect(x: start, y: stroke.minY, width: stroke.maxX - start, height: thickness))
            }
        }
        context.restoreGState()
    }

    override func showCGGlyphs(
        _ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count: Int,
        font: UIFont, textMatrix: CGAffineTransform, attributes: [NSAttributedString.Key: Any], in context: CGContext
    ) {
        if capturedInk != nil, count > 0 {
            var boxes = [CGRect](repeating: .zero, count: count)
            let ctFont = font as CTFont
            CTFontGetBoundingRectsForGlyphs(ctFont, .default, glyphs, &boxes, count)
            var glyphTransform = textMatrix
            glyphTransform.tx = 0
            glyphTransform.ty = 0
            for (index, box) in boxes.enumerated() where !box.isEmpty {
                let point = positions[index]
                capturedInk?.append(box.applying(glyphTransform).offsetBy(dx: point.x, dy: point.y))
            }
        }
        super.showCGGlyphs(
            glyphs, positions: positions, count: count, font: font, textMatrix: textMatrix,
            attributes: attributes, in: context
        )
    }
}
#endif
