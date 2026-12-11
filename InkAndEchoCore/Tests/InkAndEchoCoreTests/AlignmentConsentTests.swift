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
        let download = AlignmentConsent.afterAttach(choice: .normal, needsDownload: true, estimateMinutes: 12)
        #expect(download.title == "Sync the narration to the text?")
        #expect(download.message == "Read-along needs a one-time sync. Allow about 12 min for this audiobook. "
            + "Keep the app open while it runs. Echoleaf downloads the Whisper Base speech model once, about 147 MB.")
        #expect(download.confirmTitle == "Start syncing")
        #expect(download.cancelTitle == "Later")
        #expect(download.allowOtherTranscriptModels)
        let cached = AlignmentConsent.afterAttach(choice: .fast, needsDownload: false, estimateMinutes: nil)
        #expect(cached.message == "Read-along needs a one-time sync. Keep the app open while it runs.")
    }
}
