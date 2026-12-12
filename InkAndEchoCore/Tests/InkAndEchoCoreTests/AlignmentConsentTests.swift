import Foundation
import Testing
@testable import InkAndEchoCore

struct AlignmentConsentTests {
    @Test func firstAlignAsksOnlyBeforeADownload() throws {
        #expect(AlignmentConsent.align(choice: .normal, needsDownload: false, realign: false) == nil)
        let consent = try #require(AlignmentConsent.align(choice: .normal, needsDownload: true, realign: false))
        #expect(consent.title == "Echoleaf downloads the Whisper Base speech model once, about 147 MB. Download now?")
        #expect(consent.message.isEmpty)
        #expect(consent.confirmTitle == "Download")
        #expect(consent.cancelTitle == "Cancel")
        #expect(consent.choice == .normal)
        #expect(consent.allowOtherTranscriptModels)
        let fast = try #require(AlignmentConsent.align(choice: .lightFast, needsDownload: true, realign: false))
        #expect(fast.title == "Echoleaf downloads the Whisper Tiny speech model once, about 153 MB. Download now?")
    }

    @Test func realignAsksOnceAndKeepsItsChoice() throws {
        let cached = try #require(AlignmentConsent.align(choice: .fast, needsDownload: false, realign: true))
        #expect(cached.title == "Re-align audio?")
        #expect(cached.message == "Re-align reuses a transcript from this device when available.")
        #expect(cached.confirmTitle == "Re-align with Fast")
        #expect(!cached.allowOtherTranscriptModels)

        // Re-align with Normal over a Fast sync, Base not yet downloaded.
        let download = try #require(AlignmentConsent.align(choice: .normal, needsDownload: true, realign: true))
        #expect(download.title == "Echoleaf downloads the Whisper Base speech model once, about 147 MB. Download now?")
        #expect(download.message
            == "Re-align with Normal replaces this book’s sync and reuses a transcript from this device when available.")
        #expect(download.confirmTitle == "Download")
        #expect(download.choice == .normal)
        #expect(!download.allowOtherTranscriptModels)
    }

    @Test func afterAttachKeepsOneQuestion() {
        let download = AlignmentConsent.afterAttach(
            choice: .normal, needsDownload: true, estimateMinutes: 12, background: .continuesWithSystemProgress
        )
        #expect(download.title == "Sync the narration to the text?")
        #expect(download.message == "Read-along needs a one-time sync. Allow about 12 min for this audiobook. "
            + "It can keep going if you leave Echoleaf, with its progress shown by the system. "
            + "Echoleaf downloads the Whisper Base speech model once, about 147 MB.")
        #expect(download.confirmTitle == "Start syncing")
        #expect(download.cancelTitle == "Later")
        #expect(download.allowOtherTranscriptModels)
        let cached = AlignmentConsent.afterAttach(
            choice: .fast, needsDownload: false, estimateMinutes: nil, background: .runsWhileOpen
        )
        #expect(cached.message == "Read-along needs a one-time sync. Keep Echoleaf open while it runs.")
    }

    /// Each platform says only what its background run does: no "keep the
    /// app open" where the system carries the run, no promise where it pauses.
    @Test func afterAttachSaysWhatLeavingTheAppDoes() {
        func message(_ background: AlignmentBackgroundBehavior) -> String {
            AlignmentConsent.afterAttach(
                choice: .fast, needsDownload: false, estimateMinutes: nil, background: background
            ).message
        }
        #expect(message(.continuesWithSystemProgress)
            == "Read-along needs a one-time sync. It can keep going if you leave Echoleaf, with its progress shown by the system.")
        #expect(message(.pausesSoonAfterLeaving)
            == "Read-along needs a one-time sync. It pauses soon after you leave Echoleaf and continues when you come back.")
        #expect(message(.runsWhileOpen) == "Read-along needs a one-time sync. Keep Echoleaf open while it runs.")
    }

    @Test func aCachedTranscriptMeansNoDownload() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = TranscriptCache(directory: directory.appendingPathComponent("cache"))
        let audio = directory.appendingPathComponent("audio.m4b")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("narration".utf8).write(to: audio)
        func needs(_ choice: AlignmentChoice, allowOther: Bool = true, downloaded: Bool = false) async -> Bool {
            await WhisperAligner.needsModelDownload(
                for: choice, audioURL: audio, allowOtherTranscriptModels: allowOther,
                cache: cache, modelIsDownloaded: { _ in downloaded }
            )
        }
        #expect(!cache.hasEntries)
        #expect(await needs(.normal))
        #expect(!(await needs(.normal, downloaded: true)))

        // A Flutter Base transcript of this audio serves a first Normal
        // align, which may use the equivalent model, but not a re-align.
        let digest = try sha256(ofFileAt: audio)
        let words = [AudioWord(text: "quiet", startSeconds: 0.5, endSeconds: 0.9, confidence: 0.9)]
        let sherpaBase = "sherpa-onnx-whisper-base.en-int8"
        cache.store(words, key: try #require(TranscriptCache.key(audioSHA256: digest, model: sherpaBase)))
        #expect(cache.hasEntries)
        #expect(!(await needs(.normal)))
        #expect(await needs(.normal, allowOther: false))
        #expect(await needs(.fast))
        cache.store(words, key: try #require(TranscriptCache.key(audioSHA256: digest, model: WhisperAligner.fastModel)))
        #expect(!(await needs(.lightFast, allowOther: false)))

        // Other audio is hashed and still needs the model.
        try Data("other narration".utf8).write(to: audio)
        #expect(await needs(.fast))
    }
}
