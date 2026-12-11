import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/persistence/json_file.dart';

void main() {
  const accessDenied = PathAccessException(
    'book.json',
    OSError('Access is denied', 5),
  );

  test('retries Windows access errors until the rename succeeds', () async {
    var attempts = 0;
    await renameJsonFileWithRetry(() async {
      attempts++;
      if (attempts <= 3) throw accessDenied;
    }, isWindows: true);

    expect(attempts, 4);
  });

  test('rethrows the last Windows sharing error after ten retries', () async {
    const sharingViolation = FileSystemException(
      'Cannot rename file',
      'book.json',
      OSError('Sharing violation', 32),
    );
    const lastError = FileSystemException(
      'Still cannot rename file',
      'book.json',
      OSError('Sharing violation', 32),
    );
    var attempts = 0;

    await expectLater(
      renameJsonFileWithRetry(() async {
        attempts++;
        throw attempts == 11 ? lastError : sharingViolation;
      }, isWindows: true),
      throwsA(same(lastError)),
    );

    expect(attempts, 11);
  });

  test('does not retry unrelated Windows file errors', () async {
    const missingFile = PathNotFoundException(
      'book.json',
      OSError('File not found', 2),
    );
    var attempts = 0;

    await expectLater(
      renameJsonFileWithRetry(() async {
        attempts++;
        throw missingFile;
      }, isWindows: true),
      throwsA(same(missingFile)),
    );

    expect(attempts, 1);
  });

  test('does not retry access errors on other platforms', () async {
    var attempts = 0;

    await expectLater(
      renameJsonFileWithRetry(() async {
        attempts++;
        throw accessDenied;
      }, isWindows: false),
      throwsA(same(accessDenied)),
    );

    expect(attempts, 1);
  });
}
