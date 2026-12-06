import Foundation

/// Retains any grant supplied by Finder or the drop provider until the
/// importer has taken ownership of the request.
final class ScopedIncomingFile: Sendable {
    let url: URL
    private let accessing: Bool

    init(_ url: URL) {
        self.url = url
        accessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if accessing { url.stopAccessingSecurityScopedResource() }
    }
}

struct IncomingAudiobook: Identifiable, Sendable {
    let id = UUID()
    let urls: [URL]
    private let files: [ScopedIncomingFile]

    init(urls: [URL], retaining files: [ScopedIncomingFile]) {
        self.urls = urls
        self.files = files
    }
}

#if targetEnvironment(macCatalyst)
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class MacAudiobookHandoff {
    private(set) var pending: IncomingAudiobook?
    private(set) var targetID: UUID?
    private var confirmed = false
    private var readerModalBookID: UUID?

    var request: IncomingAudiobook? { confirmed ? pending : nil }

    func readerHasModal(for bookID: UUID?) -> Bool {
        guard let bookID else { return false }
        return readerModalBookID == bookID
    }

    func setReaderModal(_ active: Bool, for bookID: UUID) {
        if active {
            readerModalBookID = bookID
        } else if readerModalBookID == bookID {
            readerModalBookID = nil
        }
    }

    func stage(_ audiobook: IncomingAudiobook, targetID: UUID?) {
        pending = audiobook
        setTarget(targetID)
    }

    func setTarget(_ id: UUID?) {
        guard let pending else { return }
        if confirmed {
            if id != targetID { consume(id: pending.id) }
            return
        }
        targetID = id
    }

    func confirm(id: IncomingAudiobook.ID) {
        guard pending?.id == id, targetID != nil else { return }
        confirmed = true
    }

    func consume(id: IncomingAudiobook.ID) {
        guard pending?.id == id else { return }
        pending = nil
        targetID = nil
        confirmed = false
    }
}

/// Finder can deliver URLs before the library appears. Drops must begin
/// loading in the drop callback and may finish in a different order.
@MainActor @Observable
final class MacFileOpenRouter {
    struct Request: Identifiable {
        let id = UUID()
        let fromFinder: Bool
        var items: [Result<ScopedIncomingFile, any Error>?]
    }

    private var requests: [Request] = []

    var hasPendingRequests: Bool { !requests.isEmpty }

    var nextID: Request.ID? {
        guard let first = requests.first, first.items.allSatisfy({ $0 != nil }) else { return nil }
        return first.id
    }

    func send(_ url: URL) {
        guard url.isFileURL else { return }
        let item = Result<ScopedIncomingFile, any Error>.success(ScopedIncomingFile(url))
        if let lastIndex = requests.indices.last, requests[lastIndex].fromFinder {
            requests[lastIndex].items.append(item)
        } else {
            requests.append(Request(fromFinder: true, items: [item]))
        }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let request = Request(fromFinder: false, items: Array(repeating: nil, count: fileProviders.count))
        requests.append(request)
        let id = request.id
        for (index, provider) in fileProviders.enumerated() {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { @Sendable item, error in
                let result: Result<ScopedIncomingFile, any Error>
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                if let url, url.isFileURL {
                    result = .success(ScopedIncomingFile(url))
                } else {
                    result = .failure(error ?? DropError.unreadableFile)
                }
                Task { @MainActor in
                    guard let requestIndex = self.requests.firstIndex(where: { $0.id == id }) else { return }
                    self.requests[requestIndex].items[index] = result
                }
            }
        }
        return true
    }

    func takeNext() -> [Result<ScopedIncomingFile, any Error>]? {
        guard nextID != nil else { return nil }
        return requests.removeFirst().items.compactMap { $0 }
    }

    private enum DropError: LocalizedError {
        case unreadableFile

        var errorDescription: String? { "One of the dropped files couldn’t be opened." }
    }
}
#endif
