import AVFoundation
import CryptoKit
import Foundation

/// The per-book interchange file. Alignment uses the same JSON encoding as
/// alignment.json. The optional transcript and progress have portable encodings.
public struct SyncBackup: Codable, Sendable {
    public struct Restoration: Sendable {
        public let alignment: AlignmentMap
        public let transcriptCacheFailed: Bool
        public let progress: Progress?
        /// Nil when the backup carries none. Independent of the book hash.
        public let annotations: SharedAnnotationList?
        public let sameBook: Bool
    }

    public struct Progress: Codable, Sendable, Equatable {
        public let wordIndex: Int
        public let audioSeconds: Double?
        public let percent: Int
        public let updatedAt: Date

        public init(wordIndex: Int, audioSeconds: Double?, percent: Int, updatedAt: Date) {
            self.wordIndex = wordIndex
            self.audioSeconds = audioSeconds
            self.percent = percent
            self.updatedAt = updatedAt
        }

        private enum CodingKeys: String, CodingKey {
            case wordIndex, audioSeconds, percent, updatedAt
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            wordIndex = try values.decode(Int.self, forKey: .wordIndex)
            audioSeconds = try values.decode(Double?.self, forKey: .audioSeconds)
            percent = try values.decode(Int.self, forKey: .percent)
            let timestamp = try values.decode(String.self, forKey: .updatedAt)
            guard wordIndex >= 0, (0...100).contains(percent),
                  audioSeconds.map({ $0.isFinite && $0 >= 0 }) != false,
                  let date = WireDate.parse(timestamp) else {
                throw SyncBackupError.invalidProgress
            }
            updatedAt = date
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(wordIndex, forKey: .wordIndex)
            try values.encode(audioSeconds, forKey: .audioSeconds)
            try values.encode(percent, forKey: .percent)
            try values.encode(WireDate.string(updatedAt), forKey: .updatedAt)
        }

        /// Keep equal exported timestamps idempotent across devices and decoders.
        public func compareUpdatedAt(to localDate: Date) -> ComparisonResult {
            let incoming = WireDate.milliseconds(updatedAt)
            let local = WireDate.milliseconds(localDate)
            if incoming == local { return .orderedSame }
            return incoming < local ? .orderedAscending : .orderedDescending
        }
    }

    public enum Platform: String, Codable, Sendable {
        case ios, macos, android, linux, windows
    }

    public struct App: Codable, Sendable {
        public let platform: Platform
        public let version: String

        public init(platform: Platform, version: String) {
            self.platform = platform
            self.version = version
        }
    }

    public struct Audio: Codable, Sendable {
        public let sha256: String
        public let durationSeconds: Double
        public let originalFileName: String
        public let partsSha256: [String]?
    }

    public struct Book: Codable, Sendable {
        public let title: String
        public let author: String
        public let wordListSha256: String
    }

    struct Transcript: Codable, Sendable {
        let modelIdentifier: String
        let words: [Word]
    }

    struct Word: Codable, Sendable {
        let text: String
        let start: Double
        let end: Double

        init(_ word: AudioWord) {
            text = word.text
            start = max(0, word.startSeconds)
            end = max(start, word.endSeconds)
        }

        init(from decoder: any Decoder) throws {
            var values = try decoder.unkeyedContainer()
            text = try values.decode(String.self)
            start = try values.decode(Double.self)
            end = try values.decode(Double.self)
            guard values.isAtEnd, start.isFinite, end.isFinite, start >= 0, end >= start else {
                throw SyncBackupError.invalidTranscript
            }
        }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.unkeyedContainer()
            try values.encode(text)
            try values.encode(start)
            try values.encode(end)
        }

        var audioWord: AudioWord {
            AudioWord(text: text, startSeconds: start, endSeconds: end, confidence: 1)
        }
    }

    public let format: Int
    public let createdAt: Date
    public let app: App
    public let audio: Audio
    let transcript: Transcript?
    public let alignment: AlignmentMap
    public let book: Book
    public let progress: Progress?
    public let annotations: SharedAnnotationList?

    private enum CodingKeys: String, CodingKey {
        case format, createdAt, app, audio, transcript, alignment, book, progress, annotations
    }

    public static func make(
        app: App,
        audioURL: URL,
        durationSeconds: Double,
        originalFileName: String,
        partsSha256: [String]? = nil,
        alignment: AlignmentMap,
        title: String,
        author: String,
        input: AlignmentInput,
        progress: Progress? = nil,
        annotations: [SharedAnnotation] = []
    ) throws -> SyncBackup {
        try make(
            app: app, audioURL: audioURL, durationSeconds: durationSeconds, originalFileName: originalFileName,
            partsSha256: partsSha256, alignment: alignment, title: title, author: author, input: input,
            progress: progress, annotations: annotations, cache: TranscriptCache()
        )
    }

    static func make(
        app: App,
        audioURL: URL,
        durationSeconds: Double,
        originalFileName: String,
        partsSha256: [String]? = nil,
        alignment: AlignmentMap,
        title: String,
        author: String,
        input: AlignmentInput,
        progress: Progress? = nil,
        annotations: [SharedAnnotation] = [],
        cache: TranscriptCache
    ) throws -> SyncBackup {
        let digest = try sha256(ofFileAt: audioURL)
        let cached = cache.load(forAudioSHA256: digest, preferredModel: alignment.modelIdentifier)
        return SyncBackup(
            format: 1,
            createdAt: .now,
            app: app,
            audio: Audio(
                sha256: ConvertedAudiobookSource.originalDigest(beside: audioURL, matching: digest) ?? digest,
                durationSeconds: durationSeconds.isFinite ? max(0, durationSeconds) : 0,
                originalFileName: originalFileName,
                partsSha256: partsSha256.flatMap { AudiobookChapters.areValidPartHashes($0) ? $0 : nil }
            ),
            transcript: cached.map { Transcript(modelIdentifier: $0.model, words: $0.words.map(Word.init)) },
            alignment: alignment,
            book: Book(title: title, author: author, wordListSha256: wordListSHA256(input.segments)),
            progress: progress,
            annotations: annotations.isEmpty ? nil : SharedAnnotationList(annotations)
        )
    }

    public static func decode(_ data: Data) throws -> SyncBackup {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func fileName(for title: String) -> String {
        "\(fileStem(for: title)).inkecho-sync.json"
    }

    /// A book title made safe as a file name on every platform.
    public static func fileStem(for title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*")
        var name = ""
        var bytes = 0
        for character in title {
            let unsafe = character.unicodeScalars.contains { $0.value < 32 || $0.value == 127 || forbidden.contains($0) }
            let safe = unsafe ? "_" : String(character)
            bytes += safe.utf8.count
            guard bytes <= 180 else { break }
            name += safe
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let stem = name.split(separator: ".", maxSplits: 1).first?.uppercased() ?? ""
        let reserved = ["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        if reserved.contains(stem) { name = "_" + name }
        return name.isEmpty ? "Book" : name
    }

    public func restore(forAudioAt url: URL, input: AlignmentInput) throws -> Restoration {
        try restore(forAudioAt: url, input: input, cache: TranscriptCache())
    }

    func restore(forAudioAt url: URL, input: AlignmentInput, cache: TranscriptCache) throws -> Restoration {
        let digest = try verifiedAudioDigest(at: url)

        let audioWords = transcript?.words.map(\.audioWord) ?? []
        let sameBook = matchesBook(input.segments)
        let map = try restoredAlignment(for: input, audioWords: audioWords, sameBook: sameBook)
        try Task.checkCancellation()
        var transcriptCacheFailed = false
        if let transcript, !audioWords.isEmpty {
            guard let key = TranscriptCache.key(audioSHA256: digest, model: transcript.modelIdentifier) else {
                throw SyncBackupError.invalidTranscript
            }
            do {
                try cache.write(audioWords, key: key)
            } catch {
                transcriptCacheFailed = true
            }
        }
        return Restoration(
            alignment: map, transcriptCacheFailed: transcriptCacheFailed, progress: sameBook ? progress : nil,
            annotations: annotations.flatMap { $0.isEmpty ? nil : $0 }, sameBook: sameBook
        )
    }

    /// The attached file's digest once it is shown to be this backup's
    /// recording: the same file, its conversion, or its stitched parts.
    func verifiedAudioDigest(at url: URL) throws -> String {
        try Self.verifiedAudioDigest(at: url, audio: audio)
    }

    static func verifiedAudioDigest(at url: URL, audio: Audio) throws -> String {
        let digest = try sha256(ofFileAt: url)
        if digest != audio.sha256 {
            if audio.partsSha256 == nil,
               ConvertedAudiobookSource.originalDigest(beside: url, matching: digest) == audio.sha256 {
                // Older backups can lack a measured duration. Both file
                // digests still have to match the conversion's sidecar.
                if audio.durationSeconds > 0 { try verifyAudioDuration(at: url, audio: audio) }
            } else {
                try verifyMultipartAudio(at: url, audio: audio)
            }
        }
        return digest
    }

    private static func verifyMultipartAudio(at url: URL, audio: Audio) throws {
        let chaptersURL = AudiobookChapters.sidecar(in: url.deletingLastPathComponent())
        guard let backupParts = audio.partsSha256, audio.durationSeconds > 0,
              let chapters = try? AudiobookChapters.load(from: chaptersURL),
              chapters.chapters.count == backupParts.count else {
            throw SyncBackupError.audioMismatch
        }
        guard chapters.partsSha256 != nil else {
            throw SyncBackupError.legacyMultipartAudio
        }
        guard chapters.validatedPartsSha256 == backupParts else {
            throw SyncBackupError.audioMismatch
        }
        try verifyAudioDuration(at: url, audio: audio)
    }

    private static func verifyAudioDuration(at url: URL, audio: Audio) throws {
        guard audio.durationSeconds > 0, let file = try? AVAudioFile(forReading: url) else {
            throw SyncBackupError.audioMismatch
        }
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard duration.isFinite, duration > 0, abs(duration - audio.durationSeconds) < 1 else {
            throw SyncBackupError.audioMismatch
        }
    }

    private func restoredAlignment(for input: AlignmentInput, audioWords: [AudioWord], sameBook: Bool) throws -> AlignmentMap {
        var missingTranscriptError = SyncBackupError.bookMismatchWithoutTranscript
        if sameBook {
            do {
                try alignment.validateBackupAnchors(for: input)
                guard alignment.wordTimes.isEmpty else { return alignment }
                let dense = transcript.map {
                    WhisperAligner(modelIdentifier: $0.modelIdentifier)
                        .alignTranscript(audioWords, input: input).wordTimes
                } ?? []
                return alignment.withWordTimes(dense.isEmpty ? alignment.interpolateBackupWordTimes(for: input) : dense)
            } catch SyncBackupError.invalidAlignment {
                missingTranscriptError = .invalidAlignment
            }
        }
        guard let transcript, !audioWords.isEmpty else { throw missingTranscriptError }
        let map = WhisperAligner(modelIdentifier: transcript.modelIdentifier).alignTranscript(audioWords, input: input)
        guard !map.words.isEmpty else { throw SyncBackupError.unusableTranscript }
        return map
    }

    /// Whether the backup was made against exactly these words.
    public func matchesBook(_ segments: [TextSegment]) -> Bool {
        Self.wordListSHA256(segments) == book.wordListSha256
    }

    public static func wordListSHA256(_ segments: [TextSegment]) -> String {
        var hasher = SHA256()
        for segment in segments {
            // Hash the indexed tokens so differing parser or tokenizer output triggers a rebuild.
            let words = tokenizeWords(segment.text).joined(separator: " ")
            for string in [segment.id, words] {
                hasher.update(data: Data("\(string.utf8.count):".utf8))
                hasher.update(data: Data(string.utf8))
            }
        }
        return sha256Hex(hasher.finalize())
    }
}

extension SyncBackup {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        format = try values.decode(Int.self, forKey: .format)
        guard format == 1 else { throw SyncBackupError.unsupportedFormat(format) }
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        app = try values.decode(App.self, forKey: .app)
        audio = try values.decode(Audio.self, forKey: .audio)
        book = try values.decode(Book.self, forKey: .book)
        guard isSHA256Hex(audio.sha256), isSHA256Hex(book.wordListSha256),
              audio.durationSeconds.isFinite, audio.durationSeconds >= 0 else {
            throw SyncBackupError.invalidMetadata
        }
        if let parts = audio.partsSha256, !AudiobookChapters.areValidPartHashes(parts) {
            throw SyncBackupError.invalidMetadata
        }
        transcript = try values.decodeIfPresent(Transcript.self, forKey: .transcript)
        if let transcript, !TranscriptCache.isSafeModelIdentifier(transcript.modelIdentifier) {
            throw SyncBackupError.invalidTranscript
        }
        alignment = try values.decode(AlignmentMap.self, forKey: .alignment)
        progress = try values.decodeIfPresent(Progress.self, forKey: .progress)
        // A damaged annotations value never costs the user their sync.
        annotations = try? values.decodeIfPresent(SharedAnnotationList.self, forKey: .annotations)
    }
}

public enum SyncBackupError: LocalizedError, Equatable {
    case unsupportedFormat(Int)
    case invalidMetadata
    case invalidTranscript
    case invalidProgress
    case invalidAlignment
    case audioMismatch
    case legacyMultipartAudio
    case bookMismatchWithoutTranscript
    case unusableTranscript

    /// The recording matched and only the sync could not be rebuilt for this
    /// text, so highlights and notes can still be placed.
    public var leavesAnnotationsImportable: Bool {
        switch self {
        case .bookMismatchWithoutTranscript, .invalidAlignment, .unusableTranscript: true
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let version):
            return "This app does not support sync backup format \(version)."
        case .invalidMetadata:
            return "The sync backup has invalid audio or book information."
        case .invalidTranscript:
            return "The sync backup contains an invalid transcript."
        case .invalidProgress:
            return "The sync backup contains an invalid reading position."
        case .invalidAlignment:
            return "The sync backup contains invalid alignment data for this book."
        case .audioMismatch:
            return "This sync backup was made for a different audiobook file. Attach the original audiobook and try again."
        case .legacyMultipartAudio:
            return "This audiobook was joined from several files before backups could recognise it. Attach the parts again, then import the backup."
        case .bookMismatchWithoutTranscript:
            return "This ebook differs from the backup, and the backup has no transcript to rebuild its sync."
        case .unusableTranscript:
            return "The backup’s transcript could not be aligned to this ebook."
        }
    }
}
