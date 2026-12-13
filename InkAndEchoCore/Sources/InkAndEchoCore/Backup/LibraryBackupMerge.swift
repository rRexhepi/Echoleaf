import Foundation

/// The restore's merge rules (section 7), free of storage so both a
/// restore and a pending entry apply them the same way. Nothing here
/// deletes.
public enum LibraryBackupMerge {
    // MARK: - Annotations (M1 to M3)

    /// One local item as the merge sees it.
    public struct LocalAnnotation: Sendable, Equatable {
        public let exchangeID: String
        public let kind: AnnotationKind
        public let color: AnnotationColor
        public let note: String?
        public let createdAt: Date
        public let updatedAt: Date?

        public init(exchangeID: String, kind: AnnotationKind, color: AnnotationColor, note: String?, createdAt: Date, updatedAt: Date?) {
            self.exchangeID = exchangeID
            self.kind = kind
            self.color = color
            self.note = note?.isEmpty == true ? nil : note
            self.createdAt = createdAt
            self.updatedAt = updatedAt
        }
    }

    /// M2: an incoming edit that replaces a local item's colour, note and kind.
    public struct FieldUpdate: Sendable, Equatable {
        public let exchangeID: String
        public let kind: AnnotationKind
        public let color: AnnotationColor
        public let note: String?
        public let updatedAt: Date
    }

    public struct AnnotationPlan: Sendable {
        public let updates: [FieldUpdate]
        /// New items, already placed in this text (M1), with their edit times.
        public let additions: [BackupAnnotation]
        public let summary: AnnotationImportSummary
    }

    /// M2 first (by id, newer edit wins, anchors stay local), then M1 for
    /// the rest through `AnnotationMerge.plan` as today.
    public static func planAnnotations(
        incoming: [BackupAnnotation], malformed: Int, local: [LocalAnnotation], localShared: [SharedAnnotation],
        segments: [TextSegment], sameBook: Bool
    ) -> AnnotationPlan {
        let byID = Dictionary(local.map { ($0.exchangeID, $0) }, uniquingKeysWith: { first, _ in first })
        var updates: [FieldUpdate] = []
        var updated = Set<String>()
        for item in incoming {
            guard let mine = byID[item.shared.id], !updated.contains(item.shared.id) else { continue }
            let theirs = WireDate.milliseconds(item.editedAt)
            let ours = WireDate.milliseconds(mine.updatedAt ?? mine.createdAt)
            if theirs > ours {
                updates.append(FieldUpdate(
                    exchangeID: mine.exchangeID, kind: item.shared.kind, color: item.shared.color,
                    note: item.shared.note, updatedAt: item.editedAt
                ))
                updated.insert(item.shared.id)
            }
        }
        // Ids already here are counted "already here" and never added again.
        let plan = AnnotationMerge.plan(
            SharedAnnotationList(incoming.map(\.shared), malformedCount: malformed),
            existing: localShared, existingIDs: Set(local.map(\.exchangeID)), segments: segments, sameBook: sameBook
        )
        let edits = Dictionary(incoming.map { ($0.shared.id, $0.updatedAt) }, uniquingKeysWith: { first, _ in first })
        return AnnotationPlan(
            updates: updates,
            additions: plan.additions.map { BackupAnnotation($0, updatedAt: edits[$0.id] ?? nil) },
            summary: plan.summary
        )
    }

    // MARK: - Place (P0 to P3)

    public enum PlacesChoice: String, Codable, Sendable, CaseIterable {
        case keepMine
        case useBackup
    }

    /// The local place, from stored data only.
    public struct LocalPlace: Sendable, Equatable {
        public let wordIndex: Int?
        public let audioSeconds: Double?
        /// A saved place the platform cannot put at an exact word (an older
        /// row) but that is known not to be the start of the book.
        public let pastStart: Bool

        public init(wordIndex: Int?, audioSeconds: Double?, pastStart: Bool = false) {
            self.wordIndex = wordIndex
            self.audioSeconds = audioSeconds
            self.pastStart = pastStart
        }
    }

    public enum PlaceDecision: Sendable, Equatable {
        /// P0: the texts differ, or the backup has no place.
        case skip
        /// P1: nothing here yet.
        case take
        /// P2: both differ. The restore-wide choice decides.
        case differ
        /// P3: the same place.
        case same

        public func takesBackup(_ choice: PlacesChoice) -> Bool {
            switch self {
            case .take: true
            case .differ: choice == .useBackup
            case .skip, .same: false
            }
        }
    }

    /// - Parameters:
    ///   - local: nil when the book has no saved progress.
    ///   - wordCount: the local text's word count, for clamping.
    public static func placeDecision(
        sameWordList: Bool, local: LocalPlace?, incoming: SyncBackup.Progress?, wordCount: Int
    ) -> PlaceDecision {
        guard sameWordList, let incoming else { return .skip }
        guard let local, local.pastStart || (local.wordIndex ?? 0) != 0 || (local.audioSeconds ?? 0) != 0 else { return .take }
        let limit = max(0, wordCount)
        let ours = min(max(0, local.wordIndex ?? 0), limit)
        let theirs = min(max(0, incoming.wordIndex), limit)
        return ours == theirs ? .same : .differ
    }

    // MARK: - Matching (section 4)

    public struct LocalBook: Sendable {
        public let id: String
        public let title: String
        public let author: String
        public let ebookFileSha256: String?
        /// The file the user picked, when the stored copy is a conversion.
        public let ebookSourceSha256: String?
        public let lastRead: Date?
        public let addedAt: Date

        public init(
            id: String, title: String, author: String, ebookFileSha256: String?, ebookSourceSha256: String? = nil,
            lastRead: Date?, addedAt: Date
        ) {
            self.id = id
            self.title = title
            self.author = author
            self.ebookFileSha256 = ebookFileSha256
            self.ebookSourceSha256 = ebookSourceSha256
            self.lastRead = lastRead
            self.addedAt = addedAt
        }

        var fileHashes: Set<String> { Set([ebookFileSha256, ebookSourceSha256].compactMap { $0 }) }
    }

    public static func normalized(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Each backup book's local match by key. `wordList` parses a local book
    /// on demand: it is asked only for books that pass the title and author
    /// prefilter, once each.
    public static func match(
        _ backup: [LibraryBackupBook], local: [LocalBook],
        isolation: isolated (any Actor)? = #isolation,
        wordList: (LocalBook) async throws -> String?,
        progress: (Int, Int) -> Void = { _, _ in }
    ) async throws -> [String: String] {
        var parsed: [String: String?] = [:]
        var result: [String: String] = [:]
        for (index, book) in backup.enumerated() {
            try Task.checkCancellation()
            // Step 1: either file hash of the backup book against either of a
            // local book (the stored copy, and the original a conversion came from).
            let hashes = Set([book.ebookFileSha256, book.ebookSourceSha256].compactMap { $0 })
            var candidates = hashes.isEmpty ? [] : local.filter { !$0.fileHashes.isDisjoint(with: hashes) }
            let title = normalized(book.title)
            let author = normalized(book.author)
            for other in local where !candidates.contains(where: { $0.id == other.id })
                && normalized(other.title) == title && normalized(other.author) == author {
                if parsed[other.id] == nil { parsed[other.id] = try await wordList(other) }
                if parsed[other.id] == book.wordListSha256 { candidates.append(other) }
            }
            if let best = pick(candidates) { result[book.key] = best.id }
            progress(index + 1, backup.count)
        }
        return result
    }

    /// The most recently read, then the earliest added.
    static func pick(_ candidates: [LocalBook]) -> LocalBook? {
        candidates.min { a, b in
            let left = a.lastRead ?? .distantPast
            let right = b.lastRead ?? .distantPast
            if left != right { return left > right }
            return a.addedAt < b.addedAt
        }
    }

    // MARK: - Pending state merge

    /// Two backups' states for the same book, combined by the same rules:
    /// newer edits win, nothing is removed, the place with the newer time.
    public static func combine(_ existing: LibraryBackupState, with incoming: LibraryBackupState) -> LibraryBackupState {
        var merged = existing
        var index = Dictionary(merged.annotations.enumerated().map { ($0.element.shared.id, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        var contents = Set(merged.annotations.map(ContentKey.init))
        for item in incoming.annotations {
            if let at = index[item.shared.id] {
                let mine = merged.annotations[at]
                if WireDate.milliseconds(item.editedAt) > WireDate.milliseconds(mine.editedAt) {
                    var replaced = mine
                    replaced.shared.kind = item.shared.kind
                    replaced.shared.color = item.shared.color
                    replaced.shared.note = item.shared.note
                    replaced.updatedAt = item.editedAt
                    merged.annotations[at] = replaced
                }
            } else if contents.insert(ContentKey(item)).inserted {
                index[item.shared.id] = merged.annotations.count
                merged.annotations.append(item)
            }
        }
        if let theirs = incoming.place,
           merged.place.map({ theirs.compareUpdatedAt(to: $0.updatedAt) == .orderedDescending }) ?? true {
            merged.place = theirs
        }
        merged.chapters = merged.chapters ?? incoming.chapters
        merged.convertedSource = merged.convertedSource ?? incoming.convertedSource
        merged.audioOriginalName = merged.audioOriginalName ?? incoming.audioOriginalName
        merged.malformedAnnotations = 0
        return merged
    }

    private struct ContentKey: Hashable {
        let kind: AnnotationKind
        let segmentId: String
        let paragraphIndex: Int
        let quoteStart: Int?
        let quoteEnd: Int?
        let note: String?

        init(_ item: BackupAnnotation) {
            kind = item.shared.kind
            segmentId = item.shared.segmentId
            paragraphIndex = item.shared.paragraphIndex
            quoteStart = item.shared.quoteStart
            quoteEnd = item.shared.quoteEnd
            note = item.shared.note
        }
    }
}

extension LibraryBackupBook.Audio {
    /// A place may have seconds even without a sync file. Check the
    /// manifest's recording with the same rules as a sync restore.
    public func matchesRecording(at url: URL) throws -> Bool {
        let audio = SyncBackup.Audio(sha256: sha256, durationSeconds: durationSeconds,
                                     originalFileName: originalFileName ?? "", partsSha256: partsSha256)
        do {
            _ = try SyncBackup.verifiedAudioDigest(at: url, audio: audio)
            return true
        } catch SyncBackupError.audioMismatch, SyncBackupError.legacyMultipartAudio {
            return false
        }
    }
}

extension SyncBackup {
    /// S3: this device keeps its own alignment. The backup's transcript goes
    /// into the cache only when it has none for this audio and model, and
    /// only once the attached audio is shown to be the backup's recording.
    /// True when the cache was written.
    public func cacheTranscriptIfMissing(forAudioAt url: URL) throws -> Bool {
        try cacheTranscriptIfMissing(forAudioAt: url, cache: TranscriptCache())
    }

    func cacheTranscriptIfMissing(forAudioAt url: URL, cache: TranscriptCache) throws -> Bool {
        let digest = try verifiedAudioDigest(at: url)
        guard let transcript, !transcript.words.isEmpty,
              let key = TranscriptCache.key(audioSHA256: digest, model: transcript.modelIdentifier),
              cache.load(key: key) == nil else { return false }
        // Only the cache write is best effort. A recording read error
        // above must reach the caller so the sync can stay waiting.
        do {
            try cache.write(transcript.words.map(\.audioWord), key: key)
            return true
        } catch {
            return false
        }
    }
}
