import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../persistence/json_file.dart';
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
  // v2 uses 30s chunks and linear timestamp fallback. The model identifier
  // is optional in v2 so caches from before sync backups still work.
  static const _version = 2;
  final Directory? directory;

  const TranscriptCache({this.directory});

  Future<Directory> resolveDirectory() async =>
      directory ??
      Directory(
        '${(await getApplicationSupportDirectory()).path}/transcript_cache',
      );

  static File fileForHash(Directory cacheDirectory, String audioHash) {
    if (!isSha256(audioHash)) throw ArgumentError('Invalid audio SHA-256');
    return File('${cacheDirectory.path}/$audioHash.json');
  }

  Future<File> _file(String audioHash) async =>
      fileForHash(await resolveDirectory(), audioHash);

  static Future<AudioTranscript?> readFile(File file) async {
    if (!await file.exists()) return null;
    try {
      final json = await readJsonFile(file) as Map<String, dynamic>;
      final version = json['version'];
      if (version is! int || version != _version) return null;
      final storedModel = json['modelIdentifier'];
      final model =
          storedModel is String && isSafeTranscriptModelId(storedModel)
          ? storedModel
          : Aligner.defaultModelIdentifier;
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

  static Future<void> writeFile(File file, AudioTranscript transcript) async {
    await file.parent.create(recursive: true);
    await writeJsonFileAtomically(file, {
      'version': _version,
      'modelIdentifier': transcript.modelIdentifier,
      'words': transcript.words.map((word) => word.toJson()).toList(),
    });
  }

  static Future<AudioTranscript?> _readInIsolate(File file) =>
      Isolate.run(() => readFile(file));

  static Future<void> _writeInIsolate(File file, AudioTranscript transcript) =>
      Isolate.run(() => writeFile(file, transcript));

  Future<AudioTranscript?> read(String audioHash) async {
    final file = await _file(audioHash);
    if (!await file.exists()) return null;
    return _readInIsolate(file);
  }

  Future<void> write(String audioHash, AudioTranscript transcript) async {
    final file = await _file(audioHash);
    await _writeInIsolate(file, transcript);
  }
}
