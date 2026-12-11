#if os(iOS)
import CoreText
import SwiftUI
import UIKit

/// Selectable TextKit 1 view that uses the same container geometry as the paginator.
struct HighlightableTextView: UIViewRepresentable {
    let attributedString: NSAttributedString
    let dropCap: ReaderDropCap?
    let wordRanges: [(localIndex: Int, range: NSRange)]
    let wordBackgrounds: [(range: NSRange, color: UIColor)]
    let highlightedWords: Set<Int>
    let activeWord: NSRange?
    let sentence: NSRange?
    let palette: ReaderPalette
    let paragraphMenu: () -> UIMenu
    let paragraphActions: () -> [UIAccessibilityCustomAction]
    let onToggleWord: (Int) -> Void
    let onPaintWord: (Int) -> Void
    let onPaintEnded: () -> Void
    let onToggleChrome: () -> Void
    let onOpenParagraphMenu: (UIAction?) -> Void
    /// Set while an overlaid player covers the lower part of this row.
    var accessibleHeight: CGFloat?
    /// The page's turn, for a page scroll that starts on this paragraph.
    var pageScroll: ReaderPageScroll?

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
        view.installChromeTap(delegate: context.coordinator)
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
        view.setDropCap(dropCap, color: UIColor(palette.accent))
        view.wordRanges = wordRanges
        view.highlightedWords = highlightedWords
        view.onToggleWord = onToggleWord
        view.onPaintWord = onPaintWord
        view.onPaintEnded = onPaintEnded
        view.onToggleChrome = onToggleChrome
        #if targetEnvironment(macCatalyst)
        view.onOpenParagraphMenu = onOpenParagraphMenu
        #endif
        view.paragraphMenu = paragraphMenu
        view.paragraphActions = paragraphActions
        view.accessibleHeight = accessibleHeight
        view.pageScroll = pageScroll
        view.traitOverrides.userInterfaceStyle = palette.interfaceStyle
        view.tintColor = UIColor(palette.accent)
        view.apply(
            attributedString, backgrounds: wordBackgrounds, activeWord: activeWord,
            wordTint: palette.wordTint, wordInk: palette.wordInk,
            sentence: sentence, sentenceColor: palette.sentenceUnderline
        )
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // A tap that clears an existing selection belongs to UITextView.
            (gestureRecognizer.view as? InnerTextView)?.selectedRange.length == 0
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
            !event.modifierFlags.contains(.control)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            guard let view = gestureRecognizer.view, let otherView = other.view else { return false }
            return otherView.isDescendant(of: view)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            (textView as? InnerTextView)?.refreshAccessibilityActions()
        }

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

    /// The lines above an overlaid player. A scroll from it goes to its
    /// text view, which turns the page.
    final class VisibleLinesElement: UIAccessibilityElement {
        override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
            (accessibilityContainer as? UIView)?.accessibilityScroll(direction) ?? false
        }
    }

    final class InnerTextView: UITextView {
        /// Height of the text still visible above an overlaid player. While it
        /// is set the text view stops being a text element, whose line rotor
        /// and Read All would walk its whole text: VoiceOver gets one plain
        /// element with the lines that end above the player instead.
        var accessibleHeight: CGFloat? {
            didSet { if accessibleHeight != oldValue { UIAccessibility.post(notification: .layoutChanged, argument: nil) } }
        }
        private lazy var visibleElement = VisibleLinesElement(accessibilityContainer: self)
        /// The page's turn: a paragraph never scrolls, so VoiceOver's
        /// three-finger swipe from it turns the page instead.
        var pageScroll: ReaderPageScroll?

        override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
            pageScroll?.scroll(direction) ?? super.accessibilityScroll(direction)
        }

        /// The lines that end above `accessibleHeight`, nil when it is unset.
        var visibleAccessibleText: String? {
            guard let accessibleHeight, let text else { return nil }
            var visibleGlyphs = 0
            let all = layoutManager.glyphRange(for: textContainer)
            layoutManager.enumerateLineFragments(forGlyphRange: all) { rect, _, _, glyphs, stop in
                if rect.maxY <= accessibleHeight + 1 {
                    visibleGlyphs = NSMaxRange(glyphs)
                } else {
                    stop.pointee = true
                }
            }
            let characters = layoutManager.characterRange(
                forGlyphRange: NSRange(location: 0, length: visibleGlyphs), actualGlyphRange: nil
            )
            return (text as NSString).substring(with: characters)
        }

        override var isAccessibilityElement: Bool {
            get { accessibleHeight == nil && super.isAccessibilityElement }
            set { super.isAccessibilityElement = newValue }
        }

        override var accessibilityElements: [Any]? {
            get {
                guard let visible = visibleAccessibleText, let accessibleHeight else { return super.accessibilityElements }
                guard !visible.isEmpty else { return [] }
                visibleElement.accessibilityLabel = visible
                visibleElement.accessibilityTraits = .staticText
                visibleElement.accessibilityFrameInContainerSpace = CGRect(
                    x: 0, y: 0, width: bounds.width, height: min(bounds.height, max(0, accessibleHeight))
                )
                visibleElement.accessibilityCustomActions = accessibilityCustomActions
                return [visibleElement]
            }
            set { super.accessibilityElements = newValue }
        }

        private let capLabel = UILabel()
        private var dropCap: ReaderDropCap?
        var wordRanges: [(localIndex: Int, range: NSRange)] = []
        var highlightedWords: Set<Int> = []
        var paragraphMenu: (() -> UIMenu)?
        var paragraphActions: (() -> [UIAccessibilityCustomAction])? {
            didSet { refreshAccessibilityActions() }
        }
        var onToggleWord: ((Int) -> Void)?
        var onPaintWord: ((Int) -> Void)?
        var onPaintEnded: (() -> Void)?
        var onToggleChrome: (() -> Void)?
        #if targetEnvironment(macCatalyst)
        var onOpenParagraphMenu: ((UIAction?) -> Void)?

        override var keyCommands: [UIKeyCommand]? {
            let contextMenu = UIKeyCommand(
                title: "Paragraph Actions", action: #selector(openParagraphMenu),
                input: "\r", modifierFlags: .control
            )
            contextMenu.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [contextMenu]
        }

        @objc private func openParagraphMenu() {
            onOpenParagraphMenu?(selectionHighlightAction(for: selectedRange))
        }
        #endif

        private let storage: NSTextStorage
        private var baseText: NSAttributedString?
        private var wordBackgrounds: [(range: NSRange, color: UIColor)] = []
        private var activeWord: NSRange?
        private var wordTint: UIColor?
        private var wordInk: UIColor?

        init() {
            let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            let layoutManager = SentenceLayoutManager()
            layoutManager.addTextContainer(container)
            storage = NSTextStorage()
            storage.addLayoutManager(layoutManager)
            super.init(frame: .zero, textContainer: container)
            capLabel.isUserInteractionEnabled = false
            capLabel.isAccessibilityElement = false
            capLabel.isHidden = true
            addSubview(capLabel)
            container.widthTracksTextView = false
            container.heightTracksTextView = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func installChromeTap(delegate: UIGestureRecognizerDelegate) {
            let doubleTap = UITapGestureRecognizer()
            doubleTap.numberOfTapsRequired = 2
            let singleTap = UITapGestureRecognizer(target: self, action: #selector(toggleChrome))
            // Use the system double-tap interval before acting on a single
            // tap, while UIKit continues to handle the text selection itself.
            singleTap.require(toFail: doubleTap)
            for tap in [singleTap, doubleTap] {
                tap.cancelsTouchesInView = false
                tap.delaysTouchesBegan = false
                tap.delaysTouchesEnded = false
                tap.delegate = delegate
                addGestureRecognizer(tap)
            }
        }

        @objc private func toggleChrome() {
            if selectedRange.length == 0 { onToggleChrome?() }
        }

        override func layoutSubviews() {
            if bounds.width > 0 { setContainerWidth(bounds.width) }
            super.layoutSubviews()
            if let dropCap { capLabel.frame = dropCap.labelFrame }
        }

        func setDropCap(_ cap: ReaderDropCap?, color: UIColor) {
            capLabel.textColor = color
            guard dropCap != cap else { return }
            dropCap = cap
            capLabel.text = cap?.initial
            capLabel.font = cap?.font
            capLabel.isHidden = cap == nil
            ReaderDropCap.apply(cap, to: textContainer)
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }

        func measureHeight(width: CGFloat) -> CGFloat {
            setContainerWidth(width)
            layoutManager.ensureLayout(for: textContainer)
            return ceil(max(layoutManager.usedRect(for: textContainer).height, dropCap?.height ?? 0))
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
            guard let action = selectionHighlight(for: range) else { return nil }
            return UIAction(title: action.name) { _ in _ = action.perform() }
        }

        func refreshAccessibilityActions() {
            var actions = paragraphActions?() ?? []
            if let action = selectionHighlight(for: selectedRange) {
                actions.insert(UIAccessibilityCustomAction(name: action.name) { _ in action.perform() }, at: 0)
            }
            accessibilityCustomActions = actions
        }

        private func selectionHighlight(for range: NSRange) -> (name: String, perform: () -> Bool)? {
            guard range.length > 0, range.location != NSNotFound else { return nil }
            let words = wordRanges.filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.localIndex)
            guard let first = words.first else { return nil }
            let remove = words.count == 1 && highlightedWords.contains(first)
            let name = remove ? "Remove Word Highlight" : "Highlight Selection"
            return (name, { [weak self] in
                guard let self else { return false }
                selectedTextRange = nil
                if words.count == 1 {
                    onToggleWord?(first)
                } else {
                    for word in words { onPaintWord?(word) }
                    onPaintEnded?()
                }
                return true
            })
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
