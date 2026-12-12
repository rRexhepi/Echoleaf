import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'free_space_windows.dart';

/// Android's StatFs, through `FreeSpacePlugin`.
const _androidChannel = MethodChannel('inkandecho/free_space');

/// Free bytes on the volume holding [directory] (or its nearest existing
/// parent): `df` on Linux and macOS, StatFs on Android, GetDiskFreeSpaceExW
/// on Windows. Null when the platform cannot say; the backup then skips
/// the pre-check and treats running out of space as a failure with cleanup
/// (FORMAT.md section 9).
Future<int?> freeBytesAt(
  Directory directory, {
  @visibleForTesting String? platform,
}) async {
  var dir = directory.absolute;
  while (!await dir.exists() && dir.parent.path != dir.path) {
    dir = dir.parent;
  }
  switch (platform ?? Platform.operatingSystem) {
    case 'android':
      try {
        return await _androidChannel.invokeMethod<int>('freeBytes', {
          'path': dir.path,
        });
      } catch (_) {
        return null;
      }
    case 'windows':
      return windowsFreeBytes(dir.path);
    case 'linux':
    case 'macos':
      return _dfFreeBytes(dir);
  }
  return null;
}

Future<int?> _dfFreeBytes(Directory directory) async {
  try {
    final result = await Process.run('df', ['-Pk', directory.path]);
    if (result.exitCode != 0) return null;
    final lines = '${result.stdout}'.trim().split('\n');
    if (lines.length < 2) return null;
    final columns = lines.last.trim().split(RegExp(r'\s+'));
    if (columns.length < 4) return null;
    final kib = int.tryParse(columns[3]);
    return kib == null ? null : kib * 1024;
  } catch (_) {
    return null;
  }
}

/// The room a write of [bytes] needs: the bytes, 5 percent, and 64 MiB.
int roomNeededFor(int bytes) => bytes + bytes ~/ 20 + (64 << 20);

int? _osCode(Object error) =>
    error is FileSystemException ? error.osError?.errorCode : null;

/// Whether [error] is the disk running out of space: ENOSPC (28) on Linux,
/// Android and macOS; ERROR_DISK_FULL (112) and ERROR_HANDLE_DISK_FULL (39)
/// on Windows. The codes are only read on their own platform (39 is
/// ENOTEMPTY on Linux).
bool isOutOfSpace(Object error, {bool? isWindows}) {
  final code = _osCode(error);
  if (code == null) return false;
  return (isWindows ?? Platform.isWindows)
      ? code == 112 || code == 39
      : code == 28;
}

/// Whether [error] is a file too large for the destination's file system
/// (a FAT32 stick or SD card holds at most 4 GiB): EFBIG (27) on Linux,
/// Android and macOS, ERROR_FILE_TOO_LARGE (223) on Windows.
bool isFileTooLarge(Object error, {bool? isWindows}) {
  final code = _osCode(error);
  if (code == null) return false;
  return (isWindows ?? Platform.isWindows) ? code == 223 : code == 27;
}

/// "About 1.2 GB" style size for the size preview.
String formatBackupSize(int bytes) {
  const units = ['bytes', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit++;
  }
  if (unit == 0) return '$bytes bytes';
  final text = value >= 100 || value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);
  return '$text ${units[unit]}';
}

/// FORMAT.md section 13: not enough space, for a backup or a restore.
String notEnoughSpaceMessage(int neededBytes) =>
    'There is not enough free space for this. '
    'It needs about ${formatBackupSize(neededBytes)}.';
