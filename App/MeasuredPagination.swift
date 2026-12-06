import SwiftUI
import UIKit
import CoreText
import InkAndEchoCore

/// The renderer and paginator apply the same attributes to the same text.
/// Keep paragraph indents inside TextKit so continuation lines retain the
/// full column width and split fragments never acquire a false indent.
struct ReaderBodyStyle {
    let choice: ReaderFont
    let size: CGFloat
    let lineSpacing: CGFloat
    let justify: Bool
    let indent: Bool
    let dropCap: Bool
    var language: String?
    var role: Role = .body
    var presentation: ReaderParagraphPresentation?

    enum Role {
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
        if role == .body, dropCap, startsParagraph, isChapterFirst,
           let first = text.string.first, first.isLetter {
            let initial = choice.uiFont(size: size * 2.5)
            text.addAttributes([.font: initial, .baselineOffset: -size * 0.45],
                               range: NSRange(location: 0, length: String(first).utf16.count))
        }
    }

    func measuredHeight(_ text: String, width: CGFloat, startsParagraph: Bool, isChapterFirst: Bool) -> CGFloat {
        let layout = layout(for: text, width: width, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        return ceil(layout.manager.usedRect(for: layout.container).height)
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
        let words = tokenizeWords(text)
        guard words.indices.contains(word) else { return 0 }
        var position = text.startIndex
        for (index, token) in words.prefix(word + 1).enumerated() {
            guard let range = text.range(of: token, range: position..<text.endIndex) else { return 0 }
            position = range.upperBound
            if index == word {
                let layout = layout(for: text, width: width, startsParagraph: true, isChapterFirst: isChapterFirst)
                let character = NSRange(range, in: text).location
                let glyph = layout.manager.glyphIndexForCharacter(at: character)
                return layout.manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
            }
        }
        return 0
    }

    private func layout(
        for text: String, width: CGFloat, startsParagraph: Bool, isChapterFirst: Bool
    ) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer) {
        let storage = NSTextStorage(string: text)
        apply(to: storage, startsParagraph: startsParagraph, isChapterFirst: isChapterFirst)
        let container = NSTextContainer(size: CGSize(width: max(1, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let manager = NSLayoutManager()
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        return (storage, manager, container)
    }
}

@MainActor
final class PaginationCache {
    private var store: [String: [PageContent]] = [:]

    func pages(forKey key: String, compute: () -> [PageContent]) -> [PageContent] {
        if let cached = store[key] { return cached }
        let pages = compute()
        store[key] = pages
        return pages
    }

    func invalidateAll() { store.removeAll() }
}

struct PageAreaSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct ReaderScrollRowsKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}
