import Foundation
import SwiftData
import UIKit
import UniformTypeIdentifiers
import InkAndEchoCore

extension UTType {
    /// `.echoleaf-backup`, declared in the app's Info.plist.
    static let echoleafLibraryBackup = UTType(exportedAs: "com.rexhep.inkandecho.library-backup", conformingTo: .data)
}

/// Progress of a backup or a restore, as the sheet shows it.
struct LibraryBackupProgress: Equatable {
    var fraction: Double
    var detail: String
}

/// Runs `work` off the main actor and cancels it with the caller.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated) { try work() }
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}

/// Passes progress on in order: a late report never moves the bar back or
/// brings back an earlier step's label. `step` is the book's index, and
/// finishing is one past the last book.
@MainActor
final class BackupProgressGate {
    private var highest = -1.0
    private var step = -1
    private let progress: (LibraryBackupProgress) -> Void

    init(_ progress: @escaping (LibraryBackupProgress) -> Void) {
        self.progress = progress
    }

    func send(_ value: LibraryBackupProgress, step: Int) {
        guard step > self.step || (step == self.step && value.fraction >= highest) else { return }
        self.step = step
        highest = max(highest, value.fraction)
        progress(LibraryBackupProgress(fraction: highest, detail: value.detail))
    }
}

/// Bytes written so far for one book, from the writer's thread. `add`
/// returns the total each time it passes another step.
final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let step: Int64
    private var total: Int64 = 0
    private var reported: Int64 = 0

    init(step: Int64) { self.step = step }

    func add(_ bytes: Int64) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        total += bytes
        guard total - reported >= step else { return nil }
        reported = total
        return total
    }
}

/// Carries the single-threaded reader and writer across `offMain` calls.
/// Each is used by one call at a time, in order.
final class BackupHandle<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
struct LibraryBackupService {
    let modelContext: ModelContext
    let alignment: AlignmentCoordinator?
    var defaults: UserDefaults = .standard
    var pending: PendingBackupStore = LibraryBackupPending.store
    /// The app's player, so a restored place or rate reaches a loaded book.
    var audio: AudioCoordinator? = nil
    /// Where a restore stages the media it takes out of the archive.
    var workspaceRoot: URL = FileManager.default.temporaryDirectory
    /// The readers' total for manifest, settings and states (section 9).
    var dataTotalLimit: Int64 = LibraryBackup.Limits.dataTotal

    static let canApplyCustomColors: @Sendable (String) -> Bool = { ReaderCustomTheme.load($0) != nil }

    private func books() -> [Book] {
        (try? modelContext.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.addedAt)]))) ?? []
    }

    // MARK: - Back up

    struct Estimate: Equatable {
        let books: Int
        let dataBytes: Int64
        let filesBytes: Int64
    }

    /// Sizes before saving. Library data is measured from each book's
    /// alignment, which is most of it.
    func estimate() -> Estimate {
        var data: Int64 = 0
        var files: Int64 = 0
        let all = books()
        for book in all {
            data += 16 << 10
            data += Self.size(of: book.resolvedAlignmentMapURL) * 2
            data += Int64(book.coverImageData?.count ?? 0)
            files += Self.size(of: book.resolvedEbookURL) + Self.size(of: book.resolvedAudiobookURL)
        }
        return Estimate(books: all.count, dataBytes: data, filesBytes: files)
    }

    nonisolated static func size(of url: URL?) -> Int64 {
        guard let url, let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else { return 0 }
        return Int64(values.fileSize ?? 0)
    }

    nonisolated static func freeSpace(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage, capacity > 0 else { return nil }
        return capacity
    }

    struct BackupResult {
        let stagedURL: URL
        let fileName: String
        let books: Int
        /// Notes whose place no longer resolves have no portable form.
        let notesNotBackedUp: Int
        let skipped: [LibraryBackupSkipped]
    }

    /// Builds the whole file in the app's temporary folder. Cancelling, or
    /// any failure, removes it. The caller hands the file to the exporter
    /// and calls `discard` afterwards.
    func makeBackup(
        includeFiles: Bool, now: Date = .now, progress: @escaping (LibraryBackupProgress) -> Void
    ) async throws -> BackupResult {
        let all = books()
        let estimate = estimate()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryBackup-\(UUID().uuidString)", isDirectory: true)
        if includeFiles, let free = Self.freeSpace(at: FileManager.default.temporaryDirectory),
           free < LibraryBackupBuilder.requiredSpace(for: estimate.dataBytes + estimate.filesBytes, temporaryCopy: true) {
            throw LibraryBackupError.notEnoughSpace(
                needed: LibraryBackupBuilder.requiredSpace(for: estimate.dataBytes + estimate.filesBytes, temporaryCopy: true)
            )
        }
        if includeFiles { try await checkDataTotal(of: all) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileName = LibraryBackup.fileName(date: now)
        let builder: BackupHandle<LibraryBackupBuilder>
        do {
            builder = BackupHandle(try LibraryBackupBuilder(
                stagingURL: folder.appendingPathComponent(fileName), contents: includeFiles ? .dataAndFiles : .data
            ))
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        do {
            var skipped: [LibraryBackupSkipped] = []
            var written = 0
            var notes = 0
            let totalBytes = max(1, includeFiles ? estimate.filesBytes : Int64(all.count))
            var doneBytes: Int64 = 0
            let gate = BackupProgressGate(progress)
            for (index, book) in all.enumerated() {
                try Task.checkCancellation()
                let detail = "Backing up \(index + 1) of \(all.count): \(book.title)"
                gate.send(.init(fraction: Double(doneBytes) / Double(totalBytes), detail: detail), step: index)
                let base = doneBytes
                // Bytes of a book's files as they are written, about every 1%.
                let counter = ByteCounter(step: max(1, totalBytes / 100))
                let report: @Sendable (Int64) -> Void = { bytes in
                    guard includeFiles, let done = counter.add(bytes) else { return }
                    let fraction = Double(min(totalBytes, base + done)) / Double(totalBytes)
                    Task { @MainActor in gate.send(LibraryBackupProgress(fraction: fraction, detail: detail), step: index) }
                }
                switch try await source(for: book, includeFiles: includeFiles) {
                case .failure(let reason):
                    skipped.append(reason)
                case .success(let item):
                    notes += item.notesLost
                    if let reason = item.note { skipped.append(reason) }
                    let guarded = item.guarded
                    defer { if guarded { alignment?.endBookFileOperation(for: book.id) } }
                    let source = item.source
                    do {
                        let omitted = try await offMain { try builder.value.add(source, progress: report) }
                        skipped += omitted.map { LibraryBackupSkipped(title: book.title, reason: $0) }
                        written += 1
                    } catch let skip as LibraryBackupSkipped {
                        skipped.append(skip)
                    }
                    doneBytes = base + (includeFiles
                        ? Self.size(of: source.ebookURL) + Self.size(of: source.audio?.url)
                        : 1)
                }
            }
            let settings = LibraryBackupSettings.export(from: defaults, canApplyCustomColors: Self.canApplyCustomColors)
            let version = SyncBackup.App.current
            gate.send(.init(fraction: 1, detail: "Finishing the backup…"), step: all.count)
            let staged = try await offMain {
                try builder.value.finish(settings: settings, createdAt: now, platform: version.platform.rawValue, appVersion: version.version)
            }
            return BackupResult(stagedURL: staged, fileName: fileName, books: written, notesNotBackedUp: notes, skipped: skipped)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if AudiobookFileError.isOutOfStorage(error) {
                throw LibraryBackupError.notEnoughSpace(needed: estimate.dataBytes + (includeFiles ? estimate.filesBytes : 0))
            }
            throw error
        }
    }

    /// Removes a finished backup's temporary folder.
    nonisolated static func discard(_ result: BackupResult) {
        try? FileManager.default.removeItem(at: result.stagedURL.deletingLastPathComponent())
    }

    static let ebookMissing = "its ebook file is missing on this device"
    static let busy = "it was busy with an audiobook or sync task, so its sync and audio were left out"

    private struct Gathered {
        let source: LibraryBackupBookSource
        let guarded: Bool
        let notesLost: Int
        let note: LibraryBackupSkipped?
    }

    /// One book's data, read under its file guard. When the guard is taken
    /// (an alignment is running), the notes and place are still saved and
    /// only the sync and audio are left out.
    private func source(for book: Book, includeFiles: Bool) async throws -> Result<Gathered, LibraryBackupSkipped> {
        guard let ebookURL = book.resolvedEbookURL else {
            return .failure(.init(title: book.title, reason: Self.ebookMissing))
        }
        let guarded = alignment?.beginBookFileOperation(for: book.id) ?? true
        var keepGuard = false
        defer { if guarded && !keepGuard { alignment?.endBookFileOperation(for: book.id) } }
        let segments: [TextSegment]
        do {
            segments = try await SyncBackupExporter.storedSegments(for: book)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failure(.init(title: book.title, reason: "its ebook could not be read"))
        }
        try Task.checkCancellation()
        guard book.modelContext != nil, !book.isDeleted else {
            return .failure(.init(title: book.title, reason: "it was removed during the backup"))
        }
        let audioURL = guarded ? book.resolvedAudiobookURL : nil
        var syncData: Data?
        if guarded, audioURL != nil, book.resolvedAlignmentMapURL != nil {
            syncData = try? await SyncBackupExporter.data(for: book, input: AlignmentInput(segments: segments))
        }
        try Task.checkCancellation()
        let syncAudio = syncData.flatMap { try? SyncBackup.decode($0).audio }
        let state = backupState(for: book, segments: segments, audioURL: audioURL)
        let originalName = state.audioOriginalName
        let shared = state.annotations
        var cover = book.coverImageData
        if let data = cover, LibraryBackupImage.format(of: data) == nil {
            let converted = downsampledCoverData(data)
            cover = LibraryBackupImage.format(of: converted) == nil ? nil : converted
        }
        let source = LibraryBackupBookSource(
            key: book.id.uuidString.lowercased(), title: book.title, author: book.author, addedAt: book.addedAt,
            lastReadAt: book.consolidatedProgress()?.lastReadAt, wordListSha256: SyncBackup.wordListSHA256(segments),
            ebookURL: ebookURL,
            audio: audioURL.map {
                .init(url: $0, sha256: syncAudio?.sha256, durationSeconds: book.totalDurationSeconds,
                      originalFileName: originalName ?? $0.lastPathComponent,
                      partsSha256: syncAudio?.partsSha256 ?? state.chapters?.validatedPartsSha256)
            },
            state: state, syncData: syncData, cover: cover
        )
        keepGuard = guarded
        return .success(Gathered(
            source: source, guarded: guarded, notesLost: book.annotations.count - shared.count,
            note: guarded || book.resolvedAudiobookURL == nil ? nil : .init(title: book.title, reason: Self.busy)
        ))
    }

    /// Section 9: before any media is copied, the library's states plus
    /// about 1 KiB per book for its manifest entry must fit the readers'
    /// total, or the backup is refused at once with the writer-limit text.
    private func checkDataTotal(of all: [Book]) async throws {
        guard all.count <= LibraryBackup.Limits.books else { throw LibraryBackupError.libraryTooBig }
        var total = Int64(all.count) * 1024
        for book in all {
            try Task.checkCancellation()
            guard let segments = try? await SyncBackupExporter.storedSegments(for: book),
                  book.modelContext != nil, !book.isDeleted else { continue }
            let size = Int64((try? backupState(for: book, segments: segments, audioURL: nil).encoded().count) ?? 0)
            // A book over the state limit is left out, so it does not count.
            if size <= LibraryBackup.Limits.state { total += size }
            guard total < dataTotalLimit else { throw LibraryBackupError.libraryTooBig }
        }
    }

    /// The book's notes, highlights, bookmarks and place as state.json holds them.
    private func backupState(for book: Book, segments: [TextSegment], audioURL: URL?) -> LibraryBackupState {
        let shared = Annotation.shared(book.annotations, segments: segments)
        let edits = Dictionary(book.annotations.map { ($0.exchangeID, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
        let audioDirectory = audioURL?.deletingLastPathComponent()
        let chapters = audioDirectory.flatMap { try? AudiobookChapters.load(from: AudiobookChapters.sidecar(in: $0)) }
        let converted = audioDirectory.flatMap { directory -> ConvertedAudiobookSource? in
            (try? Data(contentsOf: ConvertedAudiobookSource.sidecar(in: directory)))
                .flatMap { try? JSONDecoder().decode(ConvertedAudiobookSource.self, from: $0) }
        }
        return LibraryBackupState(
            annotations: shared.map { BackupAnnotation($0, updatedAt: edits[$0.id] ?? nil) },
            place: SyncBackupExporter.savedProgress(of: book, segments: segments),
            chapters: chapters, convertedSource: converted, audioOriginalName: audioURL.map(AudiobookSourceName.read(beside:))
        )
    }

    /// Records the date shown under the buttons.
    func recordBackup(at date: Date = .now) {
        defaults.set(WireDate.string(date), forKey: LibraryBackup.lastBackupKey)
    }

    var lastBackup: Date? {
        defaults.string(forKey: LibraryBackup.lastBackupKey).flatMap(WireDate.parse)
    }

    // MARK: - Restore

    struct Preview {
        let url: URL
        let reader: BackupHandle<LibraryBackupReader>
        /// Backup book key to the local book's id.
        let matches: [String: UUID]
        let books: Int
        let alreadyHere: Int
        let needFiles: Int
        let settingsIncluded: Bool
        let placesDiffer: Int
        let malformed: [LibraryBackupSkipped]
        let createdAt: Date

        var summaryLines: [String] {
            var lines = [books == 1 ? "1 book in this backup." : "\(books) books in this backup."]
            if alreadyHere > 0 { lines.append(alreadyHere == 1 ? "1 is already here." : "\(alreadyHere) are already here.") }
            if needFiles > 0 {
                lines.append(needFiles == 1
                    ? "1 book needs its files. Its notes and place wait until you import it."
                    : "\(needFiles) books need their files. Their notes and places wait until you import them.")
            }
            lines.append(settingsIncluded ? "Includes settings and themes." : "No settings in this backup.")
            return lines
        }
    }

    /// Opens and checks the file, then matches its books to this library.
    /// Nothing is written.
    func preview(_ url: URL, progress: @escaping (LibraryBackupProgress) -> Void) async throws -> Preview {
        progress(.init(fraction: 0, detail: "Checking the backup…"))
        let reader = try await offMain { BackupHandle(try LibraryBackupReader(url: url)) }
        let manifest = reader.value.manifest
        let all = books()
        var hashes: [UUID: String] = [:]
        for (index, book) in all.enumerated() {
            try Task.checkCancellation()
            progress(.init(fraction: 0.5 * Double(index) / Double(max(1, all.count)), detail: "Looking for books already here…"))
            if let ebook = book.resolvedEbookURL, let hash = try? await offMain({ try sha256(ofFileAt: ebook) }) {
                hashes[book.id] = hash
            }
        }
        let locals = all.map { book in
            LibraryBackupMerge.LocalBook(
                id: book.id.uuidString, title: book.title, author: book.author, ebookFileSha256: hashes[book.id],
                lastRead: book.consolidatedProgress()?.lastReadAt, addedAt: book.addedAt
            )
        }
        let ebooks = Dictionary(all.map { ($0.id.uuidString, $0.resolvedEbookURL) }, uniquingKeysWith: { first, _ in first })
        var parsed: [String: [TextSegment]] = [:]
        func segments(of id: String) async -> [TextSegment]? {
            if let known = parsed[id] { return known }
            guard let url = ebooks[id] ?? nil, let importer = EBookImporterRegistry.importer(for: url),
                  let found = try? await importer.importBook(from: url).segments else { return nil }
            parsed[id] = found
            return found
        }
        let matched = try await LibraryBackupMerge.match(manifest.books, local: locals) { local in
            await segments(of: local.id).map(SyncBackup.wordListSHA256)
        } progress: { done, total in
            progress(.init(fraction: 0.5 + 0.5 * Double(done) / Double(max(1, total)), detail: "Matching books…"))
        }
        let matches = matched.compactMapValues(UUID.init(uuidString:))
        var placesDiffer = 0
        let apply = LibraryBackupApply(modelContext: modelContext, alignment: alignment)
        for book in manifest.books {
            guard let id = matches[book.key], let local = all.first(where: { $0.id == id }),
                  let incoming = try? reader.value.state(for: book).place,
                  let localSegments = await segments(of: id.uuidString) else { continue }
            let decision = apply.placeDecision(
                for: local, segments: localSegments,
                sameWordList: SyncBackup.wordListSHA256(localSegments) == book.wordListSha256, incoming: incoming
            )
            if decision == .differ { placesDiffer += 1 }
        }
        let missing = manifest.books.filter { matches[$0.key] == nil }
        return Preview(
            url: url, reader: reader, matches: matches, books: manifest.books.count + manifest.malformedBooks.count,
            alreadyHere: manifest.books.count - missing.count,
            needFiles: missing.filter { $0.files?.ebook == nil }.count,
            settingsIncluded: manifest.settingsIncluded, placesDiffer: placesDiffer,
            malformed: manifest.malformedBooks, createdAt: manifest.createdAt
        )
    }

    /// The end summary, in FORMAT.md section 13's words and order.
    struct Report: Equatable {
        var restored = 0
        /// Books whose ebook is not here.
        var waitingForFiles = 0
        /// Books here whose sync waits for their audio. They count as restored.
        var waitingForAudio = 0
        var settings: Bool?
        var settingsReason: String?
        var notesNotRestored = 0
        var keptLocalSync: [String] = []
        var skipped: [LibraryBackupSkipped] = []

        var lines: [String] {
            var lines = [restored == 1 ? "Restored 1 book." : "Restored \(restored) books."]
            if waitingForFiles > 0 { lines.append("\(waitingForFiles) waiting for their files.") }
            if waitingForAudio > 0 { lines.append("\(waitingForAudio) here waiting for their audio.") }
            switch settings {
            case true?: lines.append("Settings and themes restored.")
            // Switched off: no settings line at all (section 13).
            case false?: if let settingsReason { lines.append("Settings and themes not restored: \(settingsReason).") }
            case nil: break
            }
            if notesNotRestored > 0 {
                lines.append(notesNotRestored == 1 ? "1 note could not be restored." : "\(notesNotRestored) notes could not be restored.")
            }
            lines += keptLocalSync.map { "\($0): \(LibraryBackupApply.keptThisDevicesSync)" }
            lines += skipped.map { "\($0.title): \($0.reason)" }
            return lines
        }
    }

    /// Merges the backup into this library. It never deletes, and one
    /// book's failure never stops the rest.
    func restore(
        _ preview: Preview, restoreSettings: Bool, placesChoice: LibraryBackupMerge.PlacesChoice,
        now: Date = .now, progress: @escaping (LibraryBackupProgress) -> Void
    ) async throws -> Report {
        let reader = preview.reader
        let manifest = reader.value.manifest
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if let free = Self.freeSpace(at: support) {
            let files = reader.value.hasFiles ? manifest.filesBytes : 0
            let (total, overflow) = manifest.dataBytes.addingReportingOverflow(files)
            let needed = LibraryBackupBuilder.requiredSpace(for: overflow ? .max : total, temporaryCopy: false)
            if free < needed { throw LibraryBackupError.notEnoughSpace(needed: needed) }
        }
        var report = Report()
        report.skipped = preview.malformed
        let apply = LibraryBackupApply(modelContext: modelContext, alignment: alignment)
        let workspace = workspaceRoot
            .appendingPathComponent("LibraryRestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        for (index, book) in manifest.books.enumerated() {
            try Task.checkCancellation()
            progress(.init(fraction: Double(index) / Double(max(1, manifest.books.count)),
                           detail: "Restoring \(index + 1) of \(manifest.books.count): \(book.title)"))
            // The book's extracted media goes as soon as the book is done,
            // so the staged copies never add up across the library.
            defer { Self.releaseStaged(book, in: workspace) }
            do {
                let outcome = try await restoreBook(
                    book, preview: preview, placesChoice: placesChoice, apply: apply, workspace: workspace, now: now
                )
                switch outcome {
                case .restored(let waitingForAudio, let keptLocal, let note, let unplaced):
                    report.restored += 1
                    if waitingForAudio { report.waitingForAudio += 1 }
                    if keptLocal { report.keptLocalSync.append(book.title) }
                    report.notesNotRestored += unplaced
                    if let note { report.skipped.append(note) }
                case .waiting(let note):
                    report.waitingForFiles += 1
                    if let note { report.skipped.append(note) }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let skipped as LibraryBackupSkipped {
                report.skipped.append(.init(title: book.title, reason: skipped.reason))
            } catch {
                report.skipped.append(.init(title: book.title, reason: error.localizedDescription))
            }
        }

        if preview.settingsIncluded {
            if restoreSettings {
                do {
                    if let file = try reader.value.settings() {
                        LibraryBackupSettings.apply(file, to: defaults, canApplyCustomColors: Self.canApplyCustomColors)
                        // A book already loaded plays at the restored rate now.
                        if file.values["playback.rate"] != nil, let rate = defaults.object(forKey: AppSettings.playbackRateKey) as? Double {
                            audio?.engine.setRate(Float(rate))
                        }
                    }
                    report.settings = true
                } catch {
                    report.settings = false
                    report.settingsReason = "could not be read"
                }
            } else {
                // T1: off means settings.json is not even read.
                report.settings = false
            }
        }
        progress(.init(fraction: 1, detail: "Done"))
        return report
    }

    nonisolated static func releaseStaged(_ book: LibraryBackupBook, in workspace: URL) {
        for name in [book.key, "\(book.key)-audio"] {
            try? FileManager.default.removeItem(at: workspace.appendingPathComponent(name, isDirectory: true))
        }
    }

    private enum BookOutcome {
        case restored(waitingForAudio: Bool, keptLocal: Bool, note: LibraryBackupSkipped?, unplaced: Int = 0)
        case waiting(note: LibraryBackupSkipped?)
    }

    private func restoreBook(
        _ book: LibraryBackupBook, preview: Preview, placesChoice: LibraryBackupMerge.PlacesChoice,
        apply: LibraryBackupApply, workspace: URL, now: Date
    ) async throws -> BookOutcome {
        let reader = preview.reader
        let parts = try await offMain { () throws -> (LibraryBackupState, SyncBackup?, Data?, LibraryBackupSkipped?, Data?) in
            let state = try reader.value.state(for: book)
            var sync: (data: Data, backup: SyncBackup)?
            var note: LibraryBackupSkipped?
            do {
                sync = try reader.value.sync(for: book)
            } catch let skipped as LibraryBackupSkipped {
                note = skipped
            } catch {
                note = .init(title: book.title, reason: LibraryBackupReader.Reason.syncDamaged)
            }
            return (state, sync?.backup, sync?.data, note, reader.value.cover(for: book))
        }
        let (state, sync, syncData, cover) = (parts.0, parts.1, parts.2, parts.4)
        var syncNote = parts.3

        var local = preview.matches[book.key].flatMap(modelContext.book(withID:))
        var imported = false
        if local == nil, reader.value.hasFiles, book.files?.ebook != nil {
            do {
                local = try await importFromArchive(book, reader: reader, cover: cover, workspace: workspace)
                imported = true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let reason = (error as? LibraryBackupSkipped)?.reason ?? "its book could not be imported"
                try savePending(book, state: state, sync: syncData, cover: cover, stage: .waitingForEbook,
                                bookID: nil, placesChoice: placesChoice, reason: reason, createdAt: preview.createdAt)
                return .waiting(note: .init(title: book.title, reason: reason + ", so it waits for its files"))
            }
        }
        guard let local else {
            try savePending(book, state: state, sync: syncData, cover: cover, stage: .waitingForEbook,
                            bookID: nil, placesChoice: placesChoice, reason: nil, createdAt: preview.createdAt)
            return .waiting(note: syncNote)
        }

        guard alignment?.beginBookFileOperation(for: local.id) ?? true else {
            throw LibraryBackupSkipped(title: book.title, reason: "it was busy with an audiobook or sync task. Restore again later")
        }
        defer { alignment?.endBookFileOperation(for: local.id) }
        guard let ebookURL = local.resolvedEbookURL, let importer = EBookImporterRegistry.importer(for: ebookURL) else {
            throw LibraryBackupSkipped(title: book.title, reason: Self.ebookMissing)
        }
        let segments = try await importer.importBook(from: ebookURL).segments
        let sameWordList = SyncBackup.wordListSHA256(segments) == book.wordListSha256
        let attachedAudio = local.resolvedAudiobookURL
        let merged = try apply.applyState(
            state, to: local, segments: segments, sameWordList: sameWordList, placesChoice: placesChoice,
            lastReadAt: imported ? book.lastReadAt : nil, newerPlaceWins: imported,
            verifyRecording: attachedAudio != nil && (sync != nil || book.audio != nil)
        )
        var restoredMap: AlignmentMap?
        if merged.placeTaken { audio?.beginLibraryPlaceRestore(for: local) }
        defer {
            if merged.placeTaken { audio?.endLibraryPlaceRestore(for: local, map: restoredMap) }
        }
        let unplaced = merged.unplaced
        if local.coverImageData == nil, let cover {
            local.coverImageData = downsampledCoverData(cover)
            try? modelContext.save()
        }

        // The state is committed. A later playhead failure leaves its word
        // in effect and must not interrupt sync cleanup or skip this book.
        func restorePosition(_ position: LibraryBackupApply.AudioPosition) {
            do {
                try apply.restoreAudioPosition(position, to: local)
            } catch {
                syncNote = syncNote ?? .init(title: book.title, reason: "its audio position could not be saved")
            }
        }

        // B5: audio from the archive only for a book that has none.
        var installedAudio = false
        if attachedAudio == nil, reader.value.hasFiles, book.files?.audio.isEmpty == false, let audio = book.audio {
            // The attach resets every audio offset: the position the merged
            // place left (taken from the backup or kept here) goes back after it.
            let keptAudio = apply.audioPosition(of: local)
            do {
                try await attachFromArchive(book, audio: audio, state: state, reader: reader, to: local, workspace: workspace)
                installedAudio = true
                if let keptAudio { restorePosition(keptAudio) }
                // Like any attach, an older sync waiting for this book applies
                // now, unless this backup brings its own (section 8). A sync
                // that cannot be read counts as brought: it failed for good,
                // so the older one is dropped, not applied ahead of it.
                if book.hasSync && sameWordList {
                    if sync == nil { forgetOlderWaitingSync(for: local) }
                } else {
                    _ = await LibraryBackupPending.afterAudioAttach(to: local, context: modelContext, alignment: alignment, store: pending)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                syncNote = syncNote ?? .init(title: book.title, reason: "its audiobook could not be restored")
            }
        }

        // A sync that was read goes on even when its audio could not be
        // attached: with no audio here it waits for one (S2).
        guard let sync else {
            if let position = merged.audioToVerify, let recording = book.audio, let attachedAudio {
                do {
                    if try await offMain({ try recording.matchesRecording(at: attachedAudio) }) {
                        restorePosition(position)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    syncNote = syncNote ?? .init(title: book.title, reason: "its audio position could not be verified")
                }
            }
            return .restored(waitingForAudio: false, keptLocal: false, note: syncNote, unplaced: unplaced)
        }
        guard sameWordList else {
            return .restored(waitingForAudio: false, keptLocal: false,
                             note: .init(title: book.title, reason: "its text differs here, so its place and sync were kept as they are"), unplaced: unplaced)
        }
        let (outcome, map) = await apply.applySync(sync, to: local, segments: segments)
        restoredMap = map
        // Reuse the sync's recording check to avoid hashing the audio twice.
        // A text-level failure also comes after the recording verified.
        if let position = merged.audioToVerify {
            switch outcome {
            case .applied, .keptLocal, .skipped: restorePosition(position)
            case .waitingForAudio, .failed, .none: break
            }
        }
        switch outcome {
        case .waitingForAudio(let reason):
            if let failed = keepWaiting(book, sync: syncData, bookID: local.id, reason: reason, placesChoice: placesChoice, preview: preview) {
                return .restored(waitingForAudio: false, keptLocal: false, note: failed, unplaced: unplaced)
            }
            return .restored(waitingForAudio: true, keptLocal: false, note: syncNote, unplaced: unplaced)
        case .keptLocal:
            if installedAudio { forgetOlderWaitingSync(for: local) }
            return .restored(waitingForAudio: false, keptLocal: true, note: syncNote, unplaced: unplaced)
        case .failed(let reason):
            // Kept so a later attach or restore can still apply it.
            if let failed = keepWaiting(book, sync: syncData, bookID: local.id, reason: reason, placesChoice: placesChoice, preview: preview) {
                return .restored(waitingForAudio: false, keptLocal: false, note: failed, unplaced: unplaced)
            }
            return .restored(waitingForAudio: true, keptLocal: false,
                             note: .init(title: book.title, reason: "its sync was not restored yet: \(reason)"), unplaced: unplaced)
        case .skipped(let reason):
            if installedAudio { forgetOlderWaitingSync(for: local) }
            return .restored(waitingForAudio: false, keptLocal: false,
                             note: .init(title: book.title, reason: "its sync was not restored: \(reason)"), unplaced: unplaced)
        case .applied:
            if installedAudio { forgetOlderWaitingSync(for: local) }
            return .restored(waitingForAudio: false, keptLocal: false, note: syncNote, unplaced: unplaced)
        case .none:
            return .restored(waitingForAudio: false, keptLocal: false, note: syncNote, unplaced: unplaced)
        }
    }

    /// Section 8: in a restore that installed this book's audio, once this
    /// backup's own sync was applied, kept local or found unusable, an older
    /// one waiting for its audio goes. Without that audio it stays.
    private func forgetOlderWaitingSync(for book: Book) {
        if let older = pending.waitingForAudio(bookID: book.id.uuidString) { pending.remove(older) }
    }

    /// The book's notes and place are merged already: a sync that cannot
    /// be kept waiting is a note on a restored book, never a skipped one.
    private func keepWaiting(
        _ book: LibraryBackupBook, sync: Data?, bookID: UUID, reason: String,
        placesChoice: LibraryBackupMerge.PlacesChoice, preview: Preview
    ) -> LibraryBackupSkipped? {
        do {
            try savePending(book, state: nil, sync: sync, cover: nil, stage: .waitingForAudio,
                            bookID: bookID.uuidString, placesChoice: placesChoice, reason: reason, createdAt: preview.createdAt)
            return nil
        } catch {
            if error as? LibraryBackupError == .pendingFromNewerVersion {
                return .init(title: book.title, reason: error.localizedDescription)
            }
            return .init(title: book.title, reason: "its sync could not be kept for later: \(error.localizedDescription)")
        }
    }

    private func savePending(
        _ book: LibraryBackupBook, state: LibraryBackupState?, sync: Data?, cover: Data?,
        stage: PendingBackupEntry.Stage, bookID: String?, placesChoice: LibraryBackupMerge.PlacesChoice, reason: String?,
        createdAt: Date
    ) throws {
        let entry = PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: createdAt, stage: stage, bookId: bookID,
            title: book.title,
            fingerprint: .init(
                wordListSha256: book.wordListSha256, ebookFileSha256: book.ebookFileSha256,
                ebookSourceSha256: book.ebookSourceSha256
            ),
            placesChoice: placesChoice, reason: reason
        )
        try pending.save(entry, state: state, syncData: sync, cover: cover)
    }

    /// B1 with files: the stored ebook through the normal import, then the
    /// manifest's title, author and date added.
    private func importFromArchive(
        _ book: LibraryBackupBook, reader: BackupHandle<LibraryBackupReader>, cover: Data?, workspace: URL
    ) async throws -> Book {
        let folder = workspace.appendingPathComponent(book.key, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ebook = folder.appendingPathComponent("book.\(book.ebookExtension)")
        try await offMain { try reader.value.extractEbook(of: book, to: ebook) }
        let imported = try await ImportService(modelContext: modelContext).importBook(from: ebook)
        imported.title = book.title
        imported.author = book.author
        if let addedAt = book.addedAt { imported.addedAt = addedAt }
        if imported.coverImageData == nil, let cover { imported.coverImageData = downsampledCoverData(cover) }
        try modelContext.save()
        return imported
    }

    /// B5: the archive's audio through the normal attach, then its sidecars.
    private func attachFromArchive(
        _ book: LibraryBackupBook, audio: LibraryBackupBook.Audio, state: LibraryBackupState,
        reader: BackupHandle<LibraryBackupReader>, to local: Book, workspace: URL
    ) async throws {
        let folder = workspace.appendingPathComponent("\(book.key)-audio", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("audio.\(audio.extension)")
        try await offMain { try reader.value.extractAudio(of: book, to: file) }
        try await ImportService(modelContext: modelContext).attachAudiobook([file], to: local) { _ in }
        if let stored = local.resolvedAudiobookURL {
            // A backup that does not name the file shows it as audiobook.<ext> (section 3).
            let name = audio.originalFileName.flatMap { $0.isEmpty ? nil : $0 } ?? "audiobook.\(audio.extension)"
            try await offMain { LibraryBackupApply.writeAudioSidecars(state, originalName: name, beside: stored) }
        }
    }
}
