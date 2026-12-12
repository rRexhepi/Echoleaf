import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:shared_preferences/shared_preferences.dart';

import 'sleep_countdown.dart';

/// Same key as the Apple build's `AppSettings.playbackRateKey`.
const _kRatePref = 'inkandecho.playbackRate';

/// Set by a library backup's settings restore: every live player takes this
/// rate at once (a player reads the stored rate only when it loads a book).
/// Each restore gets a new serial, so restoring the rate restored last time
/// still reaches a player whose speed was changed since.
final ValueNotifier<({double rate, int serial})?> restoredPlaybackRate =
    ValueNotifier<({double rate, int serial})?>(null);

/// Publishes [rate] to every live player.
void publishRestoredPlaybackRate(double rate) {
  restoredPlaybackRate.value = (
    rate: rate,
    serial: (restoredPlaybackRate.value?.serial ?? 0) + 1,
  );
}

/// Playback speed presets shared by the phone UI and Android Auto speed action.
const kAudiobookPlaybackRates = <double>[0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];

/// Standard skip-back / skip-forward interval shared by reader and car controls.
const kAudiobookSkipInterval = Duration(seconds: 15);

/// Short standard sleep presets cycled by Android Auto's one-tap sleep action.
const kAndroidAutoSleepPresets = <Duration>[
  Duration(minutes: 15),
  Duration(minutes: 30),
  Duration(minutes: 60),
];

bool get _isMobile => Platform.isAndroid || Platform.isIOS;

/// Formats a playback speed like `1.0x`, `1.25x`, `1.5x`, `2.0x`.
String formatPlaybackRate(double rate) {
  if (rate == rate.roundToDouble()) return '${rate.toStringAsFixed(1)}x';
  final formatted = rate.toStringAsFixed(2);
  return '${formatted.endsWith('0') ? formatted.substring(0, formatted.length - 1) : formatted}x';
}

/// Returns the next rate preset strictly greater than [currentRate], wrapping
/// back to the slowest preset after the fastest.
double nextPlaybackRate(double currentRate) {
  for (final rate in kAudiobookPlaybackRates) {
    if (rate > currentRate + 0.001) return rate;
  }
  return kAudiobookPlaybackRates.first;
}

/// `h:mm:ss` when ≥ 1 h, `mm:ss` otherwise.
String formatDuration(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  final h = d.inHours;
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// Thin wrapper around just_audio that surfaces only what the reader needs:
/// load file, play/pause, ±15 s skip, rate (with pitch preserved), position
/// stream, total duration. Mirrors the surface of `AudioEngine.swift` from
/// the Apple build.
class InkAndEchoAudioPlayer extends ChangeNotifier {
  // Cap ExoPlayer's buffers aggressively. Default `AndroidLoadControl`
  // has `targetBufferBytes: null` (unbounded inside the time window), and
  // for high-bitrate 25-hour audiobooks ExoPlayer's Mp4Extractor can
  // grow into the gigabytes — the AVD killed us at 5.2 GB RSS in idle
  // last time. 20 s ahead / 8 MB byte cap is plenty for sequential
  // listening; seeking re-buffers from disk anyway.
  static ja.AudioPlayer _newEngine() => ja.AudioPlayer(
    audioLoadConfiguration: const ja.AudioLoadConfiguration(
      androidLoadControl: ja.AndroidLoadControl(
        minBufferDuration: Duration(seconds: 15),
        maxBufferDuration: Duration(seconds: 20),
        bufferForPlaybackDuration: Duration(seconds: 2),
        bufferForPlaybackAfterRebufferDuration: Duration(seconds: 4),
        targetBufferBytes: 8 * 1024 * 1024,
        prioritizeTimeOverSizeThresholds: false,
        backBufferDuration: Duration(seconds: 5),
      ),
    ),
  );
  final ja.AudioPlayer _player;
  final DateTime Function()? _sleepClock;
  String? _currentPath;
  bool _ready = false;
  bool _disposed = false;
  bool _sessionInitialized = false;
  int _loadGeneration = 0;
  double _rate = 1.0;
  late final SleepTimerDriver _sleep = SleepTimerDriver(
    isPlaying: () =>
        _player.playing &&
        _player.processingState == ja.ProcessingState.ready,
    pause: pause,
    onChanged: () {
      if (!_disposed) notifyListeners();
    },
    clock: _sleepClock,
  );
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<ja.PlayerState>? _stateSub;

  InkAndEchoAudioPlayer({
    @visibleForTesting ja.AudioPlayer? engine,
    @visibleForTesting DateTime Function()? sleepClock,
  }) : _player = engine ?? _newEngine(),
       _sleepClock = sleepClock {
    restoredPlaybackRate.addListener(_onRestoredRate);
    _stateSub = _player.playerStateStream.listen((_) {
      _sleep.playbackChanged();
      if (!_disposed) notifyListeners();
    });
    _positionSub = _player.positionStream.listen((_) {
      if (!_disposed) notifyListeners();
    });
    _durationSub = _player.durationStream.listen((_) {
      if (!_disposed) notifyListeners();
    });
  }

  bool get isReady => _ready;
  bool get isPlaying =>
      _player.playing &&
      _player.processingState != ja.ProcessingState.completed &&
      _player.processingState != ja.ProcessingState.idle;
  ja.ProcessingState get processingState => _player.processingState;
  Duration get position => _player.position;
  Duration get bufferedPosition => _player.bufferedPosition;
  Duration? get duration => _player.duration;
  double get rate => _rate;
  String? get currentPath => _currentPath;
  Duration? get sleepRemaining => _sleep.remaining;
  bool get hasSleepTimer => _sleep.isActive;

  /// High-cadence position stream for read-along highlighting (~25 Hz / 40 ms),
  /// independent of the audio bar's 5 Hz `ChangeNotifier` updates so long
  /// audiobooks at 1.5x–2x do not skip short words without rebuilding the
  /// audio bar. Subscribe only while read-along is active during playback.
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) =>
      _player.createPositionStream(
        steps: 1000000,
        minPeriod: period,
        maxPeriod: period,
      );

  Future<void> initSession() async {
    if (!_isMobile || _sessionInitialized) return; // audio_session is mobile-only
    try {
      final session = await AudioSession.instance;
      await session.configure(const AudioSessionConfiguration.speech());
      _sessionInitialized = true;
    } catch (_) {
      // Session plugin can be unavailable in headless tests.
    }
  }

  /// Load a local audio file. Metadata and media-session publishing on mobile
  /// are handled directly by `EcholeafAudioHandler` via `audio_service`.
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    final generation = ++_loadGeneration;
    _ready = false;
    _currentPath = path;
    if (!_disposed) notifyListeners();
    try {
      try {
        await _player.setAudioSource(ja.AudioSource.uri(Uri.file(path)));
      } on ja.PlayerInterruptedException {
        return;
      } catch (_) {
        if (_disposed || generation != _loadGeneration) return;
        await _player.setFilePath(path);
      }
      if (_disposed || generation != _loadGeneration) return;
      // Re-apply the persisted playback rate — a fresh player starts at 1x.
      try {
        final stored =
            (await SharedPreferences.getInstance()).getDouble(_kRatePref);
        if (_disposed || generation != _loadGeneration) return;
        if (stored != null && stored > 0) {
          _rate = stored;
          await _player.setSpeed(stored);
        }
      } catch (_) {
        // prefs unavailable (tests) — session keeps the default rate
      }
      if (_disposed || generation != _loadGeneration) return;
      _ready = true;
    } catch (_) {
      if (generation == _loadGeneration) _ready = false;
    }
    if (!_disposed && generation == _loadGeneration) notifyListeners();
  }

  /// Returns the positive duration of the loaded track when the player is
  /// ready for [path], or `null` while loading, unloaded, or mismatched.
  Duration? readyDurationFor(String? path) {
    if (_disposed || !_ready || path == null || _currentPath != path) {
      return null;
    }
    final current = duration;
    return (current != null && current > Duration.zero) ? current : null;
  }

  Future<void> play() async {
    if (_player.processingState == ja.ProcessingState.completed) {
      await _player.seek(Duration.zero);
    }
    if (!_isMobile) {
      await _player.play();
      return;
    }
    // On mobile, `just_audio`'s play() future completes only when playback
    // pauses, stops, or reaches EOF. Dispatch it without awaiting the whole
    // run so media session callbacks and UI actions return promptly.
    unawaited(
      _player.play().catchError((Object e, StackTrace st) {
        debugPrint('just_audio play error: $e\n$st');
      }),
    );
  }

  Future<void> pause() => _player.pause();

  Future<void> stop() async {
    _loadGeneration++;
    _sleep.set(null);
    _ready = false;
    _currentPath = null;
    await _player.stop();
    if (!_disposed) notifyListeners();
  }

  Future<void> togglePlay() async {
    if (isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> seekSeconds(double seconds) async {
    final d = duration;
    var clamped = seconds < 0 ? 0.0 : seconds;
    if (d != null && clamped > d.inMilliseconds / 1000.0) {
      clamped = d.inMilliseconds / 1000.0;
    }
    await _player.seek(Duration(milliseconds: (clamped * 1000).round()));
  }

  Future<void> skip(Duration delta) async {
    await seekSeconds(position.inMilliseconds / 1000.0 +
        delta.inMilliseconds / 1000.0);
  }

  /// Sets playback rate while preserving pitch — matches AVAudioUnitTimePitch
  /// behavior from the Apple build. just_audio's `setSpeed` keeps pitch
  /// constant by default on Android (stretches via the audio framework).
  Future<void> setRate(double rate) async {
    _rate = rate;
    await _player.setSpeed(rate);
    if (!_disposed) notifyListeners();
    try {
      await (await SharedPreferences.getInstance())
          .setDouble(_kRatePref, rate);
    } catch (_) {
      // prefs unavailable (tests) — rate still applies for this session
    }
  }

  /// Starts a sleep timer that pauses playback after `duration` of
  /// playing time: the minutes count only while audio plays, and a timer left
  /// paused for 30 minutes turns off. Pass null to cancel any active timer.
  void setSleepTimer(Duration? duration) => _sleep.set(duration);

  void _onRestoredRate() {
    final rate = restoredPlaybackRate.value?.rate;
    if (_disposed || rate == null || rate <= 0 || rate == _rate) return;
    _rate = rate;
    unawaited(_player.setSpeed(rate).catchError((Object _) {}));
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    restoredPlaybackRate.removeListener(_onRestoredRate);
    _sleep.dispose();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _stateSub?.cancel();
    await _player.dispose();
    super.dispose();
  }
}
