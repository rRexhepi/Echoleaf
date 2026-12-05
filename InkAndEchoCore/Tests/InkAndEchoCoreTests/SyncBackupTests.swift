import AVFoundation
import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Sync backup")
struct SyncBackupTests {
    private struct TokenizerFixture: Decodable {
        let text: String
        let words: [String]
    }

    private let androidModel = "sherpa-onnx-whisper-base.en-int8"
    private let input = AlignmentInput(segments: [
        TextSegment(id: "chapter-1", text: "Call me Ishmael."),
        TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
    ])

    @Test func readsAndRoundTripsSharedFixture() throws {
        let backup = try SyncBackup.decode(fixture())
        #expect(backup.format == 1)
        #expect(backup.app.platform == .ios)
        #expect(backup.app.version == "0.2.2")
        #expect(backup.audio.originalFileName == "Fixture.m4b")
        #expect(backup.audio.durationSeconds == 3.5)
        #expect(backup.book.wordListSha256 == SyncBackup.wordListSHA256(input.segments))
        #expect(backup.transcript?.words.map(\.text) == ["Call", "me", "Ishmael.", "Café", "déjà", "vu."])
        #expect(backup.alignment.wordTimes[1].starts == [1.75, 2.25, 2.75])
        #expect(backup.alignment.wordTimes[1].matchedFraction == 1)

        let encoded = try jsonObject(backup.encoded()) as NSDictionary
        let original = try jsonObject(fixture()) as NSDictionary
        #expect(encoded == original)
    }

    @Test func tokenizerMatchesFoundationAndSharedFixture() throws {
        let fixture = try JSONDecoder().decode(TokenizerFixture.self, from: self.fixture(named: "sync-backup-tokenizer"))
        let words = tokenizeWords(fixture.text)
        #expect(wordSeparators == CharacterSet.whitespacesAndNewlines)
        #expect(words == fixture.words)
        #expect(words.count == 3)
    }

    @Test func wordHashUsesTheAlignersIndexedTokens() throws {
        let normal = SyncBackup.wordListSHA256(input.segments)
        let varied = [input.segments[0], TextSegment(id: "appendix-🌿", text: "\tCafé  déjà\u{0085}vu.\r\n")]
        #expect(normal == SyncBackup.wordListSHA256(varied))
        for (id, text) in [
            ("appendix-🌿", "café déjà vu."),
            ("appendix-🌿", "Cafe\u{0301} déjà vu."),
            ("appendix-🌿", "Café\u{FEFF}déjà vu."),
            ("appendix-🌿", "Café déjà vu"),
            ("different-id", "Café déjà vu."),
        ] {
            #expect(normal != SyncBackup.wordListSHA256([input.segments[0], TextSegment(id: id, text: text)]))
        }
        #expect(normal != SyncBackup.wordListSHA256(Array(input.segments.reversed())))
    }

    @Test func refusesIncorrectAudioBeforeWritingCache() throws {
        let backup = try SyncBackup.decode(fixture())
        try withAudio(contents: "different audiobook") { audioURL, cache in
            #expect(throws: SyncBackupError.audioMismatch) {
                try backup.restore(forAudioAt: audioURL, input: self.input, cache: cache)
            }
            #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
        }
    }

    @Test func restoresDenseMapAndCachesTranscriptWithNeutralConfidence() throws {
        let backup = try SyncBackup.decode(fixture())
        try withAudio { audioURL, cache in
            #expect(try sha256(ofFileAt: audioURL) == backup.audio.sha256)
            let map = try backup.restore(forAudioAt: audioURL, input: input, cache: cache).alignment
            #expect(map.words == backup.alignment.words)
            #expect(map.sentences == backup.alignment.sentences)
            #expect(map.wordTimes == backup.alignment.wordTimes)
            let key = try #require(cache.key(forAudioAt: audioURL, model: "openai_whisper-base.en"))
            let words = try #require(cache.load(key: key))
            #expect(words[2].text == "Ishmael.")
            #expect(words[2].startSeconds == 0.75)
            #expect(words.allSatisfy { $0.confidence == 1 })
        }
    }

    @Test func restoresDartWrittenBackupWithDenseTiming() throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        #expect(backup.app.platform == .android)
        #expect(backup.audio.partsSha256 == nil)
        #expect(backup.alignment.words.map(\.audioIndex) == [-1, -1])
        #expect(backup.alignment.wordTimes.isEmpty)

        try withAudio { audioURL, cache in
            let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            #expect(!restored.transcriptCacheFailed)
            #expect(restored.alignment.words == backup.alignment.words)
            #expect(restored.alignment.sentences == backup.alignment.sentences)
            let timing = try #require(restored.alignment.wordTimes.first)
            #expect(timing.wordIndices == [0, 1, 2])
            #expect(timing.starts.last == 0.75)
            #expect(zip(timing.starts, timing.starts.dropFirst()).allSatisfy { $0 < $1 })
            let key = try #require(cache.key(forAudioAt: audioURL, model: androidModel))
            #expect(cache.load(key: key)?.first?.text == "Call")
        }
    }

    @Test func restoresMatchingOrderedPartsUnderOneSecondApart() throws {
        let backup = try SyncBackup.decode(fixture())
        let parts = try #require(backup.audio.partsSha256)
        try withAudio(duration: 4.25) { audioURL, cache in
            let digest = try sha256(ofFileAt: audioURL)
            #expect(digest != backup.audio.sha256)
            try writeChapters(beside: audioURL, parts: parts)

            let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            #expect(restored.alignment.wordTimes == backup.alignment.wordTimes)
            let key = try #require(TranscriptCache.key(audioSHA256: digest, model: WhisperAligner.defaultModel))
            #expect(cache.load(key: key)?.first?.text == "Call")
        }
    }

    @Test func rejectsReorderedPartsOrDurationsAtLeastOneSecondApart() throws {
        let backup = try SyncBackup.decode(fixture())
        let parts = try #require(backup.audio.partsSha256)
        for (duration, attachmentParts) in [(3.5, Array(parts.reversed())), (4.5, parts), (5.5, parts)] {
            try withAudio(duration: duration) { audioURL, cache in
                try writeChapters(beside: audioURL, parts: attachmentParts)
                #expect(throws: SyncBackupError.audioMismatch) {
                    try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
                }
                #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
            }
        }
    }

    @Test func legacyMultipartAttachmentRequiresReattachOnlyWhenMergedHashDiffers() throws {
        let backup = try SyncBackup.decode(fixture())
        try withAudio { audioURL, cache in
            try writeChapters(beside: audioURL, parts: nil)
            let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            #expect(restored.alignment.wordTimes == backup.alignment.wordTimes)
        }
        try withAudio(duration: 3.5) { audioURL, cache in
            try writeChapters(beside: audioURL, parts: nil)
            #expect(throws: SyncBackupError.legacyMultipartAudio) {
                try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            }
            #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
        }
    }

    @Test func rebuildsForChangedSegmentIDsFromTranscript() throws {
        let backup = try SyncBackup.decode(fixture())
        let changed = AlignmentInput(segments: [
            TextSegment(id: "chapter-new", text: input.segments[0].text), input.segments[1],
        ])
        try withAudio { audioURL, cache in
            let map = try backup.restore(forAudioAt: audioURL, input: changed, cache: cache).alignment
            #expect(map.words.first?.segmentId == "chapter-new")
            #expect(map.words.first?.startSeconds == 0.75)
            #expect(map.wordTimes.first?.wordIndices == [0, 1, 2])
        }
    }

    @Test func acceptsNullOrOmittedTranscriptForMatchingBookOnly() throws {
        for transcript in [nil, NSNull()] {
            let backup = try modifiedFixture { $0["transcript"] = transcript }
            #expect(backup.transcript == nil)
            let encoded = try jsonObject(backup.encoded())
            #expect(encoded["transcript"] == nil)
            try withAudio { audioURL, cache in
                let map = try backup.restore(forAudioAt: audioURL, input: input, cache: cache).alignment
                #expect(map.wordTimes == backup.alignment.wordTimes)
                #expect(throws: SyncBackupError.bookMismatchWithoutTranscript) {
                    try backup.restore(forAudioAt: audioURL, input: AlignmentInput(segments: []), cache: cache)
                }
                #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
            }
        }
    }

    @Test func sparseRestoreWithTranscriptKeepsAnchorsAndAddsDenseTimes() throws {
        let backup = try modifiedFixture { json in
            var alignment = try #require(json["alignment"] as? [String: Any])
            alignment.removeValue(forKey: "wordTimes")
            json["alignment"] = alignment
        }
        try withAudio { audioURL, cache in
            let map = try backup.restore(forAudioAt: audioURL, input: input, cache: cache).alignment
            #expect(map.words == backup.alignment.words)
            #expect(map.sentences == backup.alignment.sentences)
            #expect(map.createdAt == backup.alignment.createdAt)
            #expect(map.audioWordStarts == backup.alignment.audioWordStarts)
            #expect(map.wordTimes.first?.wordIndices == [0, 1, 2])
        }
    }

    @Test func sparseRestoreWithoutTranscriptUsesStoredTimes() throws {
        let backup = try modifiedFixture { json in
            json.removeValue(forKey: "transcript")
            var alignment = try #require(json["alignment"] as? [String: Any])
            var words = try #require(alignment["words"] as? [[String: Any]])
            words.insert([
                "segmentId": "chapter-1", "wordIndex": 0, "audioIndex": 0,
                "startSeconds": 0.25, "endSeconds": 0.5, "confidence": 1,
            ], at: 0)
            alignment["words"] = words
            alignment["audioWordStarts"] = [0.25, 0.55, 0.75, 1.75, 2.25, 2.75]
            alignment.removeValue(forKey: "wordTimes")
            json["alignment"] = alignment
        }
        try withAudio { audioURL, cache in
            let map = try backup.restore(forAudioAt: audioURL, input: input, cache: cache).alignment
            #expect(map.words == backup.alignment.words)
            #expect(map.sentences == backup.alignment.sentences)
            #expect(map.wordTimes.first?.wordIndices == [0, 1, 2])
            #expect(map.wordTimes.first?.starts == [0.25, 0.55, 0.75])
            #expect(map.roughSegmentIDs().contains("chapter-1"))
            #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
        }
    }

    @Test func rejectsUnusableTranscriptForChangedBookWithoutWritingCache() throws {
        let backup = try SyncBackup.decode(fixture())
        let changed = AlignmentInput(segments: [TextSegment(id: "other", text: "Unrelated content")])
        try withAudio { audioURL, cache in
            #expect(throws: SyncBackupError.unusableTranscript) {
                try backup.restore(forAudioAt: audioURL, input: changed, cache: cache)
            }
            #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
        }
    }

    @Test func rejectsUnsafeModelIdentifiers() throws {
        for model in ["../../outside", ".leading", "model/name", "model🙃"] {
            #expect(throws: SyncBackupError.invalidTranscript) {
                try modifiedFixture { json in
                    var transcript = try #require(json["transcript"] as? [String: Any])
                    transcript["modelIdentifier"] = model
                    json["transcript"] = transcript
                }
            }
        }
    }

    @Test func normalAlignmentUsesRestoredAndroidTranscriptWhenWhisperKitCacheIsMissing() throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        try withAudio { audioURL, cache in
            _ = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            let digest = try sha256(ofFileAt: audioURL)
            let aligner = WhisperAligner()
            let fallback = try #require(aligner.cachedTranscript(forAudioSHA256: digest, cache: cache, retranscribe: false))
            #expect(fallback.model == androidModel)
            #expect(fallback.words.first?.text == "Call")

            let appleKey = try #require(cache.key(forAudioAt: audioURL, model: WhisperAligner.defaultModel))
            try cache.write([AudioWord(text: "original", startSeconds: 0, endSeconds: 1, confidence: 1)], key: appleKey)
            let preferred = try #require(aligner.cachedTranscript(forAudioSHA256: digest, cache: cache, retranscribe: false))
            #expect(preferred.model == WhisperAligner.defaultModel)
            #expect(preferred.words.first?.text == "original")
        }
    }

    @Test func explicitRealignmentSkipsRestoredAndNativeTranscripts() throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        try withAudio { audioURL, cache in
            _ = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            let digest = try sha256(ofFileAt: audioURL)
            let aligner = WhisperAligner()
            #expect(aligner.cachedTranscript(forAudioSHA256: digest, cache: cache, retranscribe: true) == nil)

            let appleKey = try #require(cache.key(forAudioAt: audioURL, model: WhisperAligner.defaultModel))
            try cache.write([AudioWord(text: "original", startSeconds: 0, endSeconds: 1, confidence: 1)], key: appleKey)
            #expect(aligner.cachedTranscript(forAudioSHA256: digest, cache: cache, retranscribe: true) == nil)
        }
    }

    @Test func makeIncludesCachedTranscriptAndItsModelIdentifier() throws {
        let shared = try SyncBackup.decode(fixture())
        try withAudio { audioURL, cache in
            let key = try #require(cache.key(forAudioAt: audioURL, model: androidModel))
            try cache.write([AudioWord(text: "Ishmael", startSeconds: 0.75, endSeconds: 1.25, confidence: 0.9)], key: key)

            let backup = try SyncBackup.make(
                app: shared.app, audioURL: audioURL, durationSeconds: shared.audio.durationSeconds,
                originalFileName: shared.audio.originalFileName, partsSha256: shared.audio.partsSha256,
                alignment: shared.alignment, title: shared.book.title, author: shared.book.author,
                input: input, cache: cache
            )

            #expect(backup.audio.partsSha256 == shared.audio.partsSha256)
            #expect(backup.alignment.modelIdentifier == WhisperAligner.defaultModel)
            let transcript = try #require(backup.transcript)
            #expect(transcript.modelIdentifier == androidModel)
            #expect(transcript.words.map(\.text) == ["Ishmael"])
            #expect(transcript.words.map(\.start) == [0.75])
            #expect(transcript.words.map(\.end) == [1.25])
        }
    }

    @Test func rebuildsInvalidMatchingMapIfTranscriptIsAvailable() throws {
        for includeTranscript in [true, false] {
            let backup = try modifiedFixture { json in
                var alignment = try #require(json["alignment"] as? [String: Any])
                var words = try #require(alignment["words"] as? [[String: Any]])
                words[0]["wordIndex"] = 999
                alignment["words"] = words
                json["alignment"] = alignment
                if !includeTranscript { json.removeValue(forKey: "transcript") }
            }
            try withAudio { audioURL, cache in
                if includeTranscript {
                    let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
                    #expect(restored.alignment.words.first?.wordIndex == 2)
                } else {
                    #expect(throws: SyncBackupError.invalidAlignment) {
                        try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
                    }
                }
            }
        }
    }

    @Test func reportsCacheWriteFailureAndKeepsRestoredMap() throws {
        let backup = try SyncBackup.decode(fixture())
        try withAudio { audioURL, cache in
            try Data().write(to: cache.directory)

            let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)

            #expect(restored.transcriptCacheFailed)
            #expect(restored.alignment.wordTimes == backup.alignment.wordTimes)
        }
    }

    @Test func sanitizesExportFilename() {
        #expect(SyncBackup.fileName(for: "  Café: a / book? . ") == "Café_ a _ book_.inkecho-sync.json")
        #expect(SyncBackup.fileName(for: "...") == "Book.inkecho-sync.json")
        #expect(SyncBackup.fileName(for: "AUX") == "_AUX.inkecho-sync.json")
        #expect(SyncBackup.fileName(for: String(repeating: "🌿", count: 200)).utf8.count < 255)
    }

    private func fixture(named name: String = "sync-backup.inkecho-sync") throws -> Data {
        let url = try #require(Bundle.module.url(
            forResource: name, withExtension: "json", subdirectory: "Resources"
        ))
        return try Data(contentsOf: url)
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func modifiedFixture(_ edit: (inout [String: Any]) throws -> Void) throws -> SyncBackup {
        var json = try jsonObject(fixture())
        try edit(&json)
        return try SyncBackup.decode(JSONSerialization.data(withJSONObject: json))
    }

    private func withAudio(
        contents: String = "fixture audio", duration: Double? = nil, _ test: (URL, TranscriptCache) throws -> Void
    ) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let audioURL = directory.appendingPathComponent(duration == nil ? "audiobook.m4b" : "audiobook.wav")
        if let duration {
            let sampleRate = 8000.0
            let frameCount = AVAudioFrameCount(duration * sampleRate)
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
            buffer.frameLength = frameCount
            try #require(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(frameCount))
            let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            try file.write(from: buffer)
        } else {
            try Data(contents.utf8).write(to: audioURL)
        }
        try test(audioURL, TranscriptCache(directory: directory.appendingPathComponent("cache", isDirectory: true)))
    }

    private func writeChapters(beside audioURL: URL, parts: [String]?) throws {
        let chapters = AudiobookChapters(chapters: [
            .init(title: "Part 1", startSeconds: 0),
            .init(title: "Part 2", startSeconds: 1.5),
        ], partsSha256: parts)
        try chapters.write(to: AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent()))
    }
}
