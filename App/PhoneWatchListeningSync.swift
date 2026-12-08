#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore
import OSLog
import SwiftData

@MainActor
final class PhoneWatchListeningSync {
    private struct Checkpoint: Codable {
        let source: PhoneWatchAudioSource
        let sessionID: UUID
        let startedAt: Date
        let listenedAt: Date
        let seconds: TimeInterval
    }

    private struct Session {
        let bookID: UUID
        let source: PhoneWatchAudioSource
        let id: UUID
        let startedAt: Date
        var playing: Bool
    }

    private weak var audio: AudioCoordinator?
    private let context: ModelContext
    private let identities: PhoneWatchAudioIdentities
    private let pendingURL: URL
    private let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "WatchListening")
    private var ledger: WatchListeningLedger?
    private var pending: [UUID: Checkpoint]
    private var resolving: Set<UUID> = []
    private var session: Session?
    private var lastLocal: WatchListeningPosition?
    var didRecordCheckpoint: ((Bool) -> Void)?

    init(audio: AudioCoordinator, context: ModelContext, identities: PhoneWatchAudioIdentities, directory: URL) {
        self.audio = audio
        self.context = context
        self.identities = identities
        pendingURL = directory.appendingPathComponent("unhashed-checkpoints.json")
        pending = (try? JSONDecoder().decode([UUID: Checkpoint].self, from: Data(contentsOf: pendingURL))) ?? [:]
        do {
            ledger = try WatchListeningLedger(fileURL: directory.appendingPathComponent("listening.json"))
        } catch {
            logger.error("Opening watch listening history failed: \(error.localizedDescription, privacy: .private)")
        }
        audio.watchPlaybackCheckpoint = { [weak self] bookID, source, seconds, listenedAt, playing in
            self?.checkpoint(bookID: bookID, source: source, seconds: seconds, listenedAt: listenedAt, playing: playing)
        }
        for id in pending.keys { resolvePending(for: id) }
    }

    var pendingPositions: [WatchListeningPosition] { ledger?.pendingPositions ?? [] }

    func currentSource(for bookID: UUID) -> PhoneWatchAudioSource? {
        context.book(withID: bookID)?.resolvedAudiobookURL.flatMap(PhoneWatchAudioSource.init)
    }

    private func checkpoint(
        bookID: UUID, source: PhoneWatchAudioSource, seconds: TimeInterval, listenedAt: Date, playing: Bool
    ) {
        guard source.isCurrent(), seconds.isFinite, seconds >= 0 else { return }
        if session?.bookID != bookID || session?.source != source || (playing && session?.playing != true) {
            session = Session(bookID: bookID, source: source, id: UUID(), startedAt: listenedAt, playing: playing)
        }
        session?.playing = playing
        guard let session else { return }
        let checkpoint = Checkpoint(source: source, sessionID: session.id, startedAt: session.startedAt,
                                    listenedAt: listenedAt, seconds: seconds)
        if let identity = identities.cached(bookID: bookID, source: source) {
            if record(checkpoint, identity: identity) {
                if pending.removeValue(forKey: bookID) != nil { savePending() }
                didRecordCheckpoint?(!playing)
                return
            }
        }
        // A long legacy attachment may still be hashing when iOS suspends
        // the app. Preserve the original event until it can be identified.
        pending[bookID] = checkpoint
        savePending()
        resolvePending(for: bookID)
    }

    private func record(_ checkpoint: Checkpoint, identity: WatchAudioIdentity) -> Bool {
        do {
            guard let position = try ledger?.recordLocal(
                audio: identity, sessionID: checkpoint.sessionID, sessionStartedAt: checkpoint.startedAt,
                listenedAt: checkpoint.listenedAt, seconds: checkpoint.seconds
            ) else { return false }
            lastLocal = position
            if let winner = ledger?.position(for: identity), winner != position, winner.deviceID != ledger?.deviceID,
               let book = context.book(withID: identity.bookID) {
                try apply(winner, to: book, source: checkpoint.source)
            }
            return true
        } catch {
            logger.error("Recording watch listening history failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }

    private func resolvePending(for id: UUID) {
        guard !resolving.contains(id) else { return }
        guard let pendingCheckpoint = pending[id] else { return }
        guard let source = currentSource(for: id), source.signature == pendingCheckpoint.source.signature else {
            pending[id] = nil
            savePending()
            return
        }
        resolving.insert(id)
        Task { [weak self] in
            guard let self else { return }
            defer { resolving.remove(id) }
            do {
                let identity = try await identities.resolve(bookID: id, source: source)
                guard currentSource(for: id) == source, let latest = pending[id],
                      latest.source.signature == source.signature else { return }
                if record(latest, identity: identity) {
                    pending[id] = nil
                    savePending()
                    didRecordCheckpoint?(true)
                }
            } catch {
                logger.error("Resolving audiobook for a watch checkpoint failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func savePending() {
        do {
            try JSONEncoder().encode(pending).write(to: pendingURL, options: .atomic)
        } catch {
            logger.error("Saving unresolved watch progress failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func seed(for identity: WatchAudioIdentity, source: PhoneWatchAudioSource) -> WatchListeningPosition? {
        guard currentSource(for: identity.bookID) == source else { return nil }
        if let waiting = pending[identity.bookID], waiting.source.signature == source.signature,
           record(waiting, identity: identity) {
            pending[identity.bookID] = nil
            savePending()
        }
        if let known = ledger?.position(for: identity) { return known }
        // Books listened to before watch support already have a playhead.
        // Seed it with the saved time, never with the time of the transfer.
        guard let progress = context.book(withID: identity.bookID)?.progress,
              progress.currentAudioSeconds.isFinite, progress.currentAudioSeconds > 0 else { return nil }
        do {
            return try ledger?.recordLocal(
                audio: identity, sessionID: UUID(), sessionStartedAt: progress.lastReadAt,
                listenedAt: progress.lastReadAt, seconds: progress.currentAudioSeconds
            )
        } catch {
            logger.error("Saving previous audiobook progress failed: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    func acknowledge(_ acknowledgement: WatchListeningAcknowledgement) {
        do {
            _ = try ledger?.acknowledge(acknowledgement)
        } catch {
            logger.error("Saving a watch acknowledgement failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func receive(_ position: WatchListeningPosition) async -> WatchListeningAcknowledgement? {
        guard position.isValid, position.deviceID != ledger?.deviceID else { return nil }
        let bookID = position.audio.bookID
        let acknowledgement = WatchListeningAcknowledgement(position)
        do {
            // An absent attachment record or a verified different digest is
            // conclusive. A lookup or file read error can be temporary.
            var descriptor = FetchDescriptor<Book>(predicate: #Predicate<Book> { $0.id == bookID })
            descriptor.fetchLimit = 1
            guard let before = try context.fetch(descriptor).first, before.audiobookFileURL != nil else {
                return acknowledgement
            }
            guard let source = before.resolvedAudiobookURL.flatMap(PhoneWatchAudioSource.init) else { return nil }
            let identity = try await identities.resolve(bookID: bookID, source: source)
            guard currentSource(for: bookID) == source else { return nil }
            guard identity == position.audio else { return acknowledgement }
            guard let book = context.book(withID: bookID),
                  book.totalDurationSeconds <= 0 || position.seconds <= book.totalDurationSeconds + 1 else { return nil }
            let matchingCheckpoint = lastLocal?.audio == identity ? lastLocal?.seconds : nil
            if let settled = matchingCheckpoint ?? pending[bookID]?.seconds {
                audio?.settleWatchCheckpoint(bookID: bookID, source: source, after: settled)
            }
            if let waiting = pending[bookID], waiting.source.signature == source.signature {
                guard record(waiting, identity: identity) else { return nil }
                pending[bookID] = nil
                savePending()
            }
            guard try ledger?.merge(position, matching: identity) != nil else { return nil }
            // Retry the database write for duplicate events if an earlier save
            // failed after the durable ledger accepted the same checkpoint.
            if let winner = ledger?.position(for: identity), winner.deviceID != ledger?.deviceID {
                try apply(winner, to: book, source: source)
            }
            return acknowledgement
        } catch {
            logger.error("Applying watch progress failed: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    private func apply(_ position: WatchListeningPosition, to book: Book, source: PhoneWatchAudioSource) throws {
        let seconds = book.totalDurationSeconds > 0 ? min(position.seconds, book.totalDurationSeconds) : position.seconds
        let existing = book.progress
        if let existing, existing.audioPositionIsImported == true, let date = existing.savedPositionDate,
           position.listenedAt <= date { return }
        let progress = existing ?? ReadingProgress(book: book, lastReadAt: position.listenedAt)
        let oldAudio = (progress.currentAudioSeconds, progress.audioPositionRecorded, progress.audioPositionIsImported)
        let oldDates = (progress.lastReadAt, progress.positionUpdatedAt)
        let oldDate = oldDates.0
        let newDate = max(oldDate, position.listenedAt)
        if existing == nil || progress.savedAudioSeconds != seconds || oldDate != newDate {
            if existing == nil {
                context.insert(progress)
                book.progress = progress
            }
            if progress.savedAudioSeconds != seconds {
                progress.currentAudioSeconds = seconds
                progress.audioPositionRecorded = true
                progress.audioPositionIsImported = false
                progress.positionUpdatedAt = max(progress.savedPositionDate ?? position.listenedAt, position.listenedAt)
            } else if progress.positionUpdatedAt == nil {
                progress.positionUpdatedAt = oldDate
            }
            progress.lastReadAt = newDate
            do {
                try context.save()
            } catch {
                if existing == nil {
                    book.progress = nil
                    context.delete(progress)
                } else {
                    (progress.currentAudioSeconds, progress.audioPositionRecorded, progress.audioPositionIsImported) = oldAudio
                    (progress.lastReadAt, progress.positionUpdatedAt) = oldDates
                }
                throw error
            }
        }

        if session?.bookID == book.id { session = nil }
        audio?.applyWatchPlayhead(seconds, bookID: book.id, source: source)
    }
}
#endif
