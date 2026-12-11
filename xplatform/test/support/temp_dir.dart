import 'dart:io';

/// Deletes a test's temporary folder in teardown.
///
/// Windows refuses to delete a file that is still open (errno 32, sharing
/// violation). Some widget tests leave reads or writes started inside the
/// FakeAsync zone unfinished (cover images, atomic JSON writes), and their
/// handles stay open until the test isolate exits. A transient write from a
/// plain test usually closes within a second, so this retries with real
/// delays first. If the folder is still locked after that, on Windows only,
/// it is left for the OS temp cleanup. Every other failure is rethrown.
///
/// The delete is unconditional, as a plain `delete(recursive: true)`: a call
/// site that tolerated a missing folder before keeps its own `existsSync` guard.
/// Use this only for teardown deletes: never to hide a test's own IO.
Future<void> deleteTempDirBestEffort(
  Directory dir, {
  int attempts = 5,
  Duration delay = const Duration(milliseconds: 200),
}) async {
  for (var attempt = 1; ; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException catch (e) {
      if (!Platform.isWindows || e.osError?.errorCode != 32) rethrow;
      if (attempt >= attempts) return;
      await Future<void>.delayed(delay);
    }
  }
}
