import Foundation
import SwiftData
import InkAndEchoCore

/// One local transaction per writer, on the Books volume. Write the intent
/// before moving any originals and the incoming clocks before saving SwiftData.
/// Neither recovery nor finalization needs iCloud access or a live Task.
struct CloudJournal: Codable {
    let id: UUID
    let retire: Set<String>
    let replacements: Set<String>

    static func stage(in ledger: URL) -> URL { ledger.appendingPathComponent("Incoming", isDirectory: true) }

    func install(in directory: URL, stage: URL) throws {
        let fm = FileManager.default
        let backup = stage.appendingPathComponent("previous", isDirectory: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        // Verify that an absent staged file will unambiguously mean a move
        // completed, even if the process stops between two moves.
        guard replacements.allSatisfy({ fm.fileExists(atPath: stage.appendingPathComponent($0).path) }) else {
            throw CloudIssue.invalid
        }
        try JSONEncoder().encode(self).write(to: stage.appendingPathComponent("intent"), options: .atomic)
        for name in retire {
            let current = directory.appendingPathComponent(name)
            if fm.fileExists(atPath: current.path) {
                try fm.moveItem(at: current, to: backup.appendingPathComponent(name))
            }
        }
        for name in replacements {
            try fm.moveItem(at: stage.appendingPathComponent(name), to: directory.appendingPathComponent(name))
        }
    }

    func rollback(in directory: URL, stage: URL) throws {
        let fm = FileManager.default
        let backup = stage.appendingPathComponent("previous")
        guard fm.fileExists(atPath: stage.appendingPathComponent("intent").path) else { return }
        var failure: Error?
        // Move replacements back instead of deleting them. A second attempt
        // must never mistake an already restored original for a replacement.
        for name in replacements {
            let source = directory.appendingPathComponent(name)
            let staged = stage.appendingPathComponent(name)
            guard !fm.fileExists(atPath: staged.path), fm.fileExists(atPath: source.path) else { continue }
            do { try fm.moveItem(at: source, to: staged) }
            catch { if failure == nil { failure = error } }
        }
        for name in retire.sorted() {
            let saved = backup.appendingPathComponent(name)
            guard fm.fileExists(atPath: saved.path) else { continue }
            do { try fm.moveItem(at: saved, to: directory.appendingPathComponent(name)) }
            catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
        try clear(stage)
    }

    func prepare(_ observation: CloudObservation, stage: URL) throws {
        try JSONEncoder().encode(observation).write(to: stage.appendingPathComponent("ready"), options: .atomic)
    }

    func finish(stage: URL) throws {
        let fm = FileManager.default
        let committed = stage.appendingPathComponent("committed")
        if !fm.fileExists(atPath: committed.path) {
            try fm.moveItem(at: stage.appendingPathComponent("ready"), to: committed)
        }
        try Data(contentsOf: committed).write(to: stage.deletingLastPathComponent().appendingPathComponent(id.uuidString),
                                             options: .atomic)
        try clear(stage)
    }

    private func clear(_ stage: URL) throws {
        try FileManager.default.removeItem(at: stage.appendingPathComponent("intent"))
        try FileManager.default.removeItem(at: stage)
    }

    @MainActor
    static func recover(ledger: URL, books: URL, context: ModelContext) throws {
        let stage = stage(in: ledger)
        let fm = FileManager.default
        guard fm.fileExists(atPath: stage.path) else { return }
        let intent = stage.appendingPathComponent("intent")
        guard fm.fileExists(atPath: intent.path) else {
            // An interrupted download or cleanup. No originals are at risk.
            try fm.removeItem(at: stage)
            return
        }
        let journal = try JSONDecoder().decode(Self.self, from: Data(contentsOf: intent))
        guard journal.retire.union(journal.replacements).allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/")
        }) else { throw CloudIssue.invalid }
        let id = journal.id
        if fm.fileExists(atPath: stage.appendingPathComponent("committed").path) {
            return try journal.finish(stage: stage)
        }
        let ready = stage.appendingPathComponent("ready")
        if fm.fileExists(atPath: ready.path) {
            // A kill between context.save() and the committed rename is
            // ambiguous. Compare both the model and the installed inodes.
            let target = try JSONDecoder().decode(CloudObservation.self, from: Data(contentsOf: ready))
            guard target.record.id == id else { throw CloudIssue.invalid }
            let query = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
            if let book = try context.fetch(query).first {
                let snapshot = try CloudSnapshot(book)
                if try snapshot.fingerprints() == target.stats,
                   try snapshot.observe(previous: target, now: .now).record == target.record {
                    return try journal.finish(stage: stage)
                }
            }
        }
        try journal.rollback(in: books.appendingPathComponent(id.uuidString), stage: stage)
    }
}
