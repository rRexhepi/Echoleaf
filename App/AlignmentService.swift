import Foundation
import SwiftData
import InkAndEchoCore

@MainActor
struct AlignmentService {
    let modelContext: ModelContext

    /// Runs the full alignment pipeline for a book that already has both an ebook
    /// and an audiobook attached. Saves the resulting `AlignmentMap` as JSON next
    /// to the book's other files and stores the URL on the `Book` row.
    ///
    /// `onPartial` receives interim maps while transcription runs (with the
    /// audio-seconds frontier they cover) so the reader can light up synced
    /// chapters mid-job. Partials are never written to disk — only the final
    /// map lands in `alignment.json`. Returns the final map so callers don't
    /// re-decode the JSON they just watched being written.
    @discardableResult
    func runAlignment(
        for book: Book,
        choice: AlignmentChoice,
        allowOtherTranscriptModels: Bool = true,
        checkpointDirectory: URL? = nil,
        canPublish: @MainActor () -> Bool,
        onPartial: @MainActor @escaping (AlignmentMap, Double) -> Void = { _, _ in },
        progress: @MainActor @escaping (AlignmentStage) -> Void = { _ in }
    ) async throws -> AlignmentMap {
        guard let ebookURL = book.resolvedEbookURL,
              let audioURL = book.resolvedAudiobookURL else {
            throw AlignmentServiceError.missingFiles
        }
        #if DEBUG && targetEnvironment(simulator)
        // UI tests exercise the actual job and presentation with the bundled
        // demo map. Simulator Whisper output depends on model and hardware.
        if let value = ProcessInfo.processInfo.environment["ECHOLEAF_TEST_ALIGNMENT_SECONDS"],
           let seconds = Int(value), (1...120).contains(seconds),
           let demo = Bundle.main.url(forResource: "demo-alignment", withExtension: "json") {
            for elapsed in 0..<seconds {
                progress(.transcribing(snippet: nil, fraction: Double(elapsed) / Double(seconds), etaSeconds: Double(seconds - elapsed)))
                try await Task.sleep(for: .seconds(1))
            }
            let fixture = try await Self.readStagedMap(at: demo)
            guard canPublish() else { throw CancellationError() }
            try publish(fixture.data, for: book, beside: ebookURL)
            return fixture.map
        }
        #endif

        // The final map may have made it to disk before iOS suspended the
        // app or SwiftData saved the book's link. Finish publishing it first.
        let stagedURL = checkpointDirectory?.appendingPathComponent("alignment.json")
        if let stagedURL, FileManager.default.fileExists(atPath: stagedURL.path) {
            let staged = try await Self.readStagedMap(at: stagedURL)
            guard canPublish() else { throw CancellationError() }
            try publish(staged.data, for: book, beside: ebookURL)
            return staged.map
        }

        try Task.checkCancellation()
        progress(.loadingModel(model: "parsing book"))
        guard let importer = EBookImporterRegistry.importer(for: ebookURL) else {
            throw ImporterError.unsupportedFormat
        }
        let imported = try await importer.importBook(from: ebookURL)
        let input = AlignmentInput(segments: imported.segments)

        let aligner = WhisperAligner(choice: choice)
        let map = try await aligner.align(
            audioURL: audioURL,
            input: input,
            allowOtherTranscriptModels: allowOtherTranscriptModels,
            checkpointDirectory: checkpointDirectory,
            onPartial: { partial, coveredThrough in
                Task { @MainActor in
                    onPartial(partial, coveredThrough)
                }
            }
        ) { stage in
            // WhisperKit invokes this from its own queue; bounce to main.
            Task { @MainActor in
                progress(stage)
            }
        }

        let data = try await Self.encodeAlignmentMap(map)
        // Expiry and explicit Cancel both interrupt decoding. A completed
        // map can still publish after expiry, as long as this is the job the
        // user asked us to finish.
        guard canPublish() else { throw CancellationError() }
        if let stagedURL { try data.write(to: stagedURL, options: .atomic) }
        try publish(data, for: book, beside: ebookURL)
        progress(.complete(wordsAligned: map.words.count, sentencesAligned: map.sentences.count))
        return map
    }

    func exportSyncBackup(for book: Book, input: AlignmentInput) async throws -> Data {
        guard let audioURL = book.resolvedAudiobookURL else { throw AlignmentServiceError.missingFiles }
        guard let mapURL = book.resolvedAlignmentMapURL else { throw AlignmentServiceError.missingAlignment }
        #if targetEnvironment(macCatalyst) || os(macOS)
        let platform: SyncBackup.Platform = .macos
        #else
        let platform: SyncBackup.Platform = .ios
        #endif
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return try await Self.encodeBackup(
            app: .init(platform: platform, version: version), audioURL: audioURL,
            duration: book.totalDurationSeconds, mapURL: mapURL, title: book.title, author: book.author,
            input: input
        )
    }

    nonisolated private static func encodeBackup(
        app: SyncBackup.App, audioURL: URL, duration: Double, mapURL: URL,
        title: String, author: String, input: AlignmentInput
    ) async throws -> Data {
        let map = try decodeAlignmentMap(at: mapURL)
        let chaptersURL = AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent())
        let chapters = try? AudiobookChapters.load(from: chaptersURL)
        let backup = try SyncBackup.make(
            app: app, audioURL: audioURL, durationSeconds: duration,
            originalFileName: AudiobookSourceName.read(beside: audioURL),
            partsSha256: chapters?.validatedPartsSha256,
            alignment: map, title: title, author: author, input: input
        )
        return try backup.encoded()
    }

    func importSyncBackup(from source: URL, for book: Book, input: AlignmentInput) async throws -> SyncBackup.Restoration {
        guard let ebookURL = book.resolvedEbookURL, let audioURL = book.resolvedAudiobookURL else {
            throw AlignmentServiceError.missingFiles
        }
        let restored = try await Self.restoreBackup(at: source, audioURL: audioURL, input: input)
        let data = try await Self.encodeAlignmentMap(restored.alignment)
        try Task.checkCancellation()
        try publish(data, for: book, beside: ebookURL)
        return restored
    }

    nonisolated private static func restoreBackup(at source: URL, audioURL: URL, input: AlignmentInput) async throws -> SyncBackup.Restoration {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let backup: SyncBackup
        do {
            backup = try SyncBackup.decode(data)
        } catch is DecodingError {
            throw AlignmentServiceError.invalidBackup
        }
        return try backup.restore(forAudioAt: audioURL, input: input)
    }

    private func publish(_ data: Data, for book: Book, beside ebookURL: URL) throws {
        let mapURL = ebookURL.deletingLastPathComponent().appendingPathComponent("alignment.json")
        let previousURL = book.alignmentMapURL
        let alreadyLinked = book.resolvedAlignmentMapURL == mapURL
        try data.write(to: mapURL, options: .atomic)
        if !alreadyLinked {
            book.alignmentMapURL = mapURL
            do {
                try modelContext.save()
            } catch {
                book.alignmentMapURL = previousURL
                try? FileManager.default.removeItem(at: mapURL)
                throw error
            }
        }
    }

    nonisolated private static func encodeAlignmentMap(_ map: AlignmentMap) async throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(map)
    }

    nonisolated private static func readStagedMap(at url: URL) async throws -> (data: Data, map: AlignmentMap) {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return (data, try decodeAlignmentMap(data))
    }

    /// Multi-MB JSON — resolve the URL on the main actor (SwiftData model
    /// access), decode off it. Callers await; the reader used to decode this
    /// on @MainActor at every book open.
    func loadAlignmentMap(for book: Book) async -> AlignmentMap? {
        guard let url = book.resolvedAlignmentMapURL else { return nil }
        return await Self.loadAlignmentMap(at: url)
    }

    /// Runs on the cooperative pool (nonisolated async), never the caller's
    /// actor.
    nonisolated static func loadAlignmentMap(at url: URL) async -> AlignmentMap? {
        guard let map = try? decodeAlignmentMap(at: url) else { return nil }
        // Pre-dense caches (no per-word times) can't drive skip-free read-along.
        // Treat them as absent so the book prompts a re-align, which writes the
        // new format.
        if map.wordTimes.isEmpty && !map.words.isEmpty { return nil }
        return map
    }

    nonisolated static func decodeAlignmentMap(at url: URL) throws -> AlignmentMap {
        try decodeAlignmentMap(Data(contentsOf: url, options: .mappedIfSafe))
    }

    nonisolated private static func decodeAlignmentMap(_ data: Data) throws -> AlignmentMap {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AlignmentMap.self, from: data)
    }
}

enum AlignmentServiceError: LocalizedError {
    case missingFiles
    case missingAlignment
    case invalidBackup

    var errorDescription: String? {
        switch self {
        case .missingFiles:
            return "Both an ebook and an audiobook must be attached."
        case .missingAlignment:
            return "This book’s saved sync could not be found."
        case .invalidBackup:
            return "The selected file is not a valid sync backup."
        }
    }
}
