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
  final List<String>? partsSha256;
  final AudioTranscript? transcript;
  // Keep the nested JSON as stored, including fields Flutter doesn't use.
  final Map<String, dynamic> alignment;
  final ({String title, String author, String wordListSha256}) book;

  const SyncBackup({
    required this.createdAt,
    required this.app,
    required this.audio,
    this.partsSha256,
    this.transcript,
    required this.alignment,
    required this.book,
  });

  factory SyncBackup.fromJson(Map<String, dynamic> json) {
    final format = json['format'];
    if (format is! int) {
      throw const FormatException(
        'This file is not an Ink and Echo sync backup.',
      );
    }
    if (format != 1) {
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
      final rawParts = audio['partsSha256'] as List<dynamic>?;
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
          (platform == 'windows' && sourceName.contains('\\')) ||
          (rawParts != null &&
              (rawParts.length < 2 ||
                  !rawParts.every(
                    (part) => part is String && isSha256(part),
                  )))) {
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
        partsSha256: rawParts == null
            ? null
            : List<String>.unmodifiable(rawParts.cast<String>()),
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
        if (partsSha256 != null) 'partsSha256': partsSha256,
      },
      if (transcript != null)
        'transcript': {
          'modelIdentifier': transcript.modelIdentifier,
          'words': [for (final word in transcript.words) _encodeWord(word)],
        },
      'alignment': alignment,
      'book': {
        'title': book.title,
        'author': book.author,
        'wordListSha256': book.wordListSha256,
      },
    };
  }

  static List<Object> _encodeWord(AudioWord word) {
    final start = word.startSeconds < 0 ? 0.0 : word.startSeconds;
    final end = word.endSeconds < start ? start : word.endSeconds;
    return [word.text, start, end];
  }

  AlignmentMap? validatedAlignment(List<TextSegment> segments) {
    try {
      final map = AlignmentMap.fromJson(alignment);
      final counts = {
        for (final segment in segments)
          segment.id: tokenizeWords(segment.text).length,
      };
      bool validInterval(double start, double end) =>
          start >= 0 && end >= start && end.isFinite;

      for (final word in map.words) {
        if (word.wordIndex < 0 ||
            word.wordIndex >= (counts[word.segmentId] ?? 0) ||
            !validInterval(word.startSeconds, word.endSeconds)) {
          return null;
        }
      }
      for (final sentence in map.sentences) {
        if (!counts.containsKey(sentence.segmentId) ||
            sentence.sentenceIndex < 0 ||
            !validInterval(sentence.startSeconds, sentence.endSeconds)) {
          return null;
        }
      }
      for (final entry in (alignment['wordTimes'] as List? ?? const [])) {
        final times = entry as Map<String, dynamic>;
        final count = counts[times['segmentId']];
        final indices = times['wordIndices'] as List;
        final starts = times['starts'] as List;
        final matchedFraction = times['matchedFraction'] as num? ?? 1;
        if (count == null ||
            indices.length != starts.length ||
            !starts.every((time) => time is num && time.isFinite) ||
            !(matchedFraction >= 0 && matchedFraction <= 1)) {
          return null;
        }
        var previous = -1;
        for (final index in indices) {
          if (index is! int || index <= previous || index >= count) return null;
          previous = index;
        }
      }
      return map;
    } on TypeError {
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<SyncBackup> readFromFile(File file) async {
    final Object? decoded;
    try {
      decoded = await readJsonFile(file);
    } on FormatException {
      throw const FormatException(
        'This file is not an Ink and Echo sync backup.',
      );
    } on StateError {
      throw const FormatException(
        'This file is not an Ink and Echo sync backup.',
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'This file is not an Ink and Echo sync backup.',
      );
    }
    return SyncBackup.fromJson(decoded);
  }

  static Future<SyncBackup> read(File file) =>
      Isolate.run(() => readFromFile(file));

  Future<void> writeToFile(File file) => writeJsonFileAtomically(file, toJson());

  Future<void> write(File file) => Isolate.run(() => writeToFile(file));
}

class AudioChaptersMetadata {
  final int chapterCount;
  final List<String>? partsSha256;

  const AudioChaptersMetadata({required this.chapterCount, this.partsSha256});

  static const singleFile = AudioChaptersMetadata(chapterCount: 0);

  bool get isLegacyMultipart => partsSha256 == null && chapterCount >= 2;

  static Future<AudioChaptersMetadata> readNextTo(File audioFile) async {
    final file = File('${audioFile.parent.path}/chapters.json');
    if (!await file.exists()) return singleFile;
    try {
      final decoded = await readJsonFile(file);
      if (decoded is! Map<String, dynamic>) return singleFile;
      final rawChapters = decoded['chapters'];
      final chapterCount =
          rawChapters is List &&
              rawChapters.every((entry) => entry is Map<String, dynamic>)
          ? rawChapters.length
          : 0;
      final rawParts = decoded['partsSha256'];
      if (rawParts != null) {
        if (rawParts is List &&
            rawParts.length >= 2 &&
            rawParts.every((part) => part is String && isSha256(part))) {
          return AudioChaptersMetadata(
            chapterCount: chapterCount,
            partsSha256: List<String>.unmodifiable(rawParts.cast<String>()),
          );
        }
        return singleFile;
      }
      if (chapterCount >= 2) {
        return AudioChaptersMetadata(chapterCount: chapterCount);
      }
      return singleFile;
    } catch (_) {
      return singleFile;
    }
  }
}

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
    // Hash the indexed tokens so differing parser or tokenizer output triggers a rebuild.
    addFrame(tokenizeWords(segment.text).join(' '));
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
final _edgeDotsAndSpace = RegExp(r'^[.\s]+|[.\s]+$');
final _windowsDeviceName = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(?:\.|$)',
  caseSensitive: false,
);

String syncBackupFileName(String title) {
  final sanitized = title
      .replaceAll(_edgeDotsAndSpace, '')
      .replaceAll(_invalidFileName, '_');
  final truncated = StringBuffer();
  var byteCount = 0;
  for (final rune in sanitized.runes) {
    final character = String.fromCharCode(rune);
    byteCount += utf8.encode(character).length;
    if (byteCount > 180) break;
    truncated.write(character);
  }
  var stem = truncated.toString().replaceAll(_edgeDotsAndSpace, '');
  if (stem.isEmpty) stem = 'Book';
  if (_windowsDeviceName.hasMatch(stem)) stem = '_$stem';
  return '$stem.inkecho-sync.json';
}
