import 'dart:async';

/// A timed sleep preset that counts down only while audio plays, the Dart
/// twin of Apple's `SleepCountdown`.
///
/// The budget shrinks by the time spent playing between samples. A preset
/// that stays paused for [pausedExpiry] is cancelled, so the timer shows Off;
/// resuming sooner keeps the time left.
class SleepCountdown {
  static const pausedExpiry = Duration(minutes: 30);

  Duration? _remaining;
  DateTime? _lastPlaybackSample;
  DateTime? _pausedAt;

  /// Time left at the latest sample, or null when no preset is armed.
  Duration? get remaining => _remaining;
  bool get isArmed => _remaining != null;

  void arm(Duration budget, {required bool isPlaying, required DateTime now}) {
    _remaining = budget;
    _lastPlaybackSample = isPlaying ? now : null;
    _pausedAt = isPlaying ? null : now;
  }

  void cancel() {
    _remaining = null;
    _lastPlaybackSample = null;
    _pausedAt = null;
  }

  /// Records a play or pause transition. Returns false when the preset was
  /// cancelled because it had already been paused too long.
  bool playbackChanged({required bool isPlaying, required DateTime now}) {
    if (!isArmed || cancelIfPausedTooLong(now)) return false;
    _countPlayback(now);
    _lastPlaybackSample = isPlaying ? now : null;
    _pausedAt = isPlaying ? null : (_pausedAt ?? now);
    return true;
  }

  /// Cancels a preset that has been paused for [pausedExpiry] or longer.
  bool cancelIfPausedTooLong(DateTime now) {
    final pausedAt = _pausedAt;
    if (pausedAt == null || now.difference(pausedAt) < pausedExpiry) {
      return false;
    }
    cancel();
    return true;
  }

  /// Updates the budget and reports whether playback should pause now.
  bool tick(DateTime now) {
    if (!isArmed || cancelIfPausedTooLong(now)) return false;
    _countPlayback(now);
    return _remaining! <= Duration.zero;
  }

  void _countPlayback(DateTime now) {
    final last = _lastPlaybackSample;
    final remaining = _remaining;
    if (last == null || remaining == null) return;
    final elapsed = now.difference(last);
    if (elapsed > Duration.zero) {
      final left = remaining - elapsed;
      _remaining = left > Duration.zero ? left : Duration.zero;
    }
    _lastPlaybackSample = now;
  }
}

/// Runs a [SleepCountdown] for a player: samples playback on every
/// transition, ticks once a second while a preset is armed, pauses when the
/// budget runs out, and reports every change through [onChanged].
class SleepTimerDriver {
  SleepTimerDriver({
    required this.isPlaying,
    required this.pause,
    required this.onChanged,
    DateTime Function()? clock,
    this.tickInterval = const Duration(seconds: 1),
  }) : _clock = clock ?? DateTime.now;

  /// Whether audio is audible right now. Buffering counts as paused.
  final bool Function() isPlaying;
  final Future<void> Function() pause;
  final void Function() onChanged;
  final Duration tickInterval;
  final DateTime Function() _clock;
  final SleepCountdown _countdown = SleepCountdown();
  Timer? _ticker;

  Duration? get remaining => _countdown.remaining;
  bool get isActive => _countdown.isArmed;

  /// Arms a timed preset, or cancels it when [duration] is null or not
  /// positive.
  void set(Duration? duration) {
    _ticker?.cancel();
    _ticker = null;
    if (duration == null || duration <= Duration.zero) {
      _countdown.cancel();
    } else {
      _countdown.arm(duration, isPlaying: isPlaying(), now: _clock());
      _ticker = Timer.periodic(tickInterval, (_) => _tick());
    }
    onChanged();
  }

  /// Call on every play, pause or buffering transition.
  void playbackChanged() {
    if (!_countdown.isArmed) return;
    _countdown.playbackChanged(isPlaying: isPlaying(), now: _clock());
    if (!_countdown.isArmed) _stop();
  }

  void _tick() {
    final shouldPause = _countdown.tick(_clock());
    if (shouldPause) {
      _countdown.cancel();
      unawaited(pause());
    }
    if (!_countdown.isArmed) {
      _stop();
    } else {
      onChanged();
    }
  }

  void _stop() {
    _ticker?.cancel();
    _ticker = null;
    onChanged();
  }

  void dispose() {
    _ticker?.cancel();
    _ticker = null;
  }
}
