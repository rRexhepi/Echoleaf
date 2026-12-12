import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../persistence/json_file.dart';
import '../whisper/transcription_model.dart';
import 'aligner.dart';

class AudioTranscript {
  final String modelIdentifier;
  final List<AudioWord> words;

  const AudioTranscript({required this.modelIdentifier, required this.words});

  bool get isUsable => words.any((word) => word.text.trim().isNotEmpty);
}

final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');
final _modelId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

bool isSha256(String value) => _sha256Hex.hasMatch(value);
bool isSafeTranscriptModelId(String value) => _modelId.hasMatch(value);

Future<String> audioSha256(File audio) async =>
    (await sha256.bind(audio.openRead()).first).toString();

class TranscriptCache {
  // v2 uses 30s chunks and linear timestamp fallback. Cache files are keyed
  // by `<audioSha256>-<modelIdentifier>.json`; legacy `<audioSha256>.json`
  // files without a model in the filename remain readable as standard
  // (`sherpa-onnx-whisper-base.en-int8`) caches.
  static const _version = 2;
  static const appleStandardModelIdentifier = 'openai_whisper-base.en';
  static const appleFastModelIdentifier =
      TranscriptionModel.appleFastModelIdentifier;
  final Directory? directory;

  const TranscriptCache({this.directory});

  static String cacheKey(String audioHash, String modelIdentifier) {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    if (!isSafeTranscriptModelId(modelIdentifier)) {
      throw ArgumentError('Invalid transcript model identifier');
    }
    return '$audioHash-$modelIdentifier';
  }

  Future<Directory> resolveDirectory() async =>
      directory ??
      Directory(
        '${(await getApplicationSupportDirectory()).path}/transcript_cache',
      );

  static File _keyedFile(
    Directory cache,
    String audioHash,
    String modelIdentifier,
  ) {
    final key = cacheKey(audioHash, modelIdentifier);
    return File('${cache.path}/$key.json');
  }

  static File _legacyFile(Directory cache, String audioHash) =>
      File('${cache.path}/$audioHash.json');

  /// Reads the cached transcript for [audioHash] and [modelIdentifier].
  ///
  /// - [TranscriptionModel.standard] falls back beyond its exact keyed file:
  ///   first to a legacy unkeyed `<audioHash>.json` file (omitted or matching
  ///   standard ID), then to an explicitly tagged Apple base.en
  ///   (`openai_whisper-base.en`) transcript from an imported sync backup
  ///   (keyed or legacy SHA-only), retaining that transcript's original ID.
  ///   Standard never reads fast caches.
  /// - [TranscriptionModel.fast] falls back beyond its exact keyed file only
  ///   to an explicitly tagged Apple tiny.en (`openai_whisper-tiny.en`)
  ///   transcript from an imported sync backup (keyed or legacy SHA-only),
  ///   retaining that transcript's original ID. Fast never reads standard,
  ///   Apple base.en, or untagged legacy caches.
  Future<AudioTranscript?> read(
    String audioHash, {
    String modelIdentifier = TranscriptionModel.standardModelIdentifier,
  }) async {
    final cache = await resolveDirectory();
    final keyed = _keyedFile(cache, audioHash, modelIdentifier);
    final exact = await _readFile(
      keyed,
      expectedModelIdentifier: modelIdentifier,
      fallbackModelIdentifier: modelIdentifier,
      rejectMismatchedModel: true,
    );
    if (exact != null) return exact;

    if (modelIdentifier == TranscriptionModel.fastModelIdentifier) {
      final appleFastKeyed = await _readFile(
        _keyedFile(cache, audioHash, appleFastModelIdentifier),
        expectedModelIdentifier: appleFastModelIdentifier,
        fallbackModelIdentifier: appleFastModelIdentifier,
        rejectMismatchedModel: true,
      );
      if (appleFastKeyed != null) return appleFastKeyed;

      final legacy = _legacyFile(cache, audioHash);
      return _readFile(
        legacy,
        expectedModelIdentifier: appleFastModelIdentifier,
        fallbackModelIdentifier: TranscriptionModel.standardModelIdentifier,
        rejectMismatchedModel: true,
      );
    }

    if (modelIdentifier != TranscriptionModel.standardModelIdentifier) {
      return null;
    }

    final legacy = _legacyFile(cache, audioHash);
    final legacyStandard = await _readFile(
      legacy,
      expectedModelIdentifier: TranscriptionModel.standardModelIdentifier,
      fallbackModelIdentifier: TranscriptionModel.standardModelIdentifier,
      rejectMismatchedModel: true,
    );
    if (legacyStandard != null) return legacyStandard;

    final appleKeyed = await _readFile(
      _keyedFile(cache, audioHash, appleStandardModelIdentifier),
      expectedModelIdentifier: appleStandardModelIdentifier,
      fallbackModelIdentifier: appleStandardModelIdentifier,
      rejectMismatchedModel: true,
    );
    if (appleKeyed != null) return appleKeyed;

    return _readFile(
      legacy,
      expectedModelIdentifier: appleStandardModelIdentifier,
      fallbackModelIdentifier: TranscriptionModel.standardModelIdentifier,
      rejectMismatchedModel: true,
    );
  }

  /// Reads a cached transcript for sync backup export, preferring
  /// [preferredModel] (typically the installed alignment's modelIdentifier),
  /// then falling back across other cached models for [audioHash] in sorted
  /// order, and finally any legacy unkeyed `<audioHash>.json` file.
  ///
  /// When a fallback entry is exported, the backup's `alignment` and
  /// `transcript` sections may carry different `modelIdentifier` values; each
  /// section is independently tagged so provenance stays accurate on restore.
  Future<AudioTranscript?> readForExport(
    String audioHash, {
    String? preferredModel,
  }) async {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    final cache = await resolveDirectory();
    return _readForExportInIsolate(cache, audioHash, preferredModel);
  }

  static Future<AudioTranscript?> _readForExportInIsolate(
    Directory cache,
    String audioHash,
    String? preferredModel,
  ) => Isolate.run(
    () => readForExportFromDirectory(
      cache,
      audioHash,
      preferredModel: preferredModel,
    ),
  );

  /// Reads by model preference inside the caller's backup isolate.
  static Future<AudioTranscript?> readForExportFromDirectory(
    Directory cache,
    String audioHash, {
    String? preferredModel,
  }) async {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    final legacy = _legacyFile(cache, audioHash);

    if (preferredModel != null && isSafeTranscriptModelId(preferredModel)) {
      final exact = await _decodeFile(
        _keyedFile(cache, audioHash, preferredModel),
        expectedModelIdentifier: preferredModel,
        fallbackModelIdentifier: preferredModel,
        rejectMismatchedModel: true,
      );
      if (exact != null) return exact;

      final legacyPreferred = await _decodeFile(
        legacy,
        expectedModelIdentifier: preferredModel,
        fallbackModelIdentifier: TranscriptionModel.standard.modelIdentifier,
        rejectMismatchedModel: true,
      );
      if (legacyPreferred != null) return legacyPreferred;
    }

    if (await cache.exists()) {
      final prefix = '$audioHash-';
      final files = <({String name, File file})>[];
      await for (final entity in cache.list()) {
        if (entity is! File) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        if (!name.startsWith(prefix) || !name.endsWith('.json')) continue;
        files.add((name: name, file: entity));
      }
      files.sort((a, b) => a.name.compareTo(b.name));
      for (final entry in files) {
        final model = entry.name.substring(
          prefix.length,
          entry.name.length - 5,
        );
        if (!isSafeTranscriptModelId(model)) continue;
        final transcript = await _decodeFile(
          entry.file,
          expectedModelIdentifier: model,
          fallbackModelIdentifier: model,
          rejectMismatchedModel: true,
        );
        if (transcript != null) return transcript;
      }
    }

    return _decodeFile(
      legacy,
      fallbackModelIdentifier: TranscriptionModel.standard.modelIdentifier,
      rejectMismatchedModel: false,
    );
  }

  /// Whether [cache] already holds a transcript of [audioHash] under
  /// [modelIdentifier]'s own key (a library restore never overwrites one).
  static Future<bool> hasEntryInDirectory(
    Directory cache,
    String audioHash,
    String modelIdentifier,
  ) async {
    try {
      return await _keyedFile(cache, audioHash, modelIdentifier).exists();
    } on ArgumentError {
      return false;
    }
  }

  Future<void> write(String audioHash, AudioTranscript transcript) async {
    final cache = await resolveDirectory();
    final file = _keyedFile(cache, audioHash, transcript.modelIdentifier);
    await _writeInIsolate(file, transcript);
  }

  static Future<void> _writeInIsolate(File file, AudioTranscript transcript) =>
      Isolate.run(() => _writeFile(file, transcript));

  /// Writes to the transcript's model-specific key in the backup isolate.
  static Future<void> writeToDirectory(
    Directory cache,
    String audioHash,
    AudioTranscript transcript,
  ) => _writeFile(
    _keyedFile(cache, audioHash, transcript.modelIdentifier),
    transcript,
  );

  static Future<void> _writeFile(File file, AudioTranscript transcript) async {
    await file.parent.create(recursive: true);
    await writeJsonFileAtomically(file, {
      'version': _version,
      'modelIdentifier': transcript.modelIdentifier,
      'words': transcript.words.map((word) => word.toJson()).toList(),
    });
  }

  static Future<AudioTranscript?> _readFile(
    File file, {
    String? expectedModelIdentifier,
    required String fallbackModelIdentifier,
    required bool rejectMismatchedModel,
  }) async {
    if (!await file.exists()) return null;
    return Isolate.run(
      () => _decodeFile(
        file,
        expectedModelIdentifier: expectedModelIdentifier,
        fallbackModelIdentifier: fallbackModelIdentifier,
        rejectMismatchedModel: rejectMismatchedModel,
      ),
    );
  }

  static Future<AudioTranscript?> _decodeFile(
    File file, {
    String? expectedModelIdentifier,
    required String fallbackModelIdentifier,
    required bool rejectMismatchedModel,
  }) async {
    try {
      final json = await readJsonFile(file) as Map<String, dynamic>;
      final version = json['version'];
      if (version is! int || version != _version) return null;
      final storedModel = json['modelIdentifier'];
      final String model;
      if (storedModel == null) {
        model = fallbackModelIdentifier;
      } else if (storedModel is String &&
          isSafeTranscriptModelId(storedModel)) {
        model = storedModel;
      } else {
        return null;
      }
      if (rejectMismatchedModel &&
          expectedModelIdentifier != null &&
          model != expectedModelIdentifier) {
        return null;
      }
      final transcript = AudioTranscript(
        modelIdentifier: model,
        words: (json['words'] as List)
            .map((word) => AudioWord.fromJson(word as Map<String, dynamic>))
            .toList(growable: false),
      );
      return transcript.isUsable ? transcript : null;
    } catch (_) {
      // A corrupt or unreadable cache can be replaced by the next align.
      return null;
    }
  }
}
