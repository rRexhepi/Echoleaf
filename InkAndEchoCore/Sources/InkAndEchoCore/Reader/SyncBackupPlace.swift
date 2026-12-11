import Foundation

/// A matched backup's proposed place, independent of its exported timestamp.
public struct SyncBackupPlace: Equatable, Sendable {
    public let segmentID: String
    public let segmentWord: Int
    public let bookWord: Int
    public let wordCount: Int
    public let audioSeconds: Double?
    public let backupDuration: Double
    public let chapter: String?

    public init?(progress: SyncBackup.Progress?, segments: [TextSegment], backupDuration: Double) {
        guard let progress else { return nil }
        var total = 0
        var chapterNumber = 0
        var target: (segment: TextSegment, word: Int, number: Int)?
        var last: (segment: TextSegment, word: Int, number: Int)?
        let word = max(0, progress.wordIndex)
        for segment in segments {
            let count = tokenizeWords(segment.text).count
            guard count > 0 else { continue }
            chapterNumber += 1
            if word >= total, word - total < count {
                target = (segment, word - total, chapterNumber)
            }
            last = (segment, count, chapterNumber)
            total += count
        }
        guard let target = target ?? last else { return nil }
        let title = target.segment.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        segmentID = target.segment.id
        segmentWord = target.word
        bookWord = min(word, total)
        wordCount = total
        audioSeconds = progress.audioSeconds
        self.backupDuration = backupDuration
        chapter = title.isEmpty ? (chapterNumber == 1 ? nil : "Chapter \(target.number)") : title
    }

    public func clampedAudioSeconds(attachedDuration: Double) -> Double? {
        guard let audioSeconds else { return nil }
        if attachedDuration.isFinite, attachedDuration > 0 { return min(audioSeconds, attachedDuration) }
        if backupDuration.isFinite, backupDuration > 0 { return min(audioSeconds, backupDuration) }
        return audioSeconds
    }

    public var restoredNotice: String { "Restored your place: \(description)." }

    private var description: String {
        let percent = ReadingProgress.percent(position: bookWord, total: wordCount) ?? 0
        return chapter.map { "\($0), \(percent)%" } ?? "\(percent)%"
    }

    public enum Decision: Equatable, Sendable {
        case none, take, keep, ask(String)
    }

    public static func decide(
        _ place: Self?, geometry: SyncBackupGeometry, localWord: Int, savedAudio: Double?, playerTime: Double?
    ) -> Decision {
        guard let place else { return .none }
        if geometry.isAtStart && audioIsAtStart(savedAudio: savedAudio, playerTime: playerTime) { return .take }
        if geometry.contains(place) { return .keep }
        let percent = ReadingProgress.percent(position: localWord, total: place.wordCount) ?? 0
        return .ask("This backup was at \(place.description). You are at \(percent)% here.")
    }

    public static func audioIsAtStart(savedAudio: Double?, playerTime: Double? = nil) -> Bool {
        (savedAudio ?? 0) == 0 && (playerTime ?? 0) == 0
    }
}

public enum SyncBackupGeometry: Equatable, Sendable {
    case pages(current: Int, count: Int, pairing: ReaderPagePairing?, target: Int?)
    case scroll(segmentID: String, isFirstSegment: Bool, segmentTop: Double?, height: Double, words: ClosedRange<Int>?)

    public var isAtStart: Bool {
        switch self {
        case let .pages(current, count, pairing, _):
            Self.visiblePages(current: current, count: count, pairing: pairing).contains(0)
        case let .scroll(_, isFirstSegment, top, height, _):
            isFirstSegment && height > 0 && (top.map { $0 > -height } ?? false)
        }
    }

    public func contains(_ place: SyncBackupPlace) -> Bool {
        switch self {
        case let .pages(current, count, pairing, target):
            guard let target else { return false }
            return Self.visiblePages(current: current, count: count, pairing: pairing).contains(target)
        case let .scroll(segmentID, _, _, _, words):
            return segmentID == place.segmentID && (words?.contains(place.segmentWord) ?? false)
        }
    }

    public static func visiblePages(current: Int, count: Int, pairing: ReaderPagePairing?) -> [Int] {
        guard (0..<count).contains(current) else { return [] }
        guard let pairing else { return [current] }
        let left = pairing.firstPage(in: pairing.spread(containing: current))
        return [left, left + 1].filter { (0..<count).contains($0) }
    }
}
