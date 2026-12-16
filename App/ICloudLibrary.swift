import Foundation
import InkAndEchoCore
import SwiftData

/// Detached values only. No SwiftData object crosses the main actor boundary.
/// The same snapshot is rechecked before installing anything downloaded.
struct CloudSnapshot: Equatable, Sendable {
    let id: UUID
    var info: CloudBook.Info
    let cover: Data?
    let paths: [String: URL]
    let ebook, audio: String?
    let duration: Double
    var notes: [String: CloudBook.Note] = [:]
    var page: CloudBook.Page?
    var playhead: CloudBook.Playhead?
    var lastRead, positionDate: Date?

    @MainActor
    init(_ book: Book) throws {
        id = book.id
        info = .init(title: book.title, author: book.author, pages: book.totalPages, added: book.addedAt)
        cover = book.coverImageData
        var files: [String: URL] = [:]
        ebook = book.ebookFileURL?.pathExtension.lowercased()
        audio = book.audiobookFileURL?.pathExtension.lowercased()
        if let ebook { files["book." + ebook] = book.resolvedEbookURL ?? book.ebookFileURL }
        if let audio { files["audiobook." + audio] = book.resolvedAudiobookURL ?? book.audiobookFileURL }
        files["alignment.json"] = book.resolvedAlignmentMapURL ?? book.alignmentMapURL
        paths = files
        duration = book.totalDurationSeconds
        for row in book.annotations where !row.isDeleted && row.modelContext != nil {
            notes[row.id.uuidString] = .init(start: row.cfiStart, end: row.cfiEnd, kind: row.kindRaw,
                                            color: row.colorRaw, note: row.note, created: row.createdAt,
                                            updated: row.updatedAt, sharedID: row.sharedID,
                                            quoteStart: row.quoteStart, quoteEnd: row.quoteEnd)
        }
        if let row = try book.savedProgressRows().first ?? book.progress {
            // A row created by playback alone has no text anchor. Likewise,
            // opening the reader is not an explicit seek to zero.
            if !row.currentCFI.isEmpty || row.firstWordIndex >= 0 || row.currentPageIndex > 0 || row.bookWordIndex != nil {
                page = .init(cfi: row.currentCFI, page: row.currentPageIndex, word: row.firstWordIndex,
                             globalWord: row.bookWordIndex, count: row.bookWordCount)
            }
            if let seconds = row.savedAudioSeconds {
                playhead = .init(seconds: seconds, recorded: row.audioPositionRecorded)
            }
            lastRead = row.lastReadAt
            positionDate = row.positionUpdatedAt
        }
    }

    var sources: [String: URL] {
        var result = paths
        if let audio, let directory = paths["audiobook." + audio]?.deletingLastPathComponent() {
            for name in CloudBook.Media.sidecars {
                let file = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: file.path) { result[name] = file }
            }
        }
        return result
    }

    func fingerprints() throws -> [String: CloudFingerprint] {
        try fingerprints(of: sources)
    }

    private func fingerprints(of files: [String: URL]) throws -> [String: CloudFingerprint] {
        var result: [String: CloudFingerprint] = [:]
        for (name, url) in files where FileManager.default.fileExists(atPath: url.path) {
            do { result[name] = try CloudFingerprint(url) }
            catch CocoaError.fileReadNoSuchFile { throw CloudIssue.changed }
        }
        return result
    }

    /// Compare with this installation's last observation, never with the
    /// incoming record. Otherwise an unchanged offline copy becomes an edit.
    func observe(previous: CloudObservation?, now: Date,
                 digest: (URL) throws -> CloudAsset = { try CloudAsset.stream(from: $0) }) throws -> CloudObservation {
        let old = previous?.record
        let files = sources
        let stats = try fingerprints(of: files)
        var media = CloudBook.Media(ebook: ebook, audio: audio, duration: duration, files: [:])
        for (name, source) in files {
            if paths[name] == nil && stats[name] == nil { throw CloudIssue.changed }
            if let cached = old?.media.value.files[name],
               stats[name] == nil || previous?.stats[name] == stats[name] {
                // Repair a missing local file from its last known digest.
                media.files[name] = cached
            } else {
                guard stats[name] != nil else { throw CloudIssue.invalid }
                do { media.files[name] = try digest(source) }
                catch CocoaError.fileReadNoSuchFile { throw CloudIssue.changed }
            }
        }
        // Only re-enumerate for validation, so a newly created sidecar
        // invalidates the entire snapshot instead of lacking a fingerprint.
        guard files == sources, try stats == fingerprints(of: files) else { throw CloudIssue.changed }
        var metadata = info
        metadata.cover = cover.map(CloudAsset.init)
        var annotations = old?.notes ?? [:]
        for key in Set(annotations.keys).union(notes.keys) {
            let note = notes[key]
            annotations[key] = .init(note, at: note?.updated ?? note?.created ?? now, previous: annotations[key])
        }
        let date = old == nil ? info.added : now
        let position = positionDate ?? lastRead ?? info.added
        let key = media.recording?.digest ?? ""
        var heads = old?.playheads ?? [:]
        if playhead != nil || heads[key] != nil {
            heads[key] = .init(playhead, at: playhead == nil ? now : position, previous: heads[key])
        }
        let record = CloudBook(
            id: id, info: .init(metadata, at: date, previous: old?.info, initial: old == nil),
            media: .init(media, at: date, previous: old?.media, initial: old == nil), notes: annotations,
            page: .init(page, at: page == nil ? .distantPast : position, previous: old?.page), playheads: heads,
            lastRead: lastRead, positionDate: positionDate
        )
        guard record.isValid else { throw CloudIssue.invalid }
        return CloudObservation(record: record, stats: stats)
    }
}

struct CloudObservation: Codable, Equatable, Sendable {
    let record: CloudBook
    let stats: [String: CloudFingerprint]
}

/// A complete, verified inbound change. Only changed files were staged.
/// SwiftData and the file replacements commit together without suspension.
struct CloudInstall: Sendable {
    let record: CloudBook
    let local: CloudObservation?
    let stage: URL
    let replacements: Set<String>
    let cover: Data?

    @MainActor
    func commit(in context: ModelContext, book existing: Book?, directory: URL) throws {
        let media = record.media.value
        let metadata = record.info.value
        let oldFiles = local?.record.media.value.files ?? [:]
        var retire = Set(oldFiles.keys).subtracting(media.files.keys).union(replacements)
        // A migration may have retained a source filename. Only retire
        // originals inside this book's own directory, never an external URL.
        if let existing {
            let paths = try CloudSnapshot(existing).paths
            let parent = directory.resolvingSymlinksInPath().standardizedFileURL.path
            for (key, url) in paths where retire.contains(key) &&
                url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == parent {
                retire.insert(url.lastPathComponent)
            }
        }
        let journal = CloudJournal(id: record.id, retire: retire, replacements: replacements)
        // A rollback below must never discard pending user changes.
        if context.hasChanges { try context.save() }
        do {
            try journal.install(in: directory, stage: stage)
            let book = existing ?? Book(id: record.id, title: metadata.title, author: metadata.author)
            if existing == nil { context.insert(book) }
            book.title = metadata.title
            book.author = metadata.author
            book.addedAt = metadata.added
            book.totalPages = metadata.pages
            book.coverImageData = cover
            book.totalDurationSeconds = media.duration
            // Legacy imports may use noncanonical filenames. Keep their
            // existing URLs unless we actually installed a replacement.
            if media.ebook == nil || replacements.contains(where: { $0.hasPrefix("book.") }) {
                book.ebookFileURL = media.ebook.map { directory.appendingPathComponent("book." + $0) }
            }
            if media.audio == nil || replacements.contains(where: { $0.hasPrefix("audiobook.") }) {
                book.audiobookFileURL = media.audio.map { directory.appendingPathComponent("audiobook." + $0) }
            }
            if media.files["alignment.json"] == nil || replacements.contains("alignment.json") {
                book.alignmentMapURL = media.files["alignment.json"].map { _ in directory.appendingPathComponent("alignment.json") }
            }
            try applyNotes(to: book, context: context)
            try applyProgress(to: book, context: context)
            try journal.prepare(CloudObservation(record: record, stats: CloudSnapshot(book).fingerprints()), stage: stage)
            try context.save()
        } catch {
            context.rollback()
            try journal.rollback(in: directory, stage: stage)
            throw error
        }
        try journal.finish(stage: stage)
    }

    @MainActor private func applyNotes(to book: Book, context: ModelContext) throws {
        var current: [UUID: Annotation] = [:]
        for row in book.annotations { current[row.id] = row }
        for (key, field) in record.notes {
            guard let id = UUID(uuidString: key) else { throw CloudIssue.invalid }
            guard let note = field.value else {
                if let old = current[id] { context.delete(old) }
                continue
            }
            let row: Annotation
            if let old = current[id] {
                row = old
            } else {
                // SwiftData's unique attribute would otherwise upsert a
                // matching annotation belonging to a different book.
                let query = FetchDescriptor<Annotation>(predicate: #Predicate { $0.id == id })
                guard try context.fetchCount(query) == 0 else { throw CloudIssue.invalid }
                row = Annotation(id: id, book: book, cfiStart: note.start, cfiEnd: note.end)
                context.insert(row)
            }
            row.cfiStart = note.start
            row.cfiEnd = note.end
            row.kindRaw = note.kind
            row.colorRaw = note.color
            row.note = note.note
            row.createdAt = note.created
            row.updatedAt = note.updated
            row.sharedID = note.sharedID
            row.quoteStart = note.quoteStart
            row.quoteEnd = note.quoteEnd
        }
    }

    @MainActor private func applyProgress(to book: Book, context: ModelContext) throws {
        guard let date = record.lastRead else { return }
        let rows = try book.savedProgressRows()
        let row = rows.first ?? book.progress ?? ReadingProgress(book: book)
        if row.modelContext == nil { context.insert(row) }
        book.progress = row
        for duplicate in rows.dropFirst() { context.delete(duplicate) }
        row.lastReadAt = date
        row.positionUpdatedAt = record.positionDate
        if let page = record.page.value {
            row.currentCFI = page.cfi
            row.currentPageIndex = page.page
            row.firstWordIndex = page.word
            row.bookWordIndex = page.globalWord
            row.bookWordCount = page.count
        }
        if local?.record.playhead != record.playhead {
            row.currentAudioSeconds = record.playhead?.value?.seconds ?? 0
            row.audioPositionRecorded = record.playhead?.value?.recorded
            // This flag is local. Protect the restored position from stale
            // Watch checkpoints and smart rewind without echoing a new edit.
            row.audioPositionIsImported = row.savedAudioSeconds == nil ? nil : true
        }
    }
}
