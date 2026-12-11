import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/sleep_countdown.dart';
import 'package:just_audio/just_audio.dart' as ja;

/// A just_audio engine that only reports the states a test sends.
class _FakeEngine extends Fake implements ja.AudioPlayer {
  final states = StreamController<ja.PlayerState>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  bool _playing = false;
  ja.ProcessingState _processing = ja.ProcessingState.idle;
  int pauses = 0;

  void emit(bool playing, ja.ProcessingState processing) {
    _playing = playing;
    _processing = processing;
    states.add(ja.PlayerState(playing, processing));
  }

  @override
  Stream<ja.PlayerState> get playerStateStream => states.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<Duration?> get durationStream => _durations.stream;
  @override
  bool get playing => _playing;
  @override
  ja.ProcessingState get processingState => _processing;
  @override
  Future<void> pause() async {
    pauses++;
    emit(false, _processing);
  }

  @override
  Future<void> dispose() async {
    // Not awaited: a broadcast close waits for listeners that are gone.
    unawaited(states.close());
    unawaited(_positions.close());
    unawaited(_durations.close());
  }
}

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 22);

  group('SleepCountdown', () {
    test('counts down only while audio plays', () {
      final c = SleepCountdown()
        ..arm(const Duration(minutes: 15), isPlaying: true, now: t0);
      expect(c.tick(t0.add(const Duration(minutes: 5))), isFalse);
      expect(c.remaining, const Duration(minutes: 10));

      c.playbackChanged(isPlaying: false, now: t0.add(const Duration(minutes: 5)));
      expect(c.tick(t0.add(const Duration(minutes: 25))), isFalse);
      expect(c.remaining, const Duration(minutes: 10));

      c.playbackChanged(isPlaying: true, now: t0.add(const Duration(minutes: 29)));
      expect(c.isArmed, isTrue);
      expect(c.remaining, const Duration(minutes: 10));
      expect(c.tick(t0.add(const Duration(minutes: 38))), isFalse);
      expect(c.remaining, const Duration(minutes: 1));
      expect(c.tick(t0.add(const Duration(minutes: 39))), isTrue);
      expect(c.remaining, Duration.zero);
    });

    test('a preset paused for 30 minutes is cancelled', () {
      final c = SleepCountdown()
        ..arm(const Duration(minutes: 30), isPlaying: true, now: t0);
      c.playbackChanged(isPlaying: false, now: t0.add(const Duration(minutes: 1)));
      expect(c.tick(t0.add(const Duration(minutes: 30, seconds: 59))), isFalse);
      expect(c.isArmed, isTrue);
      expect(c.tick(t0.add(const Duration(minutes: 31))), isFalse);
      expect(c.isArmed, isFalse);
      expect(c.remaining, isNull);
    });

    test('resuming after 30 paused minutes without a tick finds it off', () {
      final c = SleepCountdown()
        ..arm(const Duration(minutes: 45), isPlaying: false, now: t0);
      expect(
        c.playbackChanged(
          isPlaying: true,
          now: t0.add(const Duration(minutes: 40)),
        ),
        isFalse,
      );
      expect(c.isArmed, isFalse);
    });

    test('a second pause keeps the first pause time', () {
      final c = SleepCountdown()
        ..arm(const Duration(minutes: 45), isPlaying: false, now: t0);
      c.playbackChanged(isPlaying: false, now: t0.add(const Duration(minutes: 20)));
      expect(c.tick(t0.add(const Duration(minutes: 30))), isFalse);
      expect(c.isArmed, isFalse);
    });
  });

  group('SleepTimerDriver', () {
    testWidgets('pauses after the playing budget and ignores paused time', (
      tester,
    ) async {
      var now = t0;
      var playing = true;
      var pauses = 0;
      var changes = 0;
      final driver = SleepTimerDriver(
        isPlaying: () => playing,
        pause: () async {
          pauses++;
          playing = false;
        },
        onChanged: () => changes++,
        clock: () => now,
      );
      addTearDown(driver.dispose);

      Future<void> advance(Duration d) async {
        now = now.add(d);
        await tester.pump(d);
      }

      driver.set(const Duration(minutes: 15));
      expect(driver.isActive, isTrue);
      await advance(const Duration(minutes: 10));
      expect(driver.remaining, const Duration(minutes: 5));

      playing = false;
      driver.playbackChanged();
      for (var i = 0; i < 20; i++) {
        await advance(const Duration(minutes: 1));
      }
      expect(driver.remaining, const Duration(minutes: 5));
      expect(pauses, 0);

      playing = true;
      driver.playbackChanged();
      await advance(const Duration(minutes: 4, seconds: 59));
      expect(driver.isActive, isTrue);
      await advance(const Duration(seconds: 1));
      expect(pauses, 1);
      expect(driver.isActive, isFalse);
      expect(driver.remaining, isNull);
      expect(changes, greaterThan(0));
    });

    testWidgets('paused for 30 minutes shows Off and never pauses', (
      tester,
    ) async {
      var now = t0;
      var pauses = 0;
      final driver = SleepTimerDriver(
        isPlaying: () => false,
        pause: () async => pauses++,
        onChanged: () {},
        clock: () => now,
      );
      addTearDown(driver.dispose);
      driver.set(const Duration(minutes: 60));
      for (var i = 0; i < 29; i++) {
        now = now.add(const Duration(minutes: 1));
        await tester.pump(const Duration(minutes: 1));
      }
      expect(driver.isActive, isTrue);
      expect(driver.remaining, const Duration(minutes: 60));
      now = now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      expect(driver.isActive, isFalse);
      expect(driver.remaining, isNull);
      expect(pauses, 0);
    });

    testWidgets('set(null) cancels', (tester) async {
      final driver = SleepTimerDriver(
        isPlaying: () => true,
        pause: () async {},
        onChanged: () {},
      );
      addTearDown(driver.dispose);
      driver.set(const Duration(minutes: 5));
      driver.set(null);
      expect(driver.isActive, isFalse);
      await tester.pump(const Duration(minutes: 6));
      expect(driver.isActive, isFalse);
    });
  });

  testWidgets(
    'the player counts sleep only while playing and ready (brief 40 C13)',
    (tester) async {
      var now = t0;
      final engine = _FakeEngine();
      final player = InkAndEchoAudioPlayer(
        engine: engine,
        sleepClock: () => now,
      );
      Future<void> advance(Duration d) async {
        now = now.add(d);
        await tester.pump(d);
      }

      // Stop the 1 s ticker even when an expectation fails. The player is
      // not awaited in dispose: its stream cancels never settle under fake
      // async.
      try {
        player.setSleepTimer(const Duration(minutes: 15));
        await advance(const Duration(minutes: 3));
        expect(player.sleepRemaining, const Duration(minutes: 15));

        engine.emit(true, ja.ProcessingState.ready);
        await tester.pump();
        await advance(const Duration(minutes: 5));
        expect(player.sleepRemaining, const Duration(minutes: 10));

        // Buffering is not audible: it counts as paused.
        engine.emit(true, ja.ProcessingState.buffering);
        await tester.pump();
        await advance(const Duration(minutes: 4));
        expect(player.sleepRemaining, const Duration(minutes: 10));

        engine.emit(true, ja.ProcessingState.ready);
        await tester.pump();
        await advance(const Duration(minutes: 10));
        expect(engine.pauses, 1);
        expect(player.hasSleepTimer, isFalse);
        expect(player.sleepRemaining, isNull);
      } finally {
        player.setSleepTimer(null);
        unawaited(engine.dispose());
      }
    },
  );
}
