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
        #expect(backup.progress == nil)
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

    @Test(arguments: ["sync-backup-progress.inkecho-sync", "sync-backup-progress-android.inkecho-sync"])
    func progressFixturesRoundTripAndRestore(name: String) throws {
        let original = try fixture(named: name)
        let backup = try SyncBackup.decode(original)
        let progress = try #require(backup.progress)
        let isAndroid = backup.app.platform == .android
        #expect(progress.wordIndex == (isAndroid ? 4 : 2))
        #expect(progress.audioSeconds == (isAndroid ? 2.25 : nil))
        #expect(progress.percent == (isAndroid ? 66 : 33))
        let reencoded = try #require(try jsonObject(backup.encoded())["progress"] as? NSDictionary)
        let originalProgress = try #require(try jsonObject(original)["progress"] as? NSDictionary)
        #expect(reencoded == originalProgress)

        try withAudio { audioURL, cache in
            let restored = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            #expect(restored.progress == progress)
            let changed = AlignmentInput(segments: [
                TextSegment(id: "other-chapter", text: input.segments[0].text), input.segments[1],
            ])
            let rebuilt = try backup.restore(forAudioAt: audioURL, input: changed, cache: cache)
            #expect(rebuilt.alignment.words.first?.segmentId == "other-chapter")
            #expect(rebuilt.progress == nil)
        }
    }

    @Test func wholeAndSubmillisecondDatesUseTheSameWirePrecision() throws {
        let whole = try modifiedFixture(named: "sync-backup-progress.inkecho-sync") { json in
            var progress = try #require(json["progress"] as? [String: Any])
            progress["updatedAt"] = "2026-12-07T13:15:00Z"
            json["progress"] = progress
        }
        let data = try jsonObject(whole.encoded())
        let encoded = try #require(data["progress"] as? [String: Any])
        #expect(encoded.count == 4)
        #expect(encoded["updatedAt"] as? String == "2026-12-07T13:15:00.000Z")
        #expect(encoded["audioSeconds"] is NSNull)

        let backup = try SyncBackup.decode(fixture(named: "sync-backup-progress.inkecho-sync"))
        let progress = try #require(backup.progress)
        #expect(progress.compareUpdatedAt(to: progress.updatedAt.addingTimeInterval(0.0009)) == .orderedSame)
        #expect(progress.compareUpdatedAt(to: progress.updatedAt.addingTimeInterval(0.001)) == .orderedAscending)
    }

    @Test func percentUsesWholeWordsAndReaches100OnlyAtTheEnd() {
        #expect(ReadingProgress.percent(position: -1, total: 100) == 0)
        #expect(ReadingProgress.percent(position: 0, total: 100) == 0)
        #expect(ReadingProgress.percent(position: 29, total: 100) == 29)
        #expect(ReadingProgress.percent(position: 999, total: 1000) == 99)
        #expect(ReadingProgress.percent(position: 1000, total: 1000) == 100)
        #expect(ReadingProgress.percent(position: 1001, total: 1000) == 100)
        #expect(ReadingProgress.percent(position: 0, total: 0) == nil)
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
            let nativeKey = try #require(cache.key(forAudioAt: audioURL, model: WhisperAligner.defaultModel))
            try cache.write([AudioWord(text: "Ishmael", startSeconds: 2, endSeconds: 2.5, confidence: 0.9)], key: nativeKey)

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
            #expect(cache.load(key: nativeKey)?.map(\.startSeconds) == [2])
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

    @Test func convertedAudioUsesOriginalBackupIdentityAndLocalTranscriptIdentity() throws {
        let original = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        try withAudio(duration: original.audio.durationSeconds) { audioURL, cache in
            let localDigest = try sha256(ofFileAt: audioURL)
            let sidecar = ConvertedAudiobookSource.sidecar(in: audioURL.deletingLastPathComponent())
            let source = ConvertedAudiobookSource(sourceSHA256: original.audio.sha256, convertedSHA256: localDigest)
            try source.write(to: sidecar)

            let restored = try original.restore(forAudioAt: audioURL, input: input, cache: cache)
            let exported = try SyncBackup.make(
                app: original.app, audioURL: audioURL, durationSeconds: original.audio.durationSeconds,
                originalFileName: "book.opus", alignment: restored.alignment, title: "Book", author: "Author",
                input: input, cache: cache
            )
            #expect(exported.audio.sha256 == original.audio.sha256)
            #expect(exported.audio.partsSha256 == nil)
            #expect(exported.transcript?.words.map(\.text) == original.transcript?.words.map(\.text))
            let model = try #require(original.transcript?.modelIdentifier)
            let cacheKey = try #require(TranscriptCache.key(audioSHA256: localDigest, model: model))
            #expect(cache.load(key: cacheKey) != nil)

            try ConvertedAudiobookSource(sourceSHA256: original.audio.sha256, convertedSHA256: original.audio.sha256)
                .write(to: sidecar)
            #expect(throws: SyncBackupError.audioMismatch) {
                try original.restore(forAudioAt: audioURL, input: input, cache: cache)
            }
        }
    }

    @Test func convertedAudioAcceptsUnknownDurationButRejectsIncorrectMeasuredDuration() throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        let legacy = try modifiedFixture(named: "sync-backup-android.inkecho-sync") { json in
            var audio = try #require(json["audio"] as? [String: Any])
            audio["durationSeconds"] = 0
            json["audio"] = audio
        }
        try withAudio(duration: backup.audio.durationSeconds + 1.25) { audioURL, cache in
            let sidecar = ConvertedAudiobookSource.sidecar(in: audioURL.deletingLastPathComponent())
            try ConvertedAudiobookSource(sourceSHA256: backup.audio.sha256, convertedSHA256: sha256(ofFileAt: audioURL))
                .write(to: sidecar)
            #expect(throws: SyncBackupError.audioMismatch) {
                try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
            }
            let restored = try legacy.restore(forAudioAt: audioURL, input: input, cache: cache)
            #expect(restored.alignment.words == backup.alignment.words)
            try FileManager.default.removeItem(at: sidecar)
            #expect(throws: SyncBackupError.audioMismatch) {
                try legacy.restore(forAudioAt: audioURL, input: input, cache: cache)
            }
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

    @Test func legacyMultipartAttachmentUsesOrdinaryMismatchWhenBackupCannotMatchParts() throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        let unknownDurationBackup = try modifiedFixture { json in
            var audio = try #require(json["audio"] as? [String: Any])
            audio["durationSeconds"] = 0
            json["audio"] = audio
        }
        try withAudio(duration: 3.5) { audioURL, cache in
            try writeChapters(beside: audioURL, parts: nil)
            for unusable in [backup, unknownDurationBackup] {
                #expect(throws: SyncBackupError.audioMismatch) {
                    try unusable.restore(forAudioAt: audioURL, input: input, cache: cache)
                }
            }
            #expect(!FileManager.default.fileExists(atPath: cache.directory.path))
        }
    }

    @Test func rejectsPartCountThatDiffersFromAttachedChapters() throws {
        let backup = try SyncBackup.decode(fixture())
        try withAudio(duration: 3.5) { audioURL, cache in
            try writeChapters(beside: audioURL, parts: backup.audio.partsSha256, chapterCount: 3)
            #expect(throws: SyncBackupError.audioMismatch) {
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

    @Test func alignmentUsesCachedTranscriptAccordingToPolicy() async throws {
        let backup = try SyncBackup.decode(fixture(named: "sync-backup-android.inkecho-sync"))
        let (audioURL, cache) = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audioURL.deletingLastPathComponent()) }
        let digest = try sha256(ofFileAt: audioURL)
        let nativeModel = WhisperAligner.defaultModel
        let aligner = WhisperAligner(cache: cache)
        #expect(cache.load(forAudioSHA256: digest, preferredModel: nativeModel) == nil)
        #expect(cache.load(forAudioSHA256: digest, preferredModel: nativeModel, allowOtherModels: false) == nil)

        _ = try backup.restore(forAudioAt: audioURL, input: input, cache: cache)
        #expect(cache.load(forAudioSHA256: digest, preferredModel: nativeModel, allowOtherModels: false) == nil)
        let fallback = try await aligner.align(audioURL: audioURL, input: input)
        #expect(fallback.modelIdentifier == androidModel)
        #expect(fallback.words.first?.startSeconds == 0.75)

        let nativeKey = try #require(TranscriptCache.key(audioSHA256: digest, model: nativeModel))
        try cache.write([AudioWord(text: "Ishmael", startSeconds: 2, endSeconds: 2.5, confidence: 0.9)], key: nativeKey)
        let preferred = try await aligner.align(audioURL: audioURL, input: input)
        #expect(preferred.modelIdentifier == nativeModel)
        #expect(preferred.words.first?.startSeconds == 2)

        let nativeOnly = try await aligner.align(audioURL: audioURL, input: input, allowOtherTranscriptModels: false) { _ in }
        #expect(nativeOnly.modelIdentifier == nativeModel)
        #expect(nativeOnly.words.first?.startSeconds == 2)
    }

    @Test(arguments: [AlignmentChoice.normal, .fast])
    func restoresBackupAndReusesTranscriptInCorrespondingLightChoice(choice: AlignmentChoice) async throws {
        let shared = try SyncBackup.decode(fixture())
        let (audioURL, cache) = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audioURL.deletingLastPathComponent()) }
        let model = choice.modelIdentifier
        let key = try #require(cache.key(forAudioAt: audioURL, model: model))
        let words = [AudioWord(text: "Ishmael", startSeconds: 1, endSeconds: 1.5, confidence: 1)]
        try cache.write(words, key: key)
        let map = WhisperAligner(choice: choice).alignTranscript(words, input: input)
        let backup = try SyncBackup.make(
            app: shared.app, audioURL: audioURL, durationSeconds: shared.audio.durationSeconds,
            originalFileName: shared.audio.originalFileName, alignment: map,
            title: shared.book.title, author: shared.book.author, input: input, cache: cache
        )
        try FileManager.default.removeItem(at: cache.directory)

        let decoded = try SyncBackup.decode(backup.encoded())
        let restored = try decoded.restore(forAudioAt: audioURL, input: input, cache: cache)
        #expect(restored.alignment.modelIdentifier == model)
        #expect(decoded.transcript?.modelIdentifier == model)
        #expect(restored.alignment.wordTimes == map.wordTimes)
        #expect(cache.load(key: key)?.map(\.startSeconds) == [1])

        let lightChoice: AlignmentChoice = choice == .normal ? .light : .lightFast
        let lightMap = try await WhisperAligner(choice: lightChoice, cache: cache).align(audioURL: audioURL, input: input)
        #expect(lightMap.modelIdentifier == model)
        #expect(lightMap.words == map.words)
        #expect(lightMap.wordTimes == map.wordTimes)
    }

    @Test func fastToNormalRealignmentUsesNativeBaseTranscript() async throws {
        let (audioURL, cache) = try makeAudio()
        defer { try? FileManager.default.removeItem(at: audioURL.deletingLastPathComponent()) }
        let digest = try sha256(ofFileAt: audioURL)
        let fastKey = try #require(cache.key(forAudioAt: audioURL, model: AlignmentChoice.fast.modelIdentifier))
        try cache.write([AudioWord(text: "Ishmael", startSeconds: 1, endSeconds: 1.5, confidence: 1)], key: fastKey)
        let fast = try await WhisperAligner(choice: .fast, cache: cache).align(audioURL: audioURL, input: input)
        #expect(AlignmentChoice.isFastModel(fast.modelIdentifier))
        #expect(fast.words.first?.startSeconds == 1)
        #expect(cache.load(forAudioSHA256: digest, preferredModel: AlignmentChoice.normal.modelIdentifier) == nil)

        let importedKey = try #require(cache.key(forAudioAt: audioURL, model: androidModel))
        try cache.write([AudioWord(text: "Ishmael", startSeconds: 0.5, endSeconds: 1, confidence: 1)], key: importedKey)
        #expect(cache.load(
            forAudioSHA256: digest, preferredModel: AlignmentChoice.normal.modelIdentifier, allowOtherModels: false
        ) == nil)
        let baseKey = try #require(cache.key(forAudioAt: audioURL, model: AlignmentChoice.normal.modelIdentifier))
        try cache.write([AudioWord(text: "Ishmael", startSeconds: 2, endSeconds: 2.5, confidence: 1)], key: baseKey)
        let normal = try await WhisperAligner(choice: .normal, cache: cache).align(
            audioURL: audioURL, input: input, allowOtherTranscriptModels: false
        ) { _ in }
        #expect(normal.modelIdentifier == AlignmentChoice.normal.modelIdentifier)
        #expect(normal.words.first?.startSeconds == 2)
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

    @Test func invalidPartHashesAreOmittedOnExportAndRejectedOnDecode() throws {
        let shared = try SyncBackup.decode(fixture())
        let invalidHashes = ["invalid", "invalid"]
        try withAudio { audioURL, cache in
            let backup = try SyncBackup.make(
                app: shared.app, audioURL: audioURL, durationSeconds: shared.audio.durationSeconds,
                originalFileName: shared.audio.originalFileName, partsSha256: invalidHashes,
                alignment: shared.alignment, title: shared.book.title, author: shared.book.author,
                input: input, cache: cache
            )
            #expect(try SyncBackup.decode(backup.encoded()).audio.partsSha256 == nil)
        }
        #expect(throws: SyncBackupError.invalidMetadata) {
            try modifiedFixture { json in
                var audio = try #require(json["audio"] as? [String: Any])
                audio["partsSha256"] = invalidHashes
                json["audio"] = audio
            }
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

    private func modifiedFixture(
        named name: String = "sync-backup.inkecho-sync", _ edit: (inout [String: Any]) throws -> Void
    ) throws -> SyncBackup {
        var json = try jsonObject(fixture(named: name))
        try edit(&json)
        return try SyncBackup.decode(JSONSerialization.data(withJSONObject: json))
    }

    private func withAudio(
        contents: String = "fixture audio", duration: Double? = nil, _ test: (URL, TranscriptCache) throws -> Void
    ) throws {
        let (url, cache) = try makeAudio(contents: contents, duration: duration)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try test(url, cache)
    }

    private func makeAudio(contents: String = "fixture audio", duration: Double? = nil) throws -> (URL, TranscriptCache) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
        return (audioURL, TranscriptCache(directory: directory.appendingPathComponent("cache", isDirectory: true)))
    }

    private func writeChapters(beside audioURL: URL, parts: [String]?, chapterCount: Int = 2) throws {
        let chapters = AudiobookChapters(chapters: (0..<chapterCount).map { index in
            .init(title: "Part \(index + 1)", startSeconds: Double(index) * 1.5)
        }, partsSha256: parts)
        try chapters.write(to: AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent()))
    }
}
