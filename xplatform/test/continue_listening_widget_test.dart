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
  Completer<void>? pendingLoadGate;
  Completer<void>? pendingPlayGate;
  Completer<void>? pendingPauseGate;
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
    _ready = false;
    _processingState = ja.ProcessingState.loading;
    notifyListeners();
    final gate = pendingLoadGate;
    if (gate != null) {
      pendingLoadGate = null;
      await gate.future;
    }
    _ready = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  void setReadyForTest(bool value) {
    _ready = value;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && _currentPath == path) ? _duration : null;

  @override
  Future<void> play() async {
    final gate = pendingPlayGate;
    if (gate != null) {
      pendingPlayGate = null;
      // Mirrors mobile just_audio: play() returns promptly while ExoPlayer
      // flips playing=true asynchronously.
      unawaited(
        gate.future.then((_) {
          _playing = true;
          _processingState = ja.ProcessingState.ready;
          notifyListeners();
        }),
      );
      return;
    }
    _playing = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    final gate = pendingPauseGate;
    if (gate != null) {
      pendingPauseGate = null;
      await gate.future;
    }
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
  final List<String> events = [];
  Completer<void>? gate;
  Object? errorToThrow;
  String? errorOnKey;
  Object? errorOnUpdateWidget;

  @override
  Future<void> saveData<T>(String key, T? value) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (errorOnKey != null && key == errorOnKey) {
      throw PlatformException(code: 'IO', message: 'failed writing $key');
    }
    if (gate != null) {
      await gate!.future;
    }
    data[key] = value;
    events.add('save:$key=$value');
  }

  @override
  Future<void> updateWidget() async {
    if (errorToThrow != null) throw errorToThrow!;
    if (errorOnUpdateWidget != null) throw errorOnUpdateWidget!;
    updates.add(Map<String, Object?>.from(data));
    events.add('update');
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
      'a cold widget seek targets the rendered book even when a different book was played last',
      () async {
        final last = await _seedBook(
          storage,
          id: 'last_played',
          title: 'Last played',
          author: 'Author A',
          lastPlayedAt: DateTime.utc(2026, 12, 7),
          currentAudioSeconds: 120,
        );
        final rendered = await _seedBook(
          storage,
          id: 'rendered',
          title: 'Rendered book',
          author: 'Author B',
          currentAudioSeconds: 75,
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
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        expect(coordinator.hasAudio, isFalse);
        await handler.customAction(kActionWidgetCommand, {
          'command': kWidgetCommandForward,
          'token': 'targeted_forward',
          'bookId': rendered.id,
        });

        expect(coordinator.loadedBookId, rendered.id);
        expect(player.isPlaying, isFalse);
        expect((await storage.find(rendered.id))?.currentAudioSeconds, 90);
        expect((await storage.find(last.id))?.currentAudioSeconds, 120);
        expect(
          widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
          'targeted_forward',
        );
        final snapshot = jsonDecode(
          widgetStore.updates.last['widget_snapshot'] as String,
        ) as Map<String, dynamic>;
        expect(snapshot['book_id'], rendered.id);
        expect(snapshot['title'], rendered.title);

        await handler.customAction(kActionWidgetCommand, {
          'command': kWidgetCommandRewind,
          'token': 'targeted_back',
          'bookId': rendered.id,
        });
        expect((await storage.find(rendered.id))?.currentAudioSeconds, 75);
        expect((await storage.find(last.id))?.currentAudioSeconds, 120);
      },
    );

    test(
      'legacy, missing and stale widget targets cannot control another book',
      () async {
        final loaded = await _seedBook(
          storage,
          id: 'loaded',
          title: 'Loaded book',
          author: 'Author A',
          lastPlayedAt: DateTime.utc(2026, 12, 7),
          currentAudioSeconds: 100,
        );
        final other = await _seedBook(
          storage,
          id: 'other',
          title: 'Other book',
          author: 'Author B',
          currentAudioSeconds: 75,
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
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        for (final target in [null, 'removed']) {
          final token = 'target_$target';
          await handler.customAction(kActionWidgetCommand, {
            'command': kWidgetCommandRewind,
            'token': token,
            'bookId': ?target,
          });
          expect(coordinator.hasAudio, isFalse);
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            token,
          );
        }

        await store.ensureLoaded();
        expect(await coordinator.switchToBook(loaded), isTrue);
        await handler.customAction(kActionWidgetCommand, {
          'command': kWidgetCommandToggle,
          'token': 'stale_other',
          'bookId': other.id,
        });
        expect(player.isPlaying, isFalse);
        expect(coordinator.loadedBookId, loaded.id);
        expect((await storage.find(loaded.id))?.currentAudioSeconds, 100);
        expect((await storage.find(other.id))?.currentAudioSeconds, 75);
        expect(
          widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
          'stale_other',
        );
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

    test(
      'failed widget publish is not recorded as synced and retries cleanly for the same snapshot',
      () async {
        final widgetStore = _RecordingWidgetStore()
          ..errorToThrow = PlatformException(code: 'IO', message: 'transient');
        final sync = ContinueListeningWidgetSync(
          isAndroid: true,
          store: widgetStore,
        );
        const snapshot = ContinueListeningWidgetSnapshot(
          bookId: 'b_retry',
          title: 'Retry Book',
          subtitle: 'Author',
          isPlaying: true,
        );

        await sync.sync(snapshot);
        expect(widgetStore.updates, isEmpty);

        // Once the error clears, syncing the EXACT SAME snapshot must retry.
        widgetStore.errorToThrow = null;
        await sync.sync(snapshot);
        expect(widgetStore.updates, hasLength(1));
        expect(
          widgetStore.updates.single[ContinueListeningWidgetKeys.title],
          'Retry Book',
        );
      },
    );

    test(
      'half-written or failed updateWidget clears _lastSynced so returning to prior snapshot is not suppressed',
      () async {
        final widgetStore = _RecordingWidgetStore();
        final sync = ContinueListeningWidgetSync(
          isAndroid: true,
          store: widgetStore,
        );
        const pausedSnapshot = ContinueListeningWidgetSnapshot(
          bookId: 'b_partial',
          title: 'Partial Write Book',
          subtitle: 'Chapter 1',
          isPlaying: false,
        );
        const playingSnapshot = ContinueListeningWidgetSnapshot(
          bookId: 'b_partial',
          title: 'Partial Write Book',
          subtitle: 'Chapter 1',
          isPlaying: true,
        );

        // 1. Initial publish succeeds for pausedSnapshot.
        await sync.sync(pausedSnapshot);
        expect(widgetStore.updates, hasLength(1));

        // 2. Publish playingSnapshot writes widget_snapshot JSON, then fails on updateWidget().
        widgetStore.errorOnUpdateWidget = PlatformException(
          code: 'WIDGET',
          message: 'updateWidget failed',
        );
        await sync.sync(playingSnapshot);
        expect(widgetStore.updates, hasLength(1));
        final staleJson =
            jsonDecode(
                  widgetStore.data[ContinueListeningWidgetKeys.snapshot]
                      as String,
                )
                as Map<String, dynamic>;
        expect(staleJson[ContinueListeningWidgetKeys.isPlaying], isTrue);

        // 3. Error clears and state returns to pausedSnapshot: must NOT be deduped!
        widgetStore.errorOnUpdateWidget = null;
        await sync.sync(pausedSnapshot);
        expect(widgetStore.updates, hasLength(2));
        final restoredJson =
            jsonDecode(
                  widgetStore.updates.last[ContinueListeningWidgetKeys.snapshot]
                      as String,
                )
                as Map<String, dynamic>;
        expect(restoredJson[ContinueListeningWidgetKeys.isPlaying], isFalse);

        // 4. Mid-key failure after widget_snapshot also clears _lastSynced.
        widgetStore.errorOnKey = ContinueListeningWidgetKeys.isPlaying;
        await sync.sync(playingSnapshot);
        expect(widgetStore.updates, hasLength(2));

        widgetStore.errorOnKey = null;
        await sync.sync(pausedSnapshot);
        expect(widgetStore.updates, hasLength(3));
        final restoredAfterMidKey =
            jsonDecode(
                  widgetStore.updates.last[ContinueListeningWidgetKeys.snapshot]
                      as String,
                )
                as Map<String, dynamic>;
        expect(
          restoredAfterMidKey[ContinueListeningWidgetKeys.isPlaying],
          isFalse,
        );
      },
    );

    test(
      'production HomeWidgetContinueListeningStore treats false/null native results as failure and retries the same snapshot',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        const channel = MethodChannel('home_widget');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

        final calls = <MethodCall>[];
        Object? Function(MethodCall call) responder = (_) => true;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return responder(call);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final sync = ContinueListeningWidgetSync(
          isAndroid: true,
          store: const HomeWidgetContinueListeningStore(),
        );
        const snapshot = ContinueListeningWidgetSnapshot(
          bookId: 'b_native',
          title: 'Native Commit Book',
          subtitle: 'Chapter 1',
          coverPath: null,
          isPlaying: true,
        );

        // 1. Native prefs.commit() returns false on a key write: must fail
        // before updateWidget and NOT record snapshot as synced.
        responder = (call) {
          if (call.method == 'saveWidgetData') {
            final args = Map<String, Object?>.from(call.arguments as Map);
            if (args['id'] == ContinueListeningWidgetKeys.title) return false;
            return true;
          }
          return true;
        };
        await sync.sync(snapshot);
        expect(
          calls.where((c) => c.method == 'updateWidget'),
          isEmpty,
        );

        // 2. Null return from saveWidgetData also fails safely without updateWidget.
        calls.clear();
        responder = (call) => call.method == 'saveWidgetData' ? null : true;
        await sync.sync(snapshot);
        expect(
          calls.where((c) => c.method == 'updateWidget'),
          isEmpty,
        );

        // 3. Same snapshot retries cleanly once native returns true (including
        // nullable cover_path=null without calling getWidgetData).
        calls.clear();
        responder = (_) => true;
        await sync.sync(snapshot);
        expect(calls.where((c) => c.method == 'getWidgetData'), isEmpty);
        final savedIds = calls
            .where((c) => c.method == 'saveWidgetData')
            .map((c) => Map<String, Object?>.from(c.arguments as Map)['id'])
            .toList();
        expect(savedIds, [
          ContinueListeningWidgetKeys.snapshot,
          ContinueListeningWidgetKeys.hasBook,
          ContinueListeningWidgetKeys.bookId,
          ContinueListeningWidgetKeys.title,
          ContinueListeningWidgetKeys.subtitle,
          ContinueListeningWidgetKeys.coverPath,
          ContinueListeningWidgetKeys.isPlaying,
        ]);
        final coverSaveArgs = Map<String, Object?>.from(
          calls
                  .where((c) => c.method == 'saveWidgetData')
                  .firstWhere(
                    (c) =>
                        Map<String, Object?>.from(c.arguments as Map)['id'] ==
                        ContinueListeningWidgetKeys.coverPath,
                  )
                  .arguments
              as Map,
        );
        expect(coverSaveArgs.containsKey('data'), isTrue);
        expect(coverSaveArgs['data'], isNull);
        final updates = calls.where((c) => c.method == 'updateWidget').toList();
        expect(updates, hasLength(1));
        expect(
          Map<String, Object?>.from(updates.single.arguments as Map)['android'],
          ContinueListeningWidgetKeys.androidProviderName,
        );

        // 4. Once truly synced, the same snapshot is deduped.
        calls.clear();
        await sync.sync(snapshot);
        expect(calls, isEmpty);

        // 5. Native updateWidget returning false clears _lastSynced so retrying
        // the same snapshot publishes and updates once native returns true.
        const pausedSnapshot = ContinueListeningWidgetSnapshot(
          bookId: 'b_native',
          title: 'Native Commit Book',
          subtitle: 'Chapter 1',
          coverPath: null,
          isPlaying: false,
        );
        responder = (call) => call.method == 'updateWidget' ? false : true;
        await sync.sync(pausedSnapshot);
        expect(calls.where((c) => c.method == 'updateWidget'), hasLength(1));

        calls.clear();
        responder = (_) => true;
        await sync.sync(pausedSnapshot);
        expect(calls.where((c) => c.method == 'updateWidget'), hasLength(1));
      },
    );

    test(
      'serializes rapid parallel widget toggle commands so pause and play settle in order',
      () async {
        await _seedBook(
          storage,
          id: 'rapid_book',
          title: 'Rapid Toggle Book',
          author: 'Author R',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 15),
          currentAudioSeconds: 45.0,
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

        await handler.play();
        await handler.flushWidgetSync();
        expect(player.isPlaying, isTrue);

        // 1. Two quick toggles while playing: first pauses, second resumes.
        final pauseGate = Completer<void>();
        player.pendingPauseGate = pauseGate;
        final t1 = handler.customAction(kActionWidgetCommand, const {
          'command': kWidgetCommandToggle,
          'token': 'rapid_tok_1',
          'bookId': 'rapid_book',
        });
        final t2 = handler.customAction(kActionWidgetCommand, const {
          'command': kWidgetCommandToggle,
          'token': 'rapid_tok_2',
          'bookId': 'rapid_book',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(player.isPlaying, isTrue);

        pauseGate.complete();
        await Future.wait([t1, t2]);
        expect(player.isPlaying, isTrue);
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
          isTrue,
        );
        final ack1Idx = widgetStore.events.indexOf(
          'save:${ContinueListeningWidgetKeys.lastCommandToken}=rapid_tok_1',
        );
        final ack2Idx = widgetStore.events.indexOf(
          'save:${ContinueListeningWidgetKeys.lastCommandToken}=rapid_tok_2',
        );
        expect(ack1Idx, greaterThanOrEqualTo(0));
        expect(ack2Idx, greaterThan(ack1Idx));

        // 2. Two quick toggles while paused: first plays, second pauses.
        await handler.pause();
        await handler.flushWidgetSync();
        expect(player.isPlaying, isFalse);

        final playGate = Completer<void>();
        player.pendingPlayGate = playGate;
        final t3 = handler.customAction(kActionWidgetCommand, const {
          'command': kWidgetCommandToggle,
          'token': 'rapid_tok_3',
          'bookId': 'rapid_book',
        });
        final t4 = handler.customAction(kActionWidgetCommand, const {
          'command': kWidgetCommandToggle,
          'token': 'rapid_tok_4',
          'bookId': 'rapid_book',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(player.isPlaying, isFalse);

        playGate.complete();
        await Future.wait([t3, t4]);
        expect(player.isPlaying, isFalse);
        expect(
          widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
          isFalse,
        );
        final ack3Idx = widgetStore.events.indexOf(
          'save:${ContinueListeningWidgetKeys.lastCommandToken}=rapid_tok_3',
        );
        final ack4Idx = widgetStore.events.indexOf(
          'save:${ContinueListeningWidgetKeys.lastCommandToken}=rapid_tok_4',
        );
        expect(ack3Idx, greaterThanOrEqualTo(0));
        expect(ack4Idx, greaterThan(ack3Idx));
      },
    );

    test(
      'cold widget command acknowledges token only after slow load, skip/play, disk persistence, and widget update',
      () async {
        await _seedBook(
          storage,
          id: 'slow_book',
          title: 'Long M4B',
          author: 'Author L',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 13),
          currentAudioSeconds: 120.0,
        );

        // 1. Cold rewind with gated loadFile: ack arrives ONLY after seek + disk save + widget update.
        {
          final store = LibraryStore(storage: storage);
          final player = _FakePlayer();
          final loadGate = Completer<void>();
          player.pendingLoadGate = loadGate;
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
            await handler.dispose();
            coordinator.dispose();
            store.dispose();
          });

          final cmdFuture = handler.customAction(kActionWidgetCommand, const {
            'command': kWidgetCommandRewind,
            'token': 'tok_rewind_1',
            'bookId': 'slow_book',
          });
          // Let store.ensureLoaded() finish and reach gated loadFile().
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            isNull,
          );

          loadGate.complete();
          await cmdFuture;

          // Disk persistence must ALREADY be flushed before customAction returned.
          final persisted = await storage.find('slow_book');
          expect(persisted?.currentAudioSeconds, closeTo(105.0, 0.1));
          expect(player.isPlaying, isFalse);
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            'tok_rewind_1',
          );
          // Token ack must be strictly after the widget update.
          final lastUpdateIdx = widgetStore.events.lastIndexOf('update');
          final ackIdx = widgetStore.events.indexOf(
            'save:${ContinueListeningWidgetKeys.lastCommandToken}=tok_rewind_1',
          );
          expect(lastUpdateIdx, greaterThanOrEqualTo(0));
          expect(ackIdx, greaterThan(lastUpdateIdx));
          // Internal command must never leak into MediaSession controls.
          expect(
            handler.playbackState.value.controls
                .where((c) => c.customAction?.name == kActionWidgetCommand),
            isEmpty,
          );
        }

        // 2. Cold play with async ExoPlayer playing transition waits until isPlaying==true before ack.
        {
          final store = LibraryStore(storage: storage);
          final player = _FakePlayer();
          final playGate = Completer<void>();
          player.pendingPlayGate = playGate;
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
            await handler.dispose();
            coordinator.dispose();
            store.dispose();
          });

          final cmdFuture = handler.customAction(kActionWidgetCommand, const {
            'command': kWidgetCommandToggle,
            'token': 'tok_play_1',
            'bookId': 'slow_book',
          });
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(player.isPlaying, isFalse);
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            isNull,
          );

          playGate.complete();
          await cmdFuture;

          expect(player.isPlaying, isTrue);
          expect(
            widgetStore.updates.last[ContinueListeningWidgetKeys.isPlaying],
            isTrue,
          );
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            'tok_play_1',
          );
        }

        // 3. Empty library still acknowledges token in finally so receiver finishes promptly.
        {
          final emptyDir = await Directory.systemTemp.createTemp(
            'echoleaf_widget_empty_',
          );
          addTearDown(() async {
            if (emptyDir.existsSync()) await emptyDir.delete(recursive: true);
          });
          final emptyStore = LibraryStore(
            storage: LibraryStorage(root: emptyDir),
          );
          final emptyCoord = AudioCoordinator(
            store: emptyStore,
            player: _FakePlayer(),
          );
          final widgetStore = _RecordingWidgetStore();
          final emptyHandler = EcholeafAudioHandler(
            coordinator: emptyCoord,
            isAndroid: true,
            onNotifyChildrenChanged: (_) async {},
            widgetSync: ContinueListeningWidgetSync(
              isAndroid: true,
              store: widgetStore,
            ),
          );
          addTearDown(() async {
            await emptyHandler.dispose();
            emptyCoord.dispose();
            emptyStore.dispose();
          });

          await emptyHandler.customAction(kActionWidgetCommand, const {
            'command': kWidgetCommandToggle,
            'token': 'tok_empty',
          });
          expect(
            widgetStore.data[ContinueListeningWidgetKeys.lastCommandToken],
            'tok_empty',
          );
        }
      },
    );

    test(
      'preserves loaded and in-flight book ownership and serializes concurrent cold taps without false errors',
      () async {
        await _seedBook(
          storage,
          id: 'book_old',
          title: 'Older Recent Book',
          author: 'Author A',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 10),
          currentAudioSeconds: 50.0,
        );
        final bookNew = await _seedBook(
          storage,
          id: 'book_new',
          title: 'Newly Opening Book',
          author: 'Author B',
        );

        // 1. Tap while Book B is still loading (isSwitching==true) must NOT jump to Book A.
        {
          final store = LibraryStore(storage: storage);
          await store.load();
          final player = _FakePlayer();
          final loadGate = Completer<void>();
          player.pendingLoadGate = loadGate;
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

          final openB = coordinator.switchToBook(bookNew, autoPlay: true);
          await Future<void>.delayed(Duration.zero);
          expect(coordinator.isSwitching, isTrue);

          // Remote play/skip while Book B loads must not cancel Book B or jump to book_old.
          await handler.play();
          await handler.fastForward();
          await handler.rewind();

          loadGate.complete();
          expect(await openB, isTrue);
          expect(coordinator.loadedBookId, 'book_new');
          expect(player.isPlaying, isTrue);

          // Even if player.isReady momentarily drops while book_new is loaded,
          // play() stays on book_new instead of jumping to book_old.
          await handler.pause();
          player.setReadyForTest(false);
          await handler.play();
          expect(coordinator.loadedBookId, 'book_new');
          expect(player.isPlaying, isTrue);
        }

        // 2. Concurrent cold play + fastForward share one recovery without cancelling autoplay or reporting missing file.
        {
          final coldDir = await Directory.systemTemp.createTemp(
            'echoleaf_cold_concurrent_',
          );
          addTearDown(() async {
            if (coldDir.existsSync()) await coldDir.delete(recursive: true);
          });
          final coldStorage = LibraryStorage(root: coldDir);
          await _seedBook(
            coldStorage,
            id: 'book_old',
            title: 'Older Recent Book',
            author: 'Author A',
            lastPlayedAt: DateTime.utc(2026, 12, 7, 10),
            currentAudioSeconds: 50.0,
          );
          final store = LibraryStore(storage: coldStorage);
          final player = _FakePlayer();
          final loadGate = Completer<void>();
          player.pendingLoadGate = loadGate;
          final coordinator = AudioCoordinator(
            store: store,
            player: player,
            chapterLoader: AudiobookChapterLoader(
              storage: coldStorage,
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

          final firstPlay = handler.play();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final secondPlay = handler.play();
          final skipForward = handler.fastForward();

          loadGate.complete();
          await Future.wait([firstPlay, secondPlay, skipForward]);

          expect(coordinator.loadedBookId, 'book_old');
          expect(player.isPlaying, isTrue);
          expect(player.position, const Duration(seconds: 65));
          expect(
            handler.playbackState.value.processingState,
            isNot(AudioProcessingState.error),
          );
        }
      },
    );

    test(
      'coordinator position ticks perform zero filesystem checks during playback',
      () async {
        await _seedBook(
          storage,
          id: 'tick_book',
          title: 'Tick Book',
          author: 'Author T',
          lastPlayedAt: DateTime.utc(2026, 12, 7, 14),
          currentAudioSeconds: 10.0,
        );
        final store = LibraryStore(storage: storage);
        await store.load();
        var fileExistsChecks = 0;
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          fileExists: (path) {
            fileExistsChecks++;
            return File(path).existsSync();
          },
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

        await handler.play();
        await handler.flushWidgetSync();

        fileExistsChecks = 0;
        for (var sec = 11; sec <= 30; sec++) {
          player.setPosition(Duration(seconds: sec));
        }
        await handler.flushWidgetSync();
        expect(fileExistsChecks, 0);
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
        expect(widgetInfo, contains('android:minResizeWidth="230dp"'));
        expect(widgetInfo, contains('android:minHeight="120dp"'));
        expect(widgetInfo, contains('android:minResizeHeight="120dp"'));

        final subScreenInfo = File(
          'android/app/src/main/res/xml/continue_listening_sub_screen_widget_info.xml',
        ).readAsStringSync();
        expect(subScreenInfo, contains('<samsung-appwidget-provider'));
        expect(subScreenInfo, contains('display="sub_screen"'));

        final providerKt = File(
          'android/app/src/main/kotlin/com/rexhep/inkandecho/ContinueListeningWidgetProvider.kt',
        ).readAsStringSync();
        expect(providerKt, contains('TRIGGERED_FROM_HOME_WIDGET'));
        expect(providerKt, contains('hasLiveSessionUpdate'));
        expect(providerKt, contains('TALL_LAYOUT_MIN_HEIGHT_DP = 304'));

        final receiverKt = File(
          'android/app/src/main/kotlin/com/rexhep/inkandecho/ContinueListeningWidgetActionReceiver.kt',
        ).readAsStringSync();
        expect(receiverKt, contains('KEY_LAST_COMMAND_TOKEN'));
        expect(receiverKt, contains('ACTION_WIDGET_COMMAND'));
        expect(receiverKt, contains('browser.disconnect()'));
        expect(receiverKt, isNot(contains('if (browser.isConnected)')));
      },
    );

    test(
      'widget static min heights and tall threshold reserve cover, controls, and sp-scaled text up to 1.5x font scale',
      () {
        int parseAttrDp(String xml, String attr) {
          final m = RegExp('android:$attr="(\\d+)dp"').firstMatch(xml);
          expect(m, isNotNull, reason: 'Missing $attr in dp');
          return int.parse(m!.group(1)!);
        }

        String elementById(String xml, String id) {
          final m = RegExp(
            '<[A-Za-z0-9_.]+\\b[^>]*android:id="@\\+id/$id"[^>]*>',
          ).firstMatch(xml);
          expect(m, isNotNull, reason: 'Missing view @+id/$id');
          return m!.group(0)!;
        }

        int optAttrDp(String element, String attr) {
          final m = RegExp('android:$attr="(\\d+)dp"').firstMatch(element);
          return m == null ? 0 : int.parse(m.group(1)!);
        }

        int parseTextSizeSp(String element, String id) {
          expect(
            RegExp(r'android:textSize="\d+dp"').hasMatch(element),
            isFalse,
            reason: '$id must use sp, not hard-coded dp',
          );
          final m = RegExp(r'android:textSize="(\d+)sp"').firstMatch(element);
          expect(m, isNotNull, reason: 'Missing sp textSize on $id');
          return int.parse(m!.group(1)!);
        }

        int parseMaxLines(String element, String id) {
          final m = RegExp(r'android:maxLines="(\d+)"').firstMatch(element);
          expect(m, isNotNull, reason: 'Missing maxLines on $id');
          return int.parse(m!.group(1)!);
        }

        final widgetInfo = File(
          'android/app/src/main/res/xml/continue_listening_widget_info.xml',
        ).readAsStringSync();
        final compactXml = File(
          'android/app/src/main/res/layout/widget_continue_listening.xml',
        ).readAsStringSync();
        final tallXml = File(
          'android/app/src/main/res/layout/widget_continue_listening_tall.xml',
        ).readAsStringSync();
        final providerKt = File(
          'android/app/src/main/kotlin/com/rexhep/inkandecho/ContinueListeningWidgetProvider.kt',
        ).readAsStringSync();

        final minHeightDp = parseAttrDp(widgetInfo, 'minHeight');
        final minResizeHeightDp = parseAttrDp(widgetInfo, 'minResizeHeight');
        final minWidthDp = parseAttrDp(widgetInfo, 'minWidth');
        final minResizeWidthDp = parseAttrDp(widgetInfo, 'minResizeWidth');
        final tallThresholdMatch = RegExp(
          r'TALL_LAYOUT_MIN_HEIGHT_DP\s*=\s*(\d+)',
        ).firstMatch(providerKt);
        expect(tallThresholdMatch, isNotNull);
        final tallThresholdDp = int.parse(tallThresholdMatch!.group(1)!);

        // Android ignores minResize* when larger than min*.
        expect(minResizeHeightDp, lessThanOrEqualTo(minHeightDp));
        expect(minResizeWidthDp, lessThanOrEqualTo(minWidthDp));

        // Conservative Android sans-serif line-height multiplier for includeFontPadding=false.
        const lineHeightFactor = 1.30;

        // Compact layout budget.
        final compactRoot = elementById(compactXml, 'widget_root');
        final compactCover = elementById(compactXml, 'widget_cover_container');
        final compactTitle = elementById(compactXml, 'widget_title');
        final compactSubtitle = elementById(compactXml, 'widget_subtitle');
        final compactRewind = elementById(compactXml, 'widget_btn_rewind');
        final compactPlay = elementById(compactXml, 'widget_btn_play_pause');
        final compactForward = elementById(compactXml, 'widget_btn_forward');

        final compactRootPadV =
            optAttrDp(compactRoot, 'paddingTop') +
            optAttrDp(compactRoot, 'paddingBottom');
        final compactRootPadH =
            optAttrDp(compactRoot, 'paddingStart') +
            optAttrDp(compactRoot, 'paddingEnd');
        final compactCoverHeight = optAttrDp(compactCover, 'layout_height');
        final compactCoverWidth =
            optAttrDp(compactCover, 'layout_width') +
            optAttrDp(compactCover, 'layout_marginEnd');
        final compactButtonsRowHeight = optAttrDp(compactPlay, 'layout_height');
        final compactButtonsRowWidth =
            optAttrDp(compactRewind, 'layout_width') +
            optAttrDp(compactPlay, 'layout_marginStart') +
            optAttrDp(compactPlay, 'layout_width') +
            optAttrDp(compactPlay, 'layout_marginEnd') +
            optAttrDp(compactForward, 'layout_width');
        // Controls row top margin in widget_continue_listening.xml.
        final compactControlsMarginTop = RegExp(
          r'android:layout_marginTop="(\d+)dp"\s+android:gravity="start\|center_vertical"',
        ).firstMatch(compactXml);
        expect(compactControlsMarginTop, isNotNull);
        final compactFixedVerticalDp =
            compactRootPadV +
            optAttrDp(compactSubtitle, 'layout_marginTop') +
            int.parse(compactControlsMarginTop!.group(1)!) +
            compactButtonsRowHeight;
        final compactTextSp =
            parseTextSizeSp(compactTitle, 'widget_title') *
                parseMaxLines(compactTitle, 'widget_title') +
            parseTextSizeSp(compactSubtitle, 'widget_subtitle') *
                parseMaxLines(compactSubtitle, 'widget_subtitle');

        expect(
          compactRootPadV + compactCoverHeight,
          lessThanOrEqualTo(minResizeHeightDp),
        );
        expect(
          compactRootPadH + compactCoverWidth + compactButtonsRowWidth,
          lessThanOrEqualTo(minResizeWidthDp),
        );
        for (final fontScale in [1.0, 1.3, 1.5]) {
          final requiredCompactHeight =
              compactFixedVerticalDp +
              compactTextSp * fontScale * lineHeightFactor;
          expect(
            requiredCompactHeight,
            lessThanOrEqualTo(minResizeHeightDp),
            reason:
                'Compact layout needs ${requiredCompactHeight.toStringAsFixed(1)}dp at ${fontScale}x font scale',
          );
        }

        // Tall layout budget.
        final tallRoot = elementById(tallXml, 'widget_root');
        final tallStatus = elementById(tallXml, 'widget_status');
        final tallCover = elementById(tallXml, 'widget_cover_container');
        final tallTitle = elementById(tallXml, 'widget_title');
        final tallSubtitle = elementById(tallXml, 'widget_subtitle');
        final tallRewind = elementById(tallXml, 'widget_btn_rewind');
        final tallPlay = elementById(tallXml, 'widget_btn_play_pause');
        final tallForward = elementById(tallXml, 'widget_btn_forward');

        final tallRootPadV =
            optAttrDp(tallRoot, 'paddingTop') +
            optAttrDp(tallRoot, 'paddingBottom');
        final tallRootPadH =
            optAttrDp(tallRoot, 'paddingStart') +
            optAttrDp(tallRoot, 'paddingEnd');
        final tallCoverTotalH =
            optAttrDp(tallCover, 'layout_marginTop') +
            optAttrDp(tallCover, 'layout_height') +
            optAttrDp(tallCover, 'layout_marginBottom');
        final tallButtonsRowHeight = optAttrDp(tallPlay, 'layout_height');
        final tallButtonsRowWidth =
            optAttrDp(tallRewind, 'layout_width') +
            optAttrDp(tallPlay, 'layout_marginStart') +
            optAttrDp(tallPlay, 'layout_width') +
            optAttrDp(tallPlay, 'layout_marginEnd') +
            optAttrDp(tallForward, 'layout_width');
        final tallControlsMarginTop = RegExp(
          r'android:layout_marginTop="(\d+)dp"\s+android:gravity="center"\s+android:orientation="horizontal"',
        ).firstMatch(tallXml);
        expect(tallControlsMarginTop, isNotNull);
        final tallFixedVerticalDp =
            tallRootPadV +
            tallCoverTotalH +
            optAttrDp(tallSubtitle, 'layout_marginTop') +
            int.parse(tallControlsMarginTop!.group(1)!) +
            tallButtonsRowHeight;
        final tallTextSp =
            parseTextSizeSp(tallStatus, 'widget_status') *
                parseMaxLines(tallStatus, 'widget_status') +
            parseTextSizeSp(tallTitle, 'widget_title') *
                parseMaxLines(tallTitle, 'widget_title') +
            parseTextSizeSp(tallSubtitle, 'widget_subtitle') *
                parseMaxLines(tallSubtitle, 'widget_subtitle');

        expect(
          tallRootPadH + tallButtonsRowWidth,
          lessThanOrEqualTo(minResizeWidthDp),
        );
        // Must still activate on Flip Flex Window (~339dp tall).
        expect(tallThresholdDp, lessThan(339));
        for (final fontScale in [1.0, 1.3, 1.5]) {
          final requiredTallHeight =
              tallFixedVerticalDp + tallTextSp * fontScale * lineHeightFactor;
          expect(
            requiredTallHeight,
            lessThanOrEqualTo(tallThresholdDp),
            reason:
                'Tall layout needs ${requiredTallHeight.toStringAsFixed(1)}dp at ${fontScale}x font scale',
          );
        }
      },
    );
  });
}
