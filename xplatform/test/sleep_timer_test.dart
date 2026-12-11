import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/sleep_countdown.dart';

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
}
