import Foundation
import SwiftData
import InkAndEchoCore
#if os(iOS)
import UIKit
#endif

@MainActor
struct AlignmentService {
    let modelContext: ModelContext

    /// Runs the full alignment pipeline for a book that already has both an ebook
    /// and an audiobook attached. Saves the resulting `AlignmentMap` as JSON next
    /// to the book's other files and stores the URL on the `Book` row.
    ///
    /// Survives the screen locking or the app moving to background by
    /// requesting a `UIApplication` background task and disabling the
    /// idle timer for the duration. Force-quit (swipe-away in app
    /// switcher) still kills the process — iOS doesn't offer any escape
    /// hatch for that.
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
        onPartial: @MainActor @escaping (AlignmentMap, Double) -> Void = { _, _ in },
        progress: @MainActor @escaping (AlignmentStage) -> Void = { _ in }
    ) async throws -> AlignmentMap {
        guard let ebookURL = book.resolvedEbookURL,
              let audioURL = book.resolvedAudiobookURL else {
            throw AlignmentServiceError.missingFiles
        }

        #if os(iOS)
        // Keep the screen awake so long alignments don't pause when the
        // device auto-locks; restore on exit. `isIdleTimerDisabled` is
        // device-wide while we hold it.
        let priorIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        // Request a background task. If the user backgrounds the app or
        // locks the screen anyway, iOS gives us a grace window (a few
        // minutes) before suspending. Without this, suspension is
        // immediate and the alignment job stalls.
        // The expiration handler MUST end the task itself: returning without
        // calling `endBackgroundTask` when the grace window expires gets the
        // process killed (0x8badf00d) instead of suspended — locking the
        // screen during a long alignment took the whole app down. The box
        // dance lets the handler and the defer share one-shot semantics.
        final class TaskIDBox: @unchecked Sendable {
            var id: UIBackgroundTaskIdentifier = .invalid
        }
        let box = TaskIDBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "InkAndEcho.alignment") {
            if box.id != .invalid {
                UIApplication.shared.endBackgroundTask(box.id)
                box.id = .invalid
            }
        }
        defer {
            if box.id != .invalid {
                UIApplication.shared.endBackgroundTask(box.id)
                box.id = .invalid
            }
            UIApplication.shared.isIdleTimerDisabled = priorIdleTimer
        }
        #endif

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

        try await publish(map, for: book, beside: ebookURL)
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
        try await publish(restored.alignment, for: book, beside: ebookURL)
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

    private func publish(_ map: AlignmentMap, for book: Book, beside ebookURL: URL) async throws {
        let mapURL = ebookURL.deletingLastPathComponent().appendingPathComponent("alignment.json")
        let data = try await Self.encodeAlignmentMap(map)
        try Task.checkCancellation()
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
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AlignmentMap.self, from: Data(contentsOf: url, options: .mappedIfSafe))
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
