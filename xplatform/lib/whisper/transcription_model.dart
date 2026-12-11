/// User-selectable Whisper model for Flutter transcription.
///
/// Stored by enum [name] in SharedPreferences. Each variant owns its
/// Hugging Face repository, ONNX filenames, local cache directory name,
/// and cross-platform [modelIdentifier].
enum TranscriptionModel {
  /// Default. Whisper base.en int8 (~161 MB), matching the model size
  /// the Apple build uses.
  standard(
    modelIdentifier: standardModelIdentifier,
    modelName: 'base.en',
    approximateDownloadMb: 161,
    directoryName: 'sherpa_onnx_whisper_base_en',
    huggingFaceRoot:
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-base.en/resolve/main',
    encoderFileName: 'base.en-encoder.int8.onnx',
    decoderFileName: 'base.en-decoder.int8.onnx',
    tokensFileName: 'base.en-tokens.txt',
  ),

  /// Smaller, faster model. Whisper tiny.en int8 (~104 MB), trading some
  /// transcription accuracy for substantially lower latency.
  fast(
    modelIdentifier: fastModelIdentifier,
    modelName: 'tiny.en',
    approximateDownloadMb: 104,
    directoryName: 'sherpa_onnx_whisper_tiny_en',
    huggingFaceRoot:
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny.en/resolve/main',
    encoderFileName: 'tiny.en-encoder.int8.onnx',
    decoderFileName: 'tiny.en-decoder.int8.onnx',
    tokensFileName: 'tiny.en-tokens.txt',
  );

  static const standardModelIdentifier = 'sherpa-onnx-whisper-base.en-int8';
  static const fastModelIdentifier = 'sherpa-onnx-whisper-tiny.en-int8';
  static const appleFastModelIdentifier = 'openai_whisper-tiny.en';

  const TranscriptionModel({
    required this.modelIdentifier,
    required this.modelName,
    required this.approximateDownloadMb,
    required this.directoryName,
    required this.huggingFaceRoot,
    required this.encoderFileName,
    required this.decoderFileName,
    required this.tokensFileName,
  });

  /// Identifier written to `AlignmentMap.modelIdentifier`, transcript
  /// cache keys, and sync backups.
  final String modelIdentifier;

  /// Short Whisper model name used in download status labels.
  final String modelName;

  /// Approximate one-time download size in MB, shown before first use.
  final int approximateDownloadMb;

  /// Human-readable one-time download size label, e.g. `~161 MB`.
  String get downloadSizeLabel => '~$approximateDownloadMb MB';

  /// The model's name in sentences people read, as Apple's
  /// `AlignmentChoice.modelDisplayName`.
  String get displayName => switch (this) {
    standard => 'Whisper Base',
    fast => 'Whisper Tiny',
  };

  /// True when [identifier] belongs to the fast model on either platform.
  static bool isFastModelIdentifier(String? identifier) =>
      identifier == fastModelIdentifier ||
      identifier == appleFastModelIdentifier;

  /// Subdirectory under Application Support where the model files live.
  /// [standard] keeps the pre-existing `sherpa_onnx_whisper_base_en` name
  /// so existing users do not re-download base.en.
  final String directoryName;

  /// Base URL for downloading the model files via `/resolve/main`.
  final String huggingFaceRoot;

  final String encoderFileName;
  final String decoderFileName;
  final String tokensFileName;

  List<String> get fileNames => [
    encoderFileName,
    decoderFileName,
    tokensFileName,
  ];

  static TranscriptionModel parse(String? raw) =>
      TranscriptionModel.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => TranscriptionModel.standard,
      );
}
