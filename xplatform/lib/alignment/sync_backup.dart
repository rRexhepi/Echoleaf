import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../persistence/json_file.dart';
import 'aligner.dart';
import 'alignment_types.dart';
import 'transcript_cache.dart';

class SyncBackup {
  static const _platforms = {'ios', 'macos', 'android', 'linux', 'windows'};

  final DateTime createdAt;
  final ({String platform, String version}) app;
  final ({String sha256, double durationSeconds, String originalFileName})
  audio;
  final AudioTranscript? transcript;
  // Keep the nested JSON as stored, including fields Flutter doesn't use.
  final Map<String, dynamic> alignment;
  final ({String title, String author, String wordListSha256}) book;

  const SyncBackup({
    required this.createdAt,
    required this.app,
    required this.audio,
    this.transcript,
    required this.alignment,
    required this.book,
  });

  factory SyncBackup.fromJson(Map<String, dynamic> json) {
    final format = json['format'];
    if (format is! int || format != 1) {
      throw const FormatException('Unsupported sync backup format.');
    }
    try {
      final timestamp = json['createdAt'] as String;
      final createdAt = DateTime.tryParse(timestamp);
      final app = json['app'] as Map<String, dynamic>;
      final audio = json['audio'] as Map<String, dynamic>;
      final book = json['book'] as Map<String, dynamic>;
      final platform = app['platform'] as String;
      final version = app['version'] as String;
      final audioHash = audio['sha256'] as String;
      final bookHash = book['wordListSha256'] as String;
      final sourceName = audio['originalFileName'] as String;
      final duration = (audio['durationSeconds'] as num).toDouble();
      if (createdAt == null ||
          iso8601UtcSeconds(createdAt) != timestamp ||
          !_platforms.contains(platform) ||
          version.trim().isEmpty ||
          !isSha256(audioHash) ||
          !isSha256(bookHash) ||
          !duration.isFinite ||
          duration < 0 ||
          sourceName.isEmpty ||
          sourceName == '.' ||
          sourceName == '..' ||
          sourceName.contains('/') ||
          sourceName.contains('\u0000') ||
          (platform == 'windows' && sourceName.contains('\\'))) {
        throw const FormatException('Invalid sync backup metadata.');
      }
      final transcript = json['transcript'] as Map<String, dynamic>?;
      return SyncBackup(
        createdAt: createdAt,
        app: (platform: platform, version: version),
        audio: (
          sha256: audioHash,
          durationSeconds: duration,
          originalFileName: sourceName,
        ),
        transcript: transcript == null ? null : _decodeTranscript(transcript),
        alignment: json['alignment'] as Map<String, dynamic>,
        book: (
          title: book['title'] as String,
          author: book['author'] as String,
          wordListSha256: bookHash,
        ),
      );
    } on TypeError {
      throw const FormatException('Invalid sync backup data.');
    }
  }

  static AudioTranscript _decodeTranscript(Map<String, dynamic> json) {
    final model = json['modelIdentifier'] as String;
    if (!isSafeTranscriptModelId(model)) {
      throw const FormatException('Invalid transcript model identifier.');
    }
    final words = (json['words'] as List)
        .map((word) {
          if (word is! List || word.length != 3) {
            throw const FormatException('Invalid transcript word.');
          }
          final start = (word[1] as num).toDouble();
          final end = (word[2] as num).toDouble();
          if (!start.isFinite || !end.isFinite || start < 0 || end < start) {
            throw const FormatException('Invalid transcript word timing.');
          }
          return AudioWord(
            text: word[0] as String,
            startSeconds: start,
            endSeconds: end,
            confidence: 1,
          );
        })
        .toList(growable: false);
    return AudioTranscript(modelIdentifier: model, words: words);
  }

  Map<String, dynamic> toJson() {
    final transcript = this.transcript;
    return {
      'format': 1,
      'createdAt': iso8601UtcSeconds(createdAt),
      'app': {'platform': app.platform, 'version': app.version},
      'audio': {
        'sha256': audio.sha256,
        'durationSeconds': audio.durationSeconds,
        'originalFileName': audio.originalFileName,
      },
      if (transcript != null)
        'transcript': {
          'modelIdentifier': transcript.modelIdentifier,
          'words': [
            for (final word in transcript.words)
              [word.text, word.startSeconds, word.endSeconds],
          ],
        },
      'alignment': alignment,
      'book': {
        'title': book.title,
        'author': book.author,
        'wordListSha256': book.wordListSha256,
      },
    };
  }

  static Future<SyncBackup> read(File file) => Isolate.run(() async {
    final json = await readJsonFile(file);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('Invalid sync backup data.');
    }
    return SyncBackup.fromJson(json);
  });

  Future<void> write(File file) =>
      Isolate.run(() => writeJsonFileAtomically(file, toJson()));
}

final _unicodeWhiteSpace = RegExp(
  '[\u0009-\u000d\u0020\u0085\u00a0\u1680\u2000-\u200a'
  '\u2028\u2029\u202f\u205f\u3000]+',
);

String bookWordListSha256(Iterable<TextSegment> segments) {
  late Digest digest;
  final hash = sha256.startChunkedConversion(
    _DigestSink((value) => digest = value),
  );
  void addFrame(String value) {
    final bytes = utf8.encode(value);
    hash.add(ascii.encode('${bytes.length}:'));
    hash.add(bytes);
  }

  for (final segment in segments) {
    addFrame(segment.id);
    addFrame(
      segment.text
          .split(_unicodeWhiteSpace)
          .where((word) => word.isNotEmpty)
          .join(' '),
    );
  }
  hash.close();
  return digest.toString();
}

class _DigestSink implements Sink<Digest> {
  final void Function(Digest) onDigest;
  _DigestSink(this.onDigest);

  @override
  void add(Digest value) => onDigest(value);

  @override
  void close() {}
}

final _invalidFileName = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');
final _trailingDotsAndSpaces = RegExp(r'[. ]+$');
final _windowsDeviceName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
  caseSensitive: false,
);

String syncBackupFileName(String title) {
  final sanitized = title.trim().replaceAll(_invalidFileName, '_');
  final truncated = StringBuffer();
  var byteCount = 0;
  for (final rune in sanitized.runes) {
    final character = String.fromCharCode(rune);
    byteCount += utf8.encode(character).length;
    if (byteCount > 230) break;
    truncated.write(character);
  }
  var stem = truncated.toString().replaceFirst(_trailingDotsAndSpaces, '');
  if (stem.isEmpty) stem = 'Book';
  if (_windowsDeviceName.hasMatch(stem)) stem = '_$stem';
  return '$stem.inkecho-sync.json';
}
