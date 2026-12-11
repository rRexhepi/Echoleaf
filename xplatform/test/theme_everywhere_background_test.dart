import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/alignment/transcription_task_handler.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/alignment_notice_host.dart';
import 'package:ink_and_echo/reader/alignment_progress_screen.dart';
import 'package:ink_and_echo/reader/audio_sheet.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_isolate.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';
import 'package:ink_and_echo/widgets/app_dialog.dart';

class _MemStorage extends LibraryStorage {
  final Map<String, StoredBook> books = {};
  final Map<String, AlignmentMap> alignments = {};
  final Directory _tempDir = Directory.systemTemp.createTempSync(
    'inkecho-theme29-test-',
  );

  void cleanUp() {
    if (_tempDir.existsSync()) {
      _tempDir.deleteSync(recursive: true);
    }
  }

  @override
  Future<List<StoredBook>> loadAll() async => books.values.toList();

  @override
  Future<StoredBook?> find(String id) async => books[id];

  @override
  Future<Directory> bookDir(String id) async {
    final dir = Directory('${_tempDir.path}/$id');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  @override
  Future<void> save(StoredBook book) async {
    books[book.id] = book;
  }

  @override
  Future<void> delete(String id) async {
    books.remove(id);
    alignments.remove(id);
  }

  @override
  Future<String> writeAlignment(StoredBook book, AlignmentMap map) async {
    alignments[book.id] = map;
    return '${_tempDir.path}/${book.id}/alignment.json';
  }

  @override
  Future<AlignmentMap?> loadAlignment(StoredBook book) async =>
      alignments[book.id];
}

class _StubPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  String? _currentPath;
  double _rate = 1.0;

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
  double get rate => _rate;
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
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {}
  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _ControlledAlignmentService extends AlignmentService {
  _ControlledAlignmentService({required super.storage});

  // These fakes never download a speech model (brief 40 C8).
  @override
  Future<bool> needsModelDownload(
    StoredBook book,
    TranscriptionModel model,
  ) async => false;

  final List<StreamController<AlignStage>> controllers = [];
  final List<bool> cancelledFlags = [];
  int startCount = 0;

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) {
    final idx = startCount++;
    cancelledFlags.add(false);
    _commitCallbacks.add(onAlignmentCommitted);
    late final StreamController<AlignStage> controller;
    controller = StreamController<AlignStage>(
      onCancel: () {
        cancelledFlags[idx] = true;
        final gate = cancelGates[idx];
        if (gate != null) return gate.future;
        return Future<void>.value();
      },
    );
    controllers.add(controller);
    scheduleMicrotask(() {
      if (!controller.isClosed) {
        controller.add(const AlignStage('Transcribing… 0 / 5 min', fraction: 0.25));
      }
    });
    return controller.stream;
  }

  final Map<int, Completer<void>> cancelGates = {};
  final List<void Function()?> _commitCallbacks = [];

  Future<void> finishSuccessfully(
    int idx,
    StoredBook book, {
    int anchorCount = 3,
  }) async {
    final map = AlignmentMap(
      words: [
        for (var i = 0; i < anchorCount; i++)
          WordAnchor(
            segmentId: 'seg-1',
            wordIndex: i,
            startSeconds: i.toDouble(),
            endSeconds: i + 0.5,
            audioIndex: i,
            confidence: 1.0,
          ),
      ],
      sentences: const [],
      audioWordStarts: [for (var i = 0; i < anchorCount; i++) i.toDouble()],
      createdAt: DateTime.utc(2026),
      modelIdentifier: TranscriptionModel.standardModelIdentifier,
    );
    await storage.writeAlignment(book, map);
    _commitCallbacks[idx]?.call();
    final c = controllers[idx];
    if (!c.isClosed) {
      c.add(const AlignStage('Done', fraction: 1.0));
      await c.close();
    }
  }

  Future<void> failRun(int idx, Object error) async {
    final c = controllers[idx];
    if (!c.isClosed) {
      c.addError(error);
      await c.close();
    }
  }
}

class _CancellableFakePool implements WhisperInferencePool {
  _CancellableFakePool({required this.gate, this.onTranscribe});

  final Completer<List<AudioWord>> gate;
  final void Function()? onTranscribe;
  int transcribeCalls = 0;
  bool disposed = false;

  @override
  int get size => 1;

  @override
  Future<List<AudioWord>> transcribe(Float32List samples, int sampleRate) {
    transcribeCalls++;
    onTranscribe?.call();
    return gate.future;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _StreamingTranscriberStub extends WhisperTranscriber {
  _StreamingTranscriberStub({
    required this.pcmController,
    required super.applicationSupportDirectoryProvider,
    required super.poolSpawner,
  });

  final StreamController<List<int>> pcmController;

  @override
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    yield const TranscribeProgress('Model ready.', fraction: 1.0);
  }

  @override
  Stream<TranscribeProgress> transcribeChunked(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
  }) => transcribePcmStreamForTesting(
    pcmController.stream,
    model: model,
    performance: performance,
    totalSeconds: 120,
    chunkSeconds: 1,
    overlapSeconds: 0,
  );
}

class _FakeAndroidClient implements AndroidForegroundTaskClient {
  _FakeAndroidClient({this.onSendDataToTask});

  final void Function(_FakeAndroidClient client, Object data)? onSendDataToTask;
  final Map<String, Object> saved = {};
  final List<Function(Object)> _callbacks = [];
  final List<Object> sentToTask = [];
  final List<String> startedBookIds = [];
  final List<({String title, String body, String bookId, int? accentColor})>
  terminalNotifications = [];
  bool running = false;
  int activeStarts = 0;
  int maxConcurrentStarts = 0;
  int stopCalls = 0;
  bool failStartService = false;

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
    saved[key] = value;
    return true;
  }

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required String notificationTitle,
    required String notificationText,
    required Function callback,
  }) async {
    if (failStartService) {
      return ServiceRequestFailure(error: StateError('cannot start'));
    }
    activeStarts++;
    if (activeStarts > maxConcurrentStarts) {
      maxConcurrentStarts = activeStarts;
    }
    running = true;
    final raw = saved[kTranscriptionRequestTaskKey] as String?;
    final req = TranscriptionTaskRequest.decode(raw);
    if (req != null) startedBookIds.add(req.bookId);
    return const ServiceRequestSuccess();
  }

  @override
  Future<bool> isRunningService() async => running;

  @override
  Future<void> stopService() async {
    stopCalls++;
    if (running) {
      running = false;
      activeStarts--;
    }
  }

  @override
  void sendDataToTask(Object data) {
    sentToTask.add(data);
    onSendDataToTask?.call(this, data);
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

StoredBook _makeBook(
  String id, {
  String title = 'Giant',
  String? audioPath = '/virtual/selfish-giant.m4b',
  String? alignmentPath,
}) => StoredBook(
  id: id,
  title: title,
  author: 'Oscar Wilde',
  segments: const [
    TextSegment(
      id: 'seg-1',
      title: 'Chapter 1',
      text:
          'Every afternoon, as they were coming from school, the children used to go and play in the Giant’s garden.',
    ),
    TextSegment(
      id: 'seg-2',
      title: 'Chapter 2',
      text:
          'It was a large lovely garden, with soft green grass and peach trees.',
    ),
  ],
  audioPath: audioPath,
  alignmentPath: alignmentPath,
  addedAt: DateTime.utc(2026),
);

AlignmentMap _sampleAlignment({String segId = 'seg-1', String modelId = ''}) =>
    AlignmentMap(
      words: [
        WordAnchor(
          segmentId: segId,
          wordIndex: 0,
          startSeconds: 1.0,
          endSeconds: 1.5,
          audioIndex: 0,
          confidence: 1.0,
        ),
      ],
      sentences: const [],
      audioWordStarts: const [1.0],
      createdAt: DateTime.utc(2026),
      modelIdentifier: modelId.isEmpty
          ? TranscriptionModel.standardModelIdentifier
          : modelId,
    );

void main() {
  final customColors = const CustomReaderThemeColors(
    page: Color(0xFF1A2B24),
    text: Color(0xFFEAF4EC),
    accent: Color(0xFFE5A952),
  );
  final customPalette = customColors.derivePalette();

  final testCases =
      <
        ({
          String name,
          ReaderSettings settings,
          ReaderPalette palette,
          Brightness appBrightness,
        })
      >[
        (
          name: 'Midnight Blue (dark reading theme over Light app theme)',
          settings: const ReaderSettings(theme: ReaderTheme.midnight),
          palette: ReaderPalette.midnight,
          appBrightness: Brightness.light,
        ),
        (
          name: 'Pale Sage (light reading theme over Dark app theme)',
          settings: const ReaderSettings(theme: ReaderTheme.sage),
          palette: ReaderPalette.sage,
          appBrightness: Brightness.dark,
        ),
        (
          name: 'Custom palette (over Light app theme)',
          settings: ReaderSettings(
            theme: ReaderTheme.custom,
            customColors: customColors,
          ),
          palette: customPalette,
          appBrightness: Brightness.light,
        ),
      ];

  group('Reading theme propagation across all book-scoped surfaces', () {
    late _MemStorage storage;
    late ReaderSettings savedSettings;

    setUp(() {
      savedSettings = activeReaderSettings.value;
      storage = _MemStorage();
    });

    tearDown(() {
      activeReaderSettings.value = savedSettings;
      storage.cleanUp();
    });

    for (final tc in testCases) {
      testWidgets(
        '${tc.name}: progress screen, banner, overflow, chapters, annotations, note dialog, audio sheet, Aa & Custom pickers, confirm dialog, and notices pick up ReaderPalette while Library keeps app theme',
        (tester) async {
          // 480px keeps ReaderScreen in compact/single-pane layout on desktop
          // test hosts (below the 520px sidebar rail threshold) so Contents
          // opens the modal chapters sheet while giving AudioBar full width.
          tester.view.physicalSize = const Size(452, 915);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          activeReaderSettings.value = tc.settings;
          final expected = tc.palette;
          final expectedChrome = readerSurfaceChrome(expected);

          final service = _ControlledAlignmentService(storage: storage);
          final store = LibraryStore(alignment: service);
          final player = _StubPlayer();
          addTearDown(() {
            store.dispose();
            player.dispose();
          });

          final book = _makeBook('book-${tc.settings.theme.name}');
          final alignPath = await storage.writeAlignment(
            book,
            _sampleAlignment(),
          );
          final seeded = book.copyWith(alignmentPath: alignPath);
          await storage.save(seeded);
          await store.load();

          final annotations = AnnotationStore(storage: storage, book: seeded);

          final appTheme = buildTheme(tc.appBrightness);

          await tester.pumpWidget(
            MaterialApp(
              theme: appTheme,
              builder: (context, child) => AlignmentNoticeHost(
                store: store,
                child: child ?? const SizedBox.shrink(),
              ),
              home: LibraryScreen(
                store: store,
                currentTheme: tc.appBrightness == Brightness.dark
                    ? AppThemeChoice.dark
                    : AppThemeChoice.light,
                onThemeChanged: (_) {},
                pageTurnMode: PageTurnMode.none,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: true,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                onOpenBook: (_) {},
              ),
            ),
          );
          await tester.pumpAndSettle();

          // 0. Library stays in the app theme (NOT the reading theme).
          final libScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
          final expectedAppColors = tc.appBrightness == Brightness.dark
              ? InkAndEchoColors.dark
              : InkAndEchoColors.light;
          expect(libScaffold.backgroundColor, expectedAppColors.canvas);

          // Open ReaderScreen directly with our stub player & annotations.
          final navState = tester.state<NavigatorState>(find.byType(Navigator));
          unawaited(
            navState.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => ReaderScreen(
                  // Written for the immersive start before brief 40 C1.
                  openImmersive: true,
                  store: store,
                  book: seeded,
                  player: player,
                  annotationStore: annotations,
                  initialAlignment: _sampleAlignment(),
                  pageTurnMode: PageTurnMode.none,
                  wordsPerPageOverride: 100,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Reveal reader chrome.
          final readerSize = tester.getSize(find.byType(ReaderScreen));
          await tester.tapAt(
            Offset(readerSize.width / 2, readerSize.height / 2),
          );
          await tester.pumpAndSettle();

          // 1. Chapters sheet picks up ReaderPalette.
          await tester.tap(find.byTooltip('Contents'));
          await tester.pumpAndSettle();
          final chaptersSheet = find.byKey(
            const ValueKey<String>('reader_chapters_sheet_surface'),
          );
          final chaptersBox = tester.widget<Container>(chaptersSheet);
          expect(
            (chaptersBox.decoration! as BoxDecoration).color,
            expected.background,
          );
          final ch1Text = tester.widget<Text>(
            find.descendant(
              of: chaptersSheet,
              matching: find.text('Chapter 1'),
            ),
          );
          expect(ch1Text.style?.color, expected.accent);
          final ch2Text = tester.widget<Text>(
            find.descendant(
              of: chaptersSheet,
              matching: find.text('Chapter 2'),
            ),
          );
          expect(ch2Text.style?.color, expected.ink);
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          // 2. Overflow menu + Annotations sheet + AudioSheet & speed popup.
          await tester.tap(find.byTooltip('More options'));
          await tester.pumpAndSettle();
          final overflowSurface = find.byKey(
            const ValueKey<String>('reader_overflow_menu_sheet'),
          );
          expect(overflowSurface, findsOneWidget);
          final overflowCtx = tester.element(overflowSurface);
          expect(overflowCtx.colors.canvas, expected.background);
          expect(overflowCtx.colors.accent, expected.accent);
          final allAnnotationsText = tester.widget<Text>(
            find.text('All annotations'),
          );
          expect(allAnnotationsText.style?.color, expected.ink);

          // Open Annotations sheet from overflow menu.
          await tester.tap(find.text('All annotations'));
          await tester.pumpAndSettle();
          final annBox = tester.widget<Container>(
            find.byKey(
              const ValueKey<String>('reader_annotations_sheet_surface'),
            ),
          );
          expect(
            (annBox.decoration! as BoxDecoration).color,
            expected.background,
          );
          final emptyAnnText = tester.widget<Text>(
            find.text('No annotations yet.'),
          );
          expect(emptyAnnText.style?.color, expected.ink);
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          // Open Audio controls sheet from overflow menu & open Speed popup.
          await tester.tap(find.byTooltip('More options'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Audio controls'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(AudioSheet),
              matching: find.text('1.0x'),
            ),
          );
          await tester.pumpAndSettle();
          final speedItem = tester.widget<Text>(find.text('1.25x'));
          expect(speedItem.style?.color, expected.ink);
          final activeSpeedItem = tester.widget<Text>(find.text('1.0x').last);
          expect(activeSpeedItem.style?.color, expected.accent);
          // Dismiss speed popup + audio sheet.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();

          // 3. Paragraph menu + Add note dialog.
          final paraFinder = find.textContaining('Every afternoon');
          expect(paraFinder, findsOneWidget);
          await tester.longPress(paraFinder);
          await tester.pumpAndSettle();
          expect(find.text('Add Note…'), findsOneWidget);
          final playFromHereText = tester.widget<Text>(
            find.text('Play from Here'),
          );
          expect(playFromHereText.style?.color, expected.accent);

          await tester.tap(find.text('Add Note…'));
          await tester.pumpAndSettle();
          final noteDialog = tester.widget<AlertDialog>(
            find.byKey(const ValueKey<String>('reader_note_dialog')),
          );
          expect(noteDialog.backgroundColor, expected.background);
          final saveBtnText = tester.widget<Text>(find.text('Save'));
          expect(saveBtnText.style?.color, expected.accent);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();

          // 4. Alignment progress full screen + Continue in background + Banner.
          await tester.tap(find.byTooltip('More options'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Re-align audio with text'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          final progressScaffold = tester.widget<Scaffold>(
            find.byKey(const ValueKey<String>('alignment_progress_screen')),
          );
          expect(progressScaffold.backgroundColor, expected.background);
          final eyebrow = tester.widget<Text>(
            find.text('ALIGNING · DO NOT QUIT'),
          );
          expect(eyebrow.style?.color, expected.accent);

          await tester.tap(
            find.byKey(
              const ValueKey<String>('alignment_continue_in_background'),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          final bannerMaterial = tester.widget<Material>(
            find.byKey(const ValueKey<String>('reader_alignment_banner')),
          );
          expect(bannerMaterial.color, expectedChrome);

          // 5. Pop back to Library -> tap library badge -> progress screen STILL
          // uses reading theme even from app-themed Library!
          navState.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          final badgeFinder = find.byKey(
            ValueKey<String>('library_alignment_badge_${seeded.id}'),
          );
          expect(badgeFinder, findsOneWidget);
          await tester.tap(badgeFinder);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          final reopenedProgress = tester.widget<Scaffold>(
            find.byKey(const ValueKey<String>('alignment_progress_screen')),
          );
          expect(reopenedProgress.backgroundColor, expected.background);

          // Dismiss back to Library and finish alignment -> themed terminal notice.
          await tester.tap(
            find.byKey(
              const ValueKey<String>('alignment_continue_in_background'),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          await service.finishSuccessfully(0, seeded, anchorCount: 4);
          await tester.pumpAndSettle();

          final notice = tester.widget<SnackBar>(
            find.byKey(const ValueKey<String>('alignment_terminal_notice')),
          );
          expect(notice.backgroundColor, expectedChrome);
          final noticeText = tester.widget<Text>(
            find.textContaining('Alignment complete'),
          );
          expect(noticeText.style?.color, expected.ink);

          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }

    testWidgets(
      'Aa sheet, Custom theme editor, nested Material RGB dialog, and reader confirm dialog inherit ReaderPalette',
      (tester) async {
        tester.view.physicalSize = const Size(452, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        activeReaderSettings.value = ReaderSettings(
          theme: ReaderTheme.custom,
          customColors: customColors,
        );
        late BuildContext rootCtx;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  rootCtx = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );

        // Aa sheet wrapped in reading Theme.
        unawaited(showReaderSettingsSheet(rootCtx));
        await tester.pumpAndSettle();
        final aaSurface = find.byKey(
          const ValueKey<String>('reader_settings_sheet_surface'),
        );
        expect(aaSurface, findsOneWidget);
        expect(
          tester.widget<Material>(aaSurface).color,
          customPalette.background,
        );
        expect(tester.element(aaSurface).colors.accent, customPalette.accent);
        Navigator.of(rootCtx).pop();
        await tester.pumpAndSettle();

        // Nested Material RGB dialog inside Custom palette.
        unawaited(
          showMaterialRgbColorDialog(
            rootCtx,
            title: 'Choose Page colour',
            initialColor: customColors.page,
            sheetPalette: customPalette,
          ),
        );
        await tester.pumpAndSettle();
        final rgbDialog = find.byKey(
          const ValueKey<String>('custom_color_picker_dialog'),
        );
        expect(rgbDialog, findsOneWidget);
        expect(
          tester.widget<AlertDialog>(rgbDialog).backgroundColor,
          customPalette.background,
        );
        expect(
          Theme.of(tester.element(rgbDialog)).colorScheme.primary,
          customPalette.accent,
        );
        Navigator.of(rootCtx).pop();
        await tester.pumpAndSettle();

        // Book-scoped confirm dialog uses ReaderPalette; app-scoped uses app theme.
        unawaited(
          showAppConfirmDialog(
            context: rootCtx,
            title: 'Stitch 2 files into one audiobook?',
            message: '1. part1.mp3\n2. part2.mp3',
            confirmLabel: 'Stitch in this order',
            palette: ReaderPalette.midnight,
          ),
        );
        await tester.pumpAndSettle();
        final confirmText = tester.widget<Text>(
          find.text('Stitch 2 files into one audiobook?'),
        );
        expect(confirmText.style?.color, ReaderPalette.midnight.ink);
        expect(
          tester.element(find.text('Stitch in this order')).colors.canvas,
          ReaderPalette.midnight.background,
        );
        Navigator.of(rootCtx).pop(false);
        await tester.pumpAndSettle();
      },
    );
  });

  group('Continue in background, reopen, cancel, queue ownership, and Android notifications', () {
    late _MemStorage storage;
    late ReaderSettings savedSettings;

    setUp(() {
      savedSettings = activeReaderSettings.value;
      storage = _MemStorage();
    });

    tearDown(() {
      activeReaderSettings.value = savedSettings;
      storage.cleanUp();
    });

    testWidgets(
      'dismiss from progress screen -> reopen from reader pill -> cancel from progress screen preserves existing alignment and shows no error notice',
      (tester) async {
        tester.view.physicalSize = const Size(452, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        activeReaderSettings.value = const ReaderSettings(
          theme: ReaderTheme.midnight,
        );
        final service = _ControlledAlignmentService(storage: storage);
        final store = LibraryStore(alignment: service);
        final player = _StubPlayer();
        addTearDown(() {
          store.dispose();
          player.dispose();
        });

        final oldMap = _sampleAlignment(segId: 'seg-1');
        final book = _makeBook('cancel-ui-book');
        final oldPath = await storage.writeAlignment(book, oldMap);
        final seeded = book.copyWith(alignmentPath: oldPath);
        await storage.save(seeded);
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => AlignmentNoticeHost(
              store: store,
              child: child ?? const SizedBox.shrink(),
            ),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: seeded,
              player: player,
              initialAlignment: oldMap,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start alignment via overflow menu.
        final size = tester.getSize(find.byType(ReaderScreen));
        await tester.tapAt(Offset(size.width / 2, size.height / 2));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Re-align audio with text'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsOneWidget,
        );

        // Dismiss via Continue in background -> reader banner visible.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('alignment_continue_in_background'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('reader_alignment_banner')),
          findsOneWidget,
        );

        // Reopen from reader banner/pill.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_alignment_banner_open')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsOneWidget,
        );

        // Tap Cancel alignment -> cooperatively cancels, pops progress screen,
        // keeps previous alignment, and emits no failure/success SnackBar.
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('alignment_cancel_button')),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey<String>('alignment_cancel_button')),
        );
        await tester.pumpAndSettle();

        expect(service.cancelledFlags.single, isTrue);
        expect(store.isAligning(seeded.id), isFalse);
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('reader_alignment_banner')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('alignment_terminal_notice')),
          findsNothing,
        );
        expect(store.bookById(seeded.id)?.alignmentPath, oldPath);
        expect((await storage.loadAlignment(seeded))?.words.length, 1);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'failed alignment shows themed terminal notice with Retry on LibraryScreen and Retry restarts job',
      (tester) async {
        tester.view.physicalSize = const Size(452, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        activeReaderSettings.value = const ReaderSettings(
          theme: ReaderTheme.sage,
        );
        final service = _ControlledAlignmentService(storage: storage);
        final store = LibraryStore(alignment: service);
        addTearDown(store.dispose);

        final book = _makeBook('fail-retry-book', title: 'Retry Story');
        await storage.save(book);
        await store.load();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            builder: (context, child) => AlignmentNoticeHost(
              store: store,
              child: child ?? const SizedBox.shrink(),
            ),
            home: LibraryScreen(
              store: store,
              currentTheme: AppThemeChoice.dark,
              onThemeChanged: (_) {},
              pageTurnMode: PageTurnMode.none,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: true,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        store.startAlignment(book);
        await tester.pump();

        await service.failRun(0, StateError('decoder crashed'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));

        final notice = tester.widget<SnackBar>(
          find.byKey(const ValueKey<String>('alignment_terminal_notice')),
        );
        expect(notice.backgroundColor, readerSurfaceChrome(ReaderPalette.sage));
        expect(
          find.textContaining('Alignment failed for Retry Story'),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(service.startCount, 2);
        expect(store.isAligning(book.id), isTrue);

        await store.cancelAlignment(book.id);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      'desktop real cooperative cancellation drains pool lease, preserves pre-existing alignment, and allows clean restart',
      () async {
        final dir = Directory.systemTemp.createTempSync('inkecho-cancel-real-');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final audioFile = File('${dir.path}/sample.m4b')
          ..writeAsBytesSync(List<int>.filled(64, 7));

        final pcmController = StreamController<List<int>>();
        final decodeGate = Completer<List<AudioWord>>();
        final decodeStarted = Completer<void>();
        late _CancellableFakePool pool;
        final transcriber = _StreamingTranscriberStub(
          pcmController: pcmController,
          applicationSupportDirectoryProvider: () async => dir,
          poolSpawner: ({
            required encoderPath,
            required decoderPath,
            required tokensPath,
            required useNNAPI,
            required count,
            required numThreadsPerWorker,
            bool preferCpuProvider = false,
            WhisperSessionOptions sessionOptions =
                WhisperSessionOptions.defaults,
            List<String> providerConfigDirs = const [],
          }) async {
            pool = _CancellableFakePool(
              gate: decodeGate,
              onTranscribe: () {
                if (!decodeStarted.isCompleted) decodeStarted.complete();
              },
            );
            return pool;
          },
        );
        final service = AlignmentService(
          storage: storage,
          transcriber: transcriber,
          transcriptCache: TranscriptCache(directory: dir),
        );
        final store = LibraryStore(alignment: service);
        addTearDown(store.dispose);

        final bookStub = _makeBook(
          'desktop-cancel',
          audioPath: audioFile.path,
        );
        final originalMap = _sampleAlignment(segId: 'seg-1');
        final originalPath = await storage.writeAlignment(
          bookStub,
          originalMap,
        );
        final book = bookStub.copyWith(alignmentPath: originalPath);
        await storage.save(book);
        await store.load();

        final job = store.startAlignment(book);
        // Feed one full 1-second chunk (16000 samples * 2 bytes = 32000 bytes)
        // so the streaming worker acquires the pool and starts decoding.
        pcmController.add(Uint8List(32000));
        // Wait for the decode itself, not a fixed delay: model setup, pool
        // spawn and chunking take a variable time on a busy machine.
        await decodeStarted.future;
        expect(pool.transcribeCalls, 1);

        // Request cancel while decodeGate is still in flight.
        final cancelFuture = store.cancelAlignment(book.id);
        expect(job.isCancelling, isTrue);

        // Retire pool to prove it waits for active lease drain before disposing.
        await transcriber.resetPool();
        expect(pool.disposed, isFalse);

        // Complete the single in-flight worker chunk so cooperative drain ends.
        decodeGate.complete(const [
          AudioWord(
            text: 'every',
            startSeconds: 0.0,
            endSeconds: 0.3,
            confidence: 1.0,
          ),
        ]);
        await cancelFuture;

        expect(job.isCancelled, isTrue);
        expect(job.failed, isFalse);
        expect(pool.disposed, isTrue);
        expect(store.isAligning(book.id), isFalse);
        expect(store.isAudioBusy(book.id), isFalse);
        // Original published alignment is preserved untouched!
        expect(store.bookById(book.id)?.alignmentPath, originalPath);
        expect(
          (await storage.loadAlignment(book))?.words.single.startSeconds,
          1.0,
        );
      },
    );

    test(
      'late cancel after published result is a no-op and preserves published alignment',
      () async {
        final service = _ControlledAlignmentService(storage: storage);
        final store = LibraryStore(alignment: service);
        addTearDown(store.dispose);

        final book = _makeBook('late-cancel');
        await storage.save(book);
        await store.load();

        final job = store.startAlignment(book);
        await service.finishSuccessfully(0, book, anchorCount: 5);
        await job.done;

        // Cancel arrives after publish.
        await store.cancelAlignment(book.id);

        expect(job.isCompleted, isTrue);
        expect(job.isCancelled, isFalse);
        expect(job.failed, isFalse);
        expect(store.bookById(book.id)?.alignmentPath, isNotNull);
        expect((await storage.loadAlignment(book))?.words.length, 5);
      },
    );

    test(
      'Android foreground queue: cancelling queued middle job keeps strict FIFO ownership between active A and queued C',
      () async {
        final client = _FakeAndroidClient();
        final store = LibraryStore(
          storage: storage,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 20),
          isAndroidOverride: true,
        );
        addTearDown(store.dispose);

        final bookA = _makeBook('and-a', title: 'Book A');
        final bookB = _makeBook('and-b', title: 'Book B');
        final bookC = _makeBook('and-c', title: 'Book C');
        await storage.save(bookA);
        await storage.save(bookB);
        await storage.save(bookC);
        await store.load();

        final jobA = store.startAlignment(bookA);
        final jobB = store.startAlignment(bookB);
        final jobC = store.startAlignment(bookC);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(client.startedBookIds, ['and-a']);
        expect(client.maxConcurrentStarts, 1);

        // Cancel queued Book B while Book A is still running.
        await store.cancelAlignment('and-b');
        expect(jobB.isCancelled, isTrue);
        // Book C MUST still wait for Book A (no concurrent foreground starts!).
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(client.startedBookIds, ['and-a']);
        expect(client.maxConcurrentStarts, 1);

        // Finish Book A -> Book C immediately takes the slot and finishes.
        await storage.writeAlignment(bookA, _sampleAlignment());
        client.emitToMain({
          'event': 'done',
          'bookId': 'and-a',
          'notified': true,
        });
        await jobA.done;
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(client.startedBookIds, ['and-a', 'and-c']);
        expect(client.maxConcurrentStarts, 1);

        await storage.writeAlignment(bookC, _sampleAlignment());
        client.emitToMain({
          'event': 'done',
          'bookId': 'and-c',
          'notified': false,
        });
        await jobC.done;

        // Book A had notified: true (service posted); Book C had notified: false
        // so LibraryStore posted the terminal notification with accentColor.
        expect(client.terminalNotifications.length, 1);
        expect(client.terminalNotifications.single.bookId, 'and-c');
        expect(client.terminalNotifications.single.title, 'Alignment complete');
      },
    );

    test(
      'Android foreground active cancel sends cancel signal, stops service without terminal notification, and hands slot to queued Book B',
      () async {
        final client = _FakeAndroidClient(
          onSendDataToTask: (c, data) {
            final decoded = jsonDecode(data as String) as Map<String, dynamic>;
            if (decoded['event'] == 'cancel') {
              scheduleMicrotask(() {
                c.running = false;
                c.activeStarts--;
                c.emitToMain({
                  'event': 'cancelled',
                  'bookId': decoded['bookId'],
                });
              });
            }
          },
        );
        final store = LibraryStore(
          storage: storage,
          foregroundTaskClient: client,
          androidServicePollInterval: const Duration(milliseconds: 20),
          isAndroidOverride: true,
        );
        addTearDown(store.dispose);

        final bookA = _makeBook('active-a', title: 'Active A');
        final bookB = _makeBook('queued-b', title: 'Queued B');
        await storage.save(bookA);
        await storage.save(bookB);
        await store.load();

        final jobA = store.startAlignment(
          bookA,
          notificationAccentColor: ReaderPalette.midnight.accent.toARGB32(),
        );
        final jobB = store.startAlignment(
          bookB,
          notificationAccentColor: ReaderPalette.midnight.accent.toARGB32(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(client.startedBookIds, ['active-a']);

        // Verify accentColor was encoded into TranscriptionTaskRequest.
        final req = TranscriptionTaskRequest.decode(
          client.saved[kTranscriptionRequestTaskKey] as String?,
        );
        expect(req?.accentColor, ReaderPalette.midnight.accent.toARGB32());

        // Cancel active Book A.
        await store.cancelAlignment('active-a');
        expect(jobA.isCancelled, isTrue);
        expect(client.sentToTask.length, 1);
        expect(client.terminalNotifications, isEmpty);

        // Book B now runs cleanly in service 5552; simulate watchdog failure
        // to verify terminal error notification fires.
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(client.startedBookIds, ['active-a', 'queued-b']);
        expect(client.maxConcurrentStarts, 1);

        client.running = false;
        client.activeStarts--;
        await jobB.done;

        expect(jobB.failed, isTrue);
        expect(client.terminalNotifications.length, 1);
        expect(client.terminalNotifications.single.bookId, 'queued-b');
        expect(client.terminalNotifications.single.title, 'Alignment failed');
        expect(
          client.terminalNotifications.single.accentColor,
          ReaderPalette.midnight.accent.toARGB32(),
        );
      },
    );

    test(
      'restarting downloadModel right after cancelling a shared download does not hang',
      () async {
        final tmp = await Directory.systemTemp.createTemp(
          'echoleaf_download_cancel_test_',
        );
        addTearDown(() async {
          if (tmp.existsSync()) {
            await tmp.delete(recursive: true);
          }
        });

        await HttpOverrides.runWithHttpOverrides(() async {
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          addTearDown(() => server.close(force: true));

          final firstGetStarted = Completer<void>();
          final releaseFirstGet = Completer<void>();
          var encoderGetCount = 0;

          server.listen((req) async {
            final fileName = req.uri.pathSegments.isEmpty
                ? ''
                : req.uri.pathSegments.last;
            final payload = utf8.encode('model-bytes-for-$fileName');
            if (req.method == 'HEAD') {
              req.response.headers.contentLength = payload.length;
              await req.response.close();
              return;
            }
            if (fileName == TranscriptionModel.fast.fileNames.first &&
                encoderGetCount++ == 0) {
              req.response.headers.contentLength = payload.length * 4;
              req.response.add(payload);
              await req.response.flush();
              if (!firstGetStarted.isCompleted) firstGetStarted.complete();
              // Hold the first download open long enough that the second
              // downloadModel() call arrives before the first generator unwinds.
              await releaseFirstGet.future.timeout(
                const Duration(seconds: 5),
                onTimeout: () {},
              );
              try {
                await req.response.close();
              } catch (_) {}
              return;
            }
            req.response.headers.contentLength = payload.length;
            req.response.add(payload);
            await req.response.close();
          });

          final transcriber = WhisperTranscriber(
            applicationSupportDirectoryProvider: () async => tmp,
            downloadRootForModel: (_) =>
                'http://${server.address.address}:${server.port}',
            useWindowsCurlForDownloads: false,
            poolSpawner: ({
              required encoderPath,
              required decoderPath,
              required tokensPath,
              required useNNAPI,
              required count,
              required numThreadsPerWorker,
              preferCpuProvider = false,
              sessionOptions = const WhisperSessionOptions(),
              providerConfigDirs = const [],
            }) async => throw UnimplementedError(),
          );

          final sub1 = transcriber
              .downloadModel(model: TranscriptionModel.fast)
              .listen((_) {});
          await firstGetStarted.future.timeout(const Duration(seconds: 5));
          await sub1.cancel();

          // Immediately subscribe again while the first HTTP handler is still
          // alive and unwinding. Previously this attached to the cancelled
          // _ActiveDownload entry and hung forever.
          final stages = await transcriber
              .downloadModel(model: TranscriptionModel.fast)
              .toList()
              .timeout(const Duration(seconds: 5));
          if (!releaseFirstGet.isCompleted) releaseFirstGet.complete();

          expect(stages, isNotEmpty);
          expect(stages.last.fraction, 1.0);
          expect(
            await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
            isTrue,
          );
        }, _LoopbackHttpOverrides());
      },
    );

    testWidgets(
      'auto-pop does not pop Reader when job settles during exit transition or under a stacked route',
      (tester) async {
        tester.view.physicalSize = const Size(452, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        activeReaderSettings.value = const ReaderSettings(
          theme: ReaderTheme.midnight,
        );
        final storage = _MemStorage();
        final service = _ControlledAlignmentService(storage: storage);
        final store = LibraryStore(storage: storage, alignment: service);
        final book = _makeBook(
          'route-race',
          title: 'Race',
          audioPath: '/fake/audio.mp3',
        );
        await storage.save(book);
        await store.load();
        addTearDown(store.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => AlignmentNoticeHost(
              store: store,
              child: child ?? const SizedBox.shrink(),
            ),
            home: Builder(
              builder: (homeCtx) => LibraryScreen(
                store: store,
                currentTheme: AppThemeChoice.light,
                onThemeChanged: (_) {},
                pageTurnMode: PageTurnMode.none,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: true,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                onOpenBook: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Reader from Library so Library sits beneath Reader.
        await tester.tap(find.text('Race').first);
        await tester.pumpAndSettle();
        expect(find.byType(ReaderScreen), findsOneWidget);

        // Start alignment and open AlignmentProgressScreen on top of Reader.
        final job1 = store.startAlignment(book);
        await tester.pump();
        final readerCtx = tester.element(find.byType(ReaderScreen));
        unawaited(
          openAlignmentProgressScreen(
            context: readerCtx,
            book: book,
            store: store,
            job: job1,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsOneWidget,
        );

        // Case A: tap "Continue in background" to start exit transition, then
        // immediately complete the job mid-transition. Auto-pop must NOT pop
        // Reader underneath.
        await tester.tap(
          find.byKey(
            const ValueKey<String>('alignment_continue_in_background'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
        await service.finishSuccessfully(0, book);
        await tester.pumpAndSettle();

        expect(find.byType(ReaderScreen), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsNothing,
        );

        // Case B: reopen AlignmentProgressScreen for a second run, push a
        // dialog above it, then complete the job. Only the progress screen
        // beneath the dialog should be removed; both the dialog and Reader
        // must survive.
        final job2 = store.startAlignment(book);
        await tester.pump();
        unawaited(
          openAlignmentProgressScreen(
            context: tester.element(find.byType(ReaderScreen)),
            book: book,
            store: store,
            job: job2,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsOneWidget,
        );

        final progressCtx = tester.element(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
        );
        unawaited(
          showDialog<void>(
            context: progressCtx,
            builder: (_) => const AlertDialog(
              key: ValueKey<String>('stacked_above_progress'),
              content: Text('Stacked dialog'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const ValueKey<String>('stacked_above_progress')),
          findsOneWidget,
        );

        await service.finishSuccessfully(1, book);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey<String>('stacked_above_progress')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('alignment_progress_screen')),
          findsNothing,
        );

        // Closing the stacked dialog returns directly to Reader (not Library).
        Navigator.of(
          tester.element(
            find.byKey(const ValueKey<String>('stacked_above_progress')),
          ),
        ).pop();
        await tester.pumpAndSettle();
        expect(find.byType(ReaderScreen), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      'cancel during final alignment write treats committed write as complete with consistent metadata',
      () async {
        final writeStarted = Completer<void>();
        final releaseWrite = Completer<void>();
        final storage = _BlockingWriteStorage(
          writeStarted: writeStarted,
          releaseWrite: releaseWrite,
        );
        final tmp = await Directory.systemTemp.createTemp(
          'echoleaf_write_cancel_test_',
        );
        addTearDown(() async {
          if (tmp.existsSync()) {
            await tmp.delete(recursive: true);
          }
        });
        final audioFile = File('${tmp.path}/sample.mp3')
          ..writeAsBytesSync(const [1, 2, 3, 4]);
        final book = _makeBook(
          'commit-race',
          title: 'Commit Race',
          audioPath: audioFile.path,
        );
        await storage.save(book);

        final transcriber = _InstantTranscriberStub();
        final cache = TranscriptCache(
          directory: Directory('${tmp.path}/cache'),
        );
        final service = AlignmentService(
          storage: storage,
          transcriber: transcriber,
          transcriptCache: cache,
        );
        final store = LibraryStore(storage: storage, alignment: service);
        addTearDown(store.dispose);
        await store.load();

        final outcomes = <AlignmentOutcome>[];
        final outcomeSub = store.alignmentOutcomes.listen(outcomes.add);
        addTearDown(outcomeSub.cancel);

        final job = store.startAlignment(book);
        await writeStarted.future.timeout(const Duration(seconds: 5));

        // Request cancel while storage.writeAlignment is already running.
        final cancelFuture = store.cancelAlignment(book.id);
        releaseWrite.complete();
        await cancelFuture.timeout(const Duration(seconds: 5));
        await job.done;

        expect(job.isCompleted, isTrue);
        expect(job.isCancelled, isFalse);
        expect(job.failed, isFalse);
        expect(outcomes.single.kind, AlignmentOutcomeKind.completed);
        final updated = store.bookById(book.id)!;
        expect(updated.alignmentPath, isNotNull);
        final loaded = await storage.loadAlignment(updated);
        expect(loaded?.words, isNotEmpty);
      },
    );

    test(
      'cancelling a queued restart while previous job unwinds keeps book busy until prior cleanup finishes',
      () async {
        final storage = _MemStorage();
        final service = _ControlledAlignmentService(storage: storage);
        final jobAUnwindGate = Completer<void>();
        service.cancelGates[0] = jobAUnwindGate;

        final store = LibraryStore(storage: storage, alignment: service);
        addTearDown(store.dispose);
        final book = _makeBook(
          'cleanup-race',
          title: 'Cleanup Race',
          audioPath: '/fake/audio.mp3',
        );
        await storage.save(book);
        await store.load();

        final jobA = store.startAlignment(book);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Begin cancelling A (holds on jobAUnwindGate).
        final cancelA = store.cancelAlignment(book.id);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(store.isAudioBusy(book.id), isTrue);

        // Force-start a second job B while A is still unwinding (simulates
        // queued restart waiting on previousCleanup).
        final jobB = store.startAlignment(book);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Cancel B while A is still unwinding: B finishes cancelled right away,
        // but _alignmentCleanups[book.id] must stay held until A finishes!
        await store.cancelAlignment(book.id);
        expect(jobB.isCancelled, isTrue);
        expect(store.isAudioBusy(book.id), isTrue);

        // Once A finishes unwinding, the cleanup clears and book is free.
        jobAUnwindGate.complete();
        await cancelA;
        await jobA.done;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(store.isAudioBusy(book.id), isFalse);
      },
    );
  });
}

class _LoopbackHttpOverrides extends HttpOverrides {}

class _BlockingWriteStorage extends _MemStorage {
  _BlockingWriteStorage({
    required this.writeStarted,
    required this.releaseWrite,
  });

  final Completer<void> writeStarted;
  final Completer<void> releaseWrite;

  @override
  Future<String> writeAlignment(StoredBook book, AlignmentMap map) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await releaseWrite.future;
    return super.writeAlignment(book, map);
  }
}

class _InstantTranscriberStub extends WhisperTranscriber {
  _InstantTranscriberStub()
    : super(
        poolSpawner: ({
          required encoderPath,
          required decoderPath,
          required tokensPath,
          required useNNAPI,
          required count,
          required numThreadsPerWorker,
          preferCpuProvider = false,
          sessionOptions = const WhisperSessionOptions(),
          providerConfigDirs = const [],
        }) async => throw UnimplementedError(),
      );

  @override
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    yield const TranscribeProgress('Model ready.', fraction: 1.0);
  }

  @override
  Stream<TranscribeProgress> transcribeChunked(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
  }) async* {
    yield const TranscribeProgress(
      'Done.',
      fraction: 1.0,
      words: [
        AudioWord(
          text: 'Every',
          startSeconds: 0.0,
          endSeconds: 0.3,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'afternoon',
          startSeconds: 0.3,
          endSeconds: 0.6,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'as',
          startSeconds: 0.6,
          endSeconds: 0.8,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'they',
          startSeconds: 0.8,
          endSeconds: 1.0,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'were',
          startSeconds: 1.0,
          endSeconds: 1.2,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'coming',
          startSeconds: 1.2,
          endSeconds: 1.5,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'from',
          startSeconds: 1.5,
          endSeconds: 1.7,
          confidence: 0.99,
        ),
        AudioWord(
          text: 'school',
          startSeconds: 1.7,
          endSeconds: 2.0,
          confidence: 0.99,
        ),
      ],
    );
  }
}
