import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/audio/continue_listening_widget_sync.dart';
import 'package:ink_and_echo/audio/echoleaf_audio_handler.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:just_audio/just_audio.dart' as ja;

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = false;
  bool _playing = false;
  ja.ProcessingState _processingState = ja.ProcessingState.idle;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 30);
  double _rate = 1.0;
  String? _currentPath;
  Duration? _sleepRemaining;
  bool _hasSleepTimer = false;
  final _readAlong = StreamController<Duration>.broadcast(sync: true);

  @override
  bool get isReady => _ready;
  @override
  bool get isPlaying => _playing;
  @override
  ja.ProcessingState get processingState => _processingState;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _position;
  @override
  Duration? get duration => _duration;
  @override
  double get rate => _rate;
  @override
  String? get currentPath => _currentPath;
  @override
  Duration? get sleepRemaining => _sleepRemaining;
  @override
  bool get hasSleepTimer => _hasSleepTimer;

  void setPosition(Duration pos) {
    _position = pos;
    notifyListeners();
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => _readAlong.stream;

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
    _position = Duration.zero;
    _ready = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && _currentPath == path) ? _duration : null;

  @override
  Future<void> play() async {
    _playing = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _ready = false;
    _currentPath = null;
    _sleepRemaining = null;
    _hasSleepTimer = false;
    _processingState = ja.ProcessingState.idle;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    final maxSec = _duration.inMilliseconds / 1000.0;
    final clamped = seconds.clamp(0.0, maxSec);
    _position = Duration(milliseconds: (clamped * 1000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) =>
      seekSeconds((_position + delta).inMilliseconds / 1000.0);

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {
    _hasSleepTimer = duration != null && duration > Duration.zero;
    _sleepRemaining = _hasSleepTimer ? duration : null;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _readAlong.close();
    super.dispose();
  }
}

class _RecordingWidgetStore implements ContinueListeningWidgetStore {
  final Map<String, Object?> data = {};
  final List<Map<String, Object?>> updates = [];
  Completer<void>? gate;
  Object? errorToThrow;

  @override
  Future<void> saveData<T>(String key, T? value) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (gate != null) {
      await gate!.future;
    }
    data[key] = value;
  }

  @override
  Future<void> updateWidget() async {
    if (errorToThrow != null) throw errorToThrow!;
    updates.add(Map<String, Object?>.from(data));
  }
}

Future<StoredBook> _seedBook(
  LibraryStorage storage, {
  required String id,
  required String title,
  required String author,
  DateTime? lastPlayedAt,
  double? currentAudioSeconds,
  bool createAudioFile = true,
  bool createCoverFile = true,
  List<Map<String, Object>>? chaptersJson,
}) async {
  final dir = await storage.bookDir(id);
  String? audioPath;
  if (createAudioFile) {
    final audio = File('${dir.path}/audiobook.m4b');
    await audio.writeAsBytes(const [0, 1, 2, 3]);
    audioPath = audio.path;
  }
  String? coverPath;
  if (createCoverFile) {
    final cover = File('${dir.path}/cover');
    await cover.writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
    coverPath = cover.path;
  }
  if (chaptersJson != null) {
    final chaptersFile = File('${dir.path}/chapters.json');
    await chaptersFile.writeAsString(jsonEncode({'chapters': chaptersJson}));
  }
  final book = StoredBook(
    id: id,
    title: title,
    author: author,
    segments: const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'PRIVATE EBOOK BODY TEXT MUST NEVER LEAK TO WIDGET OR SESSION.',
      ),
    ],
    coverPath: coverPath,
    audioPath: audioPath,
    addedAt: DateTime.utc(2026, 12, 1),
    currentAudioSeconds: currentAudioSeconds,
    lastPlayedAt: lastPlayedAt,
  );
  await storage.save(book);
  return book;
}

void main() {
  group('ContinueListeningWidgetSync & EcholeafAudioHandler integration', () {
    late Directory tempDir;
    late LibraryStorage storage;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('echoleaf_widget_test_');
      storage = LibraryStorage(root: tempDir);
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'syncs title, cover, chapter/author, and playing state without flashing empty on cold boot or leaking ebook text',
      () async {
        final book = await _seedBook(
          storage,
          id: 'w_book',
          title: 'The Selfish Giant',
          author: 'Oscar Wilde',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 10),
          currentAudioSeconds: 60.0,
          chaptersJson: const [
            {'title': 'The Garden', 'startSeconds': 0},
            {'title': 'Winter', 'startSeconds': 120},
          ],
        );

        final store = LibraryStore(storage: storage);
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: null,
          ),
        );
        final widgetStore = _RecordingWidgetStore();
        final handler = EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
          widgetSync: ContinueListeningWidgetSync(
            isAndroid: true,
            store: widgetStore,
          ),
        );
        addTearDown(() async {
          await coordinator.flushPendingPersistence();
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        // Before store.ensureLoaded(), cold constructor must NOT flash empty.
        await handler.flushWidgetSync();
        expect(widgetStore.updates, isEmpty);

        // Once store loads and startup ready fires, widget gets the last book.
        await store.ensureLoaded();
        await handler.notifyStartupReady();
        await handler.flushWidgetSync();

        expect(widgetStore.updates, hasLength(1));
        final initial = widgetStore.updates.last;
        expect(initial[ContinueListeningWidgetKeys.hasBook], isTrue);
        expect(initial[ContinueListeningWidgetKeys.bookId], 'w_book');
        expect(initial[ContinueListeningWidgetKeys.title], 'The Selfish Giant');
        expect(initial[ContinueListeningWidgetKeys.subtitle], 'Oscar Wilde');
        expect(initial[ContinueListeningWidgetKeys.coverPath], book.coverPath);
        expect(initial[ContinueListeningWidgetKeys.isPlaying], isFalse);
        expect(initial.toString(), isNot(contains('PRIVATE EBOOK BODY TEXT')));

        // Play through the handler: playing flips true, chapter becomes subtitle.
        await handler.play();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        await handler.flushWidgetSync();

        final playing = widgetStore.updates.last;
        expect(playing[ContinueListeningWidgetKeys.isPlaying], isTrue);
        expect(playing[ContinueListeningWidgetKeys.subtitle], 'The Garden');
        expect(playing.toString(), isNot(contains('PRIVATE EBOOK BODY TEXT')));

        // Smooth position ticks inside the same chapter do NOT spam widget updates.
        final countBeforeTicks = widgetStore.updates.length;
        player.setPosition(const Duration(seconds: 65));
        player.setPosition(const Duration(seconds: 70));
        await handler.flushWidgetSync();
        expect(widgetStore.updates.length, countBeforeTicks);

        // Crossing into the next chapter updates subtitle.
        player.setPosition(const Duration(seconds: 125));
        await handler.flushWidgetSync();
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.subtitle],
          'Winter',
        );

        // Pause updates is_playing to false while keeping book metadata.
        await handler.pause();
        await handler.flushWidgetSync();
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
          isFalse,
        );
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.title],
          'The Selfish Giant',
        );

        // Stop unloads audio but keeps the last book ready to resume on widget.
        await handler.stop();
        await handler.flushWidgetSync();
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.hasBook],
          isTrue,
        );
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
          isFalse,
        );
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.bookId],
          'w_book',
        );
      },
    );

    test(
      'paused widget taps play/pause and +/-15s skip through existing handler without autoplaying on skip',
      () async {
        await _seedBook(
          storage,
          id: 'paused_book',
          title: 'Paused Novel',
          author: 'Author P',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 11),
          currentAudioSeconds: 90.0,
        );
        final store = LibraryStore(storage: storage);
        await store.load();
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: null,
          ),
        );
        final widgetStore = _RecordingWidgetStore();
        final handler = EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
          widgetSync: ContinueListeningWidgetSync(
            isAndroid: true,
            store: widgetStore,
          ),
        );
        addTearDown(() async {
          await coordinator.flushPendingPersistence();
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        // Load paused (as if opened in reader and paused).
        expect(
          await coordinator.presentBook(store.bookById('paused_book')!),
          isTrue,
        );
        expect(player.isPlaying, isFalse);
        expect(player.position, const Duration(seconds: 90));

        // Tapping -15s while paused rewinds 15s and stays paused.
        await handler.rewind();
        expect(player.isPlaying, isFalse);
        expect(player.position, const Duration(seconds: 75));

        // Tapping +15s while paused advances 15s and stays paused.
        await handler.fastForward();
        expect(player.isPlaying, isFalse);
        expect(player.position, const Duration(seconds: 90));

        // Tapping play while paused resumes via the same coordinator.
        await handler.play();
        await handler.flushWidgetSync();
        expect(player.isPlaying, isTrue);
        expect(coordinator.loadedBookId, 'paused_book');
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
          isTrue,
        );
      },
    );

    test(
      'cold service recovery: play, rewind 15s, and forward 15s recover last book before store is loaded',
      () async {
        await _seedBook(
          storage,
          id: 'cold_book',
          title: 'Cold Recovery Book',
          author: 'Author C',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 12),
          currentAudioSeconds: 100.0,
        );

        // 1. Cold rewind 15s: loads last book without autoplaying and persists 85s.
        {
          final store = LibraryStore(storage: storage);
          expect(store.isLoaded, isFalse);
          final player = _FakePlayer();
          final coordinator = AudioCoordinator(
            store: store,
            player: player,
            chapterLoader: AudiobookChapterLoader(
              storage: storage,
              readEmbedded: null,
            ),
          );
          final widgetStore = _RecordingWidgetStore();
          final handler = EcholeafAudioHandler(
            coordinator: coordinator,
            isAndroid: true,
            onNotifyChildrenChanged: (_) async {},
            widgetSync: ContinueListeningWidgetSync(
              isAndroid: true,
              store: widgetStore,
            ),
          );
          addTearDown(() async {
            await coordinator.flushPendingPersistence();
            await handler.dispose();
            coordinator.dispose();
            store.dispose();
          });

          await handler.rewind();
          await coordinator.flushPendingPersistence();
          await handler.flushWidgetSync();

          expect(store.isLoaded, isTrue);
          expect(coordinator.loadedBookId, 'cold_book');
          expect(player.isPlaying, isFalse);
          expect(player.position, const Duration(seconds: 85));
          expect(handler.mediaItem.value?.title, 'Cold Recovery Book');
          expect(
            widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
            isFalse,
          );
          final persisted = await storage.find('cold_book');
          expect(persisted?.currentAudioSeconds, closeTo(85.0, 0.1));
        }

        // 2. Cold fastForward 15s: starts from persisted 85s -> moves to 100s paused.
        {
          final store = LibraryStore(storage: storage);
          expect(store.isLoaded, isFalse);
          final player = _FakePlayer();
          final coordinator = AudioCoordinator(
            store: store,
            player: player,
            chapterLoader: AudiobookChapterLoader(
              storage: storage,
              readEmbedded: null,
            ),
          );
          final handler = EcholeafAudioHandler(
            coordinator: coordinator,
            isAndroid: true,
            onNotifyChildrenChanged: (_) async {},
            widgetSync: ContinueListeningWidgetSync(
              isAndroid: true,
              store: _RecordingWidgetStore(),
            ),
          );
          addTearDown(() async {
            await coordinator.flushPendingPersistence();
            await handler.dispose();
            coordinator.dispose();
            store.dispose();
          });

          await handler.fastForward();
          await coordinator.flushPendingPersistence();

          expect(coordinator.loadedBookId, 'cold_book');
          expect(player.isPlaying, isFalse);
          expect(player.position, const Duration(seconds: 100));
        }

        // 3. Cold play: recovers last book at 100s and starts playing.
        {
          final store = LibraryStore(storage: storage);
          expect(store.isLoaded, isFalse);
          final player = _FakePlayer();
          final coordinator = AudioCoordinator(
            store: store,
            player: player,
            chapterLoader: AudiobookChapterLoader(
              storage: storage,
              readEmbedded: null,
            ),
          );
          final widgetStore = _RecordingWidgetStore();
          final handler = EcholeafAudioHandler(
            coordinator: coordinator,
            isAndroid: true,
            onNotifyChildrenChanged: (_) async {},
            widgetSync: ContinueListeningWidgetSync(
              isAndroid: true,
              store: widgetStore,
            ),
          );
          addTearDown(() async {
            await coordinator.flushPendingPersistence();
            await handler.dispose();
            coordinator.dispose();
            store.dispose();
          });

          await handler.play();
          await handler.flushWidgetSync();

          expect(coordinator.loadedBookId, 'cold_book');
          expect(player.isPlaying, isTrue);
          expect(player.position, const Duration(seconds: 100));
          expect(
            widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
            isTrue,
          );
        }
      },
    );

    test(
      'non-Android platforms never write widget data and plugin errors never break sync',
      () async {
        final desktopStore = _RecordingWidgetStore();
        final desktopSync = ContinueListeningWidgetSync(
          isAndroid: false,
          store: desktopStore,
        );
        await desktopSync.sync(
          const ContinueListeningWidgetSnapshot(
            bookId: 'b1',
            title: 'Desktop Book',
            subtitle: 'Author',
            isPlaying: true,
          ),
        );
        expect(desktopStore.updates, isEmpty);

        // MissingPluginException is swallowed cleanly.
        final failingStore = _RecordingWidgetStore()
          ..errorToThrow = MissingPluginException('No implementation');
        final androidSync = ContinueListeningWidgetSync(
          isAndroid: true,
          store: failingStore,
        );
        await expectLater(
          androidSync.sync(
            const ContinueListeningWidgetSnapshot(
              bookId: 'b1',
              title: 'Android Book',
              subtitle: 'Author',
              isPlaying: true,
            ),
          ),
          completes,
        );
      },
    );

    test(
      'coalesces overlapping widget sync calls so latest state wins without interleaving',
      () async {
        final gate = Completer<void>();
        final widgetStore = _RecordingWidgetStore()..gate = gate;
        final sync = ContinueListeningWidgetSync(
          isAndroid: true,
          store: widgetStore,
        );

        final f1 = sync.sync(
          const ContinueListeningWidgetSnapshot(
            bookId: 'b1',
            title: 'First',
            isPlaying: false,
          ),
        );
        // Queue two newer states while the first write is blocked.
        unawaited(
          sync.sync(
            const ContinueListeningWidgetSnapshot(
              bookId: 'b1',
              title: 'Middle',
              isPlaying: true,
            ),
          ),
        );
        final f3 = sync.sync(
          const ContinueListeningWidgetSnapshot(
            bookId: 'b1',
            title: 'Final',
            isPlaying: true,
          ),
        );

        gate.complete();
        await Future.wait([f1, f3]);
        await sync.flush();

        // First write completed, intermediate 'Middle' was coalesced away,
        // and 'Final' won cleanly as the last update.
        expect(
          widgetStore.updates
              .map((u) => u[ContinueListeningWidgetKeys.title])
              .toList(),
          ['First', 'Final'],
        );
      },
    );
  });

  group('MediaSession controls for cover panels (Flip Now Bar / Razr)', () {
    late Directory tempDir;
    late LibraryStorage storage;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('echoleaf_ms_test_');
      storage = LibraryStorage(root: tempDir);
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('AudioServiceConfig preserves full lock/cover media behavior', () {
      final config = buildAudioServiceConfig();
      expect(config.fastForwardInterval, const Duration(seconds: 15));
      expect(config.rewindInterval, const Duration(seconds: 15));
      expect(config.androidResumeOnClick, isTrue);
      expect(config.androidStopForegroundOnPause, isTrue);
      expect(config.androidNotificationClickStartsActivity, isTrue);
      expect(config.artDownscaleWidth, 512);
      expect(config.artDownscaleHeight, 512);
    });

    test(
      'MediaSession exposes play/pause, +/-15s skips, seek, speed, and artwork with and without chapters across play/pause',
      () async {
        await _seedBook(
          storage,
          id: 'no_chapters',
          title: 'Unchaptered Story',
          author: 'Author U',
        );
        await _seedBook(
          storage,
          id: 'with_chapters',
          title: 'Chaptered Story',
          author: 'Author C',
          chaptersJson: const [
            {'title': 'Part I', 'startSeconds': 0},
            {'title': 'Part II', 'startSeconds': 300},
          ],
        );

        final store = LibraryStore(storage: storage);
        await store.load();
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: null,
          ),
        );
        final handler = EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
          widgetSync: ContinueListeningWidgetSync(
            isAndroid: true,
            store: _RecordingWidgetStore(),
          ),
        );
        addTearDown(() async {
          await coordinator.flushPendingPersistence();
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        // 1. Without chapters: compact slots [0, 1, 2] = [Rewind, Pause, Forward].
        await handler.playFromMediaId(bookMediaId('no_chapters'));
        await Future<void>.delayed(Duration.zero);
        var state = handler.playbackState.value;
        expect(state.playing, isTrue);
        expect(state.androidCompactActionIndices, const [0, 1, 2]);
        expect(
          state.controls.take(3).map((c) => c.action).toList(),
          [MediaAction.rewind, MediaAction.pause, MediaAction.fastForward],
        );
        expect(
          state.systemActions,
          containsAll([
            MediaAction.seek,
            MediaAction.rewind,
            MediaAction.fastForward,
            MediaAction.setSpeed,
          ]),
        );
        expect(state.systemActions, isNot(contains(MediaAction.skipToNext)));
        expect(handler.mediaItem.value?.artUri?.scheme, 'content');
        expect(handler.mediaItem.value?.duration, const Duration(minutes: 30));

        // 2. Paused: MediaSession swaps Pause -> Play while preserving skips & seek.
        await handler.pause();
        state = handler.playbackState.value;
        expect(state.playing, isFalse);
        expect(
          state.controls.take(3).map((c) => c.action).toList(),
          [MediaAction.rewind, MediaAction.play, MediaAction.fastForward],
        );
        expect(state.systemActions, contains(MediaAction.seek));

        // 3. With chapters: includes chapter prev/next and compact [1, 2, 3].
        await handler.playFromMediaId(bookMediaId('with_chapters'));
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        state = handler.playbackState.value;
        expect(state.playing, isTrue);
        expect(state.androidCompactActionIndices, const [1, 2, 3]);
        expect(
          state.controls.take(5).map((c) => c.action).toList(),
          [
            MediaAction.skipToPrevious,
            MediaAction.rewind,
            MediaAction.pause,
            MediaAction.fastForward,
            MediaAction.skipToNext,
          ],
        );
        expect(
          state.systemActions,
          containsAll([
            MediaAction.seek,
            MediaAction.rewind,
            MediaAction.fastForward,
            MediaAction.setSpeed,
            MediaAction.skipToPrevious,
            MediaAction.skipToNext,
          ]),
        );
        expect(handler.mediaItem.value?.album, 'Part I');
        expect(
          handler.mediaItem.value.toString(),
          isNot(contains('PRIVATE EBOOK BODY TEXT')),
        );
      },
    );

    test(
      'Android manifest and XML declare home-screen and Samsung Flex Window widget metadata',
      () {
        final manifest = File(
          'android/app/src/main/AndroidManifest.xml',
        ).readAsStringSync();
        expect(manifest, contains('.ContinueListeningWidgetProvider'));
        expect(manifest, contains('android.appwidget.provider'));
        expect(manifest, contains('@xml/continue_listening_widget_info'));
        expect(manifest, contains('com.samsung.android.appwidget.provider'));
        expect(
          manifest,
          contains('@xml/continue_listening_sub_screen_widget_info'),
        );
        expect(manifest, contains('.ContinueListeningWidgetActionReceiver'));

        final widgetInfo = File(
          'android/app/src/main/res/xml/continue_listening_widget_info.xml',
        ).readAsStringSync();
        expect(widgetInfo, contains('android:widgetCategory="home_screen|keyguard"'));
        expect(widgetInfo, contains('android:resizeMode="horizontal|vertical"'));

        final subScreenInfo = File(
          'android/app/src/main/res/xml/continue_listening_sub_screen_widget_info.xml',
        ).readAsStringSync();
        expect(subScreenInfo, contains('<samsung-appwidget-provider'));
        expect(subScreenInfo, contains('display="sub_screen"'));
      },
    );
  });
}
