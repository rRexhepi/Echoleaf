import Foundation
import SwiftData
import InkAndEchoCore

@MainActor
struct AlignmentService {
    let modelContext: ModelContext

    enum ProgressRestoreResult: Equatable {
        case unchanged
        case keptLocal
        case applied(audioSeconds: Double?, movedBackward: Bool)
        case saveFailed(String)

        var notice: String? {
            switch self {
            case .keptLocal: "Kept your place on this device, it was newer"
            case .applied(_, true): "A newer backup restored an earlier place"
            case .saveFailed(let message): "Sync restored. Reading progress could not be saved. \(message)"
            default: nil
            }
        }

        var failed: Bool {
            if case .saveFailed = self { return true }
            return false
        }
    }

    enum AnnotationRestoreResult: Equatable {
        case merged(AnnotationImportSummary)
        case saveFailed(String)

        var notice: String {
            switch self {
            case .merged(let summary): summary.message
            case .saveFailed(let message): "Highlights and notes could not be saved. \(message)"
            }
        }
    }

    struct BackupRestoreResult {
        let transcriptCacheFailed: Bool
        let progress: ProgressRestoreResult
        /// Nil when the backup carried no highlights or notes.
        let annotations: AnnotationRestoreResult?
        /// Why the sync itself was not restored, when only annotations were.
        var syncError: String? = nil

        var failed: Bool {
            if case .saveFailed = annotations { return true }
            return progress.failed || syncError != nil
        }

        /// Whether there is something to say beyond "restored".
        var hasDetails: Bool { progress.notice != nil || annotations != nil }

        /// Every line that applies. None replaces another.
        var notice: String {
            let restored = transcriptCacheFailed
                ? "Sync restored. The transcript could not be cached."
                : "Sync backup restored."
            // A failed progress line already opens with "Sync restored."
            return [syncError ?? (progress.failed ? nil : restored), progress.notice, annotations?.notice]
                .compactMap { $0 }.joined(separator: "\n")
        }
    }

    private struct ReadingPlace: Sendable {
        let segmentID: String
        let segmentWord: Int
        let bookWord: Int
        let wordCount: Int
    }

    private struct SavedPlace: Sendable {
        let segmentID: String
        let segmentWord: Int
        let visibleBookWord: Int?
        let audioSeconds: Double?
        let updatedAt: Date
    }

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
        let annotations = Annotation.shared(book.annotations, segments: input.segments)
        let savedPlace: SavedPlace? = book.consolidatedProgress().flatMap {
            guard let updatedAt = $0.savedPositionDate else { return nil }
            return SavedPlace(
                segmentID: $0.currentCFI, segmentWord: $0.firstWordIndex, visibleBookWord: $0.bookWordIndex,
                audioSeconds: $0.savedAudioSeconds, updatedAt: updatedAt
            )
        }
        return try await Self.encodeBackup(
            app: .current, audioURL: audioURL,
            duration: book.totalDurationSeconds, mapURL: mapURL, title: book.title, author: book.author,
            input: input, savedPlace: savedPlace, annotations: annotations
        )
    }

    nonisolated private static func encodeBackup(
        app: SyncBackup.App, audioURL: URL, duration: Double, mapURL: URL,
        title: String, author: String, input: AlignmentInput, savedPlace: SavedPlace?,
        annotations: [SharedAnnotation]
    ) async throws -> Data {
        let map = try decodeAlignmentMap(at: mapURL)
        let chaptersURL = AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent())
        let chapters = try? AudiobookChapters.load(from: chaptersURL)
        let progress = savedPlace.flatMap { place -> SyncBackup.Progress? in
            var total = 0
            var anchor: Int?
            for segment in input.segments {
                let count = tokenizeWords(segment.text).count
                if segment.id == place.segmentID, place.segmentWord >= 0 {
                    anchor = total + min(place.segmentWord, count)
                }
                total += count
            }
            guard let word = place.visibleBookWord ?? anchor,
                  let percent = ReadingProgress.percent(position: word, total: total) else { return nil }
            return SyncBackup.Progress(
                wordIndex: min(word, total), audioSeconds: place.audioSeconds, percent: percent, updatedAt: place.updatedAt
            )
        }
        let backup = try SyncBackup.make(
            app: app, audioURL: audioURL, durationSeconds: duration,
            originalFileName: AudiobookSourceName.read(beside: audioURL),
            partsSha256: chapters?.validatedPartsSha256,
            alignment: map, title: title, author: author, input: input, progress: progress,
            annotations: annotations
        )
        return try backup.encoded()
    }

    func importSyncBackup(
        from source: URL, for book: Book, input: AlignmentInput,
        onPlayheadRestored: (TimeInterval?) -> Void = { _ in }
    ) async throws -> BackupRestoreResult {
        guard let ebookURL = book.resolvedEbookURL, let audioURL = book.resolvedAudiobookURL else {
            throw AlignmentServiceError.missingFiles
        }
        let restored: SyncBackup.Restoration
        let place: ReadingPlace?
        switch try await Self.restoreBackup(at: source, audioURL: audioURL, input: input) {
        case .synced(let restoration, let restoredPlace):
            (restored, place) = (restoration, restoredPlace)
        case .annotationsOnly(let incoming, let sameBook, let reason):
            try Task.checkCancellation()
            return BackupRestoreResult(
                transcriptCacheFailed: false, progress: .unchanged,
                annotations: mergeAnnotations(incoming, sameBook: sameBook, into: book, input: input),
                syncError: reason.localizedDescription
            )
        }
        let data = try await Self.encodeAlignmentMap(restored.alignment)
        try Task.checkCancellation()
        try publish(data, for: book, beside: ebookURL)
        let progress: ProgressRestoreResult
        do {
            progress = try applyBackupProgress(restored.progress, at: place, to: book)
            if case .applied(let seconds, _) = progress { onPlayheadRestored(seconds) }
        } catch {
            progress = .saveFailed(error.localizedDescription)
        }
        // Independent of the reading place: a kept or failed one never stops this.
        let annotations = restored.annotations.map {
            mergeAnnotations($0, sameBook: restored.sameBook, into: book, input: input)
        }
        return BackupRestoreResult(
            transcriptCacheFailed: restored.transcriptCacheFailed, progress: progress, annotations: annotations
        )
    }

    private func mergeAnnotations(
        _ incoming: SharedAnnotationList, sameBook: Bool, into book: Book, input: AlignmentInput
    ) -> AnnotationRestoreResult {
        do {
            return .merged(try AnnotationTransferService(modelContext: modelContext)
                .merge(incoming, sameBook: sameBook, into: book, segments: input.segments))
        } catch {
            return .saveFailed(error.localizedDescription)
        }
    }

    private enum RestoredBackup: Sendable {
        case synced(SyncBackup.Restoration, ReadingPlace?)
        case annotationsOnly(SharedAnnotationList, sameBook: Bool, reason: SyncBackupError)
    }

    nonisolated private static func restoreBackup(
        at source: URL, audioURL: URL, input: AlignmentInput
    ) async throws -> RestoredBackup {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let backup: SyncBackup
        do {
            backup = try SyncBackup.decode(data)
        } catch is DecodingError {
            throw AlignmentServiceError.invalidBackup
        }
        do {
            let restored = try backup.restore(forAudioAt: audioURL, input: input)
            return .synced(restored, restored.progress.flatMap { restoredPlace(at: $0.wordIndex, in: input) })
        } catch let error as SyncBackupError where error.leavesAnnotationsImportable {
            guard let annotations = backup.annotations, !annotations.isEmpty else { throw error }
            return .annotationsOnly(annotations, sameBook: backup.matchesBook(input.segments), reason: error)
        }
    }

    nonisolated private static func restoredPlace(at word: Int, in input: AlignmentInput) -> ReadingPlace? {
        var total = 0
        var anchor: (segmentID: String, word: Int)?
        var lastText: (segmentID: String, count: Int)?
        for segment in input.segments {
            let count = tokenizeWords(segment.text).count
            if word >= total, word - total < count { anchor = (segment.id, word - total) }
            if count > 0 { lastText = (segment.id, count) }
            total += count
        }
        if word == total, let lastText { anchor = (lastText.segmentID, lastText.count) }
        guard let anchor else { return nil }
        return ReadingPlace(segmentID: anchor.segmentID, segmentWord: anchor.word, bookWord: word, wordCount: total)
    }

    private func applyBackupProgress(
        _ incoming: SyncBackup.Progress?, at place: ReadingPlace?, to book: Book
    ) throws -> ProgressRestoreResult {
        guard let incoming, let place else { return .unchanged }
        let existing = book.consolidatedProgress()
        if let localDate = existing?.savedPositionDate {
            switch incoming.compareUpdatedAt(to: localDate) {
            case .orderedAscending: return .keptLocal
            case .orderedSame: return .unchanged
            case .orderedDescending: break
            }
        }

        let progress = existing ?? ReadingProgress(book: book)
        let previousText = (progress.currentCFI, progress.currentPageIndex, progress.firstWordIndex,
                            progress.bookWordIndex, progress.bookWordCount)
        let previousAudio = (progress.currentAudioSeconds, progress.audioPositionRecorded, progress.audioPositionIsImported)
        let previousDates = (progress.lastReadAt, progress.positionUpdatedAt)
        if existing == nil {
            modelContext.insert(progress)
            book.progress = progress
        }
        progress.currentCFI = place.segmentID
        progress.currentPageIndex = 0
        progress.firstWordIndex = place.segmentWord
        progress.bookWordIndex = place.bookWord
        progress.bookWordCount = place.wordCount
        progress.lastReadAt = max(progress.lastReadAt, incoming.updatedAt)
        progress.positionUpdatedAt = incoming.updatedAt
        let restoredSeconds = incoming.audioSeconds.map { seconds in
            book.totalDurationSeconds > 0 ? min(seconds, book.totalDurationSeconds) : seconds
        }
        let movedBackward = (previousText.3 ?? 0) > place.bookWord
            || restoredSeconds.map { $0 < previousAudio.0 } == true
        if let restoredSeconds {
            progress.currentAudioSeconds = restoredSeconds
            progress.audioPositionRecorded = true
            progress.audioPositionIsImported = true
        }
        do {
            try modelContext.save()
        } catch {
            if existing == nil {
                book.progress = nil
                modelContext.delete(progress)
            } else {
                (progress.currentCFI, progress.currentPageIndex, progress.firstWordIndex,
                 progress.bookWordIndex, progress.bookWordCount) = previousText
                (progress.currentAudioSeconds, progress.audioPositionRecorded, progress.audioPositionIsImported) = previousAudio
                (progress.lastReadAt, progress.positionUpdatedAt) = previousDates
            }
            throw error
        }
        return .applied(audioSeconds: restoredSeconds, movedBackward: movedBackward)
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
