import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/alignment/transcription_task_handler.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/alignment_notice_host.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_isolate.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';
import 'package:just_audio/just_audio.dart' as ja;

final RegExp _rawWhisperTokenPattern = RegExp(r'<\|[^|]*\|>|<\|');

/// Representative token-laden Whisper output including standalone control and
/// timestamp tokens, embedded tokens, and a mid-word fragment.
const List<AudioWord> _tokenLadenChunkWords = [
  AudioWord(
    text: '<|startoftranscript|>',
    startSeconds: 0.0,
    endSeconds: 0.05,
    confidence: 1.0,
  ),
  AudioWord(text: '<|en|>', startSeconds: 0.05, endSeconds: 0.1, confidence: 1.0),
  AudioWord(
    text: '<|transcribe|>',
    startSeconds: 0.1,
    endSeconds: 0.15,
    confidence: 1.0,
  ),
  AudioWord(
    text: '<|0.00|>',
    startSeconds: 0.15,
    endSeconds: 0.2,
    confidence: 1.0,
  ),
  AudioWord(
    text: '<|0.00|>afternoon',
    startSeconds: 0.2,
    endSeconds: 0.45,
    confidence: 1.0,
  ),
  AudioWord(
    text: 'rning',
    startSeconds: 0.45,
    endSeconds: 0.6,
    confidence: 1.0,
  ),
  AudioWord(
    text: 'children',
    startSeconds: 0.6,
    endSeconds: 0.9,
    confidence: 1.0,
  ),
  AudioWord(
    text: '<|1.20|>',
    startSeconds: 1.2,
    endSeconds: 1.25,
    confidence: 1.0,
  ),
  AudioWord(
    text: 'blossoms',
    startSeconds: 1.3,
    endSeconds: 1.7,
    confidence: 1.0,
  ),
  AudioWord(
    text: 'orchard<|2.40|>',
    startSeconds: 1.8,
    endSeconds: 2.2,
    confidence: 1.0,
  ),
  AudioWord(
    text: '<|notimestamps|>',
    startSeconds: 2.2,
    endSeconds: 2.25,
    confidence: 1.0,
  ),
  AudioWord(
    text: '<|endoftext|>',
    startSeconds: 2.25,
    endSeconds: 2.3,
    confidence: 1.0,
  ),
];

const List<String> _injectedTranscriptLeakMarkers = [
  '<|',
  '|>',
  'startoftranscript',
  'notimestamps',
  'endoftext',
  'afternoon',
  'rning',
  'children',
  'blossoms',
  'orchard',
];

void _expectCleanAlignmentCopy(String text, {required String surface}) {
  expect(
    text,
    isNotEmpty,
    reason: '$surface rendered unexpected empty label',
  );
  expect(
    _rawWhisperTokenPattern.hasMatch(text),
    isFalse,
    reason: '$surface exposed raw Whisper token syntax: "$text"',
  );
  expect(
    text.contains('|>'),
    isFalse,
    reason: '$surface exposed closing Whisper token marker: "$text"',
  );
  for (final marker in _injectedTranscriptLeakMarkers) {
    expect(
      text.toLowerCase().contains(marker),
      isFalse,
      reason: '$surface leaked Whisper transcript content ("$marker"): "$text"',
    );
  }
  expect(
    RegExp(r'^[A-Z0-9]').hasMatch(text),
    isTrue,
    reason:
        '$surface appears to start mid-word or with sliced leading text: "$text"',
  );
}

List<String> _visibleTextStringsUnder(WidgetTester tester, Finder ancestor) {
  final finder = find.descendant(of: ancestor, matching: find.byType(Text));
  final texts = <String>[];
  for (final widget in tester.widgetList<Text>(finder)) {
    final value = widget.data ?? widget.textSpan?.toPlainText() ?? '';
    if (value.isNotEmpty) {
      texts.add(value);
    }
  }
  return texts;
}

class _MemStorage extends LibraryStorage {
  final Map<String, StoredBook> books = {};
  final Map<String, AlignmentMap> alignments = {};
  final Directory _tempDir = Directory.systemTemp.createTempSync(
    'inkecho-bug4-alignment-text-',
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
  Duration? get duration => const Duration(minutes: 2);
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

class _TokenLadenPool implements WhisperInferencePool {
  @override
  int get size => 1;

  @override
  Future<List<AudioWord>> transcribe(
    Float32List samples,
    int sampleRate,
  ) async => _tokenLadenChunkWords;

  @override
  Future<void> dispose() async {}
}

class _TokenLadenStreamingTranscriber extends WhisperTranscriber {
  _TokenLadenStreamingTranscriber({
    required this.pcmStreamFactory,
    required super.applicationSupportDirectoryProvider,
    required super.poolSpawner,
  }) : super(
         config: const WhisperConfig(
           workerCount: 1,
           threadsPerWorker: 2,
           useNNAPI: false,
         ),
       );

  final Stream<List<int>> Function() pcmStreamFactory;

  @override
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    yield TranscribeProgress(
      WhisperTranscriber.downloadProgressLabel(
        model,
        50 * 1024 * 1024,
        161 * 1024 * 1024,
      ),
      fraction: 50 / 161,
    );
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
    pcmStreamFactory(),
    model: model,
    performance: performance,
    totalSeconds: 120,
    chunkSeconds: 1,
    overlapSeconds: 0,
  );
}

class _RecordingAndroidForegroundClient implements AndroidForegroundTaskClient {
  final List<({String title, String text, int serviceId})> startedServices = [];
  final List<({String title, String body, String bookId, int? accentColor})>
  terminalNotifications = [];
  final List<Function(Object)> _callbacks = [];
  bool running = false;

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
  Future<bool> saveData({required String key, required Object value}) async =>
      true;

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required String notificationTitle,
    required String notificationText,
    required Function callback,
  }) async {
    running = true;
    startedServices.add((
      title: notificationTitle,
      text: notificationText,
      serviceId: serviceId,
    ));
    return const ServiceRequestSuccess();
  }

  @override
  Future<bool> isRunningService() async => running;

  @override
  Future<void> stopService() async {
    running = false;
  }

  @override
  void sendDataToTask(Object data) {}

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

/// Malformed sherpa-onnx-shaped JSON that triggers a `FormatException` with a
/// left-sliced source excerpt (`...blossoms`) and raw Whisper tokens.
const String _malformedSherpaJsonPayload =
    '{"text": "Every afternoon the children played beneath the peach blossoms '
    'in the sunlit orchard", "tokens": ["<|0.00|>", " blossoms", "<|2.40|>"'
    'BROKEN_JSON}';

class _ThrowingRecognizer implements WhisperRecognizerHandle {
  const _ThrowingRecognizer(this._mode);

  final String _mode;

  @override
  List<AudioWord> decode(Float32List samples, int sampleRate) {
    if (_mode == 'malformed-json') {
      jsonDecode(_malformedSherpaJsonPayload);
    }
    throw StateError('native decoder busy');
  }

  @override
  void free() {}
}

WhisperRecognizerHandle _throwingRecognizerFactory({
  required String encoderPath,
  required String decoderPath,
  required String tokensPath,
  required bool useNNAPI,
  required int numThreads,
  required String provider,
}) => _ThrowingRecognizer(tokensPath);

StoredBook _makeBook(
  String id, {
  required String audioPath,
  String title = 'The Selfish Giant',
}) => StoredBook(
  id: id,
  title: title,
  author: 'Oscar Wilde',
  segments: const [
    TextSegment(
      id: 'seg-1',
      title: 'Chapter 1',
      text:
          'Every afternoon the children played beneath the peach blossoms in '
          'the sunlit orchard.',
    ),
  ],
  audioPath: audioPath,
  addedAt: DateTime.utc(2026),
);

void main() {
  // Written for the reader's immersive start before brief 40 C1.
  setUp(() => ReaderScreen.debugOpenImmersive = true);
  tearDown(() => ReaderScreen.debugOpenImmersive = false);
  group('Bug 4 alignment progress text audit', () {
    late _MemStorage storage;
    late Directory tempDir;
    late File audioFile;

    setUp(() {
      storage = _MemStorage();
      tempDir = Directory.systemTemp.createTempSync(
        'inkecho-bug4-audio-cache-',
      );
      audioFile = File('${tempDir.path}/selfish-giant.m4b')
        ..writeAsBytesSync(const [1, 2, 3, 4, 5, 6, 7, 8]);
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.paper,
      );
    });

    tearDown(() {
      storage.cleanUp();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'WhisperTranscriber and AlignmentService never emit raw Whisper tokens or mid-word labels on token-laden input',
      () async {
        const oneSecondPcmBytes = 16000 * 2;
        final transcriber = _TokenLadenStreamingTranscriber(
          pcmStreamFactory: () => Stream<List<int>>.fromIterable([
            Uint8List(oneSecondPcmBytes),
            Uint8List(oneSecondPcmBytes),
            Uint8List(oneSecondPcmBytes ~/ 2),
          ]),
          applicationSupportDirectoryProvider: () async => tempDir,
          poolSpawner:
              ({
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
              }) async => _TokenLadenPool(),
        );
        addTearDown(transcriber.dispose);

        final service = AlignmentService(
          storage: storage,
          transcriber: transcriber,
          transcriptCache: TranscriptCache(
            directory: Directory('${tempDir.path}/transcript_cache'),
          ),
        );

        final book = _makeBook('giant-stream', audioPath: audioFile.path);
        await storage.save(book);

        final stages = await service.alignBook(book).toList();
        expect(stages, isNotEmpty);
        expect(
          stages.any((s) => s.label.startsWith('Downloading ')),
          isTrue,
        );
        expect(
          stages.any((s) => s.label.startsWith('Transcribing…')),
          isTrue,
        );
        expect(
          stages.any((s) => s.label == 'Transcribing final chunks…'),
          isTrue,
        );
        expect(
          stages.any((s) => s.label == 'Aligning transcript to ebook…'),
          isTrue,
        );
        expect(stages.last.label, startsWith('Done — '));

        for (final stage in stages) {
          _expectCleanAlignmentCopy(
            stage.label,
            surface: 'AlignmentService.alignBook stage',
          );
        }

        final alignment = await storage.loadAlignment(book);
        expect(alignment, isNotNull);
        expect(
          alignment!.words,
          isNotEmpty,
          reason: 'distinctive words ("children", "blossoms") should still align',
        );
      },
    );

    testWidgets(
      'AlignmentProgressScreen, reader background strip, library badge, and terminal notice stay free of Whisper tokens and mid-word starts',
      (tester) async {
        tester.view.physicalSize = const Size(452, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const oneSecondPcmBytes = 16000 * 2;
        late StreamController<List<int>> pcmController;

        final transcriber = _TokenLadenStreamingTranscriber(
          pcmStreamFactory: () => pcmController.stream,
          applicationSupportDirectoryProvider: () async => tempDir,
          poolSpawner:
              ({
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
              }) async => _TokenLadenPool(),
        );
        addTearDown(transcriber.dispose);

        final service = AlignmentService(
          storage: storage,
          transcriber: transcriber,
          transcriptCache: TranscriptCache(
            directory: Directory('${tempDir.path}/ui_transcript_cache'),
          ),
        );
        final store = LibraryStore(
          storage: storage,
          alignment: service,
          isAndroidOverride: false,
        );
        addTearDown(store.dispose);

        final book = _makeBook(
          'giant-ui',
          audioPath: audioFile.path,
          title: 'Giant',
        );
        await storage.save(book);
        await store.load();

        final player = _StubPlayer();
        addTearDown(player.dispose);

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            theme: buildTheme(Brightness.light),
            builder: (context, child) => AlignmentNoticeHost(
              store: store,
              child: child ?? const SizedBox.shrink(),
            ),
            home: LibraryScreen(
              store: store,
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              pageTurnMode: PageTurnMode.none,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: true,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.word,
              onReadAlongModeChanged: (_) {},
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Push ReaderScreen on top of LibraryScreen.
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ReaderScreen(
              store: store,
              book: book,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start real alignment (which performs real file hashing + isolate
        // cache check) inside runAsync, then feed two chunks so the streaming
        // loop drains chunk 1 and emits a live `Transcribing… 0 / 2 min` stage
        // while keeping the job open.
        late final AlignmentJob job;
        await tester.runAsync(() async {
          final liveTranscribing = Completer<void>();
          pcmController = StreamController<List<int>>();
          job = store.startAlignment(book);
          void onStage() {
            if (job.lastStage.label.startsWith('Transcribing…') &&
                !liveTranscribing.isCompleted) {
              liveTranscribing.complete();
            }
          }

          job.addListener(onStage);
          onStage();
          pcmController.add(Uint8List(oneSecondPcmBytes));
          pcmController.add(Uint8List(oneSecondPcmBytes));
          await liveTranscribing.future.timeout(const Duration(seconds: 5));
          job.removeListener(onStage);
        });
        addTearDown(() async {
          if (!pcmController.isClosed) {
            await pcmController.close();
          }
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Open AlignmentProgressScreen from the Reader background strip.
        final initialBannerFinder = find.byKey(
          const ValueKey<String>('reader_alignment_banner_open'),
        );
        expect(initialBannerFinder, findsOneWidget);
        await tester.tap(initialBannerFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        // Surface 1: AlignmentProgressScreen
        final progressFinder = find.byKey(
          const ValueKey<String>('alignment_progress_screen'),
        );
        expect(progressFinder, findsOneWidget);
        final progressTexts = _visibleTextStringsUnder(tester, progressFinder);
        expect(
          progressTexts.any((t) => t.startsWith('Transcribing…')),
          isTrue,
          reason: 'Expected active transcribing stage on AlignmentProgressScreen: $progressTexts',
        );
        for (final text in progressTexts) {
          _expectCleanAlignmentCopy(
            text,
            surface: 'AlignmentProgressScreen',
          );
        }

        // Surface 2: Continue-in-background strip (_AlignBanner in ReaderScreen)
        await tester.tap(
          find.byKey(const ValueKey<String>('alignment_continue_in_background')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final bannerFinder = find.byKey(
          const ValueKey<String>('reader_alignment_banner'),
        );
        expect(bannerFinder, findsOneWidget);
        final bannerTexts = _visibleTextStringsUnder(tester, bannerFinder);
        expect(
          bannerTexts.any((t) => t.startsWith('Transcribing…')),
          isTrue,
          reason: 'Expected active transcribing stage on _AlignBanner: $bannerTexts',
        );
        for (final text in bannerTexts) {
          _expectCleanAlignmentCopy(
            text,
            surface: 'Reader _AlignBanner (background strip)',
          );
        }
        final bannerSemantics = tester.widget<Semantics>(
          find.ancestor(
            of: find.byKey(
              const ValueKey<String>('reader_alignment_banner_open'),
            ),
            matching: find.byType(Semantics),
          ).first,
        );
        expect(bannerSemantics.properties.label, isNotNull);
        _expectCleanAlignmentCopy(
          bannerSemantics.properties.label!,
          surface: 'Reader _AlignBanner semantics',
        );

        // Surface 3: Library badge (_LibraryAlignmentBadge on LibraryScreen)
        navKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final badgeFinder = find.byKey(
          ValueKey<String>('library_alignment_badge_${book.id}'),
        );
        expect(badgeFinder, findsOneWidget);
        final badgeTexts = _visibleTextStringsUnder(tester, badgeFinder);
        expect(badgeTexts, isNotEmpty);
        for (final text in badgeTexts) {
          _expectCleanAlignmentCopy(text, surface: 'Library badge');
          expect(
            RegExp(r'^(Aligning( \d+%|…)|Cancelling…)$').hasMatch(text),
            isTrue,
            reason: 'Unexpected library badge label: "$text"',
          );
        }
        final badgeSemantics = tester.widget<Semantics>(
          find.ancestor(
            of: badgeFinder,
            matching: find.byType(Semantics),
          ).first,
        );
        expect(badgeSemantics.properties.label, isNotNull);
        _expectCleanAlignmentCopy(
          badgeSemantics.properties.label!,
          surface: 'Library badge semantics',
        );

        // Complete the stream and verify AlignmentNoticeHost terminal SnackBar.
        await tester.runAsync(() async {
          await pcmController.close();
          final job = store.alignmentJobFor(book.id);
          if (job != null) {
            await job.done.timeout(const Duration(seconds: 5));
          }
        });
        await tester.pumpAndSettle();

        final noticeFinder = find.byKey(
          const ValueKey<String>('alignment_terminal_notice'),
        );
        expect(noticeFinder, findsOneWidget);
        final noticeTexts = _visibleTextStringsUnder(tester, noticeFinder);
        expect(noticeTexts, isNotEmpty);
        for (final text in noticeTexts) {
          _expectCleanAlignmentCopy(
            text,
            surface: 'AlignmentNoticeHost terminal snackbar',
          );
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      'Android foreground and terminal notifications stay free of Whisper tokens and mid-word starts',
      () async {
        const oneSecondPcmBytes = 16000 * 2;
        final transcriber = _TokenLadenStreamingTranscriber(
          pcmStreamFactory: () => Stream<List<int>>.fromIterable([
            Uint8List(oneSecondPcmBytes),
            Uint8List(oneSecondPcmBytes),
          ]),
          applicationSupportDirectoryProvider: () async => tempDir,
          poolSpawner:
              ({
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
              }) async => _TokenLadenPool(),
        );
        addTearDown(transcriber.dispose);

        final service = AlignmentService(
          storage: storage,
          transcriber: transcriber,
          transcriptCache: TranscriptCache(
            directory: Directory('${tempDir.path}/android_transcript_cache'),
          ),
        );
        final androidClient = _RecordingAndroidForegroundClient();
        final store = LibraryStore(
          storage: storage,
          alignment: service,
          foregroundTaskClient: androidClient,
          isAndroidOverride: true,
          androidServicePollInterval: const Duration(milliseconds: 50),
        );
        addTearDown(store.dispose);

        final book = _makeBook('giant-android', audioPath: audioFile.path);
        await storage.save(book);
        await store.load();

        final job = store.startAlignment(book);
        final emittedStages = <AlignStage>[];
        final sub = job.stream.listen(emittedStages.add);
        addTearDown(sub.cancel);

        // Wait for startService to fire on the Android foreground client.
        for (var i = 0; i < 40 && androidClient.startedServices.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(androidClient.startedServices, hasLength(1));
        final started = androidClient.startedServices.single;
        expect(started.serviceId, 5552);
        expect(started.title, 'Aligning audiobook');
        expect(started.text, 'Preparing ${book.title}');
        _expectCleanAlignmentCopy(
          started.title,
          surface: 'Android startService notificationTitle',
        );
        _expectCleanAlignmentCopy(
          started.text,
          surface: 'Android startService notificationText',
        );

        // Drive real token-laden stages from AlignmentService through the
        // production Android task-handler notification formatters and the
        // foreground-service IPC bridge.
        final realStages = await service.alignBook(book).toList();
        expect(realStages, isNotEmpty);
        for (final stage in realStages) {
          final ongoing = formatAndroidAlignmentStageNotification(
            stage: stage,
            bookTitle: book.title,
          );
          expect(ongoing.title, 'Aligning audiobook');
          _expectCleanAlignmentCopy(
            ongoing.title,
            surface: 'Android handler ongoing notificationTitle',
          );
          _expectCleanAlignmentCopy(
            ongoing.text,
            surface: 'Android handler ongoing notificationText',
          );
          androidClient.emitToMain({
            'event': 'stage',
            'bookId': book.id,
            'label': stage.label,
            'fraction': stage.fraction,
          });
        }
        // Also cover null-fraction stage formatting and terminal formatters
        // used by `_TranscriptionTaskHandler`.
        final indeterminate = formatAndroidAlignmentStageNotification(
          stage: const AlignStage('Transcribing audiobook…'),
          bookTitle: book.title,
        );
        expect(indeterminate.title, 'Aligning audiobook');
        expect(indeterminate.text, 'Transcribing audiobook… · ${book.title}');
        _expectCleanAlignmentCopy(
          indeterminate.text,
          surface: 'Android handler null-fraction notificationText',
        );

        final handlerDone = formatAndroidAlignmentDoneNotification(
          bookTitle: book.title,
          wordCount: 2,
        );
        expect(handlerDone.title, 'Alignment complete');
        expect(handlerDone.body, '${book.title} · 2 anchors synced');
        _expectCleanAlignmentCopy(
          handlerDone.title,
          surface: 'Android handler done notification title',
        );
        _expectCleanAlignmentCopy(
          handlerDone.body,
          surface: 'Android handler done notification body',
        );

        final handlerEmpty = formatAndroidAlignmentDoneNotification(
          bookTitle: book.title,
          wordCount: 0,
        );
        expect(handlerEmpty.title, 'Alignment finished');
        expect(handlerEmpty.body, '${book.title} · no anchors landed');
        _expectCleanAlignmentCopy(
          handlerEmpty.title,
          surface: 'Android handler empty notification title',
        );
        _expectCleanAlignmentCopy(
          handlerEmpty.body,
          surface: 'Android handler empty notification body',
        );

        final handlerFailedWithTitle = formatAndroidAlignmentFailedNotification(
          bookTitle: book.title,
          message: 'Background alignment stopped before finishing.',
        );
        expect(handlerFailedWithTitle.title, 'Alignment failed');
        expect(
          handlerFailedWithTitle.body,
          '${book.title} · Background alignment stopped before finishing.',
        );
        _expectCleanAlignmentCopy(
          handlerFailedWithTitle.body,
          surface: 'Android handler failed notification body (with title)',
        );

        final handlerFailedNoTitle = formatAndroidAlignmentFailedNotification(
          bookTitle: '',
          message: 'Missing alignment request for alignment service.',
        );
        expect(handlerFailedNoTitle.title, 'Alignment failed');
        expect(
          handlerFailedNoTitle.body,
          'Missing alignment request for alignment service.',
        );
        _expectCleanAlignmentCopy(
          handlerFailedNoTitle.body,
          surface: 'Android handler failed notification body (no title)',
        );

        // Complete without serviceNotifiedTerminal so LibraryStore posts the
        // Android terminal notification through the client seam.
        androidClient.emitToMain({
          'event': 'done',
          'bookId': book.id,
          'wordCount': 2,
          'notified': false,
        });
        await job.done.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(emittedStages, isNotEmpty);
        for (final stage in emittedStages) {
          _expectCleanAlignmentCopy(
            stage.label,
            surface: 'LibraryStore Android relayed stage',
          );
        }
        expect(androidClient.terminalNotifications, hasLength(1));
        final terminal = androidClient.terminalNotifications.single;
        expect(terminal.title, 'Alignment complete');
        expect(terminal.body, contains(book.title));
        expect(terminal.body, contains('anchors synced'));
        _expectCleanAlignmentCopy(
          terminal.title,
          surface: 'Android terminal notification title',
        );
        _expectCleanAlignmentCopy(
          terminal.body,
          surface: 'Android terminal notification body',
        );

        // Also check empty-anchor and failed Android terminal notifications.
        final emptyBook = _makeBook(
          'giant-android-empty',
          audioPath: audioFile.path,
        );
        await storage.save(emptyBook);
        await store.load();
        final emptyJob = store.startAlignment(emptyBook);
        for (var i = 0; i < 40 && androidClient.startedServices.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        androidClient.emitToMain({
          'event': 'done',
          'bookId': emptyBook.id,
          'wordCount': 0,
          'notified': false,
        });
        await emptyJob.done.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(androidClient.terminalNotifications, hasLength(2));
        final emptyTerminal = androidClient.terminalNotifications.last;
        expect(emptyTerminal.title, 'Alignment finished');
        expect(emptyTerminal.body, '${emptyBook.title} · no anchors landed');
        _expectCleanAlignmentCopy(
          emptyTerminal.title,
          surface: 'Android empty terminal notification title',
        );
        _expectCleanAlignmentCopy(
          emptyTerminal.body,
          surface: 'Android empty terminal notification body',
        );

        final failBook = _makeBook(
          'giant-android-fail',
          audioPath: audioFile.path,
        );
        await storage.save(failBook);
        await store.load();
        final failJob = store.startAlignment(failBook);
        for (var i = 0; i < 40 && androidClient.startedServices.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        androidClient.emitToMain({
          'event': 'error',
          'bookId': failBook.id,
          'message': 'Background alignment stopped before finishing.',
          'notified': false,
        });
        await failJob.done.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(androidClient.terminalNotifications, hasLength(3));
        final failTerminal = androidClient.terminalNotifications.last;
        expect(failTerminal.title, 'Alignment failed');
        expect(failTerminal.body, contains(failBook.title));
        _expectCleanAlignmentCopy(
          failTerminal.title,
          surface: 'Android failure terminal notification title',
        );
        _expectCleanAlignmentCopy(
          failTerminal.body,
          surface: 'Android failure terminal notification body',
        );
      },
    );

    test(
      'tokensToWords strips raw <|...|> Whisper special tokens and feeds clean words to Aligner',
      () {
        final rawTokens = <String>[
          '<|startoftranscript|>',
          '<|en|>',
          '<|transcribe|>',
          '<|0.00|>',
          ' Every',
          ' after',
          'noon',
          ' the',
          '<|1.00|>',
          '<|1.00|>',
          ' children',
          ' played',
          ' beneath',
          ' the',
          ' peach',
          ' blos',
          'soms',
          ' in',
          ' the',
          ' sun',
          'lit',
          ' orchard',
          '.',
          '<|2.40|>',
          '<|notimestamps|>',
          '<|endoftext|>',
        ];
        final timestamps = <double>[
          for (var i = 0; i < rawTokens.length; i++) i * 0.15,
        ];

        final timedWords = tokensToWords(
          tokens: rawTokens,
          timestamps: timestamps,
          clipDurationSeconds: 4.0,
        );
        expect(
          timedWords.map((w) => w.text).toList(),
          equals([
            'Every',
            'afternoon',
            'the',
            'children',
            'played',
            'beneath',
            'the',
            'peach',
            'blossoms',
            'in',
            'the',
            'sunlit',
            'orchard.',
          ]),
        );
        for (final word in timedWords) {
          expect(
            _rawWhisperTokenPattern.hasMatch(word.text),
            isFalse,
            reason: 'tokensToWords leaked Whisper token: "${word.text}"',
          );
          expect(word.text.contains('|>'), isFalse);
        }

        // Empty-timestamps fallback distributes word times linearly and still
        // drops all <|...|> tokens.
        final linearWords = tokensToWords(
          tokens: rawTokens,
          timestamps: const [],
          clipDurationSeconds: 13.0,
        );
        expect(
          linearWords.map((w) => w.text).toList(),
          equals(timedWords.map((w) => w.text).toList()),
        );
        expect(linearWords.first.startSeconds, closeTo(0.0, 1e-6));
        expect(linearWords.last.endSeconds, closeTo(13.0, 1e-6));

        const segments = [
          TextSegment(
            id: 'ch1',
            title: 'Chapter 1',
            text:
                'Every afternoon the children played beneath the peach '
                'blossoms in the sunlit orchard.',
          ),
        ];
        final map = const Aligner().align(
          audio: timedWords,
          segments: segments,
        );
        expect(map.words.length, greaterThanOrEqualTo(6));
        expect(map.sentences, isNotEmpty);
      },
    );

    test(
      'WhisperWorker replaces FormatException decode errors with a fixed plain message and preserves other errors',
      () async {
        // Confirm the raw FormatException really carries a left-sliced excerpt
        // and Whisper tokens before crossing WhisperWorker's error mapper.
        late FormatException rawJsonError;
        try {
          jsonDecode(_malformedSherpaJsonPayload);
          fail('Expected jsonDecode to throw FormatException');
        } on FormatException catch (e) {
          rawJsonError = e;
        }
        expect(rawJsonError.toString(), contains('<|0.00|>'));
        expect(rawJsonError.toString(), contains('...'));

        final mapped = formatWorkerDecodeError(rawJsonError);
        expect(mapped, 'Could not read transcription output from Whisper.');
        _expectCleanAlignmentCopy(
          mapped,
          surface: 'formatWorkerDecodeError(FormatException)',
        );
        expect(
          formatWorkerDecodeError(StateError('native decoder busy')),
          'Bad state: native decoder busy',
        );

        // Exercise the real worker isolate catch path for FormatException.
        final formatWorker = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: 'unused',
          tokensPath: 'malformed-json',
          useNNAPI: false,
          numThreads: 1,
          recognizerFactory: _throwingRecognizerFactory,
        );
        addTearDown(formatWorker.dispose);

        Object? isolateFormatError;
        try {
          await formatWorker.transcribe(Float32List(16), 16000);
        } catch (e) {
          isolateFormatError = e;
        }
        expect(isolateFormatError, isA<StateError>());
        final isolateFormatMessage =
            (isolateFormatError! as StateError).message;
        expect(
          isolateFormatMessage,
          'Could not read transcription output from Whisper.',
        );
        _expectCleanAlignmentCopy(
          isolateFormatMessage,
          surface: 'WhisperWorker FormatException isolate error',
        );
        final failedNotification = formatAndroidAlignmentFailedNotification(
          bookTitle: 'The Selfish Giant',
          message: isolateFormatError.toString(),
        );
        _expectCleanAlignmentCopy(
          failedNotification.body,
          surface: 'Android failure notification from worker FormatException',
        );

        // Exercise the real worker isolate catch path for non-FormatException.
        final otherWorker = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: 'unused',
          tokensPath: 'other-error',
          useNNAPI: false,
          numThreads: 1,
          recognizerFactory: _throwingRecognizerFactory,
        );
        addTearDown(otherWorker.dispose);

        Object? isolateOtherError;
        try {
          await otherWorker.transcribe(Float32List(16), 16000);
        } catch (e) {
          isolateOtherError = e;
        }
        expect(isolateOtherError, isA<StateError>());
        expect(
          (isolateOtherError! as StateError).message,
          'Bad state: native decoder busy',
        );
      },
    );
  });
}
