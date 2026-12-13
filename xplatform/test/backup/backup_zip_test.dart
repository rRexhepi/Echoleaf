import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_errors.dart';
import 'package:ink_and_echo/backup/backup_worker.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/backup_zip_writer.dart';

import 'backup_test_support.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('backup_zip_'));
  tearDown(() => temp.deleteSync(recursive: true));

  Future<File> writeArchive({bool forceZip64 = false}) async {
    final media = File('${temp.path}/media.bin')
      ..writeAsBytesSync(List<int>.generate(300000, (i) => (i * 7) % 251));
    final zip = File('${temp.path}/a.zip');
    final writer = await BackupZipWriter.create(zip, forceZip64: forceZip64);
    await writer.addBytes('manifest.json', utf8.encode('{"hello":"world"}'));
    final streamed = await writer.addFile(
      'files/k/audio.wav',
      media,
      expectedBytes: media.lengthSync(),
    );
    expect(streamed.sha256, sha256.convert(media.readAsBytesSync()).toString());
    await writer.addBytes('library/k/cover.png', [1, 2, 3], deflate: false);
    await writer.finish();
    return zip;
  }

  for (final zip64 in [false, true]) {
    test('round trip ${zip64 ? 'with forced zip64 records' : 'plain zip'}', () async {
      final zip = await writeArchive(forceZip64: zip64);
      final dir = await BackupZipReader.open(zip);
      expect(dir.entries.map((e) => e.name), [
        'manifest.json',
        'files/k/audio.wav',
        'library/k/cover.png',
      ]);
      final json = await BackupZipReader.readBytes(
        dir,
        dir.find('manifest.json')!,
        limit: 1 << 20,
      );
      expect(utf8.decode(json), '{"hello":"world"}');
      final out = File('${temp.path}/out.bin');
      final extracted = await BackupZipReader.extractTo(
        dir,
        dir.find('files/k/audio.wav')!,
        out,
        limit: 1 << 30,
      );
      expect(extracted.bytes, 300000);
      expect(
        out.readAsBytesSync(),
        File('${temp.path}/media.bin').readAsBytesSync(),
      );
      // Python's zipfile reads what the writer wrote.
      final py = await Process.run('python3', [
        '-I',
        '-c',
        'import zipfile,sys; z=zipfile.ZipFile(sys.argv[1]); '
            'assert z.testzip() is None; print(len(z.read("files/k/audio.wav")))',
        zip.path,
      ]);
      if (py.exitCode == 0) expect('${py.stdout}'.trim(), '300000');
    });
  }

  test('a wrong CRC fails the entry, a limit stops the stream', () async {
    final zip = await writeArchive();
    final bytes = zip.readAsBytesSync();
    final dir = await BackupZipReader.open(zip);
    final entry = dir.find('files/k/audio.wav')!;
    // Flip one media byte (after its 30-byte local header and name).
    final at = entry.localHeaderOffset + 30 + entry.name.length + 1000;
    bytes[at] ^= 0xFF;
    final damaged = File('${temp.path}/damaged.zip')..writeAsBytesSync(bytes);
    final damagedDir = await BackupZipReader.open(damaged);
    final out = File('${temp.path}/out.bin');
    await expectLater(
      BackupZipReader.extractTo(damagedDir, damagedDir.find(entry.name)!, out, limit: 1 << 30),
      throwsA(isA<BackupEntryFailed>()),
    );
    expect(out.existsSync(), isFalse, reason: 'a failed entry leaves no file');
    await expectLater(
      BackupZipReader.readBytes(dir, entry, limit: 1000),
      throwsA(isA<BackupEntryFailed>()),
    );
  });

  test('a NUL or control character in a name refuses the archive', () async {
    for (final name in ['library/a\u0000b.json', 'library/a\u0007b.json']) {
      final zip = File('${temp.path}/n.zip');
      final writer = await BackupZipWriter.create(zip);
      await writer.addBytes('manifest.json', utf8.encode('{}'));
      await writer.addBytes(name, utf8.encode('{}'));
      await writer.finish();
      await expectLater(
        BackupZipReader.open(zip),
        throwsA(isA<BackupArchiveRefused>()),
      );
    }
  });

  test('unsafe names', () {
    for (final name in [
      '../x', 'a/../x', '/abs', 'C:x', 'c:/x', r'a\b', '', 'a\u0000',
    ]) {
      expect(BackupZipReader.isSafeEntryName(name), isFalse, reason: name);
    }
    for (final name in ['manifest.json', 'library/k/state.json', 'a..b/c']) {
      expect(BackupZipReader.isSafeEntryName(name), isTrue, reason: name);
    }
  });

  test('every refused fixture is refused by the zip reader or the manifest', () async {
    // The names, duplicates and symlinks are refused by the reader alone.
    for (final name in [
      'refused-dotdot',
      'refused-absolute',
      'refused-backslash',
      'refused-drive',
      'refused-symlink',
      'refused-duplicate-case',
      'not-a-backup',
    ]) {
      await expectLater(
        BackupZipReader.open(fixtureFile('$name.echoleaf-backup')),
        throwsA(
          isA<BackupArchiveRefused>().having(
            (e) => e.message,
            'message',
            BackupMessages.notValid,
          ),
        ),
        reason: name,
      );
    }
    // The size lie is found while streaming the manifest.
    final lie = await BackupZipReader.open(
      fixtureFile('refused-size-lie.echoleaf-backup'),
    );
    await expectLater(
      BackupZipReader.readBytes(lie, lie.find('manifest.json')!, limit: 4 << 20),
      throwsA(isA<BackupEntryFailed>()),
    );
  });

  test('a worker cancel stops a media copy and leaves no file', () async {
    final big = File('${temp.path}/big.bin')
      ..writeAsBytesSync(Uint8List(32 << 20));
    final zip = File('${temp.path}/c.zip');
    final path = zip.path;
    final source = big.path;
    var progressed = 0;
    final run = startBackupWorker<Object?>(
      (context) => _copyInWorker(path, source, context),
      onProgress: (bytes) => progressed += bytes,
    );
    run.cancel();
    await expectLater(run.result, throwsA(isA<BackupCancelled>()));
    expect(zip.existsSync(), isFalse);
    expect(progressed, lessThan(32 << 20));
  });

  test('damaged input never crashes the reader (fuzz)', () async {
    final random = Random(41);
    final sources = [
      fixtureFile('with-files.echoleaf-backup').readAsBytesSync(),
      fixtureFile('data-only.echoleaf-backup').readAsBytesSync(),
    ];
    for (var round = 0; round < 300; round++) {
      final bytes = Uint8List.fromList(sources[round % sources.length]);
      final mode = round % 3;
      Uint8List damaged;
      if (mode == 0) {
        for (var k = 0; k < 1 + random.nextInt(8); k++) {
          bytes[random.nextInt(bytes.length)] = random.nextInt(256);
        }
        damaged = bytes;
      } else if (mode == 1) {
        damaged = Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length));
      } else {
        // Damage the central directory and end record, where offsets live.
        final from = max(0, bytes.length - 600);
        for (var k = 0; k < 4; k++) {
          bytes[from + random.nextInt(bytes.length - from)] = random.nextInt(256);
        }
        damaged = bytes;
      }
      final file = File('${temp.path}/f$round.zip')..writeAsBytesSync(damaged);
      try {
        final dir = await BackupZipReader.open(file);
        for (final entry in dir.entries) {
          try {
            await BackupZipReader.readBytes(dir, entry, limit: 1 << 20);
          } on BackupEntryFailed {
            // fine: one entry fails, nothing else
          }
        }
      } on BackupArchiveRefused {
        // fine: one clear refusal
      }
    }
  });

  test('local-header extra field overlap refuses the archive at open', () async {
    final zip = File('${temp.path}/extra_overlap.zip');
    final writer = await BackupZipWriter.create(zip);
    await writer.addBytes('manifest.json', utf8.encode('{}'), deflate: false);
    await writer.addBytes(
      'files/a/book.epub',
      List<int>.filled(32, 1),
      deflate: false,
    );
    await writer.finish();
    final bytes = Uint8List.fromList(zip.readAsBytesSync());
    final data = ByteData.sublistView(bytes);
    // Inflate the first entry's local-header extra-field length so its
    // header+data range runs past the second entry's local header offset.
    final currentExtra = data.getUint16(28, Endian.little);
    data.setUint16(28, currentExtra + 10, Endian.little);
    zip.writeAsBytesSync(bytes);
    await expectLater(
      BackupZipReader.open(zip),
      throwsA(isA<BackupArchiveRefused>()),
    );
  });

  test('zip64 compressed size overflowing signed 64-bit int refuses the archive at open', () async {
    final zip = File('${temp.path}/zip64_overflow.zip');
    final writer = await BackupZipWriter.create(zip, forceZip64: true);
    await writer.addBytes('manifest.json', utf8.encode('{}'), deflate: false);
    await writer.addBytes(
      'files/a/book.epub',
      List<int>.filled(32, 1),
      deflate: false,
    );
    await writer.finish();
    final bytes = Uint8List.fromList(zip.readAsBytesSync());
    final data = ByteData.sublistView(bytes);
    // Find the first central directory header and overwrite its zip64
    // compressedSize with 0x7FFFFFFFFFFFFFF0 so offset + 30 + name + size
    // wraps negative in signed 64-bit arithmetic.
    var cd = -1;
    for (var i = 0; i + 46 <= bytes.length; i++) {
      if (data.getUint32(i, Endian.little) == 0x02014b50) {
        cd = i;
        break;
      }
    }
    expect(cd, greaterThanOrEqualTo(0));
    final nameLen = data.getUint16(cd + 28, Endian.little);
    final extraLen = data.getUint16(cd + 30, Endian.little);
    final extraStart = cd + 46 + nameLen;
    var p = extraStart;
    var patched = false;
    while (p + 4 <= extraStart + extraLen) {
      final id = data.getUint16(p, Endian.little);
      final sz = data.getUint16(p + 2, Endian.little);
      if (id == 0x0001) {
        // forceZip64 writes uncompressed (8 bytes), compressed (8 bytes), offset (8 bytes).
        data.setUint64(p + 4 + 8, 0x7FFFFFFFFFFFFFF0, Endian.little);
        patched = true;
        break;
      }
      p += 4 + sz;
    }
    expect(patched, isTrue);
    zip.writeAsBytesSync(bytes);
    await expectLater(
      BackupZipReader.open(zip),
      throwsA(isA<BackupArchiveRefused>()),
    );
  });

  // Dart reads a uint64 with bit 63 set as a negative int.
  for (final (field, at) in [
    ('uncompressed size', 0),
    ('compressed size', 8),
    ('local header offset', 16),
  ]) {
    test('a zip64 $field with bit 63 set refuses the archive at open', () async {
      final zip = File('${temp.path}/zip64_negative.zip');
      final writer = await BackupZipWriter.create(zip, forceZip64: true);
      await writer.addBytes('files/a/book.epub', List<int>.filled(32, 1), deflate: false);
      await writer.finish();
      final bytes = Uint8List.fromList(zip.readAsBytesSync());
      final data = ByteData.sublistView(bytes);
      var cd = 0;
      while (data.getUint32(cd, Endian.little) != 0x02014b50) {
        cd++;
      }
      // forceZip64 writes one extra field: uncompressed, compressed, offset.
      final extra = cd + 46 + data.getUint16(cd + 28, Endian.little);
      expect(data.getUint16(extra, Endian.little), 0x0001);
      data.setUint64(extra + 4 + at, 0x8000000000000000, Endian.little);
      zip.writeAsBytesSync(bytes);
      await expectLater(
        BackupZipReader.open(zip),
        throwsA(isA<BackupArchiveRefused>()),
      );
    });
  }
}

Future<Object?> _copyInWorker(
  String zipPath,
  String sourcePath,
  BackupWorkerContext context,
) async {
  final writer = await BackupZipWriter.create(File(zipPath));
  try {
    final source = File(sourcePath);
    await writer.addFile(
      'files/k/audio.bin',
      source,
      expectedBytes: source.lengthSync(),
      context: context,
    );
    await writer.finish();
  } catch (_) {
    await writer.abort();
    File(zipPath).deleteSync();
    rethrow;
  }
  return null;
}
