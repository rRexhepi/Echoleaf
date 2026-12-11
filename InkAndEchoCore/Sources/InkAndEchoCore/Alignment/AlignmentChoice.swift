import AVFoundation
import Foundation
import WhisperKit

public enum AlignmentChoice: String, CaseIterable, Identifiable, Sendable {
    case normal
    case fast
    case light
    case lightFast

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .normal: "Normal"
        case .fast: "Fast"
        case .light: "Light"
        case .lightFast: "Light and fast"
        }
    }

    public var note: String {
        switch self {
        case .normal: "Most accurate sync."
        case .fast: "Quicker, slightly less precise sync."
        case .light: "Same accuracy, easier on older phones; takes longer."
        case .lightFast: "For older phones that want it quicker; least precise."
        }
    }

    public var modelIdentifier: String {
        switch self {
        case .normal, .light: WhisperAligner.defaultModel
        case .fast, .lightFast: WhisperAligner.fastModel
        }
    }

    public var modelDownloadSize: String {
        switch self {
        case .normal, .light: "~147 MB"
        case .fast, .lightFast: "~153 MB"
        }
    }

    /// The speech model's name in the download question and Settings.
    public var modelDisplayName: String {
        switch self {
        case .normal, .light: "Whisper Base"
        case .fast, .lightFast: "Whisper Tiny"
        }
    }

    public static func isFastModel(_ modelIdentifier: String) -> Bool {
        modelIdentifier == WhisperAligner.fastModel || modelIdentifier == sherpaTinyModel
    }

    static func equivalentTranscriptModel(for modelIdentifier: String) -> String? {
        switch modelIdentifier {
        case WhisperAligner.defaultModel: sherpaBaseModel
        case WhisperAligner.fastModel: sherpaTinyModel
        case sherpaBaseModel: WhisperAligner.defaultModel
        case sherpaTinyModel: WhisperAligner.fastModel
        default: nil
        }
    }

    private static let sherpaBaseModel = "sherpa-onnx-whisper-base.en-int8"
    private static let sherpaTinyModel = "sherpa-onnx-whisper-tiny.en-int8"

    var usesLightResources: Bool { self == .light || self == .lightFast }

    var taskPriority: TaskPriority? {
        switch self {
        case .normal: nil
        case .fast: .userInitiated
        case .light, .lightFast: .utility
        }
    }

    var prewarmsModels: Bool { usesLightResources }

    var computeOptions: ModelComputeOptions { computeOptions(canRunInBackground: Self.canRunInBackground) }

    /// Keep the encoder and decoder on the Neural Engine when it can run
    /// them. The light profile gives up GPU access for mel, and so does any
    /// job that may continue in the background on iPhone and iPad: background
    /// GPU work needs the continued-processing GPU entitlement, which the app
    /// does not hold, and fails without it.
    func computeOptions(canRunInBackground: Bool) -> ModelComputeOptions {
        if usesLightResources || canRunInBackground {
            return ModelComputeOptions(melCompute: .cpuAndNeuralEngine)
        }
        return ModelComputeOptions()
    }

    /// The Mac keeps running in the background; iPhone and iPad suspend.
    public static var canRunInBackground: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    var maxReadFrames: AVAudioFrameCount? {
        // WhisperKit defaults to 1,323,000 frames when resampling. Keep
        // the 300-second decoder input and shrink the source read instead.
        usesLightResources ? 441_000 : nil
    }

    func clipWorkerCount(activeCores: Int, physicalMemory: UInt64) -> Int {
        // An 8 GB phone can report less than its advertised RAM. Leave
        // 6 GB and smaller phones on the lower concurrency limits.
        let largerDevice = activeCores >= 4 && physicalMemory >= 7 << 30
        switch self {
        case .normal: return largerDevice ? 2 : 1
        case .fast: return max(1, min(activeCores, largerDevice ? 4 : 2))
        case .light, .lightFast: return 1
        }
    }
}
