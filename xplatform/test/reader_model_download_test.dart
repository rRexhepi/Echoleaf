// Brief 40 C8: Align says the speech model's size before its first download.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/alignment_notice_host.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/model_download_prompt.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

const _segments = [
  TextSegment(id: 'one', title: 'Chapter 1', text: 'Some words to align.'),
];

const _baseQuestion =
    'Echoleaf downloads the Whisper Base speech model once, about 161 MB. '
    'Download now?';

/// Records alignments and fails each one at once, so no job keeps running.
class _CountingAlignmentService extends AlignmentService {
  _CountingAlignmentService({required super.storage, required this.download});

  bool download;
  final List<TranscriptionModel> started = [];

  /// Holds the download check open until completed, when set.
  Completer<void>? checking;
  int checks = 0;

  @override
  Future<bool> needsModelDownload(
    StoredBook book,
    TranscriptionModel model,
  ) async {
    checks++;
    await checking?.future;
    return download;
  }

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) {
    started.add(model);
    return Stream<AlignStage>.error(StateError('stopped by the test'));
  }
}

class _OneBookStorage extends HostStorage {
  _OneBookStorage(super.directory, this.book);

  final StoredBook book;

  @override
  Future<List<StoredBook>> loadAll() async => [book];
}

Future<_CountingAlignmentService> _openReaderAndTapAlign(
  WidgetTester tester, {
  required bool download,
}) async {
  late _CountingAlignmentService service;
  final player = FakeReaderPlayer();
  addTearDown(player.dispose);
  await openHostedReader(
    tester,
    segments: _segments,
    player: player,
    audioPath: '/books/host/audiobook.m4a',
    makeStore: (storage) => LibraryStore(
      storage: storage,
      alignment: service = _CountingAlignmentService(
        storage: storage,
        download: download,
      ),
    ),
  );
  if (find.byType(ReaderHeader).evaluate().isEmpty) {
    final rect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(rect.center.dx, rect.top + 4));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Align audio with text'));
  await tester.pumpAndSettle();
  return service;
}

void main() {
  setUpAll(loadReaderTestFonts);

  test('the question names the model and the Settings size estimate', () {
    expect(speechModelDownloadQuestion(TranscriptionModel.standard),
        _baseQuestion);
    expect(
      speechModelDownloadQuestion(TranscriptionModel.fast),
      'Echoleaf downloads the Whisper Tiny speech model once, about 104 MB. '
      'Download now?',
    );
    for (final model in TranscriptionModel.values) {
      expect(model.downloadSizeLabel, '~${model.approximateDownloadMb} MB');
    }
  });

  group('needsModelDownload', () {
    late Directory root;
    late Directory support;
    late TranscriptCache cache;
    late File audio;
    late AlignmentService service;

    setUp(() {
      root = Directory.systemTemp.createTempSync('echoleaf-c8-');
      support = Directory('${root.path}/support')..createSync();
      cache = TranscriptCache(directory: Directory('${root.path}/cache'));
      audio = File('${root.path}/audiobook.m4a')
        ..writeAsBytesSync(List<int>.generate(4096, (i) => i % 251));
      service = AlignmentService(
        storage: HostStorage(root),
        transcriptCache: cache,
        modelDirectoryProvider: () async => support,
      );
    });
    tearDown(() => root.deleteSync(recursive: true));

    StoredBook book({String? audioPath}) => StoredBook(
      id: 'c8',
      title: 'C8',
      author: 'Test',
      segments: _segments,
      audioPath: audioPath ?? audio.path,
      addedAt: DateTime.utc(2026),
    );

    test('true when the model is missing and nothing is cached', () async {
      expect(
        await service.needsModelDownload(book(), TranscriptionModel.standard),
        isTrue,
      );
    });

    test('false once the model is on disk', () async {
      const model = TranscriptionModel.standard;
      final dir = Directory('${support.path}/${model.directoryName}')
        ..createSync();
      for (final name in model.fileNames) {
        File('${dir.path}/$name').writeAsStringSync('x');
      }
      expect(await service.needsModelDownload(book(), model), isFalse);
      expect(
        await service.needsModelDownload(book(), TranscriptionModel.fast),
        isTrue,
      );
    });

    test('false when a cached transcript of this audio serves the model', () async {
      await cache.write(
        await audioSha256(audio),
        const AudioTranscript(
          modelIdentifier: TranscriptionModel.standardModelIdentifier,
          words: [
            AudioWord(
              text: 'Some',
              startSeconds: 0,
              endSeconds: 1,
              confidence: 1,
            ),
          ],
        ),
      );
      expect(
        await service.needsModelDownload(book(), TranscriptionModel.standard),
        isFalse,
      );
      expect(
        await service.needsModelDownload(book(), TranscriptionModel.fast),
        isTrue,
      );
    });

    test('false when the audio file is gone: alignment fails before any '
        'download', () async {
      expect(
        await service.needsModelDownload(
          book(audioPath: '${root.path}/missing.m4a'),
          TranscriptionModel.standard,
        ),
        isFalse,
      );
    });
  });

  testWidgets('Align asks first; Cancel starts nothing', (tester) async {
    final service = await _openReaderAndTapAlign(tester, download: true);
    expect(find.text(_baseQuestion), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(service.started, isEmpty);
  });

  testWidgets('Download starts the alignment', (tester) async {
    final service = await _openReaderAndTapAlign(tester, download: true);
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(service.started, [TranscriptionModel.standard]);
  });

  testWidgets('one question at a time: Align is disabled while it checks', (
    tester,
  ) async {
    final checking = Completer<void>();
    late _CountingAlignmentService service;
    final player = FakeReaderPlayer();
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      makeStore: (storage) => LibraryStore(
        storage: storage,
        alignment: service = _CountingAlignmentService(
          storage: storage,
          download: true,
        )..checking = checking,
      ),
    );
    for (var tap = 0; tap < 2; tap++) {
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Align audio with text'));
      await tester.pumpAndSettle();
      if (find.text('Align audio with text').evaluate().isNotEmpty) {
        // The disabled tile left the sheet open.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
      }
    }
    expect(service.checks, 1);
    checking.complete();
    await tester.pumpAndSettle();
    expect(find.text(_baseQuestion), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text(_baseQuestion), findsNothing);
  });

  testWidgets('no question when nothing will download', (tester) async {
    final service = await _openReaderAndTapAlign(tester, download: false);
    expect(find.text(_baseQuestion), findsNothing);
    expect(service.started, [TranscriptionModel.standard]);
  });

  for (final choice in ['Download', 'Cancel']) {
    testWidgets('the alignment Retry asks too: $choice', (tester) async {
      await _retryAndAnswer(tester, choice);
    });
  }
}

Future<void> _retryAndAnswer(WidgetTester tester, String choice) async {

  final dir = Directory.systemTemp.createTempSync('echoleaf-c8-retry-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final book = StoredBook(
    id: 'c8-retry',
    title: 'Retry Book',
    author: 'Test',
    segments: _segments,
    audioPath: '${dir.path}/audiobook.m4a',
    addedAt: DateTime.utc(2026),
  );
  final storage = _OneBookStorage(dir, book);
  final service = _CountingAlignmentService(storage: storage, download: true);
  final store = LibraryStore(storage: storage, alignment: service);
  addTearDown(store.dispose);
  await tester.runAsync(store.load);
  // Mounted as main.dart mounts it: in MaterialApp.builder, above the
  // Navigator.
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      builder: (context, child) => AlignmentNoticeHost(
        store: store,
        child: child ?? const SizedBox.shrink(),
      ),
      home: const Scaffold(body: SizedBox.expand()),
    ),
  );
  final job = store.startAlignment(book);
  await tester.runAsync(() => job.done.catchError((_) {}));
  await tester.pumpAndSettle();
  expect(find.text('Retry'), findsOneWidget);
  await tester.tap(find.text('Retry'));
  await tester.pumpAndSettle();
  expect(find.text(_baseQuestion), findsOneWidget);
  expect(service.started, hasLength(1));
  await tester.tap(find.text(choice));
  await tester.pumpAndSettle();
  expect(service.started, hasLength(choice == 'Download' ? 2 : 1));
  final again = store.alignmentJobFor(book.id);
  if (again != null) {
    await tester.runAsync(() => again.done.catchError((_) {}));
  }
  await tester.pumpAndSettle();
}
