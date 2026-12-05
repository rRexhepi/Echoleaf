import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcription_task_handler.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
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

class _FakeForegroundTaskClient implements AndroidForegroundTaskClient {
  _FakeForegroundTaskClient({
    this.saveDataHandler,
    this.startServiceHandler,
    this.isRunningHandler,
  });

  final Future<bool> Function(String key, Object value)? saveDataHandler;
  final Future<ServiceRequestResult> Function(
    _FakeForegroundTaskClient client,
    String? savedRequestRaw,
  )?
  startServiceHandler;
  final Future<bool> Function(_FakeForegroundTaskClient client)?
  isRunningHandler;

  final Map<String, Object> storedData = {};
  final List<Function(Object)> _callbacks = [];
  bool running = false;
  int startCalls = 0;
  int stopCalls = 0;
  int activeStarts = 0;
  int maxConcurrentStarts = 0;

  void emitToMain(Map<String, Object?> payload) {
    final encoded = jsonEncode(payload);
    for (final cb in List<Function(Object)>.of(_callbacks)) {
      cb(encoded);
    }
  }

  @override
  void init() {}

  @override
  Future<NotificationPermission> checkNotificationPermission() async =>
      NotificationPermission.granted;

  @override
  Future<NotificationPermission> requestNotificationPermission() async =>
      NotificationPermission.granted;

  @override
  Future<bool> saveData({required String key, required Object value}) async {
    if (saveDataHandler != null) {
      final ok = await saveDataHandler!(key, value);
      if (!ok) return false;
    }
    storedData[key] = value;
    return true;
  }

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required String notificationTitle,
    required String notificationText,
    required Function callback,
  }) async {
    startCalls++;
    activeStarts++;
    if (activeStarts > maxConcurrentStarts) {
      maxConcurrentStarts = activeStarts;
    }
    running = true;
    final raw = storedData[kTranscriptionRequestTaskKey] as String?;
    if (startServiceHandler != null) {
      final result = await startServiceHandler!(this, raw);
      if (result is ServiceRequestFailure) {
        running = false;
        activeStarts--;
      }
      return result;
    }
    return const ServiceRequestSuccess();
  }

  @override
  Future<bool> isRunningService() async {
    if (isRunningHandler != null) return isRunningHandler!(this);
    return running;
  }

  @override
  Future<void> stopService() async {
    stopCalls++;
    if (running) {
      running = false;
      activeStarts--;
    }
  }

  @override
  void addTaskDataCallback(Function(Object) callback) =>
      _callbacks.add(callback);

  @override
  void removeTaskDataCallback(Function(Object) callback) =>
      _callbacks.remove(callback);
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
                pageTurnMode: PageTurnMode.curl,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: false,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                transcriptionPerformance: perf,
                onTranscriptionPerformanceChanged: (v) =>
                    setState(() => perf = v),
                transcriptionModel: model,
                onTranscriptionModelChanged: (v) => setState(() => model = v),
              ),
            ),
          ),
        );

        final scrollable = find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first;

        await tester.scrollUntilVisible(
          find.text('Fast (less accurate)'),
          200,
          scrollable: scrollable,
        );

        expect(find.text('Transcription model'), findsOneWidget);
        expect(find.text('Standard (more accurate)'), findsOneWidget);
        expect(find.text('Fast (less accurate)'), findsOneWidget);
        expect(find.textContaining(';'), findsNothing);

        await tester.ensureVisible(find.text('Fast (less accurate)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fast (less accurate)'));
        await tester.pump();
        expect(model, TranscriptionModel.fast);
        expect(perf, TranscriptionPerformance.balanced);

        await tester.scrollUntilVisible(
          find.text('Low CPU'),
          200,
          scrollable: scrollable,
        );

        expect(find.text('CPU usage'), findsOneWidget);
        expect(find.text('Max'), findsOneWidget);
        expect(find.text('Balanced'), findsOneWidget);
        expect(find.text('Low CPU'), findsOneWidget);
        expect(find.textContaining(';'), findsNothing);

        await tester.ensureVisible(find.text('Low CPU'));
        await tester.pumpAndSettle();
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
              pageTurnMode: PageTurnMode.curl,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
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
              pageTurnMode: PageTurnMode.curl,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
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

        final scrollable = find
            .descendant(
              of: find.byType(SettingsScreen),
              matching: find.byType(Scrollable),
            )
            .first;

        await tester.scrollUntilVisible(
          find.text('Fast (less accurate)'),
          200,
          scrollable: scrollable,
        );
        await tester.ensureVisible(find.text('Fast (less accurate)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fast (less accurate)'));
        await tester.pump();

        final modelGroup = tester.widget<RadioGroup<TranscriptionModel>>(
          find.byType(RadioGroup<TranscriptionModel>),
        );
        expect(modelGroup.groupValue, TranscriptionModel.fast);

        await tester.scrollUntilVisible(
          find.text('Low CPU'),
          200,
          scrollable: scrollable,
        );
        await tester.ensureVisible(find.text('Low CPU'));
        await tester.pumpAndSettle();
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
      'serializes Android foreground service ownership, emits waiting stage, and writes atomic requests',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final firstEntered = Completer<void>();
        final releaseFirst = Completer<void>();
        final observedRequests = <TranscriptionTaskRequest>[];

        final client = _FakeForegroundTaskClient(
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            observedRequests.add(req);
            unawaited(() async {
              if (req.bookId == 'book-a') {
                firstEntered.complete();
                await releaseFirst.future;
              }
              final book = (await storage.find(req.bookId))!;
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: req.model.modelIdentifier,
                ),
              );
              c.emitToMain({'event': 'done', 'bookId': req.bookId});
            }());
            return const ServiceRequestSuccess();
          },
        );

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookA = await addBook(store, id: 'book-a');
        final bookB = await addBook(store, id: 'book-b');

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(
          bookB,
          model: TranscriptionModel.standard,
        );
        final jobBStages = <String>[jobB.lastStage.label];
        final subB = jobB.stream.listen((s) => jobBStages.add(s.label));
        addTearDown(subB.cancel);

        // Mutating global setting while jobs are active/queued must not alter
        // either job's snapshotted model.
        store.setTranscriptionModel(TranscriptionModel.standard);

        await firstEntered.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(observedRequests, hasLength(1));
        expect(observedRequests.single.bookId, 'book-a');
        expect(observedRequests.single.model, TranscriptionModel.fast);
        expect(jobBStages, contains('Waiting for another alignment…'));

        releaseFirst.complete();
        await Future.wait([
          jobA.stream.drain<void>(),
          jobB.stream.drain<void>(),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(client.maxConcurrentStarts, 1);
        expect(service.calls, isEmpty);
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
      'saveData returning false skips startService and keeps inline fallback inside the Android queue with immutable job.model',
      () async {
        final inlineGate = Completer<void>();
        final service = _RecordingAlignmentService(
          storage: storage,
          gates: [inlineGate],
        );
        var saveAttempts = 0;
        final secondStarted = Completer<void>();

        final client = _FakeForegroundTaskClient(
          saveDataHandler: (key, value) async {
            saveAttempts++;
            return saveAttempts > 1;
          },
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            secondStarted.complete();
            unawaited(() async {
              final book = (await storage.find(req.bookId))!;
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: req.model.modelIdentifier,
                ),
              );
              c.emitToMain({'event': 'done', 'bookId': req.bookId});
            }());
            return const ServiceRequestSuccess();
          },
        );

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookA = await addBook(store, id: 'book-save-fail');
        final bookB = await addBook(store, id: 'book-queued');

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(
          bookB,
          model: TranscriptionModel.standard,
        );
        store.setTranscriptionModel(TranscriptionModel.standard);

        // Wait for bookA's saveData(false) -> inline fallback to enter alignBook.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(client.startCalls, 0);
        expect(service.calls, [
          (bookId: 'book-save-fail', model: TranscriptionModel.fast),
        ]);
        // Book B must stay queued while Book A's inline fallback holds the slot.
        expect(secondStarted.isCompleted, isFalse);

        inlineGate.complete();
        await Future.wait([
          jobA.stream.drain<void>(),
          jobB.stream.drain<void>(),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(jobA.failed, isFalse);
        expect(jobB.failed, isFalse);
        expect(client.startCalls, 1);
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
      'startService failure falls back inline with immutable job.model',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final client = _FakeForegroundTaskClient(
          startServiceHandler: (c, raw) async =>
              ServiceRequestFailure(error: StateError('cannot start service')),
        );
        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final book = await addBook(store, id: 'book-start-fail');
        final job = store.startAlignment(book);
        store.setTranscriptionModel(TranscriptionModel.standard);

        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(job.failed, isFalse);
        expect(service.calls, [
          (bookId: 'book-start-fail', model: TranscriptionModel.fast),
        ]);
      },
    );

    test(
      'started service alignment error surfaces once without inline rerun and releases the slot',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final client = _FakeForegroundTaskClient(
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            unawaited(() async {
              await Future<void>.delayed(const Duration(milliseconds: 5));
              if (req.bookId == 'book-err') {
                // Also covers null bookId errors from onStart/onDestroy.
                c.emitToMain({
                  'event': 'error',
                  'bookId': null,
                  'message': 'corrupt audio stream',
                });
                return;
              }
              final book = (await storage.find(req.bookId))!;
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: req.model.modelIdentifier,
                ),
              );
              c.emitToMain({'event': 'done', 'bookId': req.bookId});
            }());
            return const ServiceRequestSuccess();
          },
        );

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookErr = await addBook(store, id: 'book-err');
        final bookNext = await addBook(store, id: 'book-next');

        final jobErr = store.startAlignment(bookErr);
        final jobNext = store.startAlignment(
          bookNext,
          model: TranscriptionModel.standard,
        );

        await expectLater(
          jobErr.stream.drain<void>(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('corrupt audio stream'),
            ),
          ),
        );
        await jobNext.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(jobErr.failed, isTrue);
        expect(jobNext.failed, isFalse);
        expect(service.calls, isEmpty);
        expect(
          (await store.loadAlignment(
            store.latestBook(bookNext),
          ))!.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
      },
    );

    test(
      'detects silent service disappearance, fails once without inline rerun, and releases the slot',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final client = _FakeForegroundTaskClient(
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            unawaited(() async {
              await Future<void>.delayed(const Duration(milliseconds: 5));
              if (req.bookId == 'book-killed') {
                // Simulate OS process death: service stops with no done/error.
                c.running = false;
                c.activeStarts--;
                return;
              }
              final book = (await storage.find(req.bookId))!;
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: req.model.modelIdentifier,
                ),
              );
              c.emitToMain({'event': 'done', 'bookId': req.bookId});
            }());
            return const ServiceRequestSuccess();
          },
        );

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookKilled = await addBook(store, id: 'book-killed');
        final bookAfter = await addBook(store, id: 'book-after');

        final jobKilled = store.startAlignment(bookKilled);
        final jobAfter = store.startAlignment(
          bookAfter,
          model: TranscriptionModel.standard,
        );

        await expectLater(
          jobKilled.stream.drain<void>(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('stopped unexpectedly'),
            ),
          ),
        );
        await jobAfter.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(jobKilled.failed, isTrue);
        expect(jobAfter.failed, isFalse);
        expect(service.calls, isEmpty);
        expect(
          (await store.loadAlignment(
            store.latestBook(bookAfter),
          ))!.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
      },
    );

    test(
      'tolerates a single transient isRunningService error and fails only on two consecutive misses',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        var pollCount = 0;
        final recovered = Completer<void>();

        final client = _FakeForegroundTaskClient(
          isRunningHandler: (c) async {
            if (!c.running) return false;
            pollCount++;
            // Poll 1 throws, poll 2 returns true (resets miss count),
            // poll 3 throws again, poll 4 returns true (still alive).
            if (pollCount == 1 || pollCount == 3) {
              throw StateError('transient binder error');
            }
            if (pollCount >= 4 && !recovered.isCompleted) {
              recovered.complete();
            }
            return true;
          },
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            unawaited(() async {
              await recovered.future;
              final book = (await storage.find(req.bookId))!;
              await storage.writeAlignment(
                book,
                AlignmentMap(
                  words: const [],
                  sentences: const [],
                  createdAt: DateTime.utc(2026),
                  modelIdentifier: req.model.modelIdentifier,
                ),
              );
              c.emitToMain({'event': 'done', 'bookId': req.bookId});
            }());
            return const ServiceRequestSuccess();
          },
        );

        final store = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final book = await addBook(store, id: 'book-transient');
        final job = store.startAlignment(book);
        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(job.failed, isFalse);
        expect(service.calls, isEmpty);
        expect(pollCount, greaterThanOrEqualTo(4));

        // Now verify two consecutive isRunningService exceptions fail the job.
        var failPolls = 0;
        final failingClient = _FakeForegroundTaskClient(
          isRunningHandler: (c) async {
            if (!c.running) return false;
            failPolls++;
            throw StateError('persistent binder error');
          },
        );
        final failingStore = LibraryStore(
          alignment: service,
          transcriptionModel: TranscriptionModel.fast,
          foregroundTaskClient: failingClient,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(failingStore.dispose);

        final bookFail = await addBook(failingStore, id: 'book-poll-fail');
        final jobFail = failingStore.startAlignment(bookFail);
        await expectLater(
          jobFail.stream.drain<void>(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('persistent binder error'),
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(jobFail.failed, isTrue);
        expect(failPolls, greaterThanOrEqualTo(2));
        expect(service.calls, isEmpty);
      },
    );
  });
}
