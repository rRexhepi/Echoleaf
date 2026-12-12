import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import '../backup/backup_merge.dart' show AnnotationIdMerge;
import 'annotation_exchange.dart';
import 'annotation_types.dart';

/// One-file-per-book annotations store. Lives at
/// `<bookDir>/annotations.json`. Loaded into memory on first use and written
/// atomically through a per-book serialized write queue shared across all
/// store instances and sync backup merges.
class AnnotationStore extends ChangeNotifier {
  static final Map<String, Future<void>> _bookQueues = {};
  static final Map<String, Set<AnnotationStore>> _activeStores = {};

  final LibraryStorage storage;
  final StoredBook book;
  @visibleForTesting
  final Future<void> Function(File file, Object value)? writeJsonOverride;
  final List<Annotation> _items = [];
  bool _loaded = false;
  bool _corruptOnLoad = false;
  bool _disposed = false;
  int _revision = 0;
  String? _registeredPath;

  AnnotationStore({
    required this.storage,
    required this.book,
    this.writeJsonOverride,
  });

  bool get isLoaded => _loaded;
  bool get hasCorruptFile => _corruptOnLoad;
  int get revision => _revision;
  List<Annotation> get items => List.unmodifiable(_items);

  List<Annotation> forSegment(String segmentId) =>
      _items.where((a) => a.segmentId == segmentId).toList();

  List<Annotation> forParagraph(String segmentId, int paragraphIndex) => _items
      .where(
        (a) => a.segmentId == segmentId && a.paragraphIndex == paragraphIndex,
      )
      .toList();

  Future<File> _file() async {
    final f = await annotationsFileFor(storage, book.id);
    _registerPath(f.path);
    return f;
  }

  void _registerPath(String path) {
    if (_disposed || _registeredPath == path) return;
    _unregisterPath();
    _registeredPath = path;
    _activeStores.putIfAbsent(path, () => <AnnotationStore>{}).add(this);
  }

  void _unregisterPath() {
    final path = _registeredPath;
    if (path == null) return;
    _registeredPath = null;
    final set = _activeStores[path];
    if (set != null) {
      set.remove(this);
      if (set.isEmpty) _activeStores.remove(path);
    }
  }

  static Future<File> annotationsFileFor(
    LibraryStorage storage,
    String bookId,
  ) async {
    final dir = await storage.bookDir(bookId);
    return File('${dir.path}/annotations.json');
  }

  static Future<T> _queueForPath<T>(
    String path,
    Future<T> Function() action,
  ) async {
    final previous = _bookQueues[path];
    final run = () async {
      await previous;
      return action();
    }();
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _bookQueues[path] = tail;
    try {
      return await run;
    } finally {
      if (identical(_bookQueues[path], tail)) _bookQueues.remove(path);
    }
  }

  /// Waits for all queued annotation disk writes for [bookId] to finish.
  static Future<void> flushQueueFor(
    LibraryStorage storage,
    String bookId,
  ) async {
    final f = await annotationsFileFor(storage, bookId);
    while (_bookQueues[f.path] != null) {
      await _bookQueues[f.path];
    }
  }

  /// Parses `<bookDir>/annotations.json` strictly, returning an empty list
  /// when the file does not exist and throwing [FormatException] when an
  /// existing file is unreadable or corrupt.
  static Future<List<Annotation>> readFileStrict(File file) async {
    if (!file.existsSync()) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } catch (_) {
      throw const FormatException(
        'The existing annotations file is unreadable.',
      );
    }
    if (decoded is! List<dynamic>) {
      throw const FormatException(
        'The existing annotations file is unreadable.',
      );
    }
    try {
      return [
        for (final entry in decoded)
          Annotation.fromJson(entry as Map<String, dynamic>),
      ];
    } catch (_) {
      throw const FormatException(
        'The existing annotations file is unreadable.',
      );
    }
  }

  static Future<List<Annotation>> readForBookStrict(
    LibraryStorage storage,
    String bookId,
  ) async => readFileStrict(await annotationsFileFor(storage, bookId));

  /// Best-effort read for backup export: returns existing items when valid, or
  /// an empty list when absent or unreadable.
  static Future<List<Annotation>> readForBookBestEffort(
    LibraryStorage storage,
    String bookId,
  ) async {
    try {
      return await readForBookStrict(storage, bookId);
    } catch (_) {
      return const [];
    }
  }

  static void _broadcastExternalAdditions(
    String path,
    List<Annotation> additions,
  ) {
    final stores = _activeStores[path];
    if (stores == null || stores.isEmpty || additions.isEmpty) return;
    for (final store in List<AnnotationStore>.of(stores)) {
      if (store._disposed) continue;
      store._applyExternalAdditions(additions);
    }
  }

  void _applyExternalAdditions(List<Annotation> additions) {
    var addedAny = false;
    final existingIds = {for (final a in _items) a.id};
    for (final a in additions) {
      if (existingIds.add(a.id)) {
        _items.add(a);
        addedAny = true;
      }
    }
    if (addedAny) {
      _corruptOnLoad = false;
      _revision++;
      notifyListeners();
    }
  }

  /// Merges [incoming] into `<bookDir>/annotations.json` inside the shared
  /// per-book write queue using the on-disk file as the authoritative baseline,
  /// without ever overwriting a corrupt file, and refreshes every live
  /// [AnnotationStore] open for this book.
  static Future<AnnotationImportSummary> mergeIntoBookOnDisk({
    required LibraryStorage storage,
    required StoredBook book,
    required SharedAnnotationList incoming,
    required bool sameBook,
    Future<void> Function(File file, Object value)? writeJsonOverride,
  }) async {
    final file = await annotationsFileFor(storage, book.id);
    return _queueForPath(file.path, () async {
      final List<Annotation> baseline;
      try {
        baseline = await readFileStrict(file);
      } on FormatException {
        final stores = _activeStores[file.path];
        if (stores != null) {
          for (final s in stores) {
            s._corruptOnLoad = true;
          }
        }
        throw const FormatException(
          'Could not save annotations because the existing annotations file is unreadable.',
        );
      }
      final plan = AnnotationMerge.plan(
        incoming: incoming,
        existing: baseline,
        segments: book.segments,
        sameBook: sameBook,
      );
      if (plan.additions.isNotEmpty) {
        final additions = [
          for (final item in plan.additions) item.toAnnotation(),
        ];
        final combined = <Annotation>[...baseline, ...additions];
        final writer = writeJsonOverride ?? writeJsonFileAtomically;
        await writer(
          file,
          combined.map((a) => a.toJson()).toList(growable: false),
        );
        _broadcastExternalAdditions(file.path, additions);
      }
      return plan.summary;
    });
  }

  /// A library backup's merge (FORMAT.md section 7): the M2 pre-pass by id
  /// (newer note, colour or kind wins, the anchor stays local), then the
  /// usual M1 merge of the rest. Never deletes, never overwrites a corrupt
  /// file, and refreshes every live store open for this book. Returns the
  /// M1 summary and how many items M2 updated.
  static Future<({AnnotationImportSummary summary, int updated})>
  mergeBackupIntoBookOnDisk({
    required LibraryStorage storage,
    required StoredBook book,
    required SharedAnnotationList incoming,
    required bool sameBook,
  }) async {
    final file = await annotationsFileFor(storage, book.id);
    return _queueForPath(file.path, () async {
      final List<Annotation> baseline;
      try {
        baseline = await readFileStrict(file);
      } on FormatException {
        final stores = _activeStores[file.path];
        if (stores != null) {
          for (final s in stores) {
            s._corruptOnLoad = true;
          }
        }
        throw const FormatException(
          'Could not save annotations because the existing annotations file is unreadable.',
        );
      }
      final byId = AnnotationIdMerge.apply(local: baseline, incoming: incoming);
      final plan = AnnotationMerge.plan(
        incoming: byId.remaining,
        existing: byId.merged,
        segments: book.segments,
        sameBook: sameBook,
      );
      final additions = [for (final item in plan.additions) item.toAnnotation()];
      if (additions.isNotEmpty || byId.updatedIds.isNotEmpty) {
        final combined = <Annotation>[...byId.merged, ...additions];
        await writeJsonFileAtomically(
          file,
          combined.map((a) => a.toJson()).toList(growable: false),
        );
        if (byId.updatedIds.isNotEmpty) {
          final updated = {
            for (final a in byId.merged)
              if (byId.updatedIds.contains(a.id)) a.id: a,
          };
          _broadcastExternalReplacements(file.path, updated);
        }
        _broadcastExternalAdditions(file.path, additions);
      }
      return (summary: plan.summary, updated: byId.updatedIds.length);
    });
  }

  static void _broadcastExternalReplacements(
    String path,
    Map<String, Annotation> replacements,
  ) {
    final stores = _activeStores[path];
    if (stores == null || stores.isEmpty || replacements.isEmpty) return;
    for (final store in List<AnnotationStore>.of(stores)) {
      if (store._disposed) continue;
      var changed = false;
      for (var i = 0; i < store._items.length; i++) {
        final next = replacements[store._items[i].id];
        if (next != null) {
          store._items[i] = next;
          changed = true;
        }
      }
      if (changed) {
        store._revision++;
        store.notifyListeners();
      }
    }
  }

  Future<void> flushPendingWrites() => flushQueueFor(storage, book.id);

  Future<void> load() async {
    final f = await _file();
    if (_disposed) return;
    await _queueForPath(f.path, () async {
      if (_disposed) return;
      if (!f.existsSync()) {
        _corruptOnLoad = false;
        _loaded = true;
        _revision++;
        notifyListeners();
        return;
      }
      try {
        final parsed = await readFileStrict(f);
        if (_disposed) return;
        final diskIds = {for (final p in parsed) p.id};
        final combined = <Annotation>[
          ...parsed,
          for (final local in _items)
            if (!diskIds.contains(local.id)) local,
        ];
        _items
          ..clear()
          ..addAll(combined);
        _corruptOnLoad = false;
      } catch (_) {
        if (_disposed) return;
        // Corrupt store — start empty in memory rather than refusing to open the
        // book, while remembering the file is corrupt so imports never overwrite
        // it and a user edit renames it aside first.
        _corruptOnLoad = true;
      }
      _loaded = true;
      _revision++;
      notifyListeners();
    });
  }

  Future<void> reload() async {
    if (!_disposed) await load();
  }

  Future<void> _preserveCorruptFileIfNeeded(File file) async {
    if (!_corruptOnLoad || !file.existsSync()) return;
    var backup = File('${file.parent.path}/annotations.json.corrupt');
    if (backup.existsSync()) {
      backup = File(
        '${file.parent.path}/annotations.json.corrupt.${DateTime.now().toUtc().millisecondsSinceEpoch}',
      );
    }
    await file.rename(backup.path);
    _corruptOnLoad = false;
  }

  Future<void> _save() async {
    final f = await _file();
    await _queueForPath(f.path, () async {
      await _preserveCorruptFileIfNeeded(f);
      final writer = writeJsonOverride ?? writeJsonFileAtomically;
      await writer(
        f,
        _items.map((a) => a.toJson()).toList(growable: false),
      );
      _corruptOnLoad = false;
    });
  }

  /// Merges [incoming] annotations against the authoritative on-disk file
  /// inside the shared per-book queue, persists atomically, and appends the
  /// additions to the live list (preserving any concurrent edits).
  Future<AnnotationImportSummary> mergeImported(
    SharedAnnotationList incoming, {
    required bool sameBook,
  }) async {
    await _file();
    return mergeIntoBookOnDisk(
      storage: storage,
      book: book,
      incoming: incoming,
      sameBook: sameBook,
      writeJsonOverride: writeJsonOverride,
    );
  }

  Future<Annotation> add(Annotation a) async {
    _items.add(a);
    _revision++;
    notifyListeners();
    await _save();
    return a;
  }

  Future<void> remove(String id) => removeWhere((a) => a.id == id);

  Future<void> removeWhere(bool Function(Annotation) predicate) async {
    _items.removeWhere(predicate);
    _revision++;
    notifyListeners();
    await _save();
  }

  Future<void> updateNote(String id, String text) async {
    final i = _items.indexWhere((a) => a.id == id);
    if (i < 0) return;
    _items[i] = _items[i].copyWith(note: text, updatedAt: _editTime());
    _revision++;
    notifyListeners();
    await _save();
  }

  Future<void> updateColor(String id, HighlightColor color) async {
    final i = _items.indexWhere((a) => a.id == id);
    if (i < 0) return;
    _items[i] = _items[i].copyWith(color: color, updatedAt: _editTime());
    _revision++;
    notifyListeners();
    await _save();
  }

  /// The edit time stored on a note or colour change, in whole
  /// milliseconds (the precision library backups compare at).
  static DateTime _editTime() => DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().toUtc().millisecondsSinceEpoch,
    isUtc: true,
  );

  @override
  void dispose() {
    _disposed = true;
    _unregisterPath();
    super.dispose();
  }
}
