import 'dart:convert';
import 'dart:typed_data';

import '../alignment/sync_backup.dart' show SyncBackupProgress, syncBackupFileStem;
import '../annotations/annotation_exchange.dart';
import '../persistence/reading_progress.dart' show iso8601UtcMillis;
import 'backup_errors.dart';
import 'backup_zip_reader.dart';

/// The Echoleaf library backup format, version 1 (FORMAT.md, shared with the
/// Swift half). Pure data and checks: no files, no Flutter widgets.
abstract final class BackupFormat {
  static const formatName = 'echoleaf-library-backup';
  static const version = 1;
  static const fileExtension = 'echoleaf-backup';
  static const defaultLibraryName = 'Echoleaf Library';

  static const contentsData = 'data';
  static const contentsDataAndFiles = 'data+files';

  static const manifestName = 'manifest.json';
  static const settingsName = 'settings.json';

  // Limits, decompressed, enforced while streaming (section 9).
  static const maxManifestBytes = 4 << 20;
  static const maxSettingsBytes = 1 << 20;
  static const maxStateBytes = 16 << 20;
  static const maxSyncBytes = 64 << 20;
  static const maxCoverBytes = 16 << 20;
  static const maxEbookBytes = 1 << 30;
  static const maxAudioBytes = 16 << 30;
  static const maxBooks = 5000;
  static const maxEntriesPerBook = 20;
  static const maxUnknownEntries = 1000;
  /// manifest.json, settings.json and every state.json together (sync
  /// files and covers are capped alone, unknown entries never read).
  static const maxDataTotalBytes = 256 << 20;

  /// The writer's refusal when the data passes a reader limit (FORMAT.md
  /// section 13 has no shared string for it).
  static const tooMuchDataMessage =
      'This library has too much data for one backup here. '
      'Back up fewer books.';

  static final keyPattern = RegExp(r'^[a-z0-9][a-z0-9-]{0,63}$');
  static final sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
  static final audioExtensionPattern = RegExp(r'^[a-z0-9]{1,8}$');
  static const ebookExtensions = {'epub', 'mobi', 'pdf'};

  static String statePath(String key) => 'library/$key/state.json';
  static String syncPath(String key) => 'library/$key/sync.inkecho-sync.json';
  static String coverPath(String key, String ext) => 'library/$key/cover.$ext';
  static String ebookPath(String key, String ext) => 'files/$key/book.$ext';
  static String audioPath(String key, String ext) => 'files/$key/audio.$ext';

  /// `<Library name or "Echoleaf Library"> <YYYY-MM-DD>.echoleaf-backup`,
  /// the name made safe as the sync backup file stem.
  static String fileName(DateTime when, {String? libraryName}) {
    final local = when.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final date = '${local.year.toString().padLeft(4, '0')}-'
        '${two(local.month)}-${two(local.day)}';
    final name = (libraryName == null || libraryName.trim().isEmpty)
        ? defaultLibraryName
        : libraryName.trim();
    return '${syncBackupFileStem('$name $date')}.$fileExtension';
  }
}

/// ISO 8601 UTC with milliseconds (`2026-12-12T10:00:00.000Z`).
String formatBackupDate(DateTime value) => iso8601UtcMillis(value);

/// Accepts timestamps with or without fractions, with `Z` or an offset.
DateTime? parseBackupDate(Object? raw) =>
    raw is String ? SharedAnnotation.parseWireIso8601(raw) : null;

/// One book's failure, said plainly in the end summary.
class BackupSkip {
  const BackupSkip(this.title, this.reason);

  final String title;
  final String reason;

  @override
  String toString() => '$title: $reason';
}

class BackupFingerprint {
  const BackupFingerprint({
    required this.wordListSha256,
    this.ebookFileSha256,
    this.ebookSourceSha256,
  });

  final String wordListSha256;
  final String? ebookFileSha256;

  /// The original file when the stored copy was converted (a Calibre PDF on
  /// Flutter desktop), FORMAT.md section 4.
  final String? ebookSourceSha256;

  Map<String, dynamic> toJson() => {
    'wordListSha256': wordListSha256,
    'ebookFileSha256': ?ebookFileSha256,
    'ebookSourceSha256': ?ebookSourceSha256,
  };
}

class BackupAudioInfo {
  const BackupAudioInfo({
    required this.sha256,
    required this.durationSeconds,
    this.originalFileName,
    required this.extension,
    this.partsSha256,
  });

  final String sha256;
  final double durationSeconds;
  /// Absent when the backup did not name it (a display name is then
  /// `audiobook.<ext>`).
  final String? originalFileName;

  String get displayFileName => originalFileName ?? 'audiobook.$extension';
  final String extension;
  final List<String>? partsSha256;

  Map<String, dynamic> toJson() => {
    'sha256': sha256,
    'durationSeconds': durationSeconds,
    'originalFileName': ?originalFileName,
    if (partsSha256 != null) 'partsSha256': partsSha256,
    'extension': extension,
  };
}

class BackupFileRef {
  const BackupFileRef({
    required this.path,
    required this.bytes,
    required this.sha256,
  });

  final String path;
  final int bytes;
  final String sha256;

  Map<String, dynamic> toJson() => {
    'path': path,
    'bytes': bytes,
    'sha256': sha256,
  };
}

/// A manifest book entry (section 3).
class BackupBookEntry {
  const BackupBookEntry({
    required this.key,
    required this.title,
    required this.author,
    required this.fingerprint,
    required this.ebookExtension,
    required this.hasSync,
    this.addedAt,
    this.lastReadAt,
    this.audio,
    this.coverPath,
    this.ebookFile,
    this.audioFiles = const [],
  });

  final String key;
  final String title;
  final String author;
  final DateTime? addedAt;
  final DateTime? lastReadAt;
  final BackupFingerprint fingerprint;
  final String ebookExtension;
  final BackupAudioInfo? audio;
  final bool hasSync;
  final String? coverPath;
  final BackupFileRef? ebookFile;
  final List<BackupFileRef> audioFiles;

  String get statePath => BackupFormat.statePath(key);
  String get syncPath => BackupFormat.syncPath(key);

  Map<String, dynamic> toJson() => {
    'key': key,
    'title': title,
    'author': author,
    if (addedAt != null) 'addedAt': formatBackupDate(addedAt!),
    if (lastReadAt != null) 'lastReadAt': formatBackupDate(lastReadAt!),
    'fingerprint': fingerprint.toJson(),
    'ebook': {'extension': ebookExtension},
    if (audio != null) 'audio': audio!.toJson(),
    'hasSync': hasSync,
    if (coverPath != null) 'cover': {'path': coverPath},
    if (ebookFile != null || audioFiles.isNotEmpty)
      'files': {
        if (ebookFile != null) 'ebook': ebookFile!.toJson(),
        if (audioFiles.isNotEmpty)
          'audio': [for (final file in audioFiles) file.toJson()],
      },
  };

  /// Reads and checks one entry. Throws [FormatException] when the entry is
  /// malformed: that one book is skipped and reported.
  static BackupBookEntry parse(Object? raw) {
    const bad = FormatException('damaged');
    if (raw is! Map<String, dynamic>) throw bad;
    final key = raw['key'];
    if (key is! String || !BackupFormat.keyPattern.hasMatch(key)) throw bad;
    final title = raw['title'];
    final author = raw['author'];
    if (title is! String) throw bad;
    if (author is! String) throw bad;
    final fingerprint = raw['fingerprint'];
    if (fingerprint is! Map<String, dynamic>) throw bad;
    final words = fingerprint['wordListSha256'];
    final file = fingerprint['ebookFileSha256'];
    final source = fingerprint['ebookSourceSha256'];
    if (words is! String || !BackupFormat.sha256Pattern.hasMatch(words)) {
      throw bad;
    }
    for (final hash in [file, source]) {
      if (hash != null &&
          (hash is! String || !BackupFormat.sha256Pattern.hasMatch(hash))) {
        throw bad;
      }
    }
    final ebook = raw['ebook'];
    final ext = ebook is Map<String, dynamic> ? ebook['extension'] : null;
    if (ext is! String || !BackupFormat.ebookExtensions.contains(ext)) {
      throw bad;
    }
    BackupAudioInfo? audio;
    final rawAudio = raw['audio'];
    if (rawAudio != null) {
      if (rawAudio is! Map<String, dynamic>) throw bad;
      final sha = rawAudio['sha256'];
      final duration = rawAudio['durationSeconds'];
      final name = rawAudio['originalFileName'];
      final audioExt = rawAudio['extension'];
      final parts = rawAudio['partsSha256'];
      if (sha is! String || !BackupFormat.sha256Pattern.hasMatch(sha)) {
        throw bad;
      }
      if (duration != null &&
          (duration is! num || !duration.isFinite || duration < 0)) {
        throw bad;
      }
      if (name != null && name is! String) throw bad;
      if (audioExt is! String ||
          !BackupFormat.audioExtensionPattern.hasMatch(audioExt)) {
        throw bad;
      }
      if (parts != null &&
          (parts is! List ||
              parts.length < 2 ||
              !parts.every(
                (p) => p is String && BackupFormat.sha256Pattern.hasMatch(p),
              ))) {
        throw bad;
      }
      audio = BackupAudioInfo(
        sha256: sha,
        durationSeconds: (duration as num?)?.toDouble() ?? 0,
        originalFileName: name as String?,
        extension: audioExt,
        partsSha256: parts == null ? null : List<String>.from(parts as List),
      );
    }
    final hasSync = raw['hasSync'];
    if (hasSync != null && hasSync is! bool) throw bad;
    String? coverPath;
    final cover = raw['cover'];
    if (cover != null) {
      final path = cover is Map<String, dynamic> ? cover['path'] : null;
      if (path != BackupFormat.coverPath(key, 'jpg') &&
          path != BackupFormat.coverPath(key, 'png')) {
        throw bad;
      }
      coverPath = path as String;
    }
    BackupFileRef? ebookFile;
    var audioFiles = const <BackupFileRef>[];
    final files = raw['files'];
    if (files != null) {
      if (files is! Map<String, dynamic>) throw bad;
      final rawEbook = files['ebook'];
      if (rawEbook != null) {
        ebookFile = _fileRef(rawEbook, BackupFormat.ebookPath(key, ext));
      }
      final rawAudioFiles = files['audio'];
      if (rawAudioFiles != null) {
        // v1 has at most one audio entry at the fixed path: an empty list is
        // no audio (as leaving the key out), more than one makes the book
        // malformed (never stitched).
        if (rawAudioFiles is! List || rawAudioFiles.length > 1) throw bad;
        if (rawAudioFiles.isNotEmpty) {
          if (audio == null) throw bad;
          final expected = BackupFormat.audioPath(key, audio.extension);
          audioFiles = [_fileRef(rawAudioFiles.single, expected)];
        }
      }
    }
    return BackupBookEntry(
      key: key,
      title: title,
      author: author,
      addedAt: parseBackupDate(raw['addedAt']),
      lastReadAt: parseBackupDate(raw['lastReadAt']),
      fingerprint: BackupFingerprint(
        wordListSha256: words,
        ebookFileSha256: file as String?,
        ebookSourceSha256: source as String?,
      ),
      ebookExtension: ext,
      audio: audio,
      hasSync: (hasSync as bool?) ?? false,
      coverPath: coverPath,
      ebookFile: ebookFile,
      audioFiles: audioFiles,
    );
  }

  static BackupFileRef _fileRef(Object? raw, String expectedPath) {
    const bad = FormatException('damaged');
    if (raw is! Map<String, dynamic>) throw bad;
    final path = raw['path'];
    final bytes = raw['bytes'];
    final sha = raw['sha256'];
    if (path != expectedPath) throw bad;
    if (bytes is! int || bytes < 0) throw bad;
    if (sha is! String || !BackupFormat.sha256Pattern.hasMatch(sha)) throw bad;
    return BackupFileRef(path: expectedPath, bytes: bytes, sha256: sha);
  }
}

/// manifest.json (section 3), with the books that passed their checks and
/// the ones that did not.
class BackupManifest {
  const BackupManifest({
    required this.createdAt,
    required this.platform,
    required this.appVersion,
    required this.contents,
    required this.settingsIncluded,
    required this.dataBytes,
    required this.filesBytes,
    required this.books,
    this.skipped = const [],
    this.libraryName,
  });

  final DateTime createdAt;
  final String platform;
  final String appVersion;
  final String contents;
  final bool settingsIncluded;
  final int dataBytes;
  final int filesBytes;
  final List<BackupBookEntry> books;
  final List<BackupSkip> skipped;
  final String? libraryName;

  bool get withFiles => contents == BackupFormat.contentsDataAndFiles;

  Map<String, dynamic> toJson() => {
    'format': BackupFormat.formatName,
    'formatVersion': BackupFormat.version,
    'createdAt': formatBackupDate(createdAt),
    'app': {'platform': platform, 'version': appVersion},
    'contents': contents,
    'settingsIncluded': settingsIncluded,
    'sizes': {'dataBytes': dataBytes, 'filesBytes': filesBytes},
    if (libraryName != null) 'libraryName': libraryName,
    'books': [for (final book in books) book.toJson()],
  };

  /// Reads manifest.json. The newer-version refusal comes first, even when
  /// `format` is missing or wrong; anything else wrong with the manifest is
  /// "not a valid backup". A malformed book entry is only that book skipped.
  static BackupManifest parse(Uint8List bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const BackupArchiveRefused();
    }
    if (decoded is! Map<String, dynamic>) throw const BackupArchiveRefused();
    final version = decoded['formatVersion'];
    if (version is int && version > BackupFormat.version) {
      throw const BackupArchiveRefused(BackupMessages.newer);
    }
    if (decoded['format'] != BackupFormat.formatName) {
      throw const BackupArchiveRefused();
    }
    // A JSON integer only: 1.0, 0, a string or a negative number is not.
    if (version is! int || version != BackupFormat.version) {
      throw const BackupArchiveRefused();
    }
    final createdAt = parseBackupDate(decoded['createdAt']);
    final app = decoded['app'];
    final contents = decoded['contents'];
    final settingsIncluded = decoded['settingsIncluded'];
    final books = decoded['books'];
    // Section 3 validation block: `createdAt` is required and must parse,
    // `app` is optional (platform unknown), `settingsIncluded` missing means
    // false, `contents` and `books` are required.
    if (createdAt == null ||
        (contents != BackupFormat.contentsData &&
            contents != BackupFormat.contentsDataAndFiles) ||
        (settingsIncluded != null && settingsIncluded is! bool) ||
        books is! List ||
        books.length > BackupFormat.maxBooks) {
      throw const BackupArchiveRefused();
    }
    final platform = app is Map<String, dynamic> ? app['platform'] : null;
    final appVersion = app is Map<String, dynamic> ? app['version'] : null;
    final sizes = decoded['sizes'];
    int size(String name) {
      final value = sizes is Map<String, dynamic> ? sizes[name] : null;
      return value is int && value >= 0 ? value : 0;
    }

    final parsed = <BackupBookEntry>[];
    final skipped = <BackupSkip>[];
    final keys = <String>{};
    for (final raw in books) {
      try {
        final entry = BackupBookEntry.parse(raw);
        if (!keys.add(entry.key)) throw const FormatException('damaged');
        parsed.add(entry);
      } on FormatException {
        final title = raw is Map && raw['title'] is String
            ? raw['title'] as String
            : 'A book';
        skipped.add(BackupSkip(title, 'its details in the backup are damaged'));
      }
    }
    final libraryName = decoded['libraryName'];
    return BackupManifest(
      createdAt: createdAt,
      platform: platform is String ? platform : 'unknown',
      appVersion: appVersion is String ? appVersion : '',
      contents: contents as String,
      settingsIncluded: (settingsIncluded as bool?) ?? false,
      dataBytes: size('dataBytes'),
      filesBytes: size('filesBytes'),
      books: List.unmodifiable(parsed),
      skipped: List.unmodifiable(skipped),
      libraryName: libraryName is String ? libraryName : null,
    );
  }
}

/// The entry-count and size rules a whole archive must meet (section 9,
/// revision 3), checked from the raw central directory before anything else
/// is read. Per book: every entry under `library/<key>/` or `files/<key>/`
/// for a manifest key; every other entry is unknown (counted, never sized).
/// The declared sizes of manifest.json, settings.json and all state.json
/// together stay under 256 MiB. A `files/*` entry must be Stored.
void checkBackupLayout(BackupZipDirectory directory, Set<String> manifestKeys) {
  final perKey = <String, int>{};
  var unknown = 0;
  var dataTotal = 0;
  void addDataTotal(int size) {
    if (size < 0 || size >= BackupFormat.maxDataTotalBytes - dataTotal) {
      throw const BackupArchiveRefused();
    }
    dataTotal += size;
  }

  final stateEntry = RegExp(r'^library/[^/]+/state\.json$');
  for (final entry in directory.entries) {
    final name = entry.name;
    if (name.startsWith('files/') &&
        (entry.method != 0 || entry.compressedSize != entry.uncompressedSize)) {
      // Media and ebooks are Stored: a compressed or size-mismatched one
      // could inflate far past its own size.
      throw const BackupArchiveRefused();
    }
    if (name == BackupFormat.manifestName || name == BackupFormat.settingsName) {
      addDataTotal(entry.uncompressedSize);
      continue;
    }
    if (stateEntry.hasMatch(name)) addDataTotal(entry.uncompressedSize);
    final parts = name.split('/');
    final key = parts.length >= 3 && (parts[0] == 'library' || parts[0] == 'files')
        ? parts[1]
        : null;
    if (key != null && manifestKeys.contains(key)) {
      perKey.update(key, (n) => n + 1, ifAbsent: () => 1);
    } else {
      unknown++;
    }
  }
  if (unknown > BackupFormat.maxUnknownEntries ||
      perKey.values.any((n) => n > BackupFormat.maxEntriesPerBook) ||
      dataTotal >= BackupFormat.maxDataTotalBytes) {
    throw const BackupArchiveRefused();
  }
}

/// Section 9: every `files/*` entry a book names must have the manifest's
/// `bytes` as its uncompressed size, else the whole archive is refused.
void checkBackupFileSizes(BackupZipDirectory directory, BackupManifest manifest) {
  for (final book in manifest.books) {
    for (final ref in [?book.ebookFile, ...book.audioFiles]) {
      final entry = directory.find(ref.path);
      if (entry != null && entry.uncompressedSize != ref.bytes) {
        throw const BackupArchiveRefused();
      }
    }
  }
}

/// What a writer must not write because its own reader would refuse it
/// (section 9): null when the archive fits, else the words for the person.
String? checkBackupWriteLimits({
  required int manifestBytes,
  required int settingsBytes,
  required List<int> stateBytes,
  required int books,
}) {
  const tooMuch = BackupFormat.tooMuchDataMessage;
  if (books > BackupFormat.maxBooks) return tooMuch;
  if (manifestBytes > BackupFormat.maxManifestBytes) return tooMuch;
  if (settingsBytes > BackupFormat.maxSettingsBytes) return tooMuch;
  final total =
      manifestBytes + settingsBytes + stateBytes.fold<int>(0, (a, b) => a + b);
  if (total >= BackupFormat.maxDataTotalBytes) return tooMuch;
  return null;
}

/// The converted-source sidecar (`audio-source.json`).
class ConvertedAudioSource {
  const ConvertedAudioSource({
    required this.sourceSha256,
    required this.convertedSha256,
  });

  final String sourceSha256;
  final String convertedSha256;

  Map<String, dynamic> toJson() => {
    'sourceSHA256': sourceSha256,
    'convertedSHA256': convertedSha256,
  };

  static ConvertedAudioSource? tryParse(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final source = raw['sourceSHA256'];
    final converted = raw['convertedSHA256'];
    if (source is! String ||
        converted is! String ||
        !BackupFormat.sha256Pattern.hasMatch(source) ||
        !BackupFormat.sha256Pattern.hasMatch(converted)) {
      return null;
    }
    return ConvertedAudioSource(
      sourceSha256: source,
      convertedSha256: converted,
    );
  }
}

/// `library/<key>/state.json` (section 5): authoritative for annotations and
/// the place.
class BackupBookState {
  const BackupBookState({
    required this.annotations,
    this.place,
    this.chapters,
    this.convertedSource,
    this.audioOriginalName,
  });

  final SharedAnnotationList annotations;
  final SyncBackupProgress? place;
  final Map<String, dynamic>? chapters;
  final ConvertedAudioSource? convertedSource;
  final String? audioOriginalName;

  Map<String, dynamic> toJson() => {
    'stateVersion': 1,
    'annotations': [for (final a in annotations.items) a.toStateJson()],
    if (place != null) 'place': place!.toJson(),
    if (chapters != null) 'chapters': chapters,
    if (convertedSource != null) 'convertedSource': convertedSource!.toJson(),
    if (audioOriginalName != null) 'audioOriginalName': audioOriginalName,
  };

  /// Reads state.json. Throws [FormatException] when it is not a JSON
  /// object (the book is then malformed); a damaged annotation item is
  /// skipped and counted, an unreadable place is left out.
  static BackupBookState parse(Uint8List bytes) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      throw const FormatException('damaged');
    }
    return fromJson(decoded);
  }

  static BackupBookState fromJson(Object? decoded) {
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('damaged');
    }
    final rawAnnotations = decoded['annotations'];
    final annotations = rawAnnotations is List
        ? SharedAnnotationList.fromJsonList(rawAnnotations, readUpdatedAt: true)
        : const SharedAnnotationList([]);
    SyncBackupProgress? place;
    final rawPlace = decoded['place'];
    if (rawPlace is Map<String, dynamic>) {
      try {
        // Null and absent are the same: a place without audio may omit it.
        place = SyncBackupProgress.fromJson({'audioSeconds': null, ...rawPlace});
      } on FormatException {
        place = null;
      }
    }
    final chapters = decoded['chapters'];
    final name = decoded['audioOriginalName'];
    return BackupBookState(
      annotations: annotations,
      place: place,
      chapters: chapters is Map<String, dynamic> ? chapters : null,
      convertedSource: ConvertedAudioSource.tryParse(decoded['convertedSource']),
      audioOriginalName: name is String && name.isNotEmpty ? name : null,
    );
  }
}

/// What a waiting entry waits for (section 8).
enum PendingStage { waitingForEbook, waitingForAudio }

/// The places choice of one restore (section 7, P2).
enum PlacesChoice { keepMine, useBackup }

/// `PendingBackup/<folder>/pending.json`.
class PendingBackupEntry {
  const PendingBackupEntry({
    required this.receivedAt,
    required this.backupCreatedAt,
    required this.stage,
    required this.title,
    required this.fingerprint,
    required this.placesChoice,
    this.bookId,
    this.reason,
  });

  final DateTime receivedAt;
  final DateTime backupCreatedAt;
  final PendingStage stage;
  final String? bookId;
  final String title;
  final BackupFingerprint fingerprint;
  final PlacesChoice placesChoice;
  final String? reason;

  static final bookIdPattern = RegExp(r'^[a-z0-9-]{1,64}$');

  /// The entry's folder name: the word-list hash while it waits for the
  /// ebook, `book-<id>` while it waits for audio.
  String get folderName => stage == PendingStage.waitingForEbook
      ? fingerprint.wordListSha256
      : 'book-$bookId';

  PendingBackupEntry copyWith({
    PendingStage? stage,
    String? bookId,
    DateTime? backupCreatedAt,
    PlacesChoice? placesChoice,
    String? title,
    String? reason,
    bool clearReason = false,
    BackupFingerprint? fingerprint,
  }) => PendingBackupEntry(
    receivedAt: receivedAt,
    backupCreatedAt: backupCreatedAt ?? this.backupCreatedAt,
    stage: stage ?? this.stage,
    bookId: bookId ?? this.bookId,
    title: title ?? this.title,
    fingerprint: fingerprint ?? this.fingerprint,
    placesChoice: placesChoice ?? this.placesChoice,
    reason: clearReason ? null : (reason ?? this.reason),
  );

  Map<String, dynamic> toJson() => {
    'pendingVersion': 1,
    'receivedAt': formatBackupDate(receivedAt),
    'backupCreatedAt': formatBackupDate(backupCreatedAt),
    'stage': stage.name,
    'bookId': bookId,
    'title': title,
    'fingerprint': fingerprint.toJson(),
    'placesChoice': placesChoice.name,
    'reason': reason,
  };

  static PendingBackupEntry? tryParse(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final received = parseBackupDate(raw['receivedAt']);
    final created = parseBackupDate(raw['backupCreatedAt']);
    final stage = PendingStage.values
        .where((s) => s.name == raw['stage'])
        .firstOrNull;
    final title = raw['title'];
    final fingerprint = raw['fingerprint'];
    final bookId = raw['bookId'];
    final choice = PlacesChoice.values
        .where((c) => c.name == raw['placesChoice'])
        .firstOrNull;
    if (received == null ||
        created == null ||
        stage == null ||
        title is! String ||
        fingerprint is! Map<String, dynamic>) {
      return null;
    }
    final words = fingerprint['wordListSha256'];
    final file = fingerprint['ebookFileSha256'];
    final source = fingerprint['ebookSourceSha256'];
    if (words is! String || !BackupFormat.sha256Pattern.hasMatch(words)) {
      return null;
    }
    if (stage == PendingStage.waitingForAudio &&
        (bookId is! String || !bookIdPattern.hasMatch(bookId))) {
      return null;
    }
    final reason = raw['reason'];
    return PendingBackupEntry(
      receivedAt: received,
      backupCreatedAt: created,
      stage: stage,
      bookId: bookId is String ? bookId : null,
      title: title,
      fingerprint: BackupFingerprint(
        wordListSha256: words,
        ebookFileSha256:
            file is String && BackupFormat.sha256Pattern.hasMatch(file)
            ? file
            : null,
        ebookSourceSha256:
            source is String && BackupFormat.sha256Pattern.hasMatch(source)
            ? source
            : null,
      ),
      placesChoice: choice ?? PlacesChoice.keepMine,
      reason: reason is String ? reason : null,
    );
  }
}
