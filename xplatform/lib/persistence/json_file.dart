import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

Future<Object?> readJsonFile(File file) =>
    file.openRead().transform(utf8.decoder).transform(json.decoder).single;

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
    await renameJsonFileWithRetry(
      () => temporary.rename(file.path),
      isWindows: Platform.isWindows,
    );
  } finally {
    try {
      await staging.delete(recursive: true);
    } catch (_) {}
  }
}

@visibleForTesting
Future<void> renameJsonFileWithRetry(
  Future<void> Function() rename, {
  required bool isWindows,
}) async {
  const maxRetries = 10;
  const retryDelay = Duration(milliseconds: 100);

  for (var retries = 0; ; retries++) {
    try {
      await rename();
      return;
    } on FileSystemException catch (error) {
      // Windows can deny replacement until another process closes its handle.
      final code = error.osError?.errorCode;
      if (!isWindows || (code != 5 && code != 32) || retries == maxRetries) {
        rethrow;
      }
      await Future<void>.delayed(retryDelay);
    }
  }
}
