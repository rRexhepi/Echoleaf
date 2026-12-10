import 'dart:io';
import 'dart:math' as math;

import '../alignment/alignment_types.dart';
import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import 'embedded_audio_chapters.dart';

/// Matches `AlignmentMap.roughMatchThreshold` on the Apple side (`0.5`).
const _kRoughMatchThreshold = 0.5;

/// Optional embedded audio chapter reader (e.g. M4B `chpl`/chapter track).
typedef EmbeddedAudioChaptersReader =
    Future<List<({String title, double startSeconds})>> Function(File file);

/// A single chapter marker on an audiobook's timeline.
class AudiobookChapter {
  final String title;
  final double startSeconds;

  const AudiobookChapter({required this.title, required this.startSeconds});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudiobookChapter &&
          other.title == title &&
          other.startSeconds == startSeconds;

  @override
  int get hashCode => Object.hash(title, startSeconds);

  @override
  String toString() => 'AudiobookChapter($title @ ${startSeconds}s)';
}

/// Resolves chapters for a [StoredBook] using the same 3-tier order as
/// Apple's `CarPlayChapters`:
/// 1. `chapters.json` next to the audiobook (multi-part stitched books).
/// 2. Embedded container chapters via [readEmbedded] (when available).
/// 3. Aligned ebook chapter timeline (`alignment.json` + `book.segments`).
class AudiobookChapterLoader {
  final LibraryStorage storage;
  final EmbeddedAudioChaptersReader? readEmbedded;

  const AudiobookChapterLoader({
    required this.storage,
    this.readEmbedded = readEmbeddedAudioChapters,
  });

  Future<List<AudiobookChapter>> loadFor(
    StoredBook book, {
    double? durationSeconds,
  }) async {
    final audioPath = book.audioPath;
    if (audioPath == null || audioPath.isEmpty) return const [];
    final audioFile = File(audioPath);
    if (!audioFile.existsSync()) return const [];

    // 1. Stitched multipart sidecar: <bookDir>/chapters.json
    final sidecarChapters = await _loadSidecarChapters(
      audioFile,
      durationSeconds: durationSeconds,
    );
    if (sidecarChapters.isNotEmpty) return sidecarChapters;

    // 2. Embedded chapters (e.g. single-file M4B) when a reader is wired.
    final embeddedReader = readEmbedded;
    if (embeddedReader != null) {
      try {
        final raw = await embeddedReader(audioFile);
        final candidates = <AudiobookChapter>[
          for (var i = 0; i < raw.length; i++)
            AudiobookChapter(
              title: _normalizeTitle(raw[i].title, i),
              startSeconds: raw[i].startSeconds,
            ),
        ];
        final playable = _filterPlayable(
          candidates,
          durationSeconds: durationSeconds,
        );
        if (playable.isNotEmpty) return playable;
      } catch (_) {
        // Corrupt or unsupported container metadata — fall through cleanly.
      }
    }

    // 3. Aligned ebook timeline fallback (`alignment.json` + `book.segments`).
    return _loadAlignedChapters(book, durationSeconds: durationSeconds);
  }

  Future<List<AudiobookChapter>> _loadSidecarChapters(
    File audioFile, {
    double? durationSeconds,
  }) async {
    final file = File('${audioFile.parent.path}/chapters.json');
    if (!file.existsSync()) return const [];
    try {
      final decoded = await readJsonFile(file);
      if (decoded is! Map<String, dynamic>) return const [];
      final rawChapters = decoded['chapters'];
      if (rawChapters is! List) return const [];
      final parsed = <AudiobookChapter>[];
      for (var i = 0; i < rawChapters.length; i++) {
        final entry = rawChapters[i];
        if (entry is! Map<String, dynamic>) continue;
        final rawStart = entry['startSeconds'];
        if (rawStart is! num) continue;
        final start = rawStart.toDouble();
        final rawTitle = entry['title'] is String
            ? entry['title'] as String
            : null;
        parsed.add(
          AudiobookChapter(
            title: _normalizeTitle(rawTitle, parsed.length),
            startSeconds: start,
          ),
        );
      }
      return _filterPlayable(parsed, durationSeconds: durationSeconds);
    } catch (_) {
      return const [];
    }
  }

  Future<List<AudiobookChapter>> _loadAlignedChapters(
    StoredBook book, {
    double? durationSeconds,
  }) async {
    if (book.alignmentPath == null || book.segments.isEmpty) return const [];
    final AlignmentMap? map;
    try {
      map = await storage.loadAlignment(book);
    } catch (_) {
      return const [];
    }
    if (map == null || map.words.isEmpty) return const [];
    return fromAlignment(
      book.segments,
      map,
      durationSeconds: durationSeconds,
    );
  }

  /// Derives chapter starts from an in-memory [AlignmentMap] and [segments]
  /// using the same confidence and outlier filter as [_loadAlignedChapters].
  static List<AudiobookChapter> fromAlignment(
    List<TextSegment> segments,
    AlignmentMap map, {
    double? durationSeconds,
  }) {
    if (segments.isEmpty || map.words.isEmpty) return const [];

    final anchorsBySegment = <String, List<WordAnchor>>{};
    for (final word in map.words) {
      if (!word.startSeconds.isFinite || word.startSeconds < 0) continue;
      anchorsBySegment.putIfAbsent(word.segmentId, () => []).add(word);
    }

    final chapters = <AudiobookChapter>[];
    var previousStart = double.negativeInfinity;
    for (final segment in segments) {
      final words = anchorsBySegment[segment.id];
      if (words == null || words.isEmpty) continue;
      final start = _alignedStart(words);
      if (start == null || !start.isFinite || start <= previousStart) continue;
      if (durationSeconds != null &&
          durationSeconds > 0 &&
          start >= durationSeconds) {
        continue;
      }
      chapters.add(
        AudiobookChapter(
          title: _normalizeTitle(segment.title, chapters.length),
          startSeconds: start,
        ),
      );
      previousStart = start;
    }
    return chapters;
  }

  /// Mirrors `CarPlayChapters.alignedStart`: read opening anchors in text order
  /// and reject a lone early outlier anchor that landed in the previous chapter.
  static double? _alignedStart(List<WordAnchor> words) {
    final reliable = words
        .where((w) => w.confidence >= _kRoughMatchThreshold)
        .toList();
    final pool = reliable.isEmpty ? [...words] : reliable;
    pool.sort((a, b) => a.wordIndex.compareTo(b.wordIndex));
    if (pool.isEmpty) return null;
    final first = pool[0];
    if (pool.length == 1) return first.startSeconds;
    final second = pool[1];
    if (first.startSeconds > second.startSeconds) return second.startSeconds;
    if (pool.length < 3) return first.startSeconds;
    final third = pool[2];
    final secondsPerWord =
        (third.startSeconds - second.startSeconds) /
        math.max(1, third.wordIndex - second.wordIndex);
    final expectedGap =
        secondsPerWord * math.max(1, second.wordIndex - first.wordIndex);
    if (secondsPerWord > 0 &&
        (second.startSeconds - first.startSeconds) >
            math.max(8.0, 4.0 * expectedGap)) {
      return second.startSeconds;
    }
    return first.startSeconds;
  }

  static List<AudiobookChapter> _filterPlayable(
    List<AudiobookChapter> candidates, {
    double? durationSeconds,
  }) {
    final valid = candidates.where((c) {
      if (!c.startSeconds.isFinite || c.startSeconds < 0) return false;
      if (durationSeconds != null &&
          durationSeconds > 0 &&
          c.startSeconds >= durationSeconds) {
        return false;
      }
      return true;
    }).toList()..sort((a, b) => a.startSeconds.compareTo(b.startSeconds));

    final seenStarts = <double>{};
    final out = <AudiobookChapter>[];
    for (final chapter in valid) {
      if (seenStarts.add(chapter.startSeconds)) {
        out.add(chapter);
      }
    }
    return out;
  }

  static String _normalizeTitle(String? title, int index) {
    final trimmed = title?.trim();
    if (trimmed == null || trimmed.isEmpty) return 'Chapter ${index + 1}';
    return trimmed;
  }
}

/// Returns the active chapter at [positionSeconds], or `null` if [chapters] is
/// empty or [positionSeconds] precedes the first chapter.
AudiobookChapter? currentChapterAt(
  List<AudiobookChapter> chapters,
  double positionSeconds,
) {
  if (chapters.isEmpty) return null;
  AudiobookChapter? active;
  for (final chapter in chapters) {
    if (chapter.startSeconds <= positionSeconds + 0.05) {
      active = chapter;
    } else {
      break;
    }
  }
  return active;
}

/// Returns the next chapter strictly after [positionSeconds] (+50 ms guard),
/// matching `CarPlaySceneDelegate.skipChapter(forward: true)`.
AudiobookChapter? nextChapterAt(
  List<AudiobookChapter> chapters,
  double positionSeconds,
) {
  for (final chapter in chapters) {
    if (chapter.startSeconds > positionSeconds + 0.05) {
      return chapter;
    }
  }
  return null;
}

/// Returns the previous chapter target: if more than 3 seconds into a chapter,
/// restarts the current chapter; otherwise jumps to the preceding chapter.
/// Matches `CarPlaySceneDelegate.skipChapter(forward: false)`.
AudiobookChapter? previousChapterAt(
  List<AudiobookChapter> chapters,
  double positionSeconds,
) {
  if (chapters.isEmpty) return null;
  AudiobookChapter? target;
  for (final chapter in chapters) {
    if (chapter.startSeconds <= positionSeconds - 3.0) {
      target = chapter;
    } else {
      break;
    }
  }
  return target ?? chapters.first;
}
