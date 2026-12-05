import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcription_task_handler.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

class _RecordingAlignmentService extends AlignmentService {
  _RecordingAlignmentService({required super.storage, this.gates});

  final List<Completer<void>>? gates;
  final List<({String bookId, TranscriptionModel model})> calls = [];
  int _callCount = 0;

  List<TranscriptionModel> get requestedModels => [
    for (final c in calls) c.model,
  ];

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    final idx = _callCount++;
    calls.add((bookId: book.id, model: model));
    yield const AlignStage('Preparing…', fraction: 0.1);
    if (gates != null && idx < gates!.length) {
      await gates![idx].future;
    }
    final map = AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'seg-1',
          wordIndex: 0,
          startSeconds: 0.0,
          endSeconds: 0.5,
          audioIndex: 0,
          confidence: 1.0,
        ),
      ],
      sentences: const [],
      audioWordStarts: const [0.0],
      createdAt: DateTime.utc(2026),
      modelIdentifier: model.modelIdentifier,
    );
    await storage.writeAlignment(book, map);
    yield const AlignStage('Done', fraction: 1.0);
  }
}

void main() {
  group('transcription settings persistence', () {
    test('defaults to standard model and host CPU budget when unset', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(loadTranscriptionModel(prefs), TranscriptionModel.standard);
      expect(loadTranscriptionPerformance(prefs), WhisperConfig.defaultForHost);
    });

    test(
      'round-trips transcription model through SharedPreferences and falls back on unknown values',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        await saveTranscriptionModel(prefs, TranscriptionModel.fast);
        expect(prefs.getString(kTranscriptionModelPref), 'fast');
        expect(loadTranscriptionModel(prefs), TranscriptionModel.fast);

        await saveTranscriptionModel(prefs, TranscriptionModel.standard);
        expect(prefs.getString(kTranscriptionModelPref), 'standard');
        expect(loadTranscriptionModel(prefs), TranscriptionModel.standard);

        await prefs.setString(kTranscriptionModelPref, 'unknown-future-model');
        expect(loadTranscriptionModel(prefs), TranscriptionModel.standard);
      },
    );

    test(
      'keeps stored light CPU value and keeps CPU budget independent of model',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();

        await saveTranscriptionPerformance(
          prefs,
          TranscriptionPerformance.light,
        );
        expect(prefs.getString(kTranscriptionPerfPref), 'light');
        expect(
          loadTranscriptionPerformance(prefs),
          TranscriptionPerformance.light,
        );
        expect(loadTranscriptionModel(prefs), TranscriptionModel.standard);

        await saveTranscriptionModel(prefs, TranscriptionModel.fast);
        expect(
          loadTranscriptionPerformance(prefs),
          TranscriptionPerformance.light,
        );
        expect(loadTranscriptionModel(prefs), TranscriptionModel.fast);
      },
    );
  });

  group('SettingsScreen transcription controls', () {
    testWidgets(
      'renders model options and relabeled CPU usage options independently',
      (tester) async {
        var model = TranscriptionModel.standard;
        var perf = TranscriptionPerformance.balanced;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: StatefulBuilder(
              builder: (_, setState) => SettingsScreen(
                currentTheme: AppThemeChoice.system,
                onThemeChanged: (_) {},
                animationsEnabled: true,
                onAnimationsChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: false,
                onSwipeToFlipChanged: (_) {},
                transcriptionPerformance: perf,
                onTranscriptionPerformanceChanged: (v) =>
                    setState(() => perf = v),
                transcriptionModel: model,
                onTranscriptionModelChanged: (v) => setState(() => model = v),
              ),
            ),
          ),
        );

        await tester.scrollUntilVisible(find.text('Low CPU'), 200);

        expect(find.text('Transcription model'), findsOneWidget);
        expect(find.text('Standard (more accurate)'), findsOneWidget);
        expect(find.text('Fast (less accurate)'), findsOneWidget);
        expect(find.text('CPU usage'), findsOneWidget);
        expect(find.text('Max'), findsOneWidget);
        expect(find.text('Balanced'), findsOneWidget);
        expect(find.text('Low CPU'), findsOneWidget);
        expect(find.textContaining(';'), findsNothing);

        await tester.tap(find.text('Fast (less accurate)'));
        await tester.pump();
        expect(model, TranscriptionModel.fast);
        expect(perf, TranscriptionPerformance.balanced);

        await tester.tap(find.text('Low CPU'));
        await tester.pump();
        expect(perf, TranscriptionPerformance.light);
        expect(model, TranscriptionModel.fast);
      },
    );

    testWidgets(
      'keeps transcriptionModel constructor params optional for caller compatibility',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: SettingsScreen(
              currentTheme: AppThemeChoice.system,
              onThemeChanged: (_) {},
              animationsEnabled: true,
              onAnimationsChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              transcriptionPerformance: TranscriptionPerformance.balanced,
              onTranscriptionPerformanceChanged: (_) {},
            ),
          ),
        );

        await tester.scrollUntilVisible(
          find.text('Standard (more accurate)'),
          200,
        );
        final group = tester.widget<RadioGroup<TranscriptionModel>>(
          find.byType(RadioGroup<TranscriptionModel>),
        );
        expect(group.groupValue, TranscriptionModel.standard);
      },
    );

    testWidgets(
      'open Settings route reads live store model instead of a stale routed widget prop',
      (tester) async {
        final store = LibraryStore(
          storage: _EmptyLibraryStorage(),
          transcriptionModel: TranscriptionModel.standard,
        );
        addTearDown(store.dispose);
        activeTranscriptionPerformance.value =
            TranscriptionPerformance.balanced;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: LibraryScreen(
              store: store,
              currentTheme: AppThemeChoice.system,
              onThemeChanged: (_) {},
              animationsEnabled: true,
              onAnimationsChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              // Deliberately static props to verify the pushed Settings route
              // reads live store/notifier values even when LibraryScreen does
              // not rebuild.
              transcriptionPerformance: TranscriptionPerformance.balanced,
              onTranscriptionPerformanceChanged: (v) =>
                  activeTranscriptionPerformance.value = v,
              transcriptionModel: TranscriptionModel.standard,
              onTranscriptionModelChanged: store.setTranscriptionModel,
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(find.text('Low CPU'), 200);
        await tester.tap(find.text('Fast (less accurate)'));
        await tester.pump();

        final modelGroup = tester.widget<RadioGroup<TranscriptionModel>>(
          find.byType(RadioGroup<TranscriptionModel>),
        );
        expect(modelGroup.groupValue, TranscriptionModel.fast);

        await tester.tap(find.text('Low CPU'));
        await tester.pump();

        final perfGroup = tester.widget<RadioGroup<TranscriptionPerformance>>(
          find.byType(RadioGroup<TranscriptionPerformance>),
        );
        expect(perfGroup.groupValue, TranscriptionPerformance.light);
      },
    );
  });

  group('TranscriptionTaskRequest atomic payload', () {
    test('round-trips bookId and model together and handles fallbacks', () {
      const fastRequest = TranscriptionTaskRequest(
        bookId: 'book-42',
        model: TranscriptionModel.fast,
      );
      final decoded = TranscriptionTaskRequest.decode(fastRequest.encode());
      expect(decoded, isNotNull);
      expect(decoded!.bookId, 'book-42');
      expect(decoded.model, TranscriptionModel.fast);

      final unknownModel = TranscriptionTaskRequest.decode(
        '{"bookId":"book-9","model":"future-model"}',
      );
      expect(unknownModel, isNotNull);
      expect(unknownModel!.bookId, 'book-9');
      expect(unknownModel.model, TranscriptionModel.standard);

      final legacy = TranscriptionTaskRequest.decode(
        null,
        legacyBookId: 'legacy-book',
      );
      expect(legacy, isNotNull);
      expect(legacy!.bookId, 'legacy-book');
      expect(legacy.model, TranscriptionModel.standard);

      expect(TranscriptionTaskRequest.decode(null), isNull);
      expect(TranscriptionTaskRequest.decode('not-json'), isNull);
      expect(TranscriptionTaskRequest.decode('{"bookId":""}'), isNull);
    });
  });

  group('LibraryStore alignment model snapshot, overrides, and Android handoff', () {
    late Directory temp;
    late LibraryStorage storage;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-model-job-test-');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    Future<StoredBook> addBook(
      LibraryStore store, {
      String id = 'book-1',
    }) async {
      final dir = await storage.bookDir(id);
      final audio = await File('${dir.path}/audiobook.m4b').writeAsString('a');
      final book = StoredBook(
        id: id,
        title: 'Test Book $id',
        author: 'Test Author',
        segments: const [
          TextSegment(id: 'seg-1', title: 'Chapter 1', text: 'Hello world.'),
        ],
        audioPath: audio.path,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      await store.load();
      return book;
    }

    test(
      'snapshots active model synchronously and applies changes to the next job',
      () async {
        final gate1 = Completer<void>();
        final service = _RecordingAlignmentService(
          storage: storage,
          gates: [gate1],
        );
        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final firstJob = store.startAlignment(book);
        // Flip the global setting synchronously before any async step resolves.
        store.setTranscriptionModel(TranscriptionModel.standard);

        expect(firstJob.model, TranscriptionModel.fast);
        gate1.complete();
        await firstJob.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.requestedModels, [TranscriptionModel.fast]);
        expect(
          (await store.loadAlignment(store.latestBook(book)))!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );

        final secondJob = store.startAlignment(book);
        expect(secondJob.model, TranscriptionModel.standard);
        await secondJob.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.requestedModels, [
          TranscriptionModel.fast,
          TranscriptionModel.standard,
        ]);
      },
    );

    test(
      'one-off Standard override does not change global Fast setting',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final job = store.startAlignment(
          book,
          model: TranscriptionModel.standard,
        );
        expect(job.model, TranscriptionModel.standard);
        expect(store.transcriptionModel, TranscriptionModel.fast);

        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.requestedModels, [TranscriptionModel.standard]);
        expect(store.transcriptionModel, TranscriptionModel.fast);
        expect(
          (await store.loadAlignment(store.latestBook(book)))!.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
      },
    );

    test(
      'returns in-flight job without starting a concurrent override job',
      () async {
        final gate = Completer<void>();
        final service = _RecordingAlignmentService(
          storage: storage,
          gates: [gate],
        );
        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final first = store.startAlignment(book);
        final duplicate = store.startAlignment(
          book,
          model: TranscriptionModel.standard,
        );

        expect(identical(duplicate, first), isTrue);
        expect(duplicate.model, TranscriptionModel.fast);
        expect(store.isAudioBusy(book.id), isTrue);

        gate.complete();
        await first.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.requestedModels, [TranscriptionModel.fast]);
        expect(store.isAudioBusy(book.id), isFalse);
      },
    );

    test(
      'serializes Android foreground service ownership across concurrent books with atomic requests',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final firstEntered = Completer<void>();
        final releaseFirst = Completer<void>();
        var activeOwners = 0;
        var maxConcurrentOwners = 0;
        final observedRequests = <TranscriptionTaskRequest>[];

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          androidForegroundRunner: (book, job, request) async {
            activeOwners++;
            if (activeOwners > maxConcurrentOwners) {
              maxConcurrentOwners = activeOwners;
            }
            // Verify atomic round-trip matches the immutable job.model.
            final decoded = TranscriptionTaskRequest.decode(request.encode())!;
            expect(decoded.bookId, book.id);
            expect(decoded.model, job.model);
            observedRequests.add(decoded);
            try {
              if (book.id == 'book-a') {
                firstEntered.complete();
                await releaseFirst.future;
              }
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: decoded.model.modelIdentifier,
                ),
              );
            } finally {
              activeOwners--;
            }
          },
        );
        addTearDown(store.dispose);

        final bookA = await addBook(store, id: 'book-a');
        final bookB = await addBook(store, id: 'book-b');

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(
          bookB,
          model: TranscriptionModel.standard,
        );
        // Mutating the global setting while both jobs are active/queued must
        // not alter either job's snapshotted model.
        store.setTranscriptionModel(TranscriptionModel.standard);

        await firstEntered.future;
        // Book B must wait until Book A releases the foreground service slot.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(observedRequests, hasLength(1));
        expect(observedRequests.single.bookId, 'book-a');
        expect(observedRequests.single.model, TranscriptionModel.fast);

        releaseFirst.complete();
        await Future.wait([
          jobA.stream.drain<void>(),
          jobB.stream.drain<void>(),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(maxConcurrentOwners, 1);
        expect(observedRequests.map((r) => (r.bookId, r.model)).toList(), [
          ('book-a', TranscriptionModel.fast),
          ('book-b', TranscriptionModel.standard),
        ]);
        expect(
          (await store.loadAlignment(store.latestBook(bookA)))!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
        expect(
          (await store.loadAlignment(store.latestBook(bookB)))!.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
      },
    );

    test(
      'Android foreground fallback keeps immutable job.model after global setting changes',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final failForeground = Completer<void>();

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          androidForegroundRunner: (book, job, request) async {
            await failForeground.future;
            throw StateError('foreground service unavailable');
          },
        );
        addTearDown(store.dispose);

        final book = await addBook(store, id: 'book-fallback');
        final job = store.startAlignment(book);
        // Change global setting before foreground fails and falls back inline.
        store.setTranscriptionModel(TranscriptionModel.standard);
        failForeground.complete();

        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(job.failed, isFalse);
        expect(job.model, TranscriptionModel.fast);
        expect(service.calls, [
          (bookId: 'book-fallback', model: TranscriptionModel.fast),
        ]);
        expect(
          (await store.loadAlignment(store.latestBook(book)))!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
      },
    );
  });
}
