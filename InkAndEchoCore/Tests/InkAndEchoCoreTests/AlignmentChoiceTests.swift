import Foundation
import Testing
@testable import InkAndEchoCore

struct AlignmentChoiceTests {
    @Test func stableValuesAndModels() {
        #expect(AlignmentChoice.allCases.map(\.rawValue) == ["normal", "fast", "light", "lightFast"])
        #expect(AlignmentChoice.allCases.map(\.modelIdentifier) == [
            "openai_whisper-base.en", "openai_whisper-tiny.en",
            "openai_whisper-base.en", "openai_whisper-tiny.en",
        ])
        #expect(WhisperAligner().modelIdentifier == AlignmentChoice.normal.modelIdentifier)
        #expect(AlignmentChoice.isFastModel("openai_whisper-tiny.en"))
        #expect(AlignmentChoice.isFastModel("sherpa-onnx-whisper-tiny.en-int8"))
        #expect(!AlignmentChoice.isFastModel("sherpa-onnx-whisper-base.en-int8"))
    }

    @Test func deviceLoad() {
        let choices = AlignmentChoice.allCases
        #expect(choices.map { $0.clipWorkerCount(activeCores: 4, physicalMemory: 3 << 30) } == [1, 2, 1, 1])
        #expect(choices.map { $0.clipWorkerCount(activeCores: 6, physicalMemory: 6 << 30) } == [1, 2, 1, 1])
        #expect(choices.map { $0.clipWorkerCount(activeCores: 8, physicalMemory: 8 << 30) } == [2, 4, 1, 1])
        #expect(AlignmentChoice.fast.clipWorkerCount(activeCores: 1, physicalMemory: 3 << 30) == 1)
        #expect(choices.map(\.prewarmsModels) == [false, false, true, true])
        #expect(choices.map(\.maxReadFrames) == [nil, nil, 441_000, 441_000])
        #expect(choices.map(\.taskPriority) == [nil, .userInitiated, .utility, .utility])
        #if !targetEnvironment(simulator)
        #expect(choices.map { $0.computeOptions(canRunInBackground: false).melCompute } == [
            .cpuAndGPU, .cpuAndGPU, .cpuAndNeuralEngine, .cpuAndNeuralEngine,
        ])
        // A job that may continue in the background never needs the GPU.
        #expect(choices.allSatisfy { $0.computeOptions(canRunInBackground: true).melCompute == .cpuAndNeuralEngine })
        #expect(choices.allSatisfy {
            $0.computeOptions.audioEncoderCompute == .cpuAndNeuralEngine
                && $0.computeOptions.textDecoderCompute == .cpuAndNeuralEngine
                && $0.computeOptions.prefillCompute == .cpuOnly
        })
        #endif
    }
}
