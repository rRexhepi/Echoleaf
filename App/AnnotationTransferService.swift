import Foundation
import SwiftData
import InkAndEchoCore

/// Adds highlights, notes and bookmarks from another device to a book.
@MainActor
struct AnnotationTransferService {
    let modelContext: ModelContext

    /// Reads a standalone annotations file or a sync backup.
    func importFile(from source: URL, for book: Book, segments: [TextSegment]) async throws -> AnnotationImportSummary {
        let (annotations, sameBook) = try await Self.read(source, segments: segments)
        return try merge(annotations, sameBook: sameBook, into: book, segments: segments)
    }

    /// Only adds. Local items are never removed or changed.
    func merge(
        _ incoming: SharedAnnotationList, sameBook: Bool, into book: Book, segments: [TextSegment]
    ) throws -> AnnotationImportSummary {
        let plan = AnnotationMerge.plan(
            incoming, existing: Annotation.shared(book.annotations, segments: segments),
            existingIDs: Set(book.annotations.map(\.exchangeID)), segments: segments, sameBook: sameBook
        )
        guard !plan.additions.isEmpty else { return plan.summary }
        let added = Annotation.imported(plan.additions, segments: segments)
        for annotation in added {
            modelContext.insert(annotation)
            // Appending too makes the open reader see the item at once.
            book.annotations.append(annotation)
        }
        do {
            try modelContext.save()
        } catch {
            for annotation in added {
                book.annotations.removeAll { $0 === annotation }
                modelContext.delete(annotation)
            }
            throw error
        }
        return plan.summary
    }

    nonisolated private static func read(
        _ source: URL, segments: [TextSegment]
    ) async throws -> (SharedAnnotationList, sameBook: Bool) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let contents = try AnnotationFile.read(Data(contentsOf: source, options: .mappedIfSafe))
        return (contents.annotations, contents.isSameBook(as: segments))
    }
}

extension SyncBackup.App {
    /// This build, as the interchange files name it.
    static var current: SyncBackup.App {
        #if targetEnvironment(macCatalyst) || os(macOS)
        let platform: SyncBackup.Platform = .macos
        #else
        let platform: SyncBackup.Platform = .ios
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return SyncBackup.App(platform: platform, version: version)
    }
}
