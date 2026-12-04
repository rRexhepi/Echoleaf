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
  final Directory? directory;

  const TranscriptCache({this.directory});

  static String cacheKey(String audioHash, String modelIdentifier) {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    if (!isSafeTranscriptModelId(modelIdentifier)) {
      throw ArgumentError('Invalid transcript model identifier');
    }
    return '$audioHash-$modelIdentifier';
  }

  Future<Directory> _cacheDir() async =>
      directory ??
      Directory(
        '${(await getApplicationSupportDirectory()).path}/transcript_cache',
      );

  Future<File> _keyedFile(String audioHash, String modelIdentifier) async {
    final key = cacheKey(audioHash, modelIdentifier);
    final cache = await _cacheDir();
    return File('${cache.path}/$key.json');
  }

  Future<File> _legacyFile(String audioHash) async {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    final cache = await _cacheDir();
    return File('${cache.path}/$audioHash.json');
  }

  /// Reads the cached transcript for [audioHash] and [modelIdentifier].
  ///
  /// Only [TranscriptionModel.standard] falls back to the legacy unkeyed
  /// `<audioHash>.json` file (and only when its stored model is omitted or
  /// matches standard), so standard and fast caches never collide or mix.
  Future<AudioTranscript?> read(
    String audioHash, {
    String modelIdentifier = Aligner.defaultModelIdentifier,
  }) async {
    final keyed = await _keyedFile(audioHash, modelIdentifier);
    final exact = await _readFile(
      keyed,
      expectedModelIdentifier: modelIdentifier,
      fallbackModelIdentifier: modelIdentifier,
      rejectMismatchedModel: true,
    );
    if (exact != null) return exact;

    if (modelIdentifier != TranscriptionModel.standard.modelIdentifier) {
      return null;
    }

    final legacy = await _legacyFile(audioHash);
    return _readFile(
      legacy,
      expectedModelIdentifier: TranscriptionModel.standard.modelIdentifier,
      fallbackModelIdentifier: TranscriptionModel.standard.modelIdentifier,
      rejectMismatchedModel: true,
    );
  }

  /// Reads a cached transcript for sync backup export, preferring
  /// [preferredModel] (typically the installed alignment's modelIdentifier),
  /// then falling back across other cached models for [audioHash] in sorted
  /// order, and finally any legacy unkeyed `<audioHash>.json` file.
  Future<AudioTranscript?> readForExport(
    String audioHash, {
    String? preferredModel,
  }) async {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');

    if (preferredModel != null && isSafeTranscriptModelId(preferredModel)) {
      final exact = await _readFile(
        await _keyedFile(audioHash, preferredModel),
        expectedModelIdentifier: preferredModel,
        fallbackModelIdentifier: preferredModel,
        rejectMismatchedModel: true,
      );
      if (exact != null) return exact;

      final legacyPreferred = await _readFile(
        await _legacyFile(audioHash),
        expectedModelIdentifier: preferredModel,
        fallbackModelIdentifier: TranscriptionModel.standard.modelIdentifier,
        rejectMismatchedModel: true,
      );
      if (legacyPreferred != null) return legacyPreferred;
    }

    final cache = await _cacheDir();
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
        final transcript = await _readFile(
          entry.file,
          expectedModelIdentifier: model,
          fallbackModelIdentifier: model,
          rejectMismatchedModel: true,
        );
        if (transcript != null) return transcript;
      }
    }

    return _readFile(
      await _legacyFile(audioHash),
      fallbackModelIdentifier: TranscriptionModel.standard.modelIdentifier,
      rejectMismatchedModel: false,
    );
  }

  Future<void> write(String audioHash, AudioTranscript transcript) async {
    final file = await _keyedFile(audioHash, transcript.modelIdentifier);
    await file.parent.create(recursive: true);
    await Isolate.run(
      () => writeJsonFileAtomically(file, {
        'version': _version,
        'modelIdentifier': transcript.modelIdentifier,
        'words': transcript.words.map((word) => word.toJson()).toList(),
      }),
    );
  }

  static Future<AudioTranscript?> _readFile(
    File file, {
    String? expectedModelIdentifier,
    required String fallbackModelIdentifier,
    required bool rejectMismatchedModel,
  }) async {
    if (!await file.exists()) return null;
    return Isolate.run(() async {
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
    });
  }
}
