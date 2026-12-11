import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/persistence/json_file.dart';

void main() {
  const accessDenied = PathAccessException(
    'book.json',
    OSError('Access is denied', 5),
  );

  test('reports malformed UTF-8 as a format error', () async {
    final directory = await Directory.systemTemp.createTemp('json-file-test-');
    addTearDown(() => directory.delete(recursive: true));
    final file = await File(
      '${directory.path}/invalid.json',
    ).writeAsBytes([0xff]);

    await expectLater(readJsonFile(file), throwsFormatException);
  });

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

  testWidgets('uses the host platform and waits before retrying', (
    tester,
  ) async {
    var attempts = 0;
    final rename = renameJsonFileWithRetry(() async {
      attempts++;
      if (attempts == 1) throw accessDenied;
    });
    final result = expectLater(
      rename,
      Platform.isWindows ? completes : throwsA(same(accessDenied)),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 99));
    expect(attempts, 1);

    await tester.pump(const Duration(milliseconds: 1));
    expect(attempts, Platform.isWindows ? 2 : 1);
    await result;
  });
}
