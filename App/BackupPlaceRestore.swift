import Foundation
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

    private func latestProgress(for book: Book) throws -> ReadingProgress? {
        try book.savedProgressRows().first ?? book.progress
    }
}

extension AudioCoordinator {
    func applyCommittedBackupAudio(_ result: AlignmentService.ProgressRestoreResult, for book: Book) {
        guard case .applied(_, let seconds?) = result else { return }
        applyBackupPlayhead(seconds, for: book)
    }
}
