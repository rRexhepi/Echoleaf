import 'audio_player.dart';

/// Reads an audio file's duration in seconds, or null when it cannot.
typedef AudioDurationReader = Future<double?> Function(String path);

/// Opens [path] with the bundled player (just_audio, libmpv on Windows and
/// Linux), the way the reader learns an audiobook's duration, without
/// playing it.
Future<double?> readDurationWithPlayer(
  String path, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final player = InkAndEchoAudioPlayer();
  try {
    await player.loadFile(path).timeout(timeout);
    final duration = player.readyDurationFor(path);
    return duration == null
        ? null
        : duration.inMicroseconds / Duration.microsecondsPerSecond;
  } catch (_) {
    return null;
  } finally {
    await player.dispose();
  }
}
