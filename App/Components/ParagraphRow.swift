import SwiftUI
import InkAndEchoCore
#if os(iOS)
import UIKit
#endif

/// Active-word highlighting mode for `ParagraphRow`. `.word` tints the word
/// currently being narrated, at any playback rate; `.sentence` underlines
/// the sentence containing it (calmer, and the honest fallback for rough
/// chapters, whose word times are mostly interpolation); `.none` disables
/// read-along highlighting (and skips the tracker read entirely, so rows
/// don't invalidate on word changes).
enum HighlightMode {
    case word
    case sentence
    case none
}

/// One selectable paragraph. Annotations and pointer controls use the page
/// margins, so the text always wraps at the width used for pagination.
struct ParagraphRow: View {
    @Environment(\.readerAccessibleHeight) private var accessibleHeight
    @Environment(\.readerPageScroll) private var pageScroll
    @Environment(\.readerRowSpacing) private var rowSpacing
    let text: String
    let paragraphIndex: Int
    let wordOffset: Int
    /// A displayed chunk can start partway through its original paragraph.
    /// Annotation locators remain relative to that original paragraph.
    let chunkWordOffset: Int
    let hasAudio: Bool
    let seekEnabled: Bool
    let segmentID: String
    let activeWordTracker: ActiveWordTracker
    let highlightMode: HighlightMode
    let annotations: [Annotation]
    let palette: ReaderPalette
    let typography: ReaderBodyStyle
    let menuWidth: CGFloat
    let startsParagraph: Bool
    let isChapterFirst: Bool
    let onToggleChrome: () -> Void
    let onPlayFromWord: (Int) -> Void
    let onHighlight: (AnnotationColor) -> Void
    let onBookmark: () -> Void
    let onAddNote: () -> Void
    let onTapNote: (Annotation) -> Void
    let onDelete: (Annotation) -> Void
    let onToggleWord: (Int) -> Void
    let onPaintWord: (Int) -> Void
    let onPaintEnded: () -> Void

    #if targetEnvironment(macCatalyst)
    @State private var hoveringText = false
    @State private var hoveringMenu = false
    @State private var paragraphMenuAnchor = ParagraphMenuButton.Anchor()
    #endif

    private var highlight: Annotation? {
        annotations.first(where: { $0.kind == .highlight && $0.wordLocation == nil })
    }

    private var bookmark: Annotation? { annotations.first(where: { $0.kind == .bookmark }) }
    private var notes: [Annotation] { annotations.filter { $0.kind == .note } }

    var body: some View {
        let words = wordRanges
        let wordHighlights = wordHighlights
        let wordBackgrounds = words.compactMap { index, range in
            wordHighlights[index].map { (range, annotationTint($0)) }
        }
        // Read the tracker inside the row so word changes invalidate visible
        // rows directly, without rebuilding the reader or page controller.
        let activeWord = highlightMode == .none ? nil : activeWordIndex
        let activeWordRange = activeWord.flatMap { words.indices.contains($0) ? words[$0].1 : nil }
        HighlightableTextView(
            attributedString: attributedText,
            dropCap: typography.initialCap(in: text, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst),
            wordRanges: words,
            wordBackgrounds: wordBackgrounds,
            highlightedWords: Set(wordHighlights.keys),
            activeWord: highlightMode == .word ? activeWordRange : nil,
            sentence: highlightMode == .sentence ? sentenceRange(activeWord, words: words) : nil,
            palette: palette,
            paragraphMenu: paragraphMenu,
            paragraphActions: accessibilityActions,
            onToggleWord: onToggleWord,
            onPaintWord: onPaintWord,
            onPaintEnded: onPaintEnded,
            onToggleChrome: onToggleChrome,
            onOpenParagraphMenu: openParagraphMenu,
            accessibleHeight: accessibleHeight,
            pageScroll: pageScroll
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if let highlight {
                RoundedRectangle(cornerRadius: 4)
                    .fill(highlight.color.swatch.opacity(0.22))
                    .padding(.horizontal, -3)
                    // Where rows touch (indented text on the Duo spread), two
                    // highlighted paragraphs keep a hairline apart.
                    .padding(.top, rowSpacing.above == 0 ? 1 : 0)
                    .padding(.bottom, rowSpacing.below == 0 ? 1 : 0)
            }
        }
        .overlay(alignment: .topLeading) {
            marginAnnotations
                .padding(.top, 2)
                .alignmentGuide(.leading) { $0[.trailing] + 2 }
        }
        #if targetEnvironment(macCatalyst)
        .onHover { hoveringText = $0 }
        .overlay(alignment: .topTrailing) {
            GeometryReader { geometry in
                ParagraphMenuButton(
                    makeMenu: paragraphMenu, palette: palette,
                    hovered: hoveringText || hoveringMenu, anchor: paragraphMenuAnchor
                )
                // Fit within the page margin and stop at the next row.
                .frame(width: menuWidth, height: min(44, geometry.size.height))
                .onHover { hoveringMenu = $0 }
            }
            .frame(width: menuWidth)
            .alignmentGuide(.trailing) { $0[.leading] }
        }
        #endif
    }

    @ViewBuilder
    private var marginAnnotations: some View {
        HStack(spacing: 2) {
            if bookmark != nil {
                ReaderBookmarkRibbon(style: palette.bookmark)
                    .frame(width: 8, height: 13)
                    .accessibilityRepresentation {
                        Image(systemName: "bookmark.fill").accessibilityLabel("Bookmarked")
                    }
                    .allowsHitTesting(false)
            }
            if let note = notes.first {
                Button {
                    onTapNote(note)
                } label: {
                    Image(systemName: "text.bubble.fill")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(notePreview(note))
            }
        }
        .font(.system(size: 9))
        .foregroundStyle(palette.accent)
    }

    private var activeWordIndex: Int? {
        guard let word = activeWordTracker.current, word.segmentId == segmentID else { return nil }
        return word.wordIndex - wordOffset
    }

    private var attributedText: NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.foregroundColor: UIColor(palette.ink)])
        typography.apply(to: result, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        return result
    }

    private var wordRanges: [(Int, NSRange)] {
        Array(readerWordRanges(in: text).enumerated())
    }

    private func sentenceRange(_ activeWord: Int?, words: [(Int, NSRange)]) -> NSRange? {
        guard let activeWord, words.indices.contains(activeWord),
              let sentence = ReadAlongText.sentenceWordRanges(in: text)
                .first(where: { activeWord >= $0.start && activeWord < $0.end })
        else { return nil }
        let last = min(sentence.end, words.count) - 1
        return NSUnionRange(words[sentence.start].1, words[last].1)
    }

    private var wordHighlights: [Int: AnnotationColor] {
        let shown = Annotation.wordHighlights(in: annotations, segmentID: segmentID, paragraphIndex: paragraphIndex)
        return Dictionary(uniqueKeysWithValues: shown.map { ($0.key - chunkWordOffset, $0.value.color) })
    }

    private func annotationTint(_ color: AnnotationColor) -> UIColor {
        UIColor(color.swatch).withAlphaComponent(0.30)
    }

    private var bookmarkTitle: String { bookmark == nil ? "Bookmark" : "Remove Bookmark" }

    private func openParagraphMenu(selection: UIAction?) {
        #if targetEnvironment(macCatalyst)
        paragraphMenuAnchor.open(selection: selection)
        #endif
    }

    func paragraphMenu() -> UIMenu {
        var items: [UIMenuElement] = []
        if hasAudio {
            items.append(UIAction(
                title: seekEnabled ? "Play from Here" : "Play from Here (Align Audio First)",
                image: UIImage(systemName: "play.fill"),
                attributes: seekEnabled ? [] : .disabled
            ) { _ in onPlayFromWord(0) })
        }
        var swatches = AnnotationColor.allCases.map { color in
            let image = UIImage(systemName: "circle.fill")?.withTintColor(
                UIColor(color.swatch), renderingMode: .alwaysOriginal
            )
            return UIAction(title: color.rawValue.capitalized, image: image) { _ in
                onHighlight(color)
            }
        }
        if let highlight {
            swatches.append(UIAction(title: "Remove Highlight", image: UIImage(systemName: "eraser")) { _ in
                onDelete(highlight)
            })
        }
        items.append(UIMenu(title: "Highlight", image: UIImage(systemName: "highlighter"), children: swatches))
        items.append(UIAction(title: "Add Note…", image: UIImage(systemName: "text.bubble")) { _ in
            onAddNote()
        })
        items.append(UIAction(title: bookmarkTitle, image: UIImage(systemName: "bookmark")) { _ in
            onBookmark()
        })
        items.append(contentsOf: notes.map { note in
            UIMenu(title: notePreview(note), children: [
                UIAction(title: "View") { _ in onTapNote(note) },
                UIAction(title: "Delete", attributes: .destructive) { _ in onDelete(note) },
            ])
        })
        items.append(UIAction(title: "Copy Paragraph", image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.string = text
        })
        return UIMenu(children: items)
    }

    /// The paragraph menu's items in its order, then the reader-level
    /// toggle, which is not a menu item.
    func accessibilityActions() -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        if hasAudio && seekEnabled {
            actions.append(UIAccessibilityCustomAction(name: "Play from Here") { _ in
                onPlayFromWord(0)
                return true
            })
        }
        if let highlight {
            // Custom actions are flat. Keep the colors and removal together
            // in the same position as the Highlight submenu.
            actions.append(contentsOf: AnnotationColor.allCases.filter { $0 != highlight.color }.map { color in
                UIAccessibilityCustomAction(name: "Highlight \(color.rawValue.capitalized)") { _ in
                    onHighlight(color)
                    return true
                }
            })
            actions.append(UIAccessibilityCustomAction(name: "Remove Highlight") { _ in
                onDelete(highlight)
                return true
            })
        } else {
            actions.append(UIAccessibilityCustomAction(name: "Highlight") { _ in
                onHighlight(AppSettings.defaultHighlightColor())
                return true
            })
        }
        actions.append(UIAccessibilityCustomAction(name: "Add Note…") { _ in
            onAddNote()
            return true
        })
        actions.append(UIAccessibilityCustomAction(name: bookmarkTitle) { _ in
            onBookmark()
            return true
        })
        for note in notes {
            actions.append(UIAccessibilityCustomAction(name: "View \(notePreview(note))") { _ in
                onTapNote(note)
                return true
            })
            actions.append(UIAccessibilityCustomAction(name: "Delete \(notePreview(note))") { _ in
                onDelete(note)
                return true
            })
        }
        actions.append(UIAccessibilityCustomAction(name: "Copy Paragraph") { _ in
            UIPasteboard.general.string = text
            return true
        })
        actions.append(UIAccessibilityCustomAction(name: "Show or Hide Reader Controls") { _ in
            onToggleChrome()
            return true
        })
        return actions
    }

    private func notePreview(_ note: Annotation) -> String {
        let snippet = note.note.prefix(40)
        return "Note: \(snippet)\(note.note.count > 40 ? "…" : "")"
    }
}

#if targetEnvironment(macCatalyst)
private struct ParagraphMenuButton: UIViewRepresentable {
    let makeMenu: () -> UIMenu
    let palette: ReaderPalette
    let hovered: Bool
    let anchor: Anchor

    func makeUIView(context: Context) -> Button {
        let button = Button(type: .system)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = "Paragraph Actions"
        button.isAccessibilityElement = true
        button.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak button] completion in
                guard let button else {
                    completion([])
                    return
                }
                let items = button.makeParagraphMenu?().children ?? []
                completion(items + (button.keyboardSelectionAction.map { [$0] } ?? []))
            },
        ])
        return button
    }

    func updateUIView(_ button: Button, context: Context) {
        anchor.button = button
        button.traitOverrides.userInterfaceStyle = palette.interfaceStyle
        button.tintColor = UIColor(palette.accent)
        button.makeParagraphMenu = makeMenu
        button.showsActionsIcon = hovered
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Button, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Anchor {
        weak var button: Button?

        func open(selection: UIAction?) { button?.openFromKeyboard(selection: selection) }
    }

    final class Button: UIButton {
        var makeParagraphMenu: (() -> UIMenu)?
        var keyboardSelectionAction: UIAction?
        var showsActionsIcon = false {
            didSet {
                if showsActionsIcon != oldValue { updateIcon() }
            }
        }

        override var canBecomeFocused: Bool { isEnabled && !isHidden }

        func openFromKeyboard(selection: UIAction?) {
            keyboardSelectionAction = selection
            if #available(macCatalyst 17.4, *) {
                performPrimaryAction()
            } else if !accessibilityActivate() {
                keyboardSelectionAction = nil
            }
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
            keyboardSelectionAction = nil
        }

        override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
            (showsActionsIcon || isFocused) && super.point(inside: point, with: event)
        }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            updateIcon()
        }

        private func updateIcon() {
            let symbol = UIImage(systemName: "ellipsis.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16))
            setImage(showsActionsIcon || isFocused ? symbol : nil, for: .normal)
        }
    }
}
#endif
