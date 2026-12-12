import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_errors.dart';
import 'package:ink_and_echo/backup/backup_worker.dart';
import 'package:ink_and_echo/backup/free_space.dart';
import 'package:ink_and_echo/backup/free_space_windows.dart';
import 'package:ink_and_echo/state/library_store.dart';

FileSystemException _os(int code) =>
    FileSystemException('write', '/x', OSError('e', code));

void main() {
  test('finding 10: disk-full codes per platform', () {
    expect(isOutOfSpace(_os(28), isWindows: false), isTrue);
    expect(isOutOfSpace(_os(39), isWindows: false), isFalse, reason: 'ENOTEMPTY on Linux');
    expect(isOutOfSpace(_os(112), isWindows: false), isFalse);
    expect(isOutOfSpace(_os(112), isWindows: true), isTrue);
    expect(isOutOfSpace(_os(39), isWindows: true), isTrue);
    expect(isOutOfSpace(_os(28), isWindows: true), isFalse);
  });

  test('finding 8: a file too large for the destination', () {
    expect(isFileTooLarge(_os(27), isWindows: false), isTrue);
    expect(isFileTooLarge(_os(223), isWindows: true), isTrue);
    expect(isFileTooLarge(_os(27), isWindows: true), isFalse);
    expect(isFileTooLarge(_os(28), isWindows: false), isFalse);
  });

  test('finding 8: the failure says to back up library data only', () {
    expect(
      libraryBackupFailureFor(const BackupWorkerError('toobig', 'x')).message,
      BackupMessages.tooBigForOneFile,
    );
    expect(
      libraryBackupFailureFor(_os(Platform.isWindows ? 223 : 27)).message,
      BackupMessages.tooBigForOneFile,
    );
    expect(
      libraryBackupFailureFor(_os(Platform.isWindows ? 112 : 28)).message,
      'The backup could not be saved because the disk is full.',
    );
    expect(
      libraryBackupFailureFor(StateError('x')).message,
      'The backup could not be saved.',
    );
  });

  group('final 8: free space on every platform', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('inkandecho/free_space');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('Android asks StatFs for the nearest existing folder', () async {
      String? asked;
      messenger.setMockMethodCallHandler(channel, (call) async {
        asked = (call.arguments as Map)['path'] as String;
        return 123456789;
      });
      final missing = Directory('${Directory.systemTemp.path}/not-yet/made');
      expect(await freeBytesAt(missing, platform: 'android'), 123456789);
      expect(asked, Directory.systemTemp.absolute.path);
    });

    test('Android without an answer falls back to no pre-check', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'x'),
      );
      expect(await freeBytesAt(Directory.systemTemp, platform: 'android'), isNull);
    });

    test('Windows reads GetDiskFreeSpaceExW', () {
      final free = windowsFreeBytes(Directory.systemTemp.path);
      if (Platform.isWindows) {
        expect(free, greaterThan(0));
      } else {
        expect(free, isNull);
      }
    });

    test('this host reads a number', () async {
      if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
        expect(await freeBytesAt(Directory.systemTemp), greaterThan(0));
      }
    });
  });
}
