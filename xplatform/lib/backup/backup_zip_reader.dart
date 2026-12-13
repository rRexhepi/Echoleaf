import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart';

import 'backup_errors.dart';
import 'backup_worker.dart';

/// One raw central-directory record of a backup archive.
///
/// Read from the raw list, never through a name map, so duplicate names are
/// visible (FORMAT.md section 9: `archive.find` silently merges them).
class BackupZipEntry {
  const BackupZipEntry({
    required this.name,
    required this.method,
    required this.flags,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.externalAttributes,
    this.dataLimit = 0,
  });

  final String name;
  final int method;
  final int flags;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int externalAttributes;

  /// Where the next entry (or the central directory) starts: this entry's
  /// header and data must end at or before it.
  final int dataLimit;

  BackupZipEntry _withDataLimit(int limit) => BackupZipEntry(
    name: name,
    method: method,
    flags: flags,
    crc32: crc32,
    compressedSize: compressedSize,
    uncompressedSize: uncompressedSize,
    localHeaderOffset: localHeaderOffset,
    externalAttributes: externalAttributes,
    dataLimit: limit,
  );

  bool get isDirectory => name.endsWith('/');

  /// The unix file type in the high word of the external attributes is a
  /// symlink (`0xA000`), whichever host wrote the entry.
  bool get isSymlink => ((externalAttributes >> 16) & 0xF000) == 0xA000;
}

/// The checked central directory of a backup archive.
class BackupZipDirectory {
  const BackupZipDirectory({
    required this.path,
    required this.fileLength,
    required this.centralDirectoryOffset,
    required this.entries,
  });

  final String path;
  final int fileLength;
  final int centralDirectoryOffset;
  final List<BackupZipEntry> entries;

  BackupZipEntry? find(String name) {
    for (final entry in entries) {
      if (entry.name == name) return entry;
    }
    return null;
  }
}

/// Streaming reader for `.echoleaf-backup` archives (zip and zip64).
///
/// Everything here is plain `dart:io` so it runs inside worker isolates. It
/// never loads a media entry whole: entries stream in bounded chunks, CRC-32
/// and size are checked while streaming (the `archive` package checks
/// neither), and a limit stops a stream as soon as it is passed.
abstract final class BackupZipReader {
  static const _sigLocal = 0x04034b50;
  static const _sigCentral = 0x02014b50;
  static const _sigEocd = 0x06054b50;
  static const _sigZip64Eocd = 0x06064b50;
  static const _sigZip64Locator = 0x07064b50;
  static const _chunk = 1 << 20;

  /// The central directory may hold this many records at most (5,000 books
  /// times 20 entries, 1,000 unknown entries, the manifest and settings).
  static const maxEntries = 5000 * 20 + 1000 + 2;
  static const maxCentralDirectoryBytes = 64 << 20;

  /// Opens and checks [file]'s central directory. Throws
  /// [BackupArchiveRefused] when the file is not a zip, is damaged, or holds
  /// an unsafe or duplicate name, a symlink, or too many entries.
  static Future<BackupZipDirectory> open(File file) async {
    final RandomAccessFile raf;
    try {
      raf = await file.open();
    } on FileSystemException {
      throw const BackupArchiveRefused();
    }
    try {
      return await _readDirectory(file.path, raf);
    } on BackupArchiveRefused {
      rethrow;
    } catch (_) {
      throw const BackupArchiveRefused();
    } finally {
      await raf.close();
    }
  }

  static Future<BackupZipDirectory> _readDirectory(
    String path,
    RandomAccessFile raf,
  ) async {
    final length = await raf.length();
    if (length < 22) throw const BackupArchiveRefused();
    final tailLength = length < 65557 ? length : 65557;
    await raf.setPosition(length - tailLength);
    final tail = await _readExactly(raf, tailLength);
    final tailData = ByteData.sublistView(tail);
    var eocd = -1;
    for (var i = tail.length - 22; i >= 0; i--) {
      if (tailData.getUint32(i, Endian.little) == _sigEocd &&
          i + 22 + tailData.getUint16(i + 20, Endian.little) == tail.length) {
        eocd = i;
        break;
      }
    }
    if (eocd < 0) throw const BackupArchiveRefused();
    final eocdAbsolute = length - tailLength + eocd;
    var entryCount = tailData.getUint16(eocd + 10, Endian.little);
    var cdSize = tailData.getUint32(eocd + 12, Endian.little);
    var cdOffset = tailData.getUint32(eocd + 16, Endian.little);

    // zip64: a locator 20 bytes before the end record.
    if (eocdAbsolute >= 20) {
      await raf.setPosition(eocdAbsolute - 20);
      final locator = ByteData.sublistView(await _readExactly(raf, 20));
      if (locator.getUint32(0, Endian.little) == _sigZip64Locator) {
        final zip64Offset = locator.getUint64(8, Endian.little);
        if (zip64Offset < 0 ||
            eocdAbsolute < 76 ||
            zip64Offset > eocdAbsolute - 76) {
          throw const BackupArchiveRefused();
        }
        await raf.setPosition(zip64Offset);
        final record = ByteData.sublistView(await _readExactly(raf, 56));
        if (record.getUint32(0, Endian.little) != _sigZip64Eocd) {
          throw const BackupArchiveRefused();
        }
        entryCount = record.getUint64(32, Endian.little);
        cdSize = record.getUint64(40, Endian.little);
        cdOffset = record.getUint64(48, Endian.little);
      }
    }
    if (entryCount < 0 ||
        entryCount > maxEntries ||
        cdSize < 0 ||
        cdSize > maxCentralDirectoryBytes ||
        cdOffset < 0 ||
        cdOffset > eocdAbsolute ||
        cdSize > eocdAbsolute - cdOffset) {
      throw const BackupArchiveRefused();
    }
    await raf.setPosition(cdOffset);
    final cd = await _readExactly(raf, cdSize);
    final data = ByteData.sublistView(cd);
    final entries = <BackupZipEntry>[];
    final seen = <String>{};
    var at = 0;
    for (var n = 0; n < entryCount; n++) {
      if (at + 46 > cd.length || data.getUint32(at, Endian.little) != _sigCentral) {
        throw const BackupArchiveRefused();
      }
      final flags = data.getUint16(at + 8, Endian.little);
      final method = data.getUint16(at + 10, Endian.little);
      final crc = data.getUint32(at + 16, Endian.little);
      var compressed = data.getUint32(at + 20, Endian.little);
      var uncompressed = data.getUint32(at + 24, Endian.little);
      final nameLength = data.getUint16(at + 28, Endian.little);
      final extraLength = data.getUint16(at + 30, Endian.little);
      final commentLength = data.getUint16(at + 32, Endian.little);
      final external = data.getUint32(at + 38, Endian.little);
      var offset = data.getUint32(at + 42, Endian.little);
      final nameStart = at + 46;
      final extraStart = nameStart + nameLength;
      final next = extraStart + extraLength + commentLength;
      if (next > cd.length) throw const BackupArchiveRefused();
      final rawName = Uint8List.sublistView(cd, nameStart, extraStart);
      final String name;
      try {
        name = utf8.decode(rawName);
      } on FormatException {
        throw const BackupArchiveRefused();
      }
      if (!isSafeEntryName(name)) throw const BackupArchiveRefused();
      if (!seen.add(_asciiLower(name))) throw const BackupArchiveRefused();

      // zip64 extra field: the 0xFFFFFFFF fields in this order.
      var e = extraStart;
      final extraEnd = extraStart + extraLength;
      while (e + 4 <= extraEnd) {
        final id = data.getUint16(e, Endian.little);
        final size = data.getUint16(e + 2, Endian.little);
        final body = e + 4;
        if (body + size > extraEnd) throw const BackupArchiveRefused();
        if (id == 0x0001) {
          var p = body;
          int take() {
            if (p + 8 > body + size) throw const BackupArchiveRefused();
            final value = data.getUint64(p, Endian.little);
            p += 8;
            return value;
          }

          if (uncompressed == 0xFFFFFFFF) uncompressed = take();
          if (compressed == 0xFFFFFFFF) compressed = take();
          if (offset == 0xFFFFFFFF) offset = take();
        }
        e = body + size;
      }
      if (uncompressed < 0 || compressed < 0 || offset < 0) {
        throw const BackupArchiveRefused();
      }
      final entry = BackupZipEntry(
        name: name,
        method: method,
        flags: flags,
        crc32: crc,
        compressedSize: compressed,
        uncompressedSize: uncompressed,
        localHeaderOffset: offset,
        externalAttributes: external,
      );
      if (entry.isSymlink) throw const BackupArchiveRefused();
      if (cdOffset < 30 || offset > cdOffset - 30) {
        throw const BackupArchiveRefused();
      }
      entries.add(entry);
      at = next;
    }
    // No two entries may share bytes: sorted by local header, each one's
    // real local header (signature, name and extra field) and compressed data
    // must end at or before the next entry (or the central directory) starts.
    final byOffset = List<BackupZipEntry>.of(entries)
      ..sort((a, b) => a.localHeaderOffset.compareTo(b.localHeaderOffset));
    final limits = <BackupZipEntry, int>{};
    for (var i = 0; i < byOffset.length; i++) {
      final e = byOffset[i];
      final next = i + 1 < byOffset.length
          ? byOffset[i + 1].localHeaderOffset
          : cdOffset;
      if (e.localHeaderOffset > next || next - e.localHeaderOffset < 30) {
        throw const BackupArchiveRefused();
      }
      await raf.setPosition(e.localHeaderOffset);
      final localHeader = ByteData.sublistView(await _readExactly(raf, 30));
      if (localHeader.getUint32(0, Endian.little) != _sigLocal) {
        throw const BackupArchiveRefused();
      }
      final localNameLength = localHeader.getUint16(26, Endian.little);
      final localExtraLength = localHeader.getUint16(28, Endian.little);
      final headerBytes = 30 + localNameLength + localExtraLength;
      if (headerBytes > next - e.localHeaderOffset) {
        throw const BackupArchiveRefused();
      }
      final dataStart = e.localHeaderOffset + headerBytes;
      if (e.compressedSize > next - dataStart) {
        throw const BackupArchiveRefused();
      }
      limits[e] = next;
    }
    return BackupZipDirectory(
      path: path,
      fileLength: length,
      centralDirectoryOffset: cdOffset,
      entries: List.unmodifiable([
        for (final e in entries) e._withDataLimit(limits[e]!),
      ]),
    );
  }

  static String _asciiLower(String value) {
    final units = value.codeUnits.toList(growable: false);
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (u >= 0x41 && u <= 0x5A) units[i] = u + 32;
    }
    return String.fromCharCodes(units);
  }

  static final _drive = RegExp(r'^[A-Za-z]:');

  /// FORMAT.md section 9: no absolute name, no `..` component, no backslash,
  /// no drive letter, no NUL or control character.
  static bool isSafeEntryName(String name) {
    if (name.isEmpty) return false;
    if (name.startsWith('/')) return false;
    if (name.contains('\\')) return false;
    if (_drive.hasMatch(name)) return false;
    for (final unit in name.codeUnits) {
      if (unit < 0x20 || unit == 0x7F) return false;
    }
    for (final part in name.split('/')) {
      if (part == '..') return false;
    }
    return true;
  }

  static Future<Uint8List> _readExactly(RandomAccessFile raf, int count) async {
    final bytes = await raf.read(count);
    if (bytes.length != count) throw const BackupArchiveRefused();
    return bytes;
  }

  /// Where [entry]'s data starts, after its local header, checked against
  /// the central directory.
  static Future<int> _dataStart(
    RandomAccessFile raf,
    BackupZipDirectory directory,
    BackupZipEntry entry,
  ) async {
    await raf.setPosition(entry.localHeaderOffset);
    final header = await raf.read(30);
    if (header.length != 30) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    final data = ByteData.sublistView(header);
    if (data.getUint32(0, Endian.little) != _sigLocal) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    final nameLength = data.getUint16(26, Endian.little);
    final extraLength = data.getUint16(28, Endian.little);
    final name = await raf.read(nameLength);
    if (name.length != nameLength || utf8.decode(name, allowMalformed: true) != entry.name) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    final headerBytes = 30 + nameLength + extraLength;
    final limit = entry.dataLimit > 0
        ? entry.dataLimit
        : directory.centralDirectoryOffset;
    if (entry.localHeaderOffset < 0 ||
        entry.localHeaderOffset > limit ||
        headerBytes > limit - entry.localHeaderOffset) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    final start = entry.localHeaderOffset + headerBytes;
    if (entry.compressedSize < 0 || entry.compressedSize > limit - start) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    return start;
  }

  /// Streams [entry]'s decompressed bytes to [sink], at most [limit] bytes,
  /// checking the size and CRC-32 against the central directory. Returns the
  /// byte count. Throws [BackupEntryFailed] for a damaged entry.
  static Future<int> _stream(
    RandomAccessFile raf,
    BackupZipDirectory directory,
    BackupZipEntry entry, {
    required int limit,
    required Future<void> Function(Uint8List chunk) sink,
    BackupWorkerContext? context,
  }) async {
    if (entry.flags & 0x1 != 0) {
      throw BackupEntryFailed(entry.name, 'encrypted');
    }
    if (entry.uncompressedSize > limit) {
      throw BackupEntryFailed(entry.name, 'too large');
    }
    if (entry.method != 0 && entry.method != 8) {
      throw BackupEntryFailed(entry.name, 'unsupported compression');
    }
    if (entry.method == 0 && entry.compressedSize != entry.uncompressedSize) {
      throw BackupEntryFailed(entry.name, 'damaged');
    }
    final start = await _dataStart(raf, directory, entry);
    await raf.setPosition(start);
    var remaining = entry.compressedSize;
    var produced = 0;
    var crc = 0;
    Future<void> emit(List<int> bytes) async {
      if (bytes.isEmpty) return;
      produced += bytes.length;
      if (produced > entry.uncompressedSize || produced > limit) {
        throw BackupEntryFailed(entry.name, 'size does not match');
      }
      crc = getCrc32(bytes, crc);
      await sink(bytes is Uint8List ? bytes : Uint8List.fromList(bytes));
    }

    final inflater = entry.method == 8
        ? RawZLibFilter.inflateFilter(raw: true)
        : null;
    while (remaining > 0) {
      context?.throwIfCancelled();
      final take = remaining < _chunk ? remaining : _chunk;
      final chunk = await raf.read(take);
      if (chunk.isEmpty) throw BackupEntryFailed(entry.name, 'damaged');
      remaining -= chunk.length;
      if (inflater == null) {
        await emit(chunk);
      } else {
        try {
          inflater.process(chunk, 0, chunk.length);
          for (
            var out = inflater.processed(flush: false);
            out != null;
            out = inflater.processed(flush: false)
          ) {
            await emit(out);
          }
        } on FormatException {
          throw BackupEntryFailed(entry.name, 'damaged');
        }
      }
      context?.progress(chunk.length);
    }
    if (inflater != null) {
      try {
        for (
          var out = inflater.processed(end: true);
          out != null;
          out = inflater.processed(end: true)
        ) {
          await emit(out);
        }
      } on FormatException {
        throw BackupEntryFailed(entry.name, 'damaged');
      }
    }
    if (produced != entry.uncompressedSize) {
      throw BackupEntryFailed(entry.name, 'size does not match');
    }
    if ((crc & 0xFFFFFFFF) != entry.crc32) {
      throw BackupEntryFailed(entry.name, 'checksum does not match');
    }
    return produced;
  }

  /// Reads a small entry whole (JSON), at most [limit] bytes decompressed.
  static Future<Uint8List> readBytes(
    BackupZipDirectory directory,
    BackupZipEntry entry, {
    required int limit,
  }) async {
    final raf = await File(directory.path).open();
    try {
      final builder = BytesBuilder(copy: false);
      await _stream(
        raf,
        directory,
        entry,
        limit: limit,
        sink: (chunk) async => builder.add(chunk),
      );
      return builder.takeBytes();
    } on BackupEntryFailed {
      rethrow;
    } on BackupCancelled {
      rethrow;
    } catch (_) {
      throw BackupEntryFailed(entry.name, 'damaged');
    } finally {
      await raf.close();
    }
  }

  /// Streams [entry] into [destination] (created or truncated), hashing as
  /// it goes. Deletes [destination] when anything fails. Returns the SHA-256
  /// and the byte count.
  static Future<({String sha256, int bytes})> extractTo(
    BackupZipDirectory directory,
    BackupZipEntry entry,
    File destination, {
    required int limit,
    BackupWorkerContext? context,
  }) async {
    final raf = await File(directory.path).open();
    RandomAccessFile? out;
    late Digest digest;
    final hash = sha256.startChunkedConversion(
      _DigestSink((value) => digest = value),
    );
    var ok = false;
    try {
      out = await destination.open(mode: FileMode.write);
      final target = out;
      final bytes = await _stream(
        raf,
        directory,
        entry,
        limit: limit,
        context: context,
        sink: (chunk) async {
          hash.add(chunk);
          await target.writeFrom(chunk);
        },
      );
      hash.close();
      await out.flush();
      ok = true;
      return (sha256: digest.toString(), bytes: bytes);
    } on BackupEntryFailed {
      rethrow;
    } on BackupCancelled {
      rethrow;
    } on FileSystemException {
      rethrow;
    } catch (_) {
      throw BackupEntryFailed(entry.name, 'damaged');
    } finally {
      await raf.close();
      await out?.close();
      if (!ok) {
        try {
          if (await destination.exists()) await destination.delete();
        } catch (_) {}
      }
    }
  }
}

class _DigestSink implements Sink<Digest> {
  _DigestSink(this.onDigest);

  final void Function(Digest) onDigest;

  @override
  void add(Digest value) => onDigest(value);

  @override
  void close() {}
}
