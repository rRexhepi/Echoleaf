import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path_provider/path_provider.dart';

import '../alignment/alignment_types.dart';
import 'json_file.dart';
import 'reading_progress.dart';

/// Per-book on-disk record under the platform's application support dir:
/// `Books/<id>/book.epub`, `book.json` (metadata + segments),
/// `audiobook.<ext>` (optional), `alignment.json` (optional, AlignmentMap),
/// `cover` (optional bytes). Mirrors the Apple build's layout under
/// `~/Library/Application Support/InkAndEcho/Books/...` so a future sync
/// feature can ship without a migration.
class StoredBook {
  final String id;
  final String title;
  final String author;
  final List<TextSegment> segments;
  final String? coverPath;
  final String? audioPath;
  final String? audioOriginalFileName;
  final String? alignmentPath;
  final DateTime addedAt;
  final int currentSegmentIndex;
  final int currentPageInChapter;
  final int? currentWordIndex;
  final int? currentGlobalWordIndex;
  final int? totalWordCount;
  final int? totalPageCount;
  final double? currentAudioSeconds;
  final DateTime? lastPlayedAt;
  final DateTime? lastOpenedAt;
  final DateTime? progressUpdatedAt;

  const StoredBook({
    required this.id,
    required this.title,
    required this.author,
    required this.segments,
    this.coverPath,
    this.audioPath,
    this.audioOriginalFileName,
    this.alignmentPath,
    required this.addedAt,
    this.currentSegmentIndex = 0,
    this.currentPageInChapter = 0,
    this.currentWordIndex,
    this.currentGlobalWordIndex,
    this.totalWordCount,
    this.totalPageCount,
    this.currentAudioSeconds,
    this.lastPlayedAt,
    this.lastOpenedAt,
    this.progressUpdatedAt,
  });

  /// Whether this book has any saved reading or listening position from before
  /// [progressUpdatedAt] existed.
  bool get hasLegacyProgress =>
      currentSegmentIndex > 0 ||
      currentPageInChapter > 0 ||
      (currentWordIndex ?? 0) > 0 ||
      (currentGlobalWordIndex ?? 0) > 0 ||
      (currentAudioSeconds ?? 0) > 0;

  /// Whether this book has been opened or has recorded reading/listening
  /// progress.
  bool get hasBeenOpened =>
      lastOpenedAt != null ||
      currentGlobalWordIndex != null ||
      lastPlayedAt != null;

  /// Most recent user interaction timestamp across reading and audio playback,
  /// used for selecting the Continue card without conflating recency with
  /// sync-backup freshness ([progressUpdatedAt]).
  DateTime? get lastRecencyAt {
    DateTime? latest = lastOpenedAt;
    if (lastPlayedAt != null &&
        (latest == null || lastPlayedAt!.isAfter(latest))) {
      latest = lastPlayedAt;
    }
    return latest;
  }

  /// Whole reading percent `0..100` derived strictly from persisted progress
  /// fields (never paginating or tokenizing on the library screen), or `null`
  /// when unopened or when no denominator is known.
  int? get displayPercent {
    if (!hasBeenOpened) return null;
    return computeReadingPercent(
      globalWordIndex: currentGlobalWordIndex,
      totalWordCount: totalWordCount,
      currentPage: currentPageInChapter,
      totalPages: totalPageCount,
    );
  }

  StoredBook copyWith({
    String? coverPath,
    String? audioPath,
    String? alignmentPath,
    int? currentSegmentIndex,
    int? currentPageInChapter,
    int? currentWordIndex,
    bool clearCurrentWordIndex = false,
    int? currentGlobalWordIndex,
    bool clearCurrentGlobalWordIndex = false,
    int? totalWordCount,
    int? totalPageCount,
    double? currentAudioSeconds,
    bool clearCurrentAudioSeconds = false,
    DateTime? lastPlayedAt,
    DateTime? lastOpenedAt,
    DateTime? progressUpdatedAt,
    bool clearProgressUpdatedAt = false,
  }) =>
      StoredBook(
        id: id,
        title: title,
        author: author,
        segments: segments,
        coverPath: coverPath ?? this.coverPath,
        audioPath: audioPath ?? this.audioPath,
        audioOriginalFileName: audioOriginalFileName,
        alignmentPath: alignmentPath ?? this.alignmentPath,
        addedAt: addedAt,
        currentSegmentIndex: currentSegmentIndex ?? this.currentSegmentIndex,
        currentPageInChapter:
            currentPageInChapter ?? this.currentPageInChapter,
        currentWordIndex: clearCurrentWordIndex
            ? null
            : (currentWordIndex ?? this.currentWordIndex),
        currentGlobalWordIndex: clearCurrentGlobalWordIndex
            ? null
            : (currentGlobalWordIndex ?? this.currentGlobalWordIndex),
        totalWordCount: totalWordCount ?? this.totalWordCount,
        totalPageCount: totalPageCount ?? this.totalPageCount,
        currentAudioSeconds: clearCurrentAudioSeconds
            ? null
            : (currentAudioSeconds ?? this.currentAudioSeconds),
        lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
        lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
        progressUpdatedAt: clearProgressUpdatedAt
            ? null
            : (progressUpdatedAt ?? this.progressUpdatedAt),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'author': author,
        'segments': segments
            .map((s) => {'id': s.id, 'title': s.title, 'text': s.text})
            .toList(growable: false),
        'coverPath': coverPath,
        'audioPath': audioPath,
        if (audioOriginalFileName != null)
          'audioOriginalFileName': audioOriginalFileName,
        'alignmentPath': alignmentPath,
        'addedAt': addedAt.toUtc().toIso8601String(),
        'currentSegmentIndex': currentSegmentIndex,
        'currentPageInChapter': currentPageInChapter,
        if (currentWordIndex != null) 'currentWordIndex': currentWordIndex,
        if (currentGlobalWordIndex != null)
          'currentGlobalWordIndex': currentGlobalWordIndex,
        if (totalWordCount != null) 'totalWordCount': totalWordCount,
        if (totalPageCount != null) 'totalPageCount': totalPageCount,
        'currentAudioSeconds': currentAudioSeconds,
        if (lastPlayedAt != null)
          'lastPlayedAt': lastPlayedAt!.toUtc().toIso8601String(),
        if (lastOpenedAt != null)
          'lastOpenedAt': lastOpenedAt!.toUtc().toIso8601String(),
        if (progressUpdatedAt != null)
          'progressUpdatedAt': iso8601UtcMillis(progressUpdatedAt!),
      };

  factory StoredBook.fromJson(Map<String, dynamic> j) => StoredBook(
        id: j['id'] as String,
        title: j['title'] as String,
        author: j['author'] as String,
        segments: (j['segments'] as List)
            .map((e) => TextSegment(
                  id: (e as Map<String, dynamic>)['id'] as String,
                  title: e['title'] as String?,
                  text: e['text'] as String,
                ))
            .toList(growable: false),
        coverPath: j['coverPath'] as String?,
        audioPath: j['audioPath'] as String?,
        audioOriginalFileName: j['audioOriginalFileName'] as String?,
        alignmentPath: j['alignmentPath'] as String?,
        addedAt: DateTime.parse(j['addedAt'] as String),
        currentSegmentIndex: (j['currentSegmentIndex'] as int?) ?? 0,
        currentPageInChapter: (j['currentPageInChapter'] as int?) ?? 0,
        currentWordIndex: (j['currentWordIndex'] as num?)?.toInt(),
        currentGlobalWordIndex:
            (j['currentGlobalWordIndex'] as num?)?.toInt(),
        totalWordCount: (j['totalWordCount'] as num?)?.toInt(),
        totalPageCount: (j['totalPageCount'] as num?)?.toInt(),
        currentAudioSeconds: (j['currentAudioSeconds'] as num?)?.toDouble(),
        lastPlayedAt: j['lastPlayedAt'] is String
            ? DateTime.tryParse(j['lastPlayedAt'] as String)
            : null,
        lastOpenedAt: j['lastOpenedAt'] is String
            ? DateTime.tryParse(j['lastOpenedAt'] as String)
            : null,
        progressUpdatedAt: j['progressUpdatedAt'] is String
            ? DateTime.tryParse(j['progressUpdatedAt'] as String)?.toUtc()
            : null,
      );
}

class LibraryStorage {
  Directory? _root;

  LibraryStorage({Directory? root}) : _root = root;

  Future<Directory> _ensureRoot() async {
    if (_root != null) return _root!;
    final base = await getApplicationSupportDirectory();
    final root = Directory('${base.path}/Books');
    if (!root.existsSync()) await root.create(recursive: true);
    _root = root;
    return root;
  }

  /// The app's data folder that holds `Books/` (library backup waiting
  /// entries live beside it, in `PendingBackup/`).
  Future<Directory> appDataDirectory() async => (await _ensureRoot()).parent;

  /// The book's folder when it exists; never creates it (a read that must
  /// not undo a delete in flight).
  Future<Directory?> existingBookDir(String id) async {
    final root = await _ensureRoot();
    final dir = Directory('${root.path}/$id');
    return dir.existsSync() ? dir : null;
  }

  Future<Directory> bookDir(String id) async {
    final root = await _ensureRoot();
    final dir = Directory('${root.path}/$id');
    if (!dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  Future<StoredBook?> _readManifest(File manifest) async {
    if (!manifest.existsSync()) return null;
    try {
      final mtime = manifest.lastModifiedSync().toUtc();
      final j = jsonDecode(await manifest.readAsString())
          as Map<String, dynamic>;
      final book = StoredBook.fromJson(j);
      if (book.progressUpdatedAt == null && book.hasLegacyProgress) {
        final playedAt = book.lastPlayedAt?.toUtc();
        final latestLegacy = (playedAt != null && playedAt.isAfter(mtime))
            ? playedAt
            : mtime;
        final migratedStamp = truncateToUtcMillis(latestLegacy);
        final migrated = book.copyWith(progressUpdatedAt: migratedStamp);
        try {
          await save(migrated);
        } catch (_) {
          // Best effort: keep the migrated stamp in memory even if disk is read-only.
        }
        return migrated;
      }
      return book;
    } catch (_) {
      return null;
    }
  }

  Future<List<StoredBook>> loadAll() async {
    final root = await _ensureRoot();
    final out = <StoredBook>[];
    for (final entity in root.listSync()) {
      if (entity is! Directory) continue;
      final manifest = File('${entity.path}/book.json');
      final book = await _readManifest(manifest);
      if (book != null) out.add(book);
    }
    out.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return out;
  }

  Future<void> save(StoredBook book) async {
    final dir = await bookDir(book.id);
    await writeJsonFileAtomically(File('${dir.path}/book.json'), book.toJson());
  }

  /// Load a single book by id. Returns null if the manifest is missing
  /// or corrupt; never throws.
  Future<StoredBook?> find(String id) async {
    final dir = await bookDir(id);
    final manifest = File('${dir.path}/book.json');
    return _readManifest(manifest);
  }

  Future<void> delete(String id) async {
    final dir = await bookDir(id);
    if (dir.existsSync()) await dir.delete(recursive: true);
  }

  Future<AlignmentMap?> loadAlignment(StoredBook book) async {
    if (book.alignmentPath == null) return null;
    final f = File(book.alignmentPath!);
    if (!f.existsSync()) return null;
    // Multi-MB JSON: parse off the main isolate so opening an aligned book
    // doesn't jank the UI. (Isolate.run rather than compute() keeps this
    // file Flutter-free.)
    final json = await f.readAsString();
    return Isolate.run(() => AlignmentMap.fromJsonString(json));
  }

  Future<String> writeAlignment(StoredBook book, AlignmentMap map) =>
      writeAlignmentJson(book, map.toJson());

  Future<String> writeAlignmentJson(
    StoredBook book,
    Map<String, dynamic> json,
  ) async {
    final dir = await bookDir(book.id);
    final f = File('${dir.path}/alignment.json');
    await Isolate.run(() => writeJsonFileAtomically(f, json));
    return f.path;
  }
}
