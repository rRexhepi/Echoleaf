import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:just_audio/just_audio.dart' as ja;

/// A reader player with no audio behind it. [durationKnown] decides whether
/// the loaded file reports its duration; transport calls are recorded.
class FakeReaderPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  FakeReaderPlayer({
    this.durationKnown = true,
    Duration duration = const Duration(minutes: 14),
  }) : _duration = duration;

  bool durationKnown;
  bool _playing = false;
  bool _ready = false;
  Duration _position = Duration.zero;
  final Duration _duration;
  String? _currentPath;
  int toggles = 0;
  final List<double> seeks = [];

  @override
  bool get isReady => _ready;
  @override
  bool get isPlaying => _playing;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _position;
  @override
  Duration? get duration => durationKnown ? _duration : null;
  @override
  double get rate => 1.0;
  @override
  String? get currentPath => _currentPath;
  @override
  Duration? get sleepRemaining => null;
  @override
  bool get hasSleepTimer => false;

  void setPosition(Duration position) {
    _position = position;
    notifyListeners();
  }

  final _ticks = StreamController<Duration>.broadcast();

  /// Sends one read-along position, as playback would.
  void tick(Duration position) {
    _position = position;
    _ticks.add(position);
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => _ticks.stream;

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
    _ready = true;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (durationKnown && _ready && path != null && path == _currentPath)
      ? _duration
      : null;

  @override
  Future<void> play() async {
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() {
    toggles++;
    return _playing ? pause() : play();
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    seeks.add(seconds);
    _position = Duration(milliseconds: (seconds * 1000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) =>
      seekSeconds((_position + delta).inMilliseconds / 1000.0);

  @override
  Future<void> setRate(double rate) async {}

  @override
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _ticks.close();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
