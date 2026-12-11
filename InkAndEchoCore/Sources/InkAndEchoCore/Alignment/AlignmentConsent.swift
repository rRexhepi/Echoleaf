import Foundation

/// The question the reader asks before an alignment starts, or nil when it
/// starts at once. One question at most: a needed model download is folded
/// into the re-align or post-attach question instead of asked after it.
public struct AlignmentConsent: Equatable, Sendable {
    public let choice: AlignmentChoice
    public let allowOtherTranscriptModels: Bool
    public let title: String
    public let message: String
    public let confirmTitle: String
    public let cancelTitle: String

    /// Align, the Align pill, the reader options action and Re-align with Normal.
    public static func align(choice: AlignmentChoice, needsDownload: Bool, realign: Bool) -> AlignmentConsent? {
        let reuse = "reuses a transcript from this device when available."
        switch (needsDownload, realign) {
        case (false, false):
            return nil
        case (false, true):
            return AlignmentConsent(
                choice: choice, allowOtherTranscriptModels: false,
                title: "Re-align audio?", message: "Re-align \(reuse)",
                confirmTitle: "Re-align with \(choice.title)", cancelTitle: "Cancel"
            )
        case (true, let realign):
            return AlignmentConsent(
                choice: choice, allowOtherTranscriptModels: !realign,
                title: "\(downloadSentence(for: choice)) Download now?",
                message: realign ? "Re-align with \(choice.title) replaces this book’s sync and \(reuse)" : "",
                confirmTitle: "Download", cancelTitle: "Cancel"
            )
        }
    }

    /// Right after audio attaches. This question already asks for consent,
    /// so it carries the download size instead of asking twice.
    public static func afterAttach(
        choice: AlignmentChoice, needsDownload: Bool, estimateMinutes: Int?
    ) -> AlignmentConsent {
        let estimate = estimateMinutes.map { " Allow about \($0) min for this audiobook." } ?? ""
        let download = needsDownload ? " \(downloadSentence(for: choice))" : ""
        return AlignmentConsent(
            choice: choice, allowOtherTranscriptModels: true,
            title: "Sync the narration to the text?",
            message: "Read-along needs a one-time sync.\(estimate) Keep the app open while it runs.\(download)",
            confirmTitle: "Start syncing", cancelTitle: "Later"
        )
    }

    public static func downloadSentence(for choice: AlignmentChoice) -> String {
        let size = choice.modelDownloadSize.trimmingCharacters(in: CharacterSet(charactersIn: "~"))
        return "Echoleaf downloads the \(choice.modelDisplayName) speech model once, about \(size)."
    }
}

extension WhisperAligner {
    /// Whether aligning `audioURL` would download `choice`'s model. A full
    /// cached transcript skips the model, so the audio is hashed, off the
    /// main actor, only when the cache holds any transcript at all.
    public static func needsModelDownload(
        for choice: AlignmentChoice, audioURL: URL?, allowOtherTranscriptModels: Bool
    ) async -> Bool {
        await needsModelDownload(
            for: choice, audioURL: audioURL, allowOtherTranscriptModels: allowOtherTranscriptModels,
            cache: TranscriptCache(), modelIsDownloaded: isModelDownloaded(variant:)
        )
    }

    static func needsModelDownload(
        for choice: AlignmentChoice, audioURL: URL?, allowOtherTranscriptModels: Bool,
        cache: TranscriptCache, modelIsDownloaded: @Sendable @escaping (String) -> Bool
    ) async -> Bool {
        let model = choice.modelIdentifier
        return await Task.detached(priority: .userInitiated) {
            if modelIsDownloaded(model) { return false }
            guard let audioURL, cache.hasEntries, let digest = try? sha256(ofFileAt: audioURL) else { return true }
            return cache.load(
                forAudioSHA256: digest, preferredModel: model, allowOtherModels: allowOtherTranscriptModels
            ) == nil
        }.value
    }
}
