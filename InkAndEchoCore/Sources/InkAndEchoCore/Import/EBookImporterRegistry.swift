import Foundation

/// Picks the right `EBookImporter` for a file. Centralises the extension →
/// importer mapping so callers (ImportService, ReaderView, AlignmentService)
/// never have to know which concrete type handles which format.
///
/// Stored files inside a book directory follow the convention `book.<ext>`
/// where `<ext>` matches the original source; the reader re-parses on every
/// open. Adding a new format = implement EBookImporter, add a case below.
public enum EBookImporterRegistry {
    private enum Format: String, CaseIterable {
        case epub, mobi, pdf

        var extensions: [String] {
            switch self {
            case .mobi: return [rawValue, "prc", "azw"]
            default: return [rawValue]
            }
        }

        var importer: EBookImporter {
            switch self {
            case .epub: return EPUBImporter()
            case .mobi: return MOBIImporter()
            case .pdf: return PDFImporter()
            }
        }
    }

    public static let supportedExtensions = Format.allCases.flatMap(\.extensions)
    public static let scrivenerExtensions = ["scriv", "scrivx"]

    public static func importer(for url: URL) -> EBookImporter? {
        importer(forExtension: url.pathExtension)
    }

    public static func importer(forExtension ext: String) -> EBookImporter? {
        format(for: ext)?.importer
    }

    /// Canonical extension we use to name the on-disk copy of `<format>`.
    /// Distinct from the source extension only for aliased formats like
    /// `.prc` / `.azw`, which we store as `.mobi`.
    public static func storedExtension(forSource ext: String) -> String? {
        format(for: ext)?.rawValue
    }

    public static func unsupportedFormatMessage(for ext: String) -> String {
        let ext = ext.lowercased()
        let reason: String
        if scrivenerExtensions.contains(ext) {
            reason = "Scrivener projects (.\(ext)) aren't supported."
        } else if ext.isEmpty {
            reason = "This ebook format isn't supported."
        } else {
            reason = "Ebooks in .\(ext) format aren't supported."
        }
        let supported = supportedExtensions.map { ".\($0)" }.joined(separator: ", ")
        return "\(reason) Choose \(supported)."
    }

    private static func format(for ext: String) -> Format? {
        Format.allCases.first { $0.extensions.contains(ext.lowercased()) }
    }
}
