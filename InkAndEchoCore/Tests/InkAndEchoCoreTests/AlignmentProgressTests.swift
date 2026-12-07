import Testing
@testable import InkAndEchoCore

struct AlignmentProgressTests {
    @Test func previewStripsWhisperTokensBeforeCroppingToWholeWords() {
        // The timestamp pair and dialogue are from the iPad capture of The Selfish Giant.
        let partial = #"<|startoftranscript|><|en|><|transcribe|><|0.00|> And the Giant's heart melted as he looked out.<|15.40|><|15.40|> "How selfish I have been," he said.<|19.00|><|endoftext|>"#

        #expect(WhisperAligner.transcriptionPreview(partial) == #"the Giant's heart melted as he looked out. "How selfish I have been," he said."#)
    }

    @Test func previewSeparatesWordsThatOnlyATokenDivided() {
        #expect(WhisperAligner.transcriptionPreview("looked out.<|15.40|><|15.40|>How\nselfish") == "looked out. How selfish")
    }

    @Test func previewKeepsWholeWordThatStartsAtTheCutoff() {
        let preview = String(repeating: "Long ", count: 15) + "story"
        #expect(WhisperAligner.transcriptionPreview("Earlier \(preview)<|30.00|>") == preview)
    }

    @Test func previewIsAbsentWhenNothingReadableRemains() {
        #expect(WhisperAligner.transcriptionPreview("<|startoftranscript|><|nospeech|> <|endoftext|>") == nil)
        #expect(WhisperAligner.transcriptionPreview(String(repeating: "a", count: 81)) == nil)
    }
}
