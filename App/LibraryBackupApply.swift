import Foundation
import SwiftData
import InkAndEchoCore

/// Applies one backup book's data to a local book: the restore and the
/// pending entries share it, so both follow the same rules (FORMAT.md
/// section 7). Nothing local is removed.
@MainActor
struct LibraryBackupApply {
    let modelContext: ModelContext
    let alignment: AlignmentCoordinator?

    struct StateResult {
        var added = 0
        var updated = 0
        var unplaced = 0
        var placeTaken = false
        var audioToVerify: AudioPosition?
    }

    /// M1 to M3 and P0 to P3 in one save. A failed save puts every changed
    /// row back as it was. `newerPlaceWins` is for a book this restore
    /// imported: see `takesPlace`.
    func applyState(
        _ state: LibraryBackupState, to book: Book, segments: [TextSegment], sameWordList: Bool,
        placesChoice: LibraryBackupMerge.PlacesChoice, lastReadAt: Date? = nil, newerPlaceWins: Bool = false,
        verifyRecording: Bool = false
    ) throws -> StateResult {
        var result = StateResult()
        let local = book.annotations.map {
            LibraryBackupMerge.LocalAnnotation(
                exchangeID: $0.exchangeID, kind: $0.kind, color: $0.color, note: $0.note,
                createdAt: $0.createdAt, updatedAt: $0.updatedAt
            )
        }
        let plan = LibraryBackupMerge.planAnnotations(
            incoming: state.annotations, malformed: state.malformedAnnotations, local: local,
            localShared: Annotation.shared(book.annotations, segments: segments), segments: segments,
            sameBook: sameWordList
        )

        var undo: [() -> Void] = []
        for update in plan.updates {
            for row in book.annotations where row.exchangeID == update.exchangeID {
                let previous = (row.kindRaw, row.colorRaw, row.note, row.updatedAt)
                row.kind = update.kind
                row.color = update.color
                row.note = update.note ?? ""
                row.updatedAt = update.updatedAt
                undo.append {
                    row.kindRaw = previous.0
                    row.colorRaw = previous.1
                    row.note = previous.2
                    row.updatedAt = previous.3
                }
            }
            result.updated += 1
        }
        let added = Annotation.imported(plan.additions.map(\.shared), segments: segments)
        for (row, item) in zip(added, plan.additions) {
            row.updatedAt = item.updatedAt
            modelContext.insert(row)
            book.annotations.append(row)
        }
        undo.append { [modelContext] in
            for row in added {
                book.annotations.removeAll { $0 === row }
                modelContext.delete(row)
            }
        }
        result.added = added.count
        result.unplaced = plan.summary.unplaced

        let decision = placeDecision(for: book, segments: segments, sameWordList: sameWordList, incoming: state.place)
        let existing = try? book.savedProgressRows().first ?? book.progress
        let previousProgress = existing.map(BackupSavedProgress.init)
        let previousRelation = book.progress
        if let incoming = state.place,
           takesPlace(decision, incoming: incoming, over: existing, choice: placesChoice, newerWins: newerPlaceWins),
           let place = SyncBackupPlace(progress: incoming, segments: segments, backupDuration: book.totalDurationSeconds) {
            let outcome = AlignmentService(modelContext: modelContext)
                .commitBackupPlace(place, to: book, now: incoming.updatedAt, save: {})
            if case .applied(_, let seconds) = outcome {
                result.placeTaken = true
                // A library place replaces the whole position. Clear the
                // old playhead before an archive attach can carry it over.
                // For audio already here, hold the incoming seconds until
                // we know this is the same recording.
                if let row = book.progress, seconds == nil || verifyRecording {
                    if let seconds {
                        result.audioToVerify = AudioPosition(row: row, seconds: seconds, recorded: true, imported: true)
                    }
                    row.currentAudioSeconds = 0
                    row.audioPositionRecorded = nil
                    row.audioPositionIsImported = nil
                }
            }
        }
        if let lastReadAt {
            if let progress = book.progress {
                progress.lastReadAt = lastReadAt
            } else {
                // No place, but the book still reads as last read then.
                let progress = ReadingProgress(book: book, lastReadAt: lastReadAt)
                modelContext.insert(progress)
                book.progress = progress
            }
        }
        undo.append { [modelContext] in
            if let existing, let previousProgress {
                previousProgress.restore(to: existing)
            } else if let created = book.progress, created !== previousRelation {
                modelContext.delete(created)
            }
            book.progress = previousRelation
        }

        do {
            try modelContext.save()
        } catch {
            undo.reversed().forEach { $0() }
            throw error
        }
        return result
    }

    /// The places choice decides between two places that differ. A book this
    /// restore just imported holds only what waiting entries put there, so
    /// the newer place wins and the choice is not asked (section 8), with
    /// its audio position even on the same word. A tie goes to the backup.
    private func takesPlace(
        _ decision: LibraryBackupMerge.PlaceDecision, incoming: SyncBackup.Progress, over row: ReadingProgress?,
        choice: LibraryBackupMerge.PlacesChoice, newerWins: Bool
    ) -> Bool {
        guard newerWins, decision == .differ || decision == .same else { return decision.takesBackup(choice) }
        guard let saved = row?.savedPositionDate else { return true }
        return WireDate.milliseconds(incoming.updatedAt) >= WireDate.milliseconds(saved)
    }

    /// The audio position on the row a book's place is read from.
    struct AudioPosition {
        let row: ReadingProgress
        let seconds: Double
        let recorded: Bool?
        let imported: Bool?
    }

    /// The position in effect after `applyState`, whether the backup's place
    /// was taken or this device's kept, read before an archive attach.
    func audioPosition(of book: Book) -> AudioPosition? {
        guard let row = (try? book.savedProgressRows().first) ?? book.progress,
              let seconds = row.savedAudioSeconds else { return nil }
        return AudioPosition(row: row, seconds: seconds, recorded: row.audioPositionRecorded,
                             imported: row.audioPositionIsImported)
    }

    /// Put back the position held through an attach or recording check,
    /// unless playback has recorded a new one in the meantime.
    func restoreAudioPosition(_ kept: AudioPosition, to book: Book) throws {
        let row = kept.row
        guard !row.isDeleted, row.savedAudioSeconds == nil else { return }
        let duration = book.totalDurationSeconds
        let seconds = duration.isFinite && duration > 0 ? min(kept.seconds, duration) : kept.seconds
        let previous = (row.currentAudioSeconds, row.audioPositionRecorded, row.audioPositionIsImported)
        (row.currentAudioSeconds, row.audioPositionRecorded, row.audioPositionIsImported) = (seconds, kept.recorded, kept.imported)
        do {
            try modelContext.save()
        } catch {
            (row.currentAudioSeconds, row.audioPositionRecorded, row.audioPositionIsImported) = previous
            throw error
        }
    }

    /// P0 to P3 from stored data. The restore's summary and the restore
    /// itself both decide here, so the places choice shows exactly when it
    /// changes something.
    func placeDecision(
        for book: Book, segments: [TextSegment], sameWordList: Bool, incoming: SyncBackup.Progress?
    ) -> LibraryBackupMerge.PlaceDecision {
        let wordCount = segments.reduce(0) { $0 + tokenizeWords($1.text).count }
        return LibraryBackupMerge.placeDecision(
            sameWordList: sameWordList, local: localPlace(of: book, segments: segments), incoming: incoming, wordCount: wordCount
        )
    }

    /// The local place in book-global words. Older rows without a
    /// book-global index are measured from their chapter anchor, as the
    /// sync exporter does.
    func localPlace(of book: Book, segments: [TextSegment]) -> LibraryBackupMerge.LocalPlace? {
        guard let progress = (try? book.savedProgressRows().first) ?? book.progress else { return nil }
        var word = progress.bookWordIndex
        var pastStart = false
        if word == nil, !progress.currentCFI.isEmpty {
            // An older row: its chapter anchor, else the chapter's first word
            // when only a page was saved. A real place there is never the
            // start of the book (FORMAT.md P1).
            var total = 0
            var found = false
            for segment in segments {
                let count = tokenizeWords(segment.text).count
                if segment.id == progress.currentCFI {
                    word = total + min(max(0, progress.firstWordIndex), count)
                    pastStart = progress.firstWordIndex < 0 && progress.currentPageIndex > 0
                    found = true
                    break
                }
                total += count
            }
            if !found { pastStart = true }
        }
        return LibraryBackupMerge.LocalPlace(
            wordIndex: word ?? 0, audioSeconds: progress.savedAudioSeconds ?? 0, pastStart: pastStart
        )
    }

    enum SyncOutcome: Equatable {
        case none
        case applied
        /// S3: this device's alignment stays.
        case keptLocal
        case waitingForAudio(String)
        /// The backup's sync can never apply to this text (a decode or
        /// text-level failure). Its waiting entry may go.
        case skipped(String)
        /// Something that may pass next time (a full disk, a cancelled
        /// task, a read error). The sync is kept waiting.
        case failed(String)
    }

    /// Only these say the sync itself is unusable here. Anything else,
    /// a file system error included, leaves the sync waiting.
    static func outcome(for error: any Error) -> SyncOutcome {
        switch error as? SyncBackupError {
        case .audioMismatch?: .waitingForAudio(waitingForMatchingAudio)
        case .legacyMultipartAudio?: .waitingForAudio(error.localizedDescription)
        case .unsupportedFormat?, .invalidMetadata?, .invalidTranscript?, .invalidProgress?, .invalidAlignment?,
             .bookMismatchWithoutTranscript?, .unusableTranscript?:
            .skipped(error.localizedDescription)
        case nil: .failed(error is CancellationError ? "the restore was stopped" : error.localizedDescription)
        }
    }

    static let waitingForMatchingAudio = "waiting for the matching audio"
    /// FORMAT.md section 13, straight apostrophe.
    nonisolated static let keptThisDevicesSync = "kept this device's sync"
    static let waitingForAudio = "waiting for its audiobook"

    /// S1 to S3. The caller holds the book's file guard.
    func applySync(_ backup: SyncBackup, to book: Book, segments: [TextSegment]) async -> (SyncOutcome, AlignmentMap?) {
        guard let audioURL = book.resolvedAudiobookURL else { return (.waitingForAudio(Self.waitingForAudio), nil) }
        if book.resolvedAlignmentMapURL != nil {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try backup.cacheTranscriptIfMissing(forAudioAt: audioURL)
                }.value
                return (.keptLocal, nil)
            } catch let error as SyncBackupError where error == .audioMismatch || error == .legacyMultipartAudio {
                return (Self.outcome(for: error), nil)
            } catch {
                // The cache is best effort: this device's alignment stays.
                return (.keptLocal, nil)
            }
        }
        do {
            let map = try await AlignmentService(modelContext: modelContext)
                .restoreLibrarySync(backup, for: book, input: AlignmentInput(segments: segments), alignment: alignment)
            return (.applied, map)
        } catch {
            return (Self.outcome(for: error), nil)
        }
    }

    /// The sidecars a restored audio file had: chapters, the conversion it
    /// came from (only when it describes exactly this file) and its name.
    nonisolated static func writeAudioSidecars(_ state: LibraryBackupState, originalName: String?, beside audioURL: URL) {
        let directory = audioURL.deletingLastPathComponent()
        if let chapters = state.chapters {
            try? chapters.write(to: AudiobookChapters.sidecar(in: directory))
        }
        if let converted = state.convertedSource, (try? sha256(ofFileAt: audioURL)) == converted.convertedSHA256 {
            try? converted.write(to: ConvertedAudiobookSource.sidecar(in: directory))
        }
        if let name = state.audioOriginalName ?? originalName, !name.isEmpty {
            try? name.write(to: AudiobookSourceName.sidecar(in: directory), atomically: true, encoding: .utf8)
        }
    }
}

/// Pending entries (FORMAT.md section 8): applied when their ebook is
/// imported, by any path, and when their audio is attached.
@MainActor
enum LibraryBackupPending {
    /// Shows "Restored from your library backup: <title>". Set by the library.
    static var notify: ((String) -> Void)?
    static var store = PendingBackupStore.device

    static func notice(for title: String) -> String { "Restored from your library backup: \(title)" }

    /// After an ebook import: every entry for this book, oldest backup first.
    @discardableResult
    static func afterImport(
        of book: Book, segments: [TextSegment], context: ModelContext, alignment: AlignmentCoordinator? = nil
    ) async -> Int {
        let store = store
        // Nothing waits (most imports): no hashing of the ebook at all.
        guard !store.all().isEmpty, let ebookURL = book.resolvedEbookURL else { return 0 }
        let wordList = SyncBackup.wordListSHA256(segments)
        let fileHash = try? await Task.detached(priority: .utility) { try sha256(ofFileAt: ebookURL) }.value
        // A sync left waiting for a book that was removed follows this copy.
        for item in store.waitingForAudio(wordListSha256: wordList, ebookFileSha256: fileHash) {
            guard let id = item.entry.bookId.flatMap(UUID.init(uuidString:)), id != book.id,
                  context.book(withID: id) == nil else { continue }
            _ = try? store.waitForAudio(item, bookID: book.id.uuidString, reason: item.entry.reason)
        }
        let items = store.waitingForEbook(wordListSha256: wordList, ebookFileSha256: fileHash)
        guard !items.isEmpty else { return 0 }
        let apply = LibraryBackupApply(modelContext: context, alignment: alignment)
        var applied = 0
        for item in items {
            guard book.modelContext != nil, !book.isDeleted else { break }
            // An entry this build cannot read is never applied empty and
            // removed: it waits for a build that can (section 8).
            guard !item.hasUnreadableState else { continue }
            do {
                _ = try apply.applyState(
                    item.state(), to: book, segments: segments,
                    sameWordList: item.entry.fingerprint.wordListSha256 == wordList, placesChoice: item.entry.placesChoice
                )
            } catch {
                continue
            }
            if book.coverImageData == nil, let cover = item.cover() {
                book.coverImageData = downsampledCoverData(cover)
                try? context.save()
            }
            if item.hasSync, item.entry.fingerprint.wordListSha256 == wordList {
                _ = try? store.waitForAudio(item, bookID: book.id.uuidString, reason: nil)
            } else {
                store.remove(item)
            }
            applied += 1
        }
        if applied > 0 { notify?(book.title) }
        return applied
    }

    /// After an audio attach: a sync waiting for this book is applied when
    /// it verifies against the new audio, and its entry deleted. A
    /// recording that does not verify, or a failure that may pass, leaves
    /// the entry alone: it is deleted only once applied, kept local, or
    /// shown to be unusable for this text.
    static func afterAudioAttach(
        to book: Book, context: ModelContext, alignment: AlignmentCoordinator?, store: PendingBackupStore? = nil
    ) async -> AlignmentMap? {
        let store = store ?? self.store
        guard let item = store.waitingForAudio(bookID: book.id.uuidString) else { return nil }
        let data: Data?
        do {
            data = try Data(contentsOf: item.syncURL)
        } catch CocoaError.fileReadNoSuchFile {
            data = nil
        } catch {
            // Not readable right now: that may pass, so it waits.
            return nil
        }
        // A sync that is missing or damaged never applies: the entry goes (section 8).
        guard let data, let backup = try? SyncBackup.decode(data) else {
            store.remove(item)
            return nil
        }
        guard let ebookURL = book.resolvedEbookURL,
              let importer = EBookImporterRegistry.importer(for: ebookURL),
              let segments = try? await importer.importBook(from: ebookURL).segments else { return nil }
        let (outcome, map) = await LibraryBackupApply(modelContext: context, alignment: alignment)
            .applySync(backup, to: book, segments: segments)
        switch outcome {
        case .applied, .keptLocal:
            store.remove(item)
            notify?(book.title)
            return map
        case .skipped:
            store.remove(item)
            return nil
        case .waitingForAudio, .failed, .none:
            return nil
        }
    }
}
