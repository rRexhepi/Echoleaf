import Foundation

public struct ReaderSectionPresentation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case cover
        case frontMatter
        case body
    }

    public let kind: Kind
    public let language: String?
    /// Keys index the paragraphs returned by `ReadAlongText.paragraphs(in:)`.
    public let paragraphs: [Int: ReaderParagraphPresentation]

    public init(kind: Kind, language: String? = nil, paragraphs: [Int: ReaderParagraphPresentation] = [:]) {
        self.kind = kind
        self.language = language
        self.paragraphs = paragraphs
    }
}

public struct ReaderParagraphPresentation: Equatable, Sendable {
    public let isHeading: Bool
    public let isItalic: Bool
    public let isCentered: Bool
    /// UTF-16 positions of spaces that the reader can draw as line breaks.
    public let lineBreakOffsets: [Int]

    public init(isHeading: Bool = false, isItalic: Bool = false, isCentered: Bool = false, lineBreakOffsets: [Int] = []) {
        self.isHeading = isHeading
        self.isItalic = isItalic
        self.isCentered = isCentered
        self.lineBreakOffsets = lineBreakOffsets
    }
}

struct ReaderLandmark {
    let href: String
    let fragment: String?
    let kind: ReaderSectionPresentation.Kind

    init(href: String, fragment: String?, kind: ReaderSectionPresentation.Kind) {
        self.href = href
        self.fragment = fragment
        self.kind = kind
    }

    init?(rawHref: String, kind: ReaderSectionPresentation.Kind?) {
        guard let kind else { return nil }
        let parts = rawHref.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard let path = parts.first, let href = localReaderHref(String(path), allowsEmpty: true) else { return nil }
        let fragment = parts.dropFirst().first.map { String($0) }
        self.init(href: href, fragment: fragment.flatMap { $0.removingPercentEncoding ?? $0 }, kind: kind)
    }
}

func readerSectionKind(types: String) -> ReaderSectionPresentation.Kind? {
    let tokens = Set(types.lowercased().split(whereSeparator: \.isWhitespace))
    if tokens.contains("cover") { return .cover }
    if !tokens.isDisjoint(with: [
        "frontmatter", "titlepage", "title-page", "halftitlepage", "copyright-page",
        "dedication", "epigraph", "foreword", "preface", "acknowledgments", "acknowledgements", "toc",
    ]) { return .frontMatter }
    if !tokens.isDisjoint(with: ["bodymatter", "backmatter", "text", "chapter", "part", "prologue", "epilogue", "appendix"]) {
        return .body
    }
    return nil
}

private let languageTagPattern = try! NSRegularExpression(
    pattern: #"\A(?:[a-z]{2,3}(?:-[a-z]{3}){0,3}|[a-z]{4,8})(?:-[a-z]{4})?(?:-[a-z]{2}|-[0-9]{3})?(?:-[a-z0-9]{5,8}|-[0-9][a-z0-9]{3})*(?:-[a-wy-z0-9](?:-[a-z0-9]{2,8})+)*(?:-x(?:-[a-z0-9]{1,8})+)?\z|\Ax(?:-[a-z0-9]{1,8})+\z"#,
    options: .caseInsensitive
)

func readerLanguageTag(_ raw: String?) -> String? {
    guard let tag = raw?.trimmingCharacters(in: .whitespacesAndNewlines), tag.utf8.count <= 255,
          languageTagPattern.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) != nil else { return nil }
    return tag
}

func readerLandmarks(in xhtml: String) -> [ReaderLandmark] {
    var result: [ReaderLandmark] = []
    var navDepth = 0
    var landmarksDepth: Int?
    scanReaderMarkup(xhtml) { tag, _ in
        guard let tag else { return }
        if tag.name == "nav" {
            if tag.isClosing {
                if landmarksDepth == navDepth { landmarksDepth = nil }
                navDepth = max(0, navDepth - 1)
            } else if !tag.isEmpty {
                navDepth += 1
                if landmarksDepth == nil, tag.types.split(whereSeparator: \.isWhitespace).contains("landmarks") {
                    landmarksDepth = navDepth
                }
            }
        } else if landmarksDepth != nil, !tag.isClosing, tag.name == "a", let href = tag.attributes["href"],
                  let landmark = ReaderLandmark(rawHref: href, kind: tag.kind) {
            result.append(landmark)
        }
    }
    return result
}

/// A best-effort pass over the original markup. Source ranges let the legacy
/// splitter retain ownership of all text, chapter boundaries and identifiers.
struct EPUBReaderDocument {
    private struct Context {
        var kind: ReaderSectionPresentation.Kind?
        var language: String?
        var isHeading = false
        var isItalic = false
        var isCentered = false
    }

    private struct Frame {
        let name: String
        let start: Int
        let context: Context
    }

    private struct TextRun {
        let range: NSRange
        let context: Context
    }

    private let xhtml: NSString
    private let defaultKind: ReaderSectionPresentation.Kind
    private var defaultLanguage: String?
    private var runs: [TextRun] = []
    private var blocks: [NSRange] = []
    private var breaks: [NSRange] = []
    private(set) var coverImage: String?

    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let blocks: Set<String> = ["p", "div", "section", "blockquote", "li", "center"]
    private static let rasterExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif"]

    init(xhtml: String, landmarks: [ReaderLandmark], language: String?) {
        self.xhtml = xhtml as NSString
        defaultLanguage = language
        let documentKind = landmarks.first(where: { $0.fragment == nil })?.kind
        defaultKind = documentKind ?? .body
        var anchorKinds: [String: ReaderSectionPresentation.Kind] = [:]
        for landmark in landmarks {
            if let fragment = landmark.fragment, anchorKinds[fragment] == nil {
                anchorKinds[fragment] = landmark.kind
            }
        }
        let base = Context(kind: documentKind, language: language)
        var stack: [Frame] = []

        scanReaderMarkup(xhtml) { tag, range in
            let context = stack.last?.context ?? base
            guard let tag else {
                if !self.xhtml.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    runs.append(TextRun(range: range, context: context))
                }
                return
            }
            if tag.isClosing {
                guard let index = stack.lastIndex(where: { $0.name == tag.name }) else { return }
                let frame = stack[index]
                if Self.headings.contains(tag.name) || Self.blocks.contains(tag.name) {
                    blocks.append(NSRange(location: frame.start, length: NSMaxRange(range) - frame.start))
                }
                stack.removeSubrange(index...)
                return
            }

            let attrs = tag.attributes
            let id = attrs["id"] ?? attrs["xml:id"] ?? attrs["name"]
            var next = context
            next.kind = tag.kind ?? id.flatMap { anchorKinds[$0] } ?? context.kind
            next.language = readerLanguageTag(attrs["xml:lang"]) ?? readerLanguageTag(attrs["lang"]) ?? context.language
            if tag.name == "html" || tag.name == "body" {
                defaultLanguage = next.language
            }
            next.isHeading = context.isHeading || Self.headings.contains(tag.name)
            next.isItalic = context.isItalic || tag.name == "em" || tag.name == "i"
            next.isCentered = context.isCentered || tag.name == "center"
            if let align = attrs["align"] { next.isCentered = align.lowercased() == "center" }
            for declaration in (attrs["style"] ?? "").lowercased().split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                guard parts.count == 2 else { continue }
                switch (parts[0], parts[1]) {
                case ("text-align", "center"): next.isCentered = true
                case ("text-align", "left"), ("text-align", "right"), ("text-align", "justify"),
                     ("text-align", "start"), ("text-align", "end"): next.isCentered = false
                case ("font-style", "italic"), ("font-style", "oblique"): next.isItalic = true
                case ("font-style", "normal"): next.isItalic = false
                default: break
                }
            }
            if tag.name == "br" { breaks.append(range) }
            if coverImage == nil, next.kind == .cover, tag.name == "img" || tag.name == "image",
               let source = attrs["src"] ?? attrs["href"] ?? attrs["xlink:href"],
               let href = localReaderHref(source),
               Self.rasterExtensions.contains((href as NSString).pathExtension.lowercased()) {
                coverImage = href
            }
            if !tag.isEmpty {
                stack.append(Frame(name: tag.name, start: range.location, context: next))
            }
        }
    }

    func presentation(for range: NSRange, text: String) -> ReaderSectionPresentation {
        let sourceRuns = textRuns(in: range)
        let first = sourceRuns.first?.context
        let kind = sourceRuns.allSatisfy { $0.context.kind == first?.kind }
            ? (first?.kind ?? defaultKind) : .body
        let language = sourceRuns.allSatisfy { $0.context.language == first?.language }
            ? (first?.language ?? defaultLanguage) : defaultLanguage
        return ReaderSectionPresentation(
            kind: kind,
            language: language,
            paragraphs: kind == .frontMatter ? paragraphPresentation(for: range, text: text) : [:]
        )
    }

    private func textRuns(in range: NSRange) -> ArraySlice<TextRun> {
        var lower = 0
        var upper = runs.count
        while lower < upper {
            let mid = (lower + upper) / 2
            if NSMaxRange(runs[mid].range) <= range.location { lower = mid + 1 }
            else { upper = mid }
        }
        return runs[lower...].prefix { $0.range.location < NSMaxRange(range) }
    }

    private func paragraphPresentation(for range: NSRange, text: String) -> [Int: ReaderParagraphPresentation] {
        let paragraphs = ReadAlongText.paragraphs(in: text)
        // Identical repeated paragraphs cannot be mapped by text alone.
        // Keep their default styling instead of applying it to the wrong row.
        let indicesByText = Dictionary(grouping: paragraphs.indices, by: { paragraphs[$0] })
        var result: [Int: ReaderParagraphPresentation] = [:]
        for block in blocks {
            let candidate = NSIntersectionRange(block, range)
            guard candidate.length > 0 else { continue }
            let sourceRuns = textRuns(in: candidate)
            guard !sourceRuns.isEmpty else { continue }
            let heading = sourceRuns.allSatisfy(\.context.isHeading)
            let italic = sourceRuns.allSatisfy(\.context.isItalic)
            let centered = sourceRuns.allSatisfy(\.context.isCentered)
            let innerBreaks = breaks.filter { NSIntersectionRange(candidate, $0).length == $0.length }
            guard heading || italic || centered || !innerBreaks.isEmpty else { continue }
            let normalized = ReadAlongText.paragraphs(in: stripHTML(xhtml.substring(with: candidate)))
            guard normalized.count == 1, let indices = indicesByText[normalized[0]], indices.count == 1 else { continue }
            let index = indices[0]
            let lineBreakOffsets = matchingBreaks(innerBreaks, in: candidate, paragraph: paragraphs[index])
            if heading || italic || centered || !lineBreakOffsets.isEmpty {
                result[index] = ReaderParagraphPresentation(
                    isHeading: heading, isItalic: italic, isCentered: centered, lineBreakOffsets: lineBreakOffsets
                )
            }
        }
        return result
    }

    private func matchingBreaks(_ breaks: [NSRange], in range: NSRange, paragraph: String) -> [Int] {
        guard !breaks.isEmpty else { return [] }
        var start = range.location
        var lines: [String] = []
        for boundary in breaks + [NSRange(location: NSMaxRange(range), length: 0)] {
            let source = xhtml.substring(with: NSRange(location: start, length: boundary.location - start))
            let parts = ReadAlongText.paragraphs(in: stripHTML(source))
            guard parts.count == 1 else { return [] }
            lines.append(parts[0])
            start = NSMaxRange(boundary)
        }
        guard lines.joined(separator: " ") == paragraph else { return [] }
        var offset = -1
        return lines.dropLast().map { line in
            offset += line.utf16.count + 1
            return offset
        }
    }
}

/// Recognize only local archive references. The reader receives a path or
/// inert presentation values and never opens a publisher document.
private func localReaderHref(_ raw: String, allowsEmpty: Bool = false) -> String? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let decoded = value.removingPercentEncoding ?? value
    guard (allowsEmpty || !decoded.isEmpty), !decoded.hasPrefix("/"),
          !decoded.contains(":"), !decoded.contains("\\"),
          !decoded.contains("?"), !decoded.contains("#") else { return nil }
    return collapsePathSegments(decoded)
}

private struct ReaderTag {
    let name: String
    let attributes: [String: String]
    let isClosing: Bool
    let isEmpty: Bool

    var types: String { attributes["epub:type"] ?? "" }
    var kind: ReaderSectionPresentation.Kind? {
        let roles = (attributes["role"] ?? "").split(whereSeparator: \.isWhitespace)
            .filter { $0.hasPrefix("doc-") }.map { $0.dropFirst(4) }.joined(separator: " ")
        return readerSectionKind(types: types) ?? readerSectionKind(types: roles)
    }
}

// Ignore non-content blocks, comments, declarations and processing instructions.
// The tag and attribute alternatives respect quoted > characters.
private let readerMarkup = try! NSRegularExpression(
    pattern: #"<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|<!(?:[^>"'\[]|"[^"]*"|'[^']*'|\[[\s\S]*?\])*+>|<(head|script|style)\b(?:[^>"']|"[^"]*"|'[^']*')*+>[\s\S]*?</\1\s*>|<(/?)([a-z][\w.-]*(?::[a-z][\w.-]*)?)\b((?:[^<>"']|"[^"]*"|'[^']*')*)>"#,
    options: .caseInsensitive
)
private let readerAttribute = try! NSRegularExpression(pattern: #"([^\s=/"'<>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
private let readerVoidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]

private func scanReaderMarkup(_ xhtml: String, visit: (ReaderTag?, NSRange) -> Void) {
    let source = xhtml as NSString
    var cursor = 0
    func visitText(upTo end: Int) {
        if cursor < end {
            visit(nil, NSRange(location: cursor, length: end - cursor))
        }
    }
    readerMarkup.enumerateMatches(in: xhtml, range: NSRange(location: 0, length: source.length)) { match, _, _ in
        guard let match else { return }
        visitText(upTo: match.range.location)
        cursor = NSMaxRange(match.range)
        guard match.range(at: 3).location != NSNotFound else { return }
        let qualifiedName = source.substring(with: match.range(at: 3)).lowercased()
        let name = String(qualifiedName.split(separator: ":").last ?? "")
        let isClosing = match.range(at: 2).length != 0
        let attributeRange = match.range(at: 4)
        var attributes: [String: String] = [:]
        if !isClosing {
            readerAttribute.enumerateMatches(in: xhtml, range: attributeRange) { match, _, _ in
                guard let match else { return }
                let key = source.substring(with: match.range(at: 1)).lowercased()
                let value = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 3)
                attributes[key] = source.substring(with: value)
            }
        }
        let isEmpty = readerVoidTags.contains(name) || source.character(at: cursor - 2) == 47
        visit(ReaderTag(name: name, attributes: attributes, isClosing: isClosing, isEmpty: isEmpty), match.range)
    }
    visitText(upTo: source.length)
}
