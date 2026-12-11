import Foundation
import Observation
import SwiftData
import InkAndEchoCore

struct BackupPlaceQuestion: Equatable {
    let bookID: UUID
    let revision: Int
    let place: SyncBackupPlace
    let title: String
}

struct BackupStartSnapshot {
    let isAtStart: Bool
    let saved: BackupSavedProgress?
}

/// The same fields are compared during a background restore and restored on
/// a failed save. Keeping their raw values preserves legacy nil flags.
struct BackupSavedProgress: Equatable {
    let segmentID: String
    let page: Int
    let word: Int
    let bookWord: Int?
    let wordCount: Int?
    let audio: Double
    let audioRecorded: Bool?
    let audioImported: Bool?
    let positionDate: Date?
    let lastRead: Date

    @MainActor init(_ progress: ReadingProgress) {
        segmentID = progress.currentCFI
        page = progress.currentPageIndex
        word = progress.firstWordIndex
        bookWord = progress.bookWordIndex
        wordCount = progress.bookWordCount
        audio = progress.currentAudioSeconds
        audioRecorded = progress.audioPositionRecorded
        audioImported = progress.audioPositionIsImported
        positionDate = progress.positionUpdatedAt
        lastRead = progress.lastReadAt
    }

    @MainActor func restore(to progress: ReadingProgress) {
        progress.currentCFI = segmentID
        progress.currentPageIndex = page
        progress.firstWordIndex = word
        progress.bookWordIndex = bookWord
        progress.bookWordCount = wordCount
        progress.currentAudioSeconds = audio
        progress.audioPositionRecorded = audioRecorded
        progress.audioPositionIsImported = audioImported
        progress.positionUpdatedAt = positionDate
        progress.lastReadAt = lastRead
    }
}

extension AlignmentService {
    func backupStartSnapshot(for book: Book, textIsAtStart: Bool, playerTime: Double?) throws -> BackupStartSnapshot {
        let progress = try latestProgress(for: book)
        return BackupStartSnapshot(
            isAtStart: textIsAtStart && SyncBackupPlace.audioIsAtStart(
                savedAudio: progress?.savedAudioSeconds, playerTime: playerTime
            ),
            saved: progress.map(BackupSavedProgress.init)
        )
    }

    /// TAKE uses the import's guard. Go There takes a fresh guard and checks
    /// the revision and reader there, before reading or writing progress.
    func goToBackupPlace(
        _ question: BackupPlaceQuestion, alignment: AlignmentCoordinator, isCurrentReader: () -> Bool,
        save: (() throws -> Void)? = nil
    ) -> ProgressRestoreResult {
        guard alignment.beginBookFileOperation(for: question.bookID) else { return .busy }
        defer { alignment.endBookFileOperation(for: question.bookID) }
        guard alignment.fileChangeRevision(for: question.bookID) == question.revision,
              let book = modelContext.book(withID: question.bookID), isCurrentReader() else { return .unchanged }
        return commitBackupPlace(question.place, to: book, save: save)
    }

    func commitBackupPlace(
        _ place: SyncBackupPlace, to book: Book, snapshot: BackupStartSnapshot? = nil,
        now: Date = .now, save: (() throws -> Void)? = nil
    ) -> ProgressRestoreResult {
        guard snapshot?.isAtStart != false, book.modelContext != nil, !book.isDeleted else { return .unchanged }
        do {
            let existing = try latestProgress(for: book)
            let previous = existing.map(BackupSavedProgress.init)
            if let snapshot {
                guard snapshot.saved == previous,
                      SyncBackupPlace.audioIsAtStart(savedAudio: existing?.savedAudioSeconds) else { return .unchanged }
            }

            let previousRelation = book.progress
            let progress = existing ?? ReadingProgress(book: book)
            if existing == nil { modelContext.insert(progress) }
            book.progress = progress
            progress.currentCFI = place.segmentID
            progress.currentPageIndex = 0
            progress.firstWordIndex = place.segmentWord
            progress.bookWordIndex = place.bookWord
            progress.bookWordCount = place.wordCount
            let stamp = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
            progress.positionUpdatedAt = stamp
            progress.lastReadAt = max(progress.lastReadAt, stamp)
            let seconds = place.clampedAudioSeconds(attachedDuration: book.totalDurationSeconds)
            if let seconds {
                progress.currentAudioSeconds = seconds
                progress.audioPositionRecorded = true
                progress.audioPositionIsImported = true
            }
            do {
                if let save { try save() }
                else { try modelContext.save() }
            } catch {
                previous?.restore(to: progress)
                book.progress = previousRelation
                if existing == nil { modelContext.delete(progress) }
                throw error
            }
            return .applied(place, audioSeconds: seconds)
        } catch {
            return .saveFailed(error.localizedDescription)
        }
    }

    /// The saved audio the decision reads, from the same row as the snapshot
    /// and the commit.
    func savedAudioSeconds(for book: Book) -> Double? {
        (try? latestProgress(for: book))??.savedAudioSeconds
    }

    private func latestProgress(for book: Book) throws -> ReadingProgress? {
        try book.savedProgressRows().first ?? book.progress
    }
}

/// What a restore needs from the reader that started it. The closures read
/// the reader's live state each time they run.
@MainActor
struct BackupRestoreHost {
    let book: Book
    let input: AlignmentInput
    let service: AlignmentService
    let alignment: AlignmentCoordinator
    let follow: FollowState
    var isVisible: () -> Bool
    /// Waits for pending pagination, turns and scroll seeks. False when the
    /// reader left or its geometry did not settle in time.
    var settleGeometry: () async -> Bool
    var savePlace: () -> Void
    var playerTime: () -> Double?
    var geometry: (SyncBackupPlace?) -> SyncBackupGeometry?
    var anchorWord: () -> Int
    var applyMap: (AlignmentMap, Int) async -> Void
    /// Moves the player, then the page, to a committed place. True when
    /// the page moves.
    var navigate: (AlignmentService.ProgressRestoreResult) -> Bool
    /// Loads the map until it matches the book's current file revision.
    var reloadUntilCurrent: () async -> Void
    var didRelease: () -> Void
}

/// Import Sync Backup's order of work (restore-place.md sections 2, 4.4
/// and 6) around one reader: the follow hold, the decision, and the
/// Go There / Stay Here question.
@MainActor @Observable
final class BackupRestoreSession {
    /// The Go There / Stay Here question while it shows.
    private(set) var question: BackupPlaceQuestion?

    /// Preflight 1.1: the book's file operation and the follow hold together.
    func begin(_ host: BackupRestoreHost) -> Bool {
        guard !host.follow.isRestoringBackup, host.alignment.beginBookFileOperation(for: host.book.id) else {
            return false
        }
        host.follow.beginBackupRestore()
        return true
    }

    /// Runs after `begin`. The file operation ends before this returns, so a
    /// question shows outside it. The hold stays while the question shows.
    func restore(from source: URL, host: BackupRestoreHost) async throws -> AlignmentService.BackupRestoreResult {
        var asked: BackupPlaceQuestion?
        defer { if asked == nil { release(host) } }
        let (restored, question) = try await run(source, host: host)
        if let question, host.isVisible() {
            asked = question
            self.question = question
        }
        return restored
    }

    /// Go There. Nil when the question no longer shows (a second tap, or it
    /// was dismissed); the commit checks the revision and reader itself.
    func goThere(_ asked: BackupPlaceQuestion, host: BackupRestoreHost) async -> AlignmentService.ProgressRestoreResult? {
        let result = host.service.goToBackupPlace(asked, alignment: host.alignment) {
            host.isVisible() && self.question == asked && host.book.id == asked.bookID
        }
        guard question == asked else { return nil }
        question = nil
        await navigate(result, host: host)
        // Another file operation can finish while the question shows.
        await host.reloadUntilCurrent()
        release(host)
        return result
    }

    /// Stay Here, Escape, or the reader closing.
    func dismiss(host: BackupRestoreHost) {
        guard question != nil else { return }
        question = nil
        release(host)
    }

    /// A changed sync revision dismisses the question as Stay Here (row 33).
    /// Returns the reload that ends the hold, or nil when nothing showed.
    func dismissIfStale(revision: Int, host: BackupRestoreHost) -> Task<Void, Never>? {
        guard let question, question.revision != revision else { return nil }
        self.question = nil
        return Task { @MainActor in
            await host.reloadUntilCurrent()
            release(host)
        }
    }

    private func run(
        _ source: URL, host: BackupRestoreHost
    ) async throws -> (AlignmentService.BackupRestoreResult, BackupPlaceQuestion?) {
        let bookID = host.book.id
        let service = host.service
        defer { host.alignment.endBookFileOperation(for: bookID) }
        let settled = await host.settleGeometry()
        host.savePlace()
        let snapshot = try? service.backupStartSnapshot(
            for: host.book, textIsAtStart: settled && host.isVisible() && host.geometry(nil)?.isAtStart == true,
            playerTime: host.playerTime()
        )
        var restored = try await service.importSyncBackup(
            from: source, for: host.book, input: host.input, alignment: host.alignment
        )
        guard let sync = restored.publishedSync else { return (restored, nil) }
        var live = false
        if host.isVisible() {
            await host.applyMap(sync.map, sync.revision)
            live = await host.settleGeometry()
        }
        guard let place = sync.place else { return (restored, nil) }
        if live, host.isVisible(), let geometry = host.geometry(place) {
            let decision = SyncBackupPlace.decide(
                place, geometry: geometry, localWord: host.anchorWord(),
                savedAudio: service.savedAudioSeconds(for: host.book), playerTime: host.playerTime()
            )
            switch decision {
            case .take:
                restored.progress = service.commitBackupPlace(place, to: host.book)
            case .ask(let title):
                return (restored, BackupPlaceQuestion(bookID: bookID, revision: sync.revision, place: place, title: title))
            case .keep, .none:
                break
            }
        } else if let snapshot, let book = service.modelContext.book(withID: bookID) {
            // Section 4.3: no live geometry, because the reader left or its
            // layout did not settle. Only an untouched start takes the place.
            restored.progress = service.commitBackupPlace(place, to: book, snapshot: snapshot)
        }
        await navigate(restored.progress, host: host)
        return (restored, nil)
    }

    private func navigate(_ result: AlignmentService.ProgressRestoreResult, host: BackupRestoreHost) async {
        guard host.navigate(result) else { return }
        _ = await host.settleGeometry()
        host.follow.isNavigatingBackup = false
    }

    /// Section 4.4: releasing never turns a page. Narration follows again
    /// only as it would after a manual turn.
    private func release(_ host: BackupRestoreHost) {
        host.follow.finishBackupRestore()
        host.didRelease()
    }
}

extension SyncBackupGeometry {
    /// Wl: the reader's resume anchor as a book word. The synthetic cover,
    /// which is not an alignment segment, is word 0 (row 3).
    static func anchorWord(chapterStart: Int?, isCover: Bool, pageWord: Int?) -> Int {
        guard let chapterStart, !isCover else { return 0 }
        return chapterStart + (pageWord ?? 0)
    }

    /// The book's first displayed segment: the synthetic cover when it shows.
    static func firstDisplayedSegmentID(cover: TextSegment?, segments: [TextSegment]) -> String? {
        cover?.id ?? segments.first?.id
    }
}

extension AudioCoordinator {
    func applyCommittedBackupAudio(_ result: AlignmentService.ProgressRestoreResult, for book: Book) {
        guard case .applied(_, let seconds?) = result else { return }
        applyBackupPlayhead(seconds, for: book)
    }
}
