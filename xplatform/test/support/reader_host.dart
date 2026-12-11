import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'temp_dir.dart';

/// Keeps a test book's files in one temp folder and never writes `book.json`.
class HostStorage extends LibraryStorage {
  HostStorage(this.directory, {List<StoredBook> books = const []})
    : books = [...books];

  final Directory directory;

  /// What [loadAll] finds, so a store can hold the reader's book. Saves
  /// update it.
  final List<StoredBook> books;

  /// Runs before each save, so a test can hold one open.
  Future<void> Function(StoredBook book)? beforeSave;

  /// Makes every later save throw it, when set.
  Object? failSaves;

  /// Makes a save of a book it matches throw.
  bool Function(StoredBook book)? failSaveOf;

  @override
  Future<Directory> bookDir(String id) async => directory;

  @override
  Future<List<StoredBook>> loadAll() async => books;

  /// The temp folder goes in the test's tear-down.
  @override
  Future<void> delete(String id) async {}

  @override
  Future<void> save(StoredBook book) async {
    final failure = failSaves;
    if (failure != null) throw failure;
    await beforeSave?.call(book);
    if (failSaveOf?.call(book) ?? false) throw const FileSystemException('Disk full');
    final index = books.indexWhere((entry) => entry.id == book.id);
    if (index >= 0) books[index] = book;
  }
}

/// A player that never loads anything.
class IdleHostPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  @override
  bool get isReady => false;

  @override
  bool get isPlaying => false;

  @override
  Duration get position => Duration.zero;

  @override
  Future<void> initSession() async {}

  @override
  Future<void> dispose() async => super.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class HostedReader {
  HostedReader(this.store, this.annotations, this.book);

  final LibraryStore store;
  final AnnotationStore annotations;
  final StoredBook book;
}

/// Opens [ReaderScreen] on a temp-folder book with [initialAnnotations]
/// already loaded.
Future<HostedReader> openHostedReader(
  WidgetTester tester, {
  required List<TextSegment> segments,
  List<Annotation> initialAnnotations = const [],
  Size size = const Size(412, 760),
  ReaderSettings settings = const ReaderSettings(
    twoPages: ReaderTwoPagesMode.never,
  ),
  int? wordsPerPage,
  PageTurnMode turnMode = PageTurnMode.none,
  TargetPlatform platform = TargetPlatform.android,
  InkAndEchoAudioPlayer? player,
  String? audioPath,
  AlignmentMap? alignment,
  VoidCallback? onOpenSettings,
  bool justImportedWithoutAudio = false,
  bool storeHoldsBook = false,
  StoredBook Function(StoredBook book)? editBook,
  LibraryStore Function(LibraryStorage storage)? makeStore,
  Future<File?> Function({
    required String dialogTitle,
    required List<String> allowedExtensions,
  })?
  pickFile,
  Widget Function(Widget reader)? wrap,
  AudioCoordinator Function(
    LibraryStore store,
    InkAndEchoAudioPlayer player,
  )?
  makeCoordinator,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  activeReaderSettings.value = settings;
  addTearDown(() => activeReaderSettings.value = const ReaderSettings());

  final directory = Directory.systemTemp.createTempSync('echoleaf-host-');
  final plain = StoredBook(
    id: 'host-book',
    title: 'A Hosted Book',
    author: 'Test Author',
    segments: segments,
    audioPath: audioPath,
    addedAt: DateTime.utc(2026),
  );
  final seeded = editBook?.call(plain) ?? plain;
  final storage = HostStorage(
    directory,
    books: storeHoldsBook ? [seeded] : const [],
  );
  final store = makeStore?.call(storage) ?? LibraryStore(storage: storage);
  final effectivePlayer = player ?? IdleHostPlayer();
  addTearDown(() async {
    if (player == null) await effectivePlayer.dispose();
    store.dispose();
    await deleteTempDirBestEffort(directory);
  });
  if (storeHoldsBook) await tester.runAsync(store.load);
  final coordinator = makeCoordinator?.call(store, effectivePlayer);
  if (coordinator != null) addTearDown(coordinator.dispose);
  final book = storeHoldsBook ? store.bookById(seeded.id)! : seeded;
  final annotations = AnnotationStore(
    storage: storage,
    book: book,
    writeJsonOverride: (file, value) async =>
        file.writeAsStringSync(jsonEncode(value)),
  );
  await tester.runAsync(() async {
    final file = await AnnotationStore.annotationsFileFor(storage, book.id);
    file.writeAsStringSync(
      jsonEncode(initialAnnotations.map((mark) => mark.toJson()).toList()),
    );
    await annotations.load();
  });
  final reader = ReaderScreen(
    store: store,
    book: book,
    player: effectivePlayer,
    annotationStore: annotations,
    initialAlignment: alignment,
    onOpenSettings: onOpenSettings,
    justImportedWithoutAudio: justImportedWithoutAudio,
    pickFileOverride: pickFile,
    wordsPerPageOverride: wordsPerPage,
    pageTurnMode: turnMode,
    audioCoordinator: coordinator,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light).copyWith(platform: platform),
      home: wrap == null ? reader : wrap(reader),
    ),
  );
  await tester.pumpAndSettle();
  return HostedReader(store, annotations, book);
}
