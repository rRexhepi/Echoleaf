import Foundation
import SwiftData
import InkAndEchoCore

/// Runs one reconciliation at a time. Never hold a SwiftData model, the
/// alignment lock or the main actor across a cloud file transfer.
@MainActor
final class ICloudEngine {
    let context: ModelContext
    let books: URL
    let defaults: UserDefaults
    let alignment: AlignmentCoordinator
    let audio: AudioCoordinator
    var launchSettings: [String: JSONValue]
    var readers: [UUID: UUID] = [:]
    var audioChanged: (UUID) -> Void = { _ in }

    init(context: ModelContext, books: URL, defaults: UserDefaults,
         alignment: AlignmentCoordinator, audio: AudioCoordinator) {
        self.context = context
        self.books = books
        self.defaults = defaults
        self.alignment = alignment
        self.audio = audio
        self.launchSettings = defaults === UserDefaults.standard ? ReaderPreferences.migration : [:]
    }

    private func removalKey(_ writer: UUID) -> String { "inkandecho.iCloud.removed." + writer.uuidString }

    func removed(_ id: UUID, writer: UUID) {
        let key = removalKey(writer)
        var pending = defaults.stringArray(forKey: key) ?? []
        pending.append(id.uuidString)
        defaults.set(pending, forKey: key)
    }

    private func pending(_ writer: UUID) -> Set<UUID> {
        Set((defaults.stringArray(forKey: removalKey(writer)) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func active(_ id: UUID) -> Bool {
        readers.values.contains(id) || (audio.loadedBookID == id && audio.engine.state == .playing)
    }

    private func blocked(_ id: UUID) -> Bool {
        !alignment.canBeginBookFileOperation(for: id) || LibraryBackupActivity.shared.hasWork
    }

    private func book(_ id: UUID) throws -> Book? {
        let query = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        return try context.fetch(query).first(where: { $0.isInLibrary })
    }

    struct Report {
        var error: String?
        var waiting = false
        var uploading = false
        var deferred = false

        mutating func record(_ failure: Error) throws {
            switch failure {
            case is CancellationError, CloudIssue.accountChanged: throw failure
            case CloudIssue.pending: waiting = true
            case CloudIssue.busy, CloudIssue.changed: deferred = true
            default: if error == nil { error = failure.localizedDescription }
            }
        }
    }

    func run(_ repo: CloudRepository, discovered: Set<String> = []) async throws -> Report {
        if LibraryBackupActivity.shared.hasWork { throw CloudIssue.busy }
        try CloudJournal.recover(ledger: repo.ledger, books: books, context: context)
        let listing = try await offMain { try repo.list(discovered) }
        var report = Report(error: listing.cloud.error, uploading: listing.cloud.uploading)
        do {
            let sent = try await syncSettings(repo, names: listing.settings)
            if sent && repo.drive.ubiquitous { report.uploading = true }
        } catch { try report.record(error) }

        let ids = try context.fetch(FetchDescriptor<Book>()).filter(\.isInLibrary).map(\.id)
        let removals = pending(repo.writer)
        let orphaned = listing.removed.filter { FileManager.default.fileExists(atPath: books.appendingPathComponent($0.uuidString).path) }
        let all = Set(ids).union(listing.groups.keys).union(removals).union(orphaned)
            .union(listing.removed.intersection(listing.assets.keys))
        for id in all.sorted(by: { $0.uuidString < $1.uuidString }) {
            try repo.drive.check()
            do {
                guard !blocked(id) else { throw CloudIssue.busy }
                if removals.contains(id) || listing.removed.contains(id) {
                    try await delete(id, requested: removals.contains(id), listing: listing, repo: repo)
                    if !listing.removed.contains(id) && repo.drive.ubiquitous { report.uploading = true }
                    continue
                }
                let snapshot = try book(id).map(CloudSnapshot.init)
                let deferInstall = active(id)
                let change = try await offMain {
                    try repo.prepare(id, snapshot: snapshot, names: listing.groups[id] ?? [], deferInstall: deferInstall)
                }
                if change.published && repo.drive.ubiquitous { report.uploading = true }
                if let issue = change.issue { try report.record(issue) }
                if change.deferred { report.deferred = true }
                if let install = change.install { try await apply(install, snapshot: snapshot, repo: repo) }
            } catch { try report.record(error) }
        }
        try repo.drive.check()
        return report
    }

    private func delete(_ id: UUID, requested: Bool, listing: CloudRepository.Listing,
                        repo: CloudRepository) async throws {
        let deleted = try await offMain { try repo.deletion(id, requested: requested, listing: listing) }
        try repo.drive.check()
        guard deleted else { return }
        if let book = try book(id) {
            guard !blocked(id), !active(id) else { throw CloudIssue.busy }
            if context.hasChanges { try context.save() }
            audio.unload(ifBookID: id)
            context.delete(book)
            do { try context.save() }
            catch { context.rollback(); throw error }
            defaults.removeObject(forKey: ReaderAudioRequest.offeredKey(for: id))
            alignment.alignmentFileChanged(for: id)
            audioChanged(id)
        }
        // A failed cleanup after a successful save must be retryable even
        // after the row and every remote asset have gone.
        let directory = books.appendingPathComponent(id.uuidString)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        let retired = try await offMain { try repo.retire(id, listing: listing) }
        if requested && retired && listing.removed.contains(id) {
            defaults.set(pending(repo.writer).subtracting([id]).map(\.uuidString), forKey: removalKey(repo.writer))
        }
    }

    private func apply(_ install: CloudInstall, snapshot: CloudSnapshot?, repo: CloudRepository) async throws {
        defer {
            // An unfinished journal owns all of its files until recovery.
            if !FileManager.default.fileExists(atPath: install.stage.appendingPathComponent("intent").path) {
                try? FileManager.default.removeItem(at: install.stage)
            }
        }
        let id = install.record.id
        try repo.drive.check()
        guard !active(id), !blocked(id), !pending(repo.writer).contains(id) else { throw CloudIssue.busy }
        let current = try book(id)
        guard try current.map(CloudSnapshot.init) == snapshot,
              try snapshot?.fingerprints() == install.local?.stats else { throw CloudIssue.changed }
        let changedMedia = install.local?.record.media.value != install.record.media.value || !install.replacements.isEmpty
        let changedAudio = install.local?.record.media.value.recording != install.record.media.value.recording
        if changedMedia || install.local?.record.playhead != install.record.playhead {
            audio.unload(ifBookID: id)
        }
        try install.commit(in: context, book: current, directory: books.appendingPathComponent(id.uuidString))
        if changedMedia { alignment.alignmentFileChanged(for: id) }
        if changedAudio { audioChanged(id) }
    }

    private var preferences: LibraryBackupSettingsFile {
        LibraryBackupSettings.export(from: defaults, canApplyCustomColors: LibraryBackupService.canApplyCustomColors)
    }

    private func syncSettings(_ repo: CloudRepository, names: Set<String>) async throws -> Bool {
        let initial = preferences
        let seeded = launchSettings
        let (local, settings, sent) = try await offMain { try repo.settings(initial, names: names, seeded: seeded) }
        launchSettings = [:]
        try repo.drive.check()
        guard local != settings else { return sent }
        let changes = settings.changes(from: local)
        guard preferences == initial else { throw CloudIssue.changed }
        if !changes.values.isEmpty || !changes.apple.isEmpty {
            guard !LibraryBackupActivity.shared.hasWork, readers.isEmpty, audio.engine.state != .playing else {
                throw CloudIssue.busy
            }
            let file = changes.file
            let pin = LibraryBackupSettings.themePin(for: file, in: defaults)
            try repo.save(CloudPreferences(local, observed: initial, pending: settings, themePin: pin), "preferences")
            if !file.values.isEmpty || file.platform.values.contains(where: { !$0.isEmpty }) {
                LibraryBackupSettings.apply(file, to: defaults, canApplyCustomColors: LibraryBackupService.canApplyCustomColors)
            }
            LibraryBackupSettings.resetSynced(Set(changes.values.filter { $0.value.value == nil }.keys),
                                              apple: Set(changes.apple.filter { $0.value.value == nil }.keys),
                                              in: defaults)
            if changes.values["playback.rate"] != nil {
                let rate = defaults.object(forKey: AppSettings.playbackRateKey) as? Double ?? 1
                audio.engine.setRate(Float(rate))
            }
        }
        try repo.saveLocal(CloudPreferences(settings, observed: preferences), "preferences")
        return sent
    }
}
