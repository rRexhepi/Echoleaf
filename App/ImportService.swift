import Foundation
import AVFoundation
import SwiftData
import InkAndEchoCore

@MainActor
struct ImportService {
    let modelContext: ModelContext
    private static var activeAttachmentPreparations: Set<URL> = []

    /// Imports a book from a source URL. Supported formats route through
    /// `EBookImporterRegistry`: EPUB and MOBI/PRC/AZW (pure Swift parsers),
    /// PDF (PDFKit). The original file is copied into the app's Application
    /// Support directory under `book.<canonical-ext>` and re-parsed on every
    /// open, so adding a new format requires no schema changes.
    ///
    /// Calibre's `ebook-convert` was the prior PDF / AZW3 path on macOS but
    /// is dormant — App Sandbox blocks subprocess execution of arbitrary
    /// binaries, and Calibre's GPLv3 license is incompatible with App Store
    /// distribution. PDFKit replaces it for PDF; AZW3 / KF8 throw
    /// `unsupportedKF8` and prompt the user to convert externally.
    func importBook(from sourceURL: URL) async throws -> Book {
        let ext = sourceURL.pathExtension.lowercased()
        guard let storedExt = EBookImporterRegistry.storedExtension(forSource: ext),
              let importer = EBookImporterRegistry.importer(forExtension: ext) else {
            throw ImportServiceError.unsupportedFormat(ext)
        }

        // `.fileImporter` returns security-scoped URLs on iOS; reads
        // succeed only between start/stop calls. Without this, the
        // open + copy below fail with EPERM and the picker appears
        // to silently no-op.
        let needsScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if needsScope { sourceURL.stopAccessingSecurityScopedResource() } }

        let imported = try await importer.importBook(from: sourceURL)

        let bookID = UUID()
        let bookDir = try appStorageURL()
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: bookDir, withIntermediateDirectories: true)

        let storedURL = bookDir.appendingPathComponent("book.\(storedExt)")
        try await Self.copyOffMain(from: sourceURL, to: storedURL)

        let book = Book(
            id: bookID,
            title: imported.title,
            author: imported.author,
            coverImageData: imported.coverImageData.map { downsampledCoverData($0) },
            ebookFileURL: storedURL,
            audiobookFileURL: nil,
            alignmentMapURL: nil,
            totalDurationSeconds: 0,
            totalPages: imported.totalPages,
            addedAt: .now
        )
        modelContext.insert(book)
        try modelContext.save()
        // A library backup may be waiting for exactly this book.
        await LibraryBackupPending.afterImport(of: book, segments: imported.segments, context: modelContext)
        return book
    }

    /// Prepare the single file or the confirmed order of multiple parts in a
    /// private directory. Reading, conversion and cancellation all happen
    /// before the existing audiobook is replaced.
    func attachAudiobook(
        _ urls: [URL], to book: Book, onCommit: () -> Void = {}, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        do {
            try await prepareAndAttachAudiobook(urls, to: book, onCommit: onCommit, progress: progress)
        } catch {
            try Task.checkCancellation()
            if AudiobookFileError.isOutOfStorage(error) { throw AudiobookFileError.storageFull }
            throw error
        }
    }

    private func prepareAndAttachAudiobook(
        _ urls: [URL], to book: Book, onCommit: () -> Void, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let first = urls.first else { return }
        try urls.forEach(AudiobookFormat.validateExtension)
        try Task.checkCancellation()
        let bookDir = try bookDir(for: book)
        AudiobookAttachmentFiles.discardAbandonedPreparations(in: bookDir, keeping: Self.activeAttachmentPreparations)
        let staging = AudiobookAttachmentFiles.preparationDirectory(in: bookDir)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        Self.activeAttachmentPreparations.insert(staging)
        defer {
            try? FileManager.default.removeItem(at: staging)
            Self.activeAttachmentPreparations.remove(staging)
        }
        let scoped = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer {
            for (url, needsScope) in scoped where needsScope {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let multipart = urls.count > 1
        let needsConversion = urls.contains(where: AudiobookFormat.requiresConversion)
        let ext = multipart || needsConversion ? "m4a" : first.pathExtension.lowercased()
        let incoming = staging.appendingPathComponent("audio.\(ext)")
        var chapters: AudiobookChapters?
        var convertedSource: ConvertedAudiobookSource?
        if multipart {
            chapters = try await Self.mergeParts(urls, into: incoming, staging: staging, progress: progress)
        } else if needsConversion {
            convertedSource = try await Self.convertOgg(first, into: incoming, staging: staging, progress: progress)
        } else {
            try await Self.copyAudio(first, to: incoming)
            try await AudiobookFormat.checkProtection(of: AVURLAsset(url: incoming), reporting: first)
        }

        let duration = try await Task.detached {
            try AudiobookFormat.readableDuration(of: incoming, reporting: first)
        }.value
        guard book.modelContext != nil, !book.isDeleted else { throw ImportServiceError.missingEbook }
        try finalizeAttach(incoming, duration: duration, to: book, in: bookDir, staging: staging,
                           chapters: chapters, originalName: multipart ? nil : first.lastPathComponent,
                           convertedSource: convertedSource)
        // Stop any playhead still using the old file before another main actor
        // task can persist that position to the newly attached audiobook.
        onCommit()
    }

    /// Bundled demo trio (epub + m4b + PRE-BAKED alignment.json): the epub
    /// imports through the normal path, the audio attaches through the
    /// normal path, then the baked map drops in and `alignmentMapURL` is
    /// set directly (it's just a stored URL) — read-along is live seconds
    /// after "Try it", no model download, no align wait. The map was baked
    /// headless with the same importer + aligner against these exact
    /// files, so segment IDs and word indices match what the app derives
    /// when it re-parses the epub at open.
    func installDemoBook(epub: URL, audio: URL, alignment: URL) async throws -> Book {
        let book = try await importBook(from: epub)
        try await attachAudiobook([audio], to: book) { _ in }
        let mapURL = try bookDir(for: book).appendingPathComponent("alignment.json")
        try FileManager.default.copyItem(at: alignment, to: mapURL)
        book.alignmentMapURL = mapURL
        try modelContext.save()
        // The import may have found a library backup's entry for this book. The
        // demo's own audio and map stay, so the entry settles here.
        _ = await LibraryBackupPending.afterAudioAttach(to: book, context: modelContext, alignment: nil)
        return book
    }

    /// The parts in playback order: by track-number tag (ID3 `TRCK` /
    /// iTunes `trkn`) when every part carries a distinct one, otherwise
    /// Finder-style natural filename sort (zero-padding-proof).
    nonisolated static func resolvedPartOrder(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        var tracks: [URL: Int] = [:]
        for url in urls {
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            guard let metadata = try? await AVURLAsset(url: url).load(.metadata) else { continue }
            let items = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .id3MetadataTrackNumber)
                + AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .iTunesMetadataTrackNumber)
            for item in items {
                if let number = (try? await item.load(.numberValue)) ?? nil {
                    tracks[url] = number.intValue
                    break
                }
                // ID3 track tags are strings, routinely "3/12".
                if let string = (try? await item.load(.stringValue)) ?? nil,
                   let number = Int(string.prefix(while: \.isNumber)) {
                    tracks[url] = number
                    break
                }
            }
        }
        if tracks.count == urls.count, Set(tracks.values).count == urls.count {
            return urls.sorted { tracks[$0]! < tracks[$1]! }
        }
        return urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// One AAC m4a from the ordered parts via `AVMutableComposition` —
    /// re-encoding through the AppleM4A preset also irons out mixed source
    /// codecs and sample rates. Composition inserts are metadata work; the
    /// export is the long pole, so progress polls it and Task cancellation
    /// cancels it mid-flight. Nonisolated: sample-table reads during insert
    /// must not stall the main actor.
    private nonisolated static func mergeParts(
        _ urls: [URL],
        into outputURL: URL,
        staging: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> AudiobookChapters {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ImportServiceError.audioExportFailed
        }
        var chapters: [AudiobookChapters.Chapter] = []
        var partsSha256: [String] = []
        var cursor = CMTime.zero
        let preparationShare = urls.contains(where: AudiobookFormat.requiresConversion) ? 0.5 : 0.05
        for (index, source) in urls.enumerated() {
            try Task.checkCancellation()
            let sourceAsset = AVURLAsset(url: source)
            try await AudiobookFormat.checkProtection(of: sourceAsset)
            let asset: AVURLAsset
            if AudiobookFormat.requiresConversion(source) {
                let decoded = staging.appendingPathComponent("part-\(index).m4a")
                try await OggAudiobookConverter.convert(source, to: decoded, forStitching: true) { fraction in
                    progress(preparationShare * (Double(index) + fraction) / Double(urls.count))
                }
                asset = AVURLAsset(url: decoded)
            } else {
                asset = sourceAsset
            }
            do {
                let duration = try await asset.load(.duration)
                guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first,
                      duration.seconds.isFinite, duration.seconds > 0 else {
                    throw AudiobookFileError.unreadable(source.lastPathComponent)
                }
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceTrack, at: cursor)
                chapters.append(.init(title: await partTitle(for: sourceAsset, fallback: source), startSeconds: cursor.seconds))
                partsSha256.append(try sha256(ofFileAt: source))
                cursor = cursor + duration
            } catch {
                try Task.checkCancellation()
                throw AudiobookFileError.readFailure(error, source: source)
            }
            progress(preparationShare * Double(index + 1) / Double(urls.count))
        }

        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw ImportServiceError.audioExportFailed
        }
        session.outputURL = outputURL
        session.outputFileType = .m4a

        let box = ExportBox(session)
        let poll = Task.detached {
            while !Task.isCancelled {
                progress(preparationShare + (1 - preparationShare) * Double(box.session.progress))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { poll.cancel() }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { @Sendable in continuation.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }

        guard session.status == .completed else {
            try Task.checkCancellation()
            if let error = session.error, AudiobookFileError.isOutOfStorage(error) {
                throw AudiobookFileError.storageFull
            }
            throw ImportServiceError.audioExportFailed
        }
        return AudiobookChapters(chapters: chapters, partsSha256: partsSha256)
    }

    private nonisolated static func copyAudio(_ source: URL, to destination: URL) async throws {
        do {
            try await copyOffMain(from: source, to: destination)
        } catch {
            try Task.checkCancellation()
            if AudiobookFileError.isOutOfStorage(error) { throw AudiobookFileError.storageFull }
            throw AudiobookFileError.sourceUnavailable(source.lastPathComponent)
        }
    }

    private nonisolated static func convertOgg(
        _ source: URL, into incoming: URL, staging: URL, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> ConvertedAudiobookSource {
        let snapshot = staging.appendingPathComponent(source.lastPathComponent)
        try await copyAudio(source, to: snapshot)
        try await OggAudiobookConverter.convert(snapshot, to: incoming) { progress(0.95 * $0) }
        do {
            let converted = try ConvertedAudiobookSource(
                sourceSHA256: sha256(ofFileAt: snapshot), convertedSHA256: sha256(ofFileAt: incoming)
            )
            progress(1)
            return converted
        } catch {
            try Task.checkCancellation()
            throw AudiobookFileError.preparationFailure(error, source: source)
        }
    }

    private nonisolated static func partTitle(for asset: AVAsset, fallback url: URL) async -> String {
        if let metadata = try? await asset.load(.commonMetadata),
           let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierTitle).first,
           let title = (try? await item.load(.stringValue)) ?? nil,
           !title.isEmpty {
            return title
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// `AVAssetExportSession` isn't Sendable, but `progress`,
    /// `cancelExport()`, and `exportAsynchronously` are thread-safe; this box
    /// carries exactly those uses across the poll/cancellation boundaries.
    private final class ExportBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    private func finalizeAttach(
        _ incoming: URL, duration: Double, to book: Book, in bookDir: URL, staging: URL,
        chapters: AudiobookChapters?, originalName: String?, convertedSource: ConvertedAudiobookSource?
    ) throws {
        try Task.checkCancellation()
        let stored = bookDir.appendingPathComponent("audiobook.\(incoming.pathExtension)")
        let incomingChapters = AudiobookChapters.sidecar(in: staging)
        let incomingName = AudiobookSourceName.sidecar(in: staging)
        let incomingSource = ConvertedAudiobookSource.sidecar(in: staging)
        try chapters?.write(to: incomingChapters)
        try originalName?.write(to: incomingName, atomically: true, encoding: .utf8)
        try convertedSource?.write(to: incomingSource)

        try AudiobookAttachmentFiles.install(audio: incoming, at: stored, sidecars: [
            (nil, bookDir.appendingPathComponent("alignment.json")),
            (chapters == nil ? nil : incomingChapters, AudiobookChapters.sidecar(in: bookDir)),
            (originalName == nil ? nil : incomingName, AudiobookSourceName.sidecar(in: bookDir)),
            (convertedSource == nil ? nil : incomingSource, ConvertedAudiobookSource.sidecar(in: bookDir)),
        ]) {
            try book.commitAudiobookAttachment(at: stored, duration: duration, save: modelContext.save)
        }

        // Keep the old extension on disk until its replacement is committed.
        AudiobookAttachmentFiles.removeSupersededAudio(beside: stored)
    }

    private func bookDir(for book: Book) throws -> URL {
        guard let ebookURL = book.resolvedEbookURL else {
            throw ImportServiceError.missingEbook
        }
        return ebookURL.deletingLastPathComponent()
    }

    /// Removes a book and its on-disk files. Record first, files second: if
    /// the save fails, the book is still intact rather than a zombie row
    /// pointing at deleted files. The directory is derived from the book ID
    /// (not the ebook URL), so a book whose ebook copy failed but whose
    /// audio exists doesn't orphan its files forever.
    func deleteBook(_ book: Book) throws {
        let bookID = book.id
        modelContext.delete(book)
        try modelContext.save()
        ICloudSync.shared.removed(bookID, in: modelContext)
        UserDefaults.standard.removeObject(forKey: ReaderAudioRequest.offeredKey(for: bookID))
        let dir = try appStorageURL()
            .appendingPathComponent("Books", isDirectory: true)
            .appendingPathComponent(bookID.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// Byte copies happen off the main actor — a multi-hundred-MB m4b copy
    /// inline froze the UI for its full duration. The security-scoped access
    /// started by the caller is process-wide per URL, so it remains valid on
    /// the worker thread (the caller's `defer` stops it only after this
    /// returns). Same-volume moves/removals stay inline: they're metadata
    /// operations.
    private static func copyOffMain(from src: URL, to dst: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: src, to: dst)
        }.value
    }

    private func appStorageURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("InkAndEcho", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

enum ImportServiceError: LocalizedError {
    case unsupportedFormat(String)
    case missingEbook
    case audioExportFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return EBookImporterRegistry.unsupportedFormatMessage(for: ext)
        case .missingEbook:
            return "Book has no associated ebook file."
        case .audioExportFailed:
            return "These files couldn’t be combined into an audiobook."
        }
    }
}
