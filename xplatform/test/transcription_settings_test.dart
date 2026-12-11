import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcription_task_handler.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:ink_and_echo/whisper/alignment_choice.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryLibraryStorage extends LibraryStorage {
  final Map<String, StoredBook> _books = {};
  final Map<String, AlignmentMap> _alignments = {};
  final Directory _tempDir = Directory.systemTemp.createTempSync(
    'inkecho-reader-align-mem-',
  );

  void cleanUp() {
    if (_tempDir.existsSync()) {
      _tempDir.deleteSync(recursive: true);
    }
  }

  @override
  Future<List<StoredBook>> loadAll() async => _books.values.toList();

  @override
  Future<StoredBook?> find(String id) async => _books[id];

  @override
  Future<Directory> bookDir(String id) async {
    final dir = Directory('${_tempDir.path}/$id');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  @override
  Future<void> save(StoredBook book) async {
    _books[book.id] = book;
  }

  @override
  Future<void> delete(String id) async {
    _books.remove(id);
    _alignments.remove(id);
  }

  @override
  Future<String> writeAlignment(StoredBook book, AlignmentMap map) async {
    _alignments[book.id] = map;
    return '${_tempDir.path}/${book.id}/alignment.json';
  }

  @override
  Future<AlignmentMap?> loadAlignment(StoredBook book) async =>
      _alignments[book.id];
}

class _NoopPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  String? _currentPath;

  @override
  bool get isReady => true;
  @override
  bool get isPlaying => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => const Duration(minutes: 10);
  @override
  double get rate => 1.0;
  @override
  String? get currentPath => _currentPath;
  @override
  Duration? get sleepRemaining => null;
  @override
  bool get hasSleepTimer => false;

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => const Stream<Duration>.empty();

  @override
  Future<void> initSession() async {}

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    _currentPath = path;
  }

  @override
  Duration? readyDurationFor(String? path) =>
      path != null && path == _currentPath ? duration : null;

  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> togglePlay() async {}
  @override
  Future<void> seekSeconds(double seconds) async {}
  @override
  Future<void> skip(Duration delta) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  void setSleepTimer(Duration? duration) {}
  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _ThrowingResetAlignmentService extends AlignmentService {
  _ThrowingResetAlignmentService({required super.storage});

  // These fakes never download a speech model (brief 40 C8).
  @override
  Future<bool> needsModelDownload(
    StoredBook book,
    TranscriptionModel model,
  ) async => false;

  int resetCalls = 0;

  @override
  Future<void> resetTranscriberPool() async {
    resetCalls++;
    throw StateError('pool reset failed');
  }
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

  final List<Object> sentTaskData = [];
  final List<
    ({String title, String body, String bookId, int? accentColor})
  >
  terminalNotifications = [];

  @override
  void sendDataToTask(Object data) {
    sentTaskData.add(data);
  }

  @override
  Future<bool> showTerminalNotification({
    required String title,
    required String body,
    required String bookId,
    int? accentColor,
  }) async {
    terminalNotifications.add((
      title: title,
      body: body,
      bookId: bookId,
      accentColor: accentColor,
    ));
    return true;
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

  // These fakes never download a speech model (brief 40 C8).
  @override
  Future<bool> needsModelDownload(
    StoredBook book,
    TranscriptionModel model,
  ) async => false;

  final List<Completer<void>>? gates;
  final List<
    ({
      String bookId,
      TranscriptionModel model,
      TranscriptionPerformance? performance,
    })
  >
  calls = [];
  int _callCount = 0;

  List<TranscriptionModel> get requestedModels => [
    for (final c in calls) c.model,
  ];

  List<TranscriptionPerformance?> get requestedPerformances => [
    for (final c in calls) c.performance,
  ];

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) async* {
    final idx = _callCount++;
    calls.add((bookId: book.id, model: model, performance: performance));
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
    onAlignmentCommitted?.call();
    yield const AlignStage('Done', fraction: 1.0);
  }
}

void main() {
  group('AlignmentChoice definitions and WhisperConfig host budgets', () {
    test('exposes exact shared titles, notes, stored names, models, and loads', () {
      expect(AlignmentChoice.values, [
        AlignmentChoice.normal,
        AlignmentChoice.fast,
        AlignmentChoice.light,
        AlignmentChoice.lightFast,
      ]);

      expect(AlignmentChoice.normal.name, 'normal');
      expect(AlignmentChoice.normal.title, 'Normal');
      expect(AlignmentChoice.normal.note, 'Most accurate sync.');
      expect(AlignmentChoice.normal.model, TranscriptionModel.standard);
      expect(
        AlignmentChoice.normal.performance,
        TranscriptionPerformance.balanced,
      );

      expect(AlignmentChoice.fast.name, 'fast');
      expect(AlignmentChoice.fast.title, 'Fast');
      expect(
        AlignmentChoice.fast.note,
        'Quicker, slightly less precise sync.',
      );
      expect(AlignmentChoice.fast.model, TranscriptionModel.fast);
      expect(AlignmentChoice.fast.performance, TranscriptionPerformance.max);

      expect(AlignmentChoice.light.name, 'light');
      expect(AlignmentChoice.light.title, 'Light');
      expect(
        AlignmentChoice.light.note,
        'Same accuracy, easier on older phones; takes longer.',
      );
      expect(AlignmentChoice.light.model, TranscriptionModel.standard);
      expect(AlignmentChoice.light.performance, TranscriptionPerformance.light);

      expect(AlignmentChoice.lightFast.name, 'lightFast');
      expect(AlignmentChoice.lightFast.title, 'Light and fast');
      expect(
        AlignmentChoice.lightFast.note,
        'For older phones that want it quicker; least precise.',
      );
      expect(AlignmentChoice.lightFast.model, TranscriptionModel.fast);
      expect(
        AlignmentChoice.lightFast.performance,
        TranscriptionPerformance.light,
      );
    });

    test('computes expected worker and thread counts on 4-core 3 GB phone and 8-core 8 GB phone', () {
      // 4-core, 3 GB older phone.
      final oldNormal = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.normal.performance,
        isMobile: true,
        cores: 4,
        totalRamMb: 3072,
      );
      expect((oldNormal.workerCount, oldNormal.threadsPerWorker), (1, 4));
      expect(oldNormal.preferCpuProvider, isFalse);
      expect(oldNormal.sessionOptions, WhisperSessionOptions.defaults);

      final oldFast = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.fast.performance,
        isMobile: true,
        cores: 4,
        totalRamMb: 3072,
      );
      expect((oldFast.workerCount, oldFast.threadsPerWorker), (1, 4));
      expect(oldFast.preferCpuProvider, isFalse);
      expect(oldFast.sessionOptions, WhisperSessionOptions.defaults);

      final oldLight = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.light.performance,
        isMobile: true,
        cores: 4,
        totalRamMb: 3072,
      );
      expect((oldLight.workerCount, oldLight.threadsPerWorker), (1, 2));
      expect(oldLight.preferCpuProvider, isTrue);
      expect(oldLight.sessionOptions, WhisperConfig.lightSessionOptions);

      final oldLightFast = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.lightFast.performance,
        isMobile: true,
        cores: 4,
        totalRamMb: 3072,
      );
      expect((oldLightFast.workerCount, oldLightFast.threadsPerWorker), (1, 2));
      expect(oldLightFast.preferCpuProvider, isTrue);
      expect(oldLightFast.sessionOptions, WhisperConfig.lightSessionOptions);

      // 8-core, 8 GB modern phone.
      final modernFast = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.fast.performance,
        isMobile: true,
        cores: 8,
        totalRamMb: 8192,
      );
      expect((modernFast.workerCount, modernFast.threadsPerWorker), (2, 4));

      // Desktop default Normal uses balanced budget (1 worker x 4 threads on 8 cores).
      final desktopNormal = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.normal.performance,
        isMobile: false,
        cores: 8,
        totalRamMb: 16384,
      );
      expect((desktopNormal.workerCount, desktopNormal.threadsPerWorker), (1, 4));
      expect(desktopNormal.preferCpuProvider, isFalse);
      expect(desktopNormal.sessionOptions, WhisperSessionOptions.defaults);
      final desktopFast = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.fast.performance,
        isMobile: false,
        cores: 8,
        totalRamMb: 16384,
      );
      expect((desktopFast.workerCount, desktopFast.threadsPerWorker), (2, 4));
      expect(desktopFast.preferCpuProvider, isFalse);
      expect(desktopFast.sessionOptions, WhisperSessionOptions.defaults);
      final desktopLight = WhisperConfig.forHostSpecs(
        level: AlignmentChoice.light.performance,
        isMobile: false,
        cores: 8,
        totalRamMb: 16384,
      );
      expect((desktopLight.workerCount, desktopLight.threadsPerWorker), (1, 2));
      expect(desktopLight.preferCpuProvider, isFalse);
      expect(desktopLight.sessionOptions, WhisperConfig.lightSessionOptions);
    });
  });

  group('InkAndEchoApp alignment persistence and pool-reset isolation', () {
    testWidgets(
      'persists latest choice across rapid taps even when pool reset throws',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final storage = _InMemoryLibraryStorage();
        addTearDown(storage.cleanUp);
        final alignment = _ThrowingResetAlignmentService(storage: storage);
        final store = LibraryStore(storage: storage, alignment: alignment);
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        // Open the real menu once, then fire back-to-back rapid selections
        // without settling between them so overlapping saves stay serialized.
        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(AlignmentChoice.fast.title).last);
        await tester.pump();
        final picker = tester.widget<AppChoicePicker<AlignmentChoice>>(
          find.byType(AppChoicePicker<AlignmentChoice>),
        );
        picker.onChanged(AlignmentChoice.light);
        picker.onChanged(AlignmentChoice.lightFast);
        await tester.pumpAndSettle();

        expect(alignment.resetCalls, 3);
        expect(store.alignmentChoice, AlignmentChoice.lightFast);
        expect(activeAlignmentChoice.value, AlignmentChoice.lightFast);
        expect(
          activeTranscriptionPerformance.value,
          TranscriptionPerformance.light,
        );
        expect(loadAlignmentChoice(prefs), AlignmentChoice.lightFast);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('alignment choice persistence and legacy migration', () {
    test('defaults to Normal when unset or prefs null', () async {
      expect(loadAlignmentChoice(null), AlignmentChoice.normal);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(loadAlignmentChoice(prefs), AlignmentChoice.normal);
    });

    test('migrates every legacy (model, performance) combination to the nearest choice', () async {
      final cases = <(Map<String, Object>, AlignmentChoice)>[
        // standard + Low CPU -> Light
        (
          {
            kTranscriptionModelPref: 'standard',
            kTranscriptionPerfPref: 'light',
          },
          AlignmentChoice.light,
        ),
        // absent model (implicit standard) + Low CPU -> Light
        ({kTranscriptionPerfPref: 'light'}, AlignmentChoice.light),
        // standard + Balanced -> Normal
        (
          {
            kTranscriptionModelPref: 'standard',
            kTranscriptionPerfPref: 'balanced',
          },
          AlignmentChoice.normal,
        ),
        // standard + Max -> Normal
        (
          {kTranscriptionModelPref: 'standard', kTranscriptionPerfPref: 'max'},
          AlignmentChoice.normal,
        ),
        // standard + absent perf -> Normal
        ({kTranscriptionModelPref: 'standard'}, AlignmentChoice.normal),
        // absent model + Balanced / Max -> Normal
        ({kTranscriptionPerfPref: 'balanced'}, AlignmentChoice.normal),
        ({kTranscriptionPerfPref: 'max'}, AlignmentChoice.normal),
        // fast + Low CPU -> Light and fast
        (
          {kTranscriptionModelPref: 'fast', kTranscriptionPerfPref: 'light'},
          AlignmentChoice.lightFast,
        ),
        // fast + Balanced -> Fast
        (
          {kTranscriptionModelPref: 'fast', kTranscriptionPerfPref: 'balanced'},
          AlignmentChoice.fast,
        ),
        // fast + Max -> Fast
        (
          {kTranscriptionModelPref: 'fast', kTranscriptionPerfPref: 'max'},
          AlignmentChoice.fast,
        ),
        // fast + absent perf -> Fast
        ({kTranscriptionModelPref: 'fast'}, AlignmentChoice.fast),
      ];

      for (final (initial, expected) in cases) {
        SharedPreferences.setMockInitialValues(initial);
        final prefs = await SharedPreferences.getInstance();
        expect(
          loadAlignmentChoice(prefs),
          expected,
          reason: 'Legacy prefs $initial should migrate to $expected',
        );
      }
    });

    test(
      'round-trips explicit alignmentChoice, overrides legacy keys, and falls back to Normal on unknown values',
      () async {
        SharedPreferences.setMockInitialValues({
          kTranscriptionModelPref: 'fast',
          kTranscriptionPerfPref: 'light',
        });
        final prefs = await SharedPreferences.getInstance();
        expect(loadAlignmentChoice(prefs), AlignmentChoice.lightFast);

        for (final choice in AlignmentChoice.values) {
          await saveAlignmentChoice(prefs, choice);
          expect(prefs.getString(kAlignmentChoicePref), choice.name);
          expect(loadAlignmentChoice(prefs), choice);
        }

        await prefs.setString(kAlignmentChoicePref, 'future-choice');
        expect(loadAlignmentChoice(prefs), AlignmentChoice.normal);
      },
    );

    test(
      'migrateAndLoadAlignmentChoice persists migrated choice once while keeping legacy keys, skips fresh installs, and survives save failures',
      () async {
        // Fresh install: no legacy keys -> does not write kAlignmentChoicePref.
        SharedPreferences.setMockInitialValues({});
        final freshPrefs = await SharedPreferences.getInstance();
        expect(
          await migrateAndLoadAlignmentChoice(freshPrefs),
          AlignmentChoice.normal,
        );
        expect(freshPrefs.getString(kAlignmentChoicePref), isNull);

        // Legacy upgrade: fast + light -> persists lightFast and keeps legacy keys.
        SharedPreferences.setMockInitialValues({
          kTranscriptionModelPref: 'fast',
          kTranscriptionPerfPref: 'light',
        });
        final legacyPrefs = await SharedPreferences.getInstance();
        expect(
          await migrateAndLoadAlignmentChoice(legacyPrefs),
          AlignmentChoice.lightFast,
        );
        expect(legacyPrefs.getString(kAlignmentChoicePref), 'lightFast');
        expect(legacyPrefs.getString(kTranscriptionModelPref), 'fast');
        expect(legacyPrefs.getString(kTranscriptionPerfPref), 'light');

        // Already migrated: does not overwrite explicit kAlignmentChoicePref.
        await saveAlignmentChoice(legacyPrefs, AlignmentChoice.normal);
        var persistCalls = 0;
        expect(
          await migrateAndLoadAlignmentChoice(
            legacyPrefs,
            persist: (p, c) async {
              persistCalls++;
              await saveAlignmentChoice(p, c);
            },
          ),
          AlignmentChoice.normal,
        );
        expect(persistCalls, 0);

        // Persistence failure preserves effective migrated choice without throwing.
        SharedPreferences.setMockInitialValues({
          kTranscriptionModelPref: 'standard',
          kTranscriptionPerfPref: 'light',
        });
        final failingPrefs = await SharedPreferences.getInstance();
        expect(
          await migrateAndLoadAlignmentChoice(
            failingPrefs,
            persist: (_, _) async => throw StateError('disk full'),
          ),
          AlignmentChoice.light,
        );
        expect(failingPrefs.getString(kAlignmentChoicePref), isNull);
      },
    );
  });

  group('SettingsScreen Alignment controls', () {
    testWidgets(
      'renders Alignment picker inside Read-along & Audio with all four choices, notes, and model cache state',
      (tester) async {
        var choice = AlignmentChoice.normal;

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
                alignmentChoice: choice,
                onAlignmentChoiceChanged: (v) => setState(() => choice = v),
                modelDownloadedChecker: (model) async =>
                    model == TranscriptionModel.fast,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        expect(find.text('Alignment'), findsOneWidget);
        expect(find.text('TRANSCRIPTION'), findsNothing);
        expect(find.text('Transcription model'), findsNothing);
        expect(find.text('CPU usage'), findsNothing);
        expect(find.text('Low CPU'), findsNothing);
        expect(find.text('Standard (more accurate)'), findsNothing);
        expect(find.text('Fast (less accurate)'), findsNothing);
        expect(find.text(AlignmentChoice.normal.note), findsOneWidget);
        expect(find.textContaining('~161 MB'), findsOneWidget);

        // Open menu and verify all four choices with their notes are listed.
        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();
        for (final c in AlignmentChoice.values) {
          expect(find.text(c.title), findsWidgets);
          expect(find.text(c.note), findsWidgets);
        }

        // Select Fast (mocked as cached on disk -> shows downloaded status).
        await tester.tap(find.text(AlignmentChoice.fast.title).last);
        await tester.pumpAndSettle();
        expect(choice, AlignmentChoice.fast);
        expect(find.text(AlignmentChoice.fast.note), findsOneWidget);
        expect(find.textContaining('Alignment model downloaded'), findsOneWidget);

        for (final next in [
          AlignmentChoice.light,
          AlignmentChoice.lightFast,
          AlignmentChoice.normal,
        ]) {
          await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
          await tester.pumpAndSettle();
          await tester.tap(find.text(next.title).last);
          await tester.pumpAndSettle();
          expect(choice, next);
          expect(find.text(next.note), findsOneWidget);
        }
      },
    );

    testWidgets(
      'keeps alignmentChoice constructor params optional with Normal default',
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
            ),
          ),
        );

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        final picker = tester.widget<AppChoicePicker<AlignmentChoice>>(
          find.byType(AppChoicePicker<AlignmentChoice>),
        );
        expect(picker.selected, AlignmentChoice.normal);
      },
    );

    testWidgets(
      'open Settings route reads live store alignmentChoice instead of a stale routed widget prop',
      (tester) async {
        final store = LibraryStore(
          storage: _InMemoryLibraryStorage(),
          alignmentChoice: AlignmentChoice.normal,
        );
        addTearDown(store.dispose);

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
              // Deliberately static prop to verify pushed Settings route
              // rebuilds live from store.alignmentChoice.
              alignmentChoice: AlignmentChoice.normal,
              onAlignmentChoiceChanged: store.setAlignmentChoice,
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Light and fast').last);
        await tester.pumpAndSettle();

        final picker = tester.widget<AppChoicePicker<AlignmentChoice>>(
          find.byType(AppChoicePicker<AlignmentChoice>),
        );
        expect(picker.selected, AlignmentChoice.lightFast);
        expect(store.alignmentChoice, AlignmentChoice.lightFast);
        expect(find.text('Sentence · Light and fast'), findsOneWidget);
      },
    );
  });

  group('TranscriptionTaskRequest atomic payload', () {
    test('round-trips bookId, model, and performance together and handles legacy fallbacks', () {
      const request = TranscriptionTaskRequest(
        bookId: 'book-42',
        model: TranscriptionModel.fast,
        performance: TranscriptionPerformance.light,
      );
      final decoded = TranscriptionTaskRequest.decode(request.encode());
      expect(decoded, isNotNull);
      expect(decoded!.bookId, 'book-42');
      expect(decoded.model, TranscriptionModel.fast);
      expect(decoded.performance, TranscriptionPerformance.light);

      // Older JSON payloads without `performance` default to balanced.
      final olderPayload = TranscriptionTaskRequest.decode(
        '{"bookId":"book-7","model":"fast"}',
      );
      expect(olderPayload, isNotNull);
      expect(olderPayload!.bookId, 'book-7');
      expect(olderPayload.model, TranscriptionModel.fast);
      expect(olderPayload.performance, TranscriptionPerformance.balanced);

      final unknownFields = TranscriptionTaskRequest.decode(
        '{"bookId":"book-9","model":"future-model","performance":"future-perf"}',
      );
      expect(unknownFields, isNotNull);
      expect(unknownFields!.bookId, 'book-9');
      expect(unknownFields.model, TranscriptionModel.standard);
      expect(unknownFields.performance, TranscriptionPerformance.balanced);

      final legacy = TranscriptionTaskRequest.decode(
        null,
        legacyBookId: 'legacy-book',
      );
      expect(legacy, isNotNull);
      expect(legacy!.bookId, 'legacy-book');
      expect(legacy.model, TranscriptionModel.standard);
      expect(legacy.performance, TranscriptionPerformance.balanced);

      expect(TranscriptionTaskRequest.decode(null), isNull);
      expect(TranscriptionTaskRequest.decode('not-json'), isNull);
      expect(TranscriptionTaskRequest.decode('{"bookId":""}'), isNull);
    });
  });

  group('LibraryStore alignment snapshot, overrides, and Android handoff', () {
    late Directory temp;
    late LibraryStorage storage;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-choice-job-test-');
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
      'snapshots both model and performance synchronously and applies changes to the next job',
      () async {
        final gate1 = Completer<void>();
        final service = _RecordingAlignmentService(
          storage: storage,
          gates: [gate1],
        );
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.lightFast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final firstJob = store.startAlignment(book);
        // Flip the global choice synchronously before any async step resolves.
        store.setAlignmentChoice(AlignmentChoice.normal);

        expect(firstJob.model, TranscriptionModel.fast);
        expect(firstJob.performance, TranscriptionPerformance.light);
        gate1.complete();
        await firstJob.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.calls, [
          (
            bookId: 'book-1',
            model: TranscriptionModel.fast,
            performance: TranscriptionPerformance.light,
          ),
        ]);
        expect(
          (await store.loadAlignment(store.latestBook(book)))!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );

        final secondJob = store.startAlignment(book);
        expect(secondJob.model, TranscriptionModel.standard);
        expect(secondJob.performance, TranscriptionPerformance.balanced);
        await secondJob.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.calls, [
          (
            bookId: 'book-1',
            model: TranscriptionModel.fast,
            performance: TranscriptionPerformance.light,
          ),
          (
            bookId: 'book-1',
            model: TranscriptionModel.standard,
            performance: TranscriptionPerformance.balanced,
          ),
        ]);
      },
    );

    test(
      'one-off Re-align with Normal override does not change global Fast/Light setting',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.fast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final job = store.startAlignment(book, choice: AlignmentChoice.normal);
        expect(job.model, TranscriptionModel.standard);
        expect(job.performance, TranscriptionPerformance.balanced);
        expect(store.alignmentChoice, AlignmentChoice.fast);

        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.calls, [
          (
            bookId: 'book-1',
            model: TranscriptionModel.standard,
            performance: TranscriptionPerformance.balanced,
          ),
        ]);
        expect(store.alignmentChoice, AlignmentChoice.fast);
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
          alignmentChoice: AlignmentChoice.lightFast,
        );
        addTearDown(store.dispose);
        final book = await addBook(store);

        final first = store.startAlignment(book);
        final duplicate = store.startAlignment(
          book,
          choice: AlignmentChoice.normal,
        );

        expect(identical(duplicate, first), isTrue);
        expect(duplicate.model, TranscriptionModel.fast);
        expect(duplicate.performance, TranscriptionPerformance.light);
        expect(store.isAudioBusy(book.id), isTrue);

        gate.complete();
        await first.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(service.calls, [
          (
            bookId: 'book-1',
            model: TranscriptionModel.fast,
            performance: TranscriptionPerformance.light,
          ),
        ]);
        expect(store.isAudioBusy(book.id), isFalse);
      },
    );

    test(
      'serializes Android foreground service ownership and snapshots model + performance for queued jobs',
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
          alignmentChoice: AlignmentChoice.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookA = await addBook(store, id: 'book-a');
        final bookB = await addBook(store, id: 'book-b');

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(
          bookB,
          choice: AlignmentChoice.light,
        );
        final jobBStages = <String>[jobB.lastStage.label];
        final subB = jobB.stream.listen((s) => jobBStages.add(s.label));
        addTearDown(subB.cancel);

        // Mutating global setting while jobs are active/queued must not alter
        // either job's snapshotted model or performance.
        store.setAlignmentChoice(AlignmentChoice.normal);

        await firstEntered.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(observedRequests, hasLength(1));
        expect(observedRequests.single.bookId, 'book-a');
        expect(observedRequests.single.model, TranscriptionModel.fast);
        expect(observedRequests.single.performance, TranscriptionPerformance.max);
        expect(jobBStages, contains('Waiting for another alignment…'));

        releaseFirst.complete();
        await Future.wait([
          jobA.stream.drain<void>(),
          jobB.stream.drain<void>(),
        ]);
        await Future<void>.delayed(Duration.zero);

        expect(client.maxConcurrentStarts, 1);
        expect(service.calls, isEmpty);
        expect(
          observedRequests
              .map((r) => (r.bookId, r.model, r.performance))
              .toList(),
          [
            ('book-a', TranscriptionModel.fast, TranscriptionPerformance.max),
            (
              'book-b',
              TranscriptionModel.standard,
              TranscriptionPerformance.light,
            ),
          ],
        );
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
      'saveData returning false skips startService and keeps inline fallback inside the Android queue with immutable model and performance',
      () async {
        final inlineGate = Completer<void>();
        final service = _RecordingAlignmentService(
          storage: storage,
          gates: [inlineGate],
        );
        var saveAttempts = 0;
        final secondStarted = Completer<void>();
        final observedRequests = <TranscriptionTaskRequest>[];

        final client = _FakeForegroundTaskClient(
          saveDataHandler: (key, value) async {
            saveAttempts++;
            return saveAttempts > 1;
          },
          startServiceHandler: (c, raw) async {
            final req = TranscriptionTaskRequest.decode(raw)!;
            observedRequests.add(req);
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
          alignmentChoice: AlignmentChoice.lightFast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookA = await addBook(store, id: 'book-save-fail');
        final bookB = await addBook(store, id: 'book-queued');

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(
          bookB,
          choice: AlignmentChoice.normal,
        );
        store.setAlignmentChoice(AlignmentChoice.fast);

        // Wait for bookA's saveData(false) -> inline fallback to enter alignBook.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(client.startCalls, 0);
        expect(service.calls, [
          (
            bookId: 'book-save-fail',
            model: TranscriptionModel.fast,
            performance: TranscriptionPerformance.light,
          ),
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
          observedRequests
              .map((r) => (r.bookId, r.model, r.performance))
              .toList(),
          [
            (
              'book-queued',
              TranscriptionModel.standard,
              TranscriptionPerformance.balanced,
            ),
          ],
        );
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
      'startService failure falls back inline with immutable model and performance',
      () async {
        final service = _RecordingAlignmentService(storage: storage);
        final client = _FakeForegroundTaskClient(
          startServiceHandler: (c, raw) async =>
              ServiceRequestFailure(error: StateError('cannot start service')),
        );
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.light,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final book = await addBook(store, id: 'book-start-fail');
        final job = store.startAlignment(book);
        store.setAlignmentChoice(AlignmentChoice.fast);

        await job.stream.drain<void>();
        await Future<void>.delayed(Duration.zero);

        expect(job.failed, isFalse);
        expect(service.calls, [
          (
            bookId: 'book-start-fail',
            model: TranscriptionModel.standard,
            performance: TranscriptionPerformance.light,
          ),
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
          alignmentChoice: AlignmentChoice.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookErr = await addBook(store, id: 'book-err');
        final bookNext = await addBook(store, id: 'book-next');

        final jobErr = store.startAlignment(bookErr);
        final jobNext = store.startAlignment(
          bookNext,
          choice: AlignmentChoice.normal,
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
          alignmentChoice: AlignmentChoice.fast,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(store.dispose);

        final bookKilled = await addBook(store, id: 'book-killed');
        final bookAfter = await addBook(store, id: 'book-after');

        final jobKilled = store.startAlignment(bookKilled);
        final jobAfter = store.startAlignment(
          bookAfter,
          choice: AlignmentChoice.normal,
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
          alignmentChoice: AlignmentChoice.fast,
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
          alignmentChoice: AlignmentChoice.fast,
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

  group('ReaderScreen alignment actions and Re-align with Normal', () {
    late _InMemoryLibraryStorage storage;

    setUp(() {
      storage = _InMemoryLibraryStorage();
    });

    tearDown(() {
      storage.cleanUp();
    });

    Future<StoredBook> seedBook({
      required String id,
      String? alignmentModelIdentifier,
    }) async {
      String? alignmentPath;
      final bookStub = StoredBook(
        id: id,
        title: 'Reader Book',
        author: 'Author',
        segments: const [
          TextSegment(id: 'seg-1', title: 'Chapter 1', text: 'Hello world.'),
        ],
        audioPath: '/virtual/$id/audiobook.m4b',
        addedAt: DateTime.utc(2026),
      );
      if (alignmentModelIdentifier != null) {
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
          modelIdentifier: alignmentModelIdentifier,
        );
        alignmentPath = await storage.writeAlignment(bookStub, map);
      }
      final book = bookStub.copyWith(alignmentPath: alignmentPath);
      await storage.save(book);
      return book;
    }

    Future<void> openOverflow(WidgetTester tester) async {
      final size = tester.getSize(find.byType(ReaderScreen));
      await tester.tapAt(Offset(size.width / 2, size.height / 2));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'Fast setting shows saved-choice Re-align and explicit Re-align with Normal without changing saved setting',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final service = _RecordingAlignmentService(storage: storage);
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.fast,
        );
        final player = _NoopPlayer();
        addTearDown(() {
          store.dispose();
          player.dispose();
        });
        final book = await seedBook(
          id: 'fast-aligned',
          alignmentModelIdentifier: TranscriptionModel.fastModelIdentifier,
        );
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await openOverflow(tester);
        expect(find.text('Re-align audio with text'), findsOneWidget);
        expect(find.text('Re-align with Normal'), findsOneWidget);
        expect(find.text('Re-align with Standard'), findsNothing);

        await tester.tap(find.text('Re-align with Normal'));
        await tester.pumpAndSettle();

        expect(service.calls, [
          (
            bookId: 'fast-aligned',
            model: TranscriptionModel.standard,
            performance: TranscriptionPerformance.balanced,
          ),
        ]);
        expect(store.alignmentChoice, AlignmentChoice.fast);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Light setting omits redundant Re-align with Normal on a base.en map, and shows both on a fast map',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final service = _RecordingAlignmentService(storage: storage);
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.light,
        );
        final player = _NoopPlayer();
        addTearDown(() {
          store.dispose();
          player.dispose();
        });
        final baseBook = await seedBook(
          id: 'light-aligned-base',
          alignmentModelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: const ValueKey('light-base'),
              store: store,
              book: baseBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await openOverflow(tester);
        expect(find.text('Re-align audio with text'), findsOneWidget);
        expect(find.text('Re-align with Normal'), findsNothing);

        await tester.tap(find.text('Re-align audio with text'));
        await tester.pumpAndSettle();

        expect(service.calls, [
          (
            bookId: 'light-aligned-base',
            model: TranscriptionModel.standard,
            performance: TranscriptionPerformance.light,
          ),
        ]);
        expect(store.alignmentChoice, AlignmentChoice.light);

        // When current map is from the fast model under Light setting, offer
        // both saved-choice Re-align and explicit Re-align with Normal.
        final fastMapBook = await seedBook(
          id: 'light-aligned-fast',
          alignmentModelIdentifier: TranscriptionModel.fastModelIdentifier,
        );
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: const ValueKey('light-fast'),
              store: store,
              book: fastMapBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await openOverflow(tester);
        expect(find.text('Re-align audio with text'), findsOneWidget);
        expect(find.text('Re-align with Normal'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Normal setting shows Re-align with Normal only when current map is from a fast model',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final service = _RecordingAlignmentService(storage: storage);
        final store = LibraryStore(
          alignment: service,
          alignmentChoice: AlignmentChoice.normal,
        );
        final player = _NoopPlayer();
        addTearDown(() {
          store.dispose();
          player.dispose();
        });

        // Fast-aligned book under Normal setting -> shows Re-align with Normal.
        final fastMapBook = await seedBook(
          id: 'normal-over-fast',
          alignmentModelIdentifier: TranscriptionModel.appleFastModelIdentifier,
        );
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: const ValueKey('fast-map'),
              store: store,
              book: fastMapBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await openOverflow(tester);
        expect(find.text('Re-align with Normal'), findsOneWidget);
        expect(find.text('Re-align audio with text'), findsNothing);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Standard-aligned book under Normal setting -> shows only Re-align audio with text.
        final stdMapBook = await seedBook(
          id: 'normal-over-std',
          alignmentModelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: const ValueKey('std-map'),
              store: store,
              book: stdMapBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await openOverflow(tester);
        expect(find.text('Re-align audio with text'), findsOneWidget);
        expect(find.text('Re-align with Normal'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
