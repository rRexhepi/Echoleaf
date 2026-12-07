import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import 'annotation_exchange.dart';
import 'annotation_types.dart';

/// One-file-per-book annotations store. Lives at
/// `<bookDir>/annotations.json`. Loaded into memory on first use and written
/// atomically through a serialized per-store write queue.
class AnnotationStore extends ChangeNotifier {
  final LibraryStorage storage;
  final StoredBook book;
  final List<Annotation> _items = [];
  bool _loaded = false;
  bool _corruptOnLoad = false;
  int _revision = 0;
  Future<void>? _pendingWrite;

  AnnotationStore({required this.storage, required this.book});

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

  Future<File> _file() => annotationsFileFor(storage, book.id);

  static Future<File> annotationsFileFor(
    LibraryStorage storage,
    String bookId,
  ) async {
    final dir = await storage.bookDir(bookId);
    return File('${dir.path}/annotations.json');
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

  /// Merges [incoming] into `<bookDir>/annotations.json` directly on disk
  /// without ever overwriting a corrupt file.
  static Future<AnnotationImportSummary> mergeIntoBookOnDisk({
    required LibraryStorage storage,
    required StoredBook book,
    required SharedAnnotationList incoming,
    required bool sameBook,
  }) async {
    final file = await annotationsFileFor(storage, book.id);
    final existing = await readFileStrict(file);
    final plan = AnnotationMerge.plan(
      incoming: incoming,
      existing: existing,
      segments: book.segments,
      sameBook: sameBook,
    );
    if (plan.additions.isNotEmpty) {
      final combined = <Annotation>[
        ...existing,
        for (final added in plan.additions) added.toAnnotation(),
      ];
      await writeJsonFileAtomically(
        file,
        combined.map((a) => a.toJson()).toList(growable: false),
      );
    }
    return plan.summary;
  }

  Future<void> flushPendingWrites() async {
    while (_pendingWrite != null) {
      await _pendingWrite;
    }
  }

  Future<T> _queueWrite<T>(Future<T> Function() action) async {
    final previous = _pendingWrite;
    final run = () async {
      await previous;
      return action();
    }();
    final tail = run.then<void>((_) {}, onError: (Object _) {});
    _pendingWrite = tail;
    try {
      return await run;
    } finally {
      if (identical(_pendingWrite, tail)) _pendingWrite = null;
    }
  }

  Future<void> load() async {
    final f = await _file();
    if (!f.existsSync()) {
      _corruptOnLoad = false;
      _loaded = true;
      _revision++;
      notifyListeners();
      return;
    }
    try {
      final parsed = await readFileStrict(f);
      _items
        ..clear()
        ..addAll(parsed);
      _corruptOnLoad = false;
    } catch (_) {
      // Corrupt store — start empty in memory rather than refusing to open the
      // book, while remembering the file is corrupt so imports never overwrite it.
      _corruptOnLoad = true;
    }
    _loaded = true;
    _revision++;
    notifyListeners();
  }

  Future<void> reload() async {
    await flushPendingWrites();
    await load();
  }

  Future<void> _save() => _queueWrite(() async {
    final f = await _file();
    await writeJsonFileAtomically(
      f,
      _items.map((a) => a.toJson()).toList(growable: false),
    );
    _corruptOnLoad = false;
  });

  /// Merges [incoming] annotations into this store and persists atomically.
  ///
  /// Refuses to overwrite a corrupt `annotations.json` on disk. Existing items
  /// are never modified or deleted.
  Future<AnnotationImportSummary> mergeImported(
    SharedAnnotationList incoming, {
    required bool sameBook,
  }) => _queueWrite(() async {
    if (_corruptOnLoad) {
      throw const FormatException(
        'Could not save annotations because the existing annotations file is unreadable.',
      );
    }
    final f = await _file();
    final List<Annotation> baseline;
    if (f.existsSync()) {
      try {
        baseline = await readFileStrict(f);
      } on FormatException {
        _corruptOnLoad = true;
        throw const FormatException(
          'Could not save annotations because the existing annotations file is unreadable.',
        );
      }
      if (!_loaded) {
        _items
          ..clear()
          ..addAll(baseline);
        _loaded = true;
      }
    } else {
      if (!_loaded) _loaded = true;
      baseline = _items;
    }

    // Merge against both in-memory items and validated on-disk items.
    final existing = _items.isEmpty && baseline.isNotEmpty ? baseline : _items;
    final plan = AnnotationMerge.plan(
      incoming: incoming,
      existing: existing,
      segments: book.segments,
      sameBook: sameBook,
    );
    if (plan.additions.isEmpty) {
      return plan.summary;
    }

    final additions = [
      for (final item in plan.additions) item.toAnnotation(),
    ];
    final combined = <Annotation>[...existing, ...additions];
    await writeJsonFileAtomically(
      f,
      combined.map((a) => a.toJson()).toList(growable: false),
    );
    _corruptOnLoad = false;
    _items
      ..clear()
      ..addAll(combined);
    _revision++;
    notifyListeners();
    return plan.summary;
  });

  Future<Annotation> add(Annotation a) async {
    _items.add(a);
    _revision++;
    notifyListeners();
    await _save();
    return a;
  }

  Future<void> remove(String id) async {
    _items.removeWhere((a) => a.id == id);
    _revision++;
    notifyListeners();
    await _save();
  }

  Future<void> updateNote(String id, String text) async {
    final i = _items.indexWhere((a) => a.id == id);
    if (i < 0) return;
    _items[i] = _items[i].copyWith(note: text);
    _revision++;
    notifyListeners();
    await _save();
  }

  Future<void> updateColor(String id, HighlightColor color) async {
    final i = _items.indexWhere((a) => a.id == id);
    if (i < 0) return;
    _items[i] = _items[i].copyWith(color: color);
    _revision++;
    notifyListeners();
    await _save();
  }
}
