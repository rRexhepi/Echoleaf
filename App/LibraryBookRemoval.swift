import SwiftUI
import UniformTypeIdentifiers
import InkAndEchoCore

struct LibraryBookRemoval {
    enum Backup: Equatable {
        case sync, annotations

        var buttonTitle: LocalizedStringKey {
            switch self {
            case .sync: "Export Backup First"
            case .annotations: "Export Annotations First"
            }
        }

        @MainActor
        func document(for book: Book) async throws -> LibraryBackupDocument {
            switch self {
            case .sync:
                let data = try await SyncBackupExporter.data(for: book)
                return LibraryBackupDocument(data: data, fileName: SyncBackup.fileName(for: book.title))
            case .annotations:
                let segments = try await SyncBackupExporter.storedSegments(for: book)
                let data = try await AnnotationExporter(book: book, segments: segments).jsonData()
                return LibraryBackupDocument(data: data, fileName: AnnotationFile.fileName(for: book.title))
            }
        }
    }

    let bookID: UUID
    let title: String
    let didExport: Bool
    let backup: Backup?

    @MainActor
    init(book: Book, didExport: Bool = false) {
        bookID = book.id
        title = book.title
        self.didExport = didExport
        if didExport {
            backup = nil
        } else if book.resolvedAlignmentMapURL != nil, book.resolvedAudiobookURL != nil {
            backup = .sync
        } else {
            backup = book.annotations.isEmpty ? nil : .annotations
        }
    }
}

struct LibraryBackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    let fileName: String

    init(data: Data, fileName: String) {
        self.data = data
        self.fileName = fileName
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.init(data: data, fileName: configuration.file.preferredFilename ?? "Backup.json")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
