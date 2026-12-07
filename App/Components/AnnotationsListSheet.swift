import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import InkAndEchoCore

/// Reading-order sort shared by the sheet and the exporter — chapter order
/// first (unresolvable locators last), paragraph order within.
func annotationsInReadingOrder(_ annotations: [Annotation], segments: [TextSegment]) -> [Annotation] {
    let segmentOrder = Dictionary(
        segments.enumerated().map { ($0.element.id, $0.offset) },
        uniquingKeysWith: { first, _ in first }
    )
    return annotations.sorted { a, b in
        let aLoc = a.paragraphLocation
        let bLoc = b.paragraphLocation
        let aOrder = aLoc.flatMap { segmentOrder[$0.segmentID] } ?? Int.max
        let bOrder = bLoc.flatMap { segmentOrder[$0.segmentID] } ?? Int.max
        if aOrder != bOrder { return aOrder < bOrder }
        return (aLoc?.paragraphIndex ?? 0) < (bLoc?.paragraphIndex ?? 0)
    }
}

/// Modal sheet listing every annotation (highlight / bookmark / note) on
/// the current book, sorted in reading order. Tapping a row jumps the
/// reader to that paragraph via the `onJump` callback.
struct AnnotationsListSheet: View {
    let book: Book
    let segments: [TextSegment]
    let palette: ReaderPalette
    let onJump: (Annotation) -> Void
    let onImported: () -> Void
    let onDismiss: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var showImporter = false
    @State private var importResult: String?
    @State private var importing = false
    @State private var exports = AnnotationExportFiles()
    @State private var exportRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Text("Annotations")
                    .font(.system(.title2, design: .serif))
                    .foregroundStyle(palette.ink)
                Spacer()
                HStack(spacing: 4) {
                    if !book.annotations.isEmpty {
                        exportMenu
                    }
                    importButton
                }
                Button("Done") {
                    onDismiss()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(20)

            if let importResult {
                Text(importResult)
                    .font(.callout)
                    .foregroundStyle(palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                    .accessibilityIdentifier("annotations.importResult")
            }

            Divider().background(palette.line)

            if book.annotations.isEmpty {
                emptyAnnotationsState
            } else {
                List {
                    ForEach(sortedAnnotations) { annotation in
                        AnnotationRow(annotation: annotation, segments: segments, palette: palette)
                            .listRowBackground(palette.paper)
                            .listRowSeparatorTint(palette.line)
                            .onTapGesture {
                                onJump(annotation)
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(idealWidth: 420, minHeight: 360)
        .background(palette.paper)
        .presentationBackground(palette.paper)
        .readerAppearance(palette)
        .task(id: exportRevision) { await prepareExports() }
        #if targetEnvironment(macCatalyst)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { @Sendable result in
            Task { @MainActor in importPicked(result) }
        }
        #else
        .background {
            ReaderFileImporter(isPresented: $showImporter, contentTypes: [.json], palette: palette) { urls in
                if let url = urls.first { importPicked(.success(url)) }
            }
        }
        #endif
    }

    /// Empty-state body matching `Screens.html`: a small triplet of glyphs
    /// (bookmark / note bubble / highlight pill), serif headline, supporting
    /// prose. Centered in the sheet.
    private var emptyAnnotationsState: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(spacing: 16) {
                Image(systemName: "bookmark")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.muted)
                Image(systemName: "text.bubble")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.muted)
                RoundedRectangle(cornerRadius: 2)
                    .fill(palette.accent.opacity(0.35))
                    .frame(width: 22, height: 12)
            }
            .padding(.bottom, 22)
            Text("Nothing marked yet.")
                .font(.system(.title3, design: .serif))
                .fontWeight(.semibold)
                .foregroundStyle(palette.ink)
            Text("Tap the ⋯ beside a paragraph to bookmark it, write a note, or highlight a passage. Everything you mark shows up here.")
                .font(.system(.callout, design: .serif))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(.top, 8)
                .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 32)
    }

    private var exportMenu: some View {
        Menu {
            if let markdownURL = exports.markdown {
                ShareLink(item: markdownURL) {
                    Label("Export Markdown", systemImage: "doc.text")
                }
            }
            if let jsonURL = exports.json {
                ShareLink(item: jsonURL) {
                    Label("Export JSON", systemImage: "curlybraces")
                }
            }
        } label: {
            headerIcon("square.and.arrow.up")
        }
        .menuStyle(.borderlessButton)
        .disabled(exports.markdown == nil && exports.json == nil)
        .accessibilityLabel("Export highlights and notes")
        .accessibilityIdentifier("annotations.export")
    }

    private var importButton: some View {
        Button { showImporter = true } label: {
            headerIcon("square.and.arrow.down")
        }
        .buttonStyle(.plain)
        .disabled(importing || segments.isEmpty)
        .help("Import highlights and notes")
        .accessibilityLabel("Import highlights and notes")
        .accessibilityIdentifier("annotations.import")
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(palette.ink)
            .frame(width: 32, height: 32)
            .contentShape(Rectangle())
    }

    /// ShareLink needs concrete files, so write them before the menu opens.
    private func prepareExports() async {
        guard !book.annotations.isEmpty else { return }
        let exporter = AnnotationExporter(book: book, segments: segments)
        await exports.prepare(
            markdown: { try? exporter.markdownFileURL() },
            json: { try? await exporter.jsonFileURL() }
        )
    }

    private func importPicked(_ result: Result<URL, Error>) {
        importing = true
        importResult = nil
        Task { @MainActor in
            defer { importing = false }
            do {
                let service = AnnotationTransferService(modelContext: modelContext)
                let summary = try await service.importFile(from: result.get(), for: book, segments: segments)
                importResult = summary.message
                exports.invalidate()
                onImported()
                exportRevision &+= 1
            } catch {
                importResult = error.localizedDescription
            }
            if let importResult {
                AccessibilityNotification.Announcement(importResult).post()
            }
        }
    }

    private var sortedAnnotations: [Annotation] {
        annotationsInReadingOrder(book.annotations, segments: segments)
    }
}

/// The two files the export menu offers.
@MainActor @Observable
final class AnnotationExportFiles {
    private(set) var markdown: URL?
    private(set) var json: URL?
    private var generation = 0

    /// The list changed, so what was written no longer matches it.
    func invalidate() {
        generation += 1
        markdown = nil
        json = nil
    }

    /// Offers nothing until both files are written, and drops a run that a
    /// newer one has replaced.
    func prepare(markdown: () -> URL?, json: () async -> URL?) async {
        invalidate()
        let current = generation
        let files = (markdown: markdown(), json: await json())
        guard current == generation else { return }
        self.markdown = files.markdown
        self.json = files.json
    }
}

/// Serializes a book's annotations for export — the user's escape hatch, so
/// a store reset or lost device never takes their notes with it. Markdown
/// for reading, JSON in the shared format that imports on either platform.
@MainActor
struct AnnotationExporter {
    let book: Book
    let segments: [TextSegment]

    /// Markdown export written to tmp, for ShareLink.
    func markdownFileURL() throws -> URL {
        let safeTitle = book.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return try write(Data(markdown().utf8), name: "\(safeTitle) annotations.md")
    }

    /// JSON export written to tmp, for ShareLink.
    func jsonFileURL() async throws -> URL {
        try write(await jsonData(), name: AnnotationFile.fileName(for: book.title))
    }

    // MARK: - Markdown

    func markdown() -> String {
        var out = "# \(book.title)\n\nby \(book.author)\n"
        var currentChapter: String?
        for annotation in annotationsInReadingOrder(book.annotations, segments: segments) {
            let chapter = chapterLabel(annotation)
            if chapter != currentChapter {
                out += "\n## \(chapter)\n\n"
                currentChapter = chapter
            }
            let kind = annotation.kind.rawValue.capitalized
            let place = annotation.paragraphLocation.map { "¶\($0.paragraphIndex + 1)" } ?? "?"
            switch annotation.kind {
            case .note:
                out += "- **\(kind)** (\(place)): \(annotation.note)\n"
                if let snippet = paragraphText(annotation) {
                    out += "  > \(snippet)\n"
                }
            case .highlight, .bookmark:
                out += "- **\(kind)** (\(place)): \(paragraphText(annotation) ?? "—")\n"
            }
        }
        return out
    }

    // MARK: - JSON

    func jsonData() async throws -> Data {
        try await Self.encode(
            app: .current, title: book.title, author: book.author, segments: segments,
            annotations: Annotation.shared(book.annotations, segments: segments)
        )
    }

    /// Hashing a whole book's words stays off the main actor.
    nonisolated private static func encode(
        app: SyncBackup.App, title: String, author: String, segments: [TextSegment],
        annotations: [SharedAnnotation]
    ) async throws -> Data {
        try AnnotationFile(
            app: app, title: title, author: author, segments: segments, annotations: annotations
        ).encoded()
    }

    // MARK: - Resolution

    private func chapterIndex(_ annotation: Annotation) -> Int? {
        guard let loc = annotation.paragraphLocation else { return nil }
        return segments.firstIndex(where: { $0.id == loc.segmentID })
    }

    private func chapterLabel(_ annotation: Annotation) -> String {
        guard let idx = chapterIndex(annotation) else { return "Unknown chapter" }
        if let title = segments[idx].title?.trimmingCharacters(in: .whitespaces), !title.isEmpty {
            return "Chapter \(idx + 1) · \(title)"
        }
        return "Chapter \(idx + 1)"
    }

    /// Same paragraph resolution the sheet rows use (importer maps `</p>`
    /// to `\n\n`).
    private func paragraphText(_ annotation: Annotation) -> String? {
        guard let loc = annotation.paragraphLocation,
              let segment = segments.first(where: { $0.id == loc.segmentID }) else { return nil }
        let paras = segment.text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard loc.paragraphIndex < paras.count else { return nil }
        return paras[loc.paragraphIndex]
    }

    private func write(_ data: Data, name: String) throws -> URL {
        // A folder per export: a slower, older write never lands on a newer file.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }
}

/// One row in `AnnotationsListSheet` — kind icon, chapter / paragraph
/// label, and a 3-line preview of either the note text or the
/// highlighted/bookmarked paragraph.
struct AnnotationRow: View {
    let annotation: Annotation
    let segments: [TextSegment]
    let palette: ReaderPalette

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            kindIcon
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(chapterLabel)
                    .font(.system(.caption, design: .default))
                    .textCase(.uppercase)
                    .tracking(1.0)
                    .foregroundStyle(palette.muted)
                Text(snippet)
                    .font(.system(.callout, design: .serif))
                    .foregroundStyle(palette.ink)
                    .lineLimit(3)
            }
            Spacer()
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var kindIcon: some View {
        switch annotation.kind {
        case .highlight:
            Image(systemName: "highlighter")
                .foregroundStyle(palette.accent)
        case .bookmark:
            Image(systemName: "bookmark.fill")
                .foregroundStyle(palette.accent)
        case .note:
            Image(systemName: "text.bubble.fill")
                .foregroundStyle(palette.accent)
        }
    }

    private var chapterLabel: String {
        guard let loc = annotation.paragraphLocation,
              let idx = segments.firstIndex(where: { $0.id == loc.segmentID }) else {
            return "Unknown"
        }
        return "Chapter \(idx + 1) · ¶\(loc.paragraphIndex + 1)"
    }

    private var snippet: String {
        if annotation.kind == .note, !annotation.note.isEmpty {
            return annotation.note
        }
        guard let loc = annotation.paragraphLocation,
              let segment = segments.first(where: { $0.id == loc.segmentID }) else {
            return "—"
        }
        let paras = segment.text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard loc.paragraphIndex < paras.count else { return "—" }
        return paras[loc.paragraphIndex]
    }
}
