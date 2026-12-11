import 'dart:convert';
import 'dart:io';

Future<Object?> readJsonFile(File file) async {
  // Close the file before parsing so a concurrent Windows save can replace it.
  return jsonDecode(utf8.decode(await file.readAsBytes()));
}

Future<void> writeJsonFileAtomically(File file, Object value) async {
  final staging = await file.parent.createTemp('.json-');
  try {
    final temporary = File('${staging.path}/data');
    final output = temporary.openWrite();
    try {
      JsonUtf8Encoder(
        null,
        null,
        64 * 1024,
      ).startChunkedConversion(output).add(value);
    } finally {
      await output.close();
    }
    await renameJsonFileWithRetry(() => temporary.rename(file.path));
  } finally {
    try {
      await staging.delete(recursive: true);
    } catch (_) {}
  }
}

// Exposed for tests to inject rename failures and select the platform.
Future<void> renameJsonFileWithRetry(
  Future<void> Function() rename, {
  bool? isWindows,
}) async {
  final retryWindowsErrors = isWindows ?? Platform.isWindows;
  const maxRetries = 10;
  const retryDelay = Duration(milliseconds: 100);

  for (var retries = 0; ; retries++) {
    try {
      await rename();
      return;
    } on FileSystemException catch (error) {
      // Windows can deny replacement until another process closes its handle.
      final code = error.osError?.errorCode;
      if (!retryWindowsErrors ||
          (code != 5 && code != 32) ||
          retries == maxRetries) {
        rethrow;
      }
      await Future<void>.delayed(retryDelay);
    }
  }
}
