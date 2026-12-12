import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:crypto/crypto.dart';

import 'backup_errors.dart' show BackupSourceChanged;
import 'backup_worker.dart';

class _Record {
  _Record({
    required this.name,
    required this.method,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.offset,
  });

  final List<int> name;
  final int method;
  int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int offset;
}

/// What streaming a file into the archive measured.
typedef StreamedFile = ({String sha256, int bytes});

/// Streaming writer for `.echoleaf-backup` archives.
///
/// JSON entries are Deflate (small, compressed in memory), media and ebook
/// entries Stored and streamed in bounded chunks with their CRC-32 and
/// SHA-256 computed on the way. zip64 records are written as soon as a
/// size or an offset needs them, so archives above 4 GiB work.
///
/// Media streaming ([addFile]) runs on a [BackupWorkerContext] inside a
/// worker isolate: the writer itself is plain `dart:io`.
class BackupZipWriter {
  BackupZipWriter._(this._raf, this._dosTime, this._dosDate, this._forceZip64);

  final RandomAccessFile _raf;
  final int _dosTime;
  final int _dosDate;
  final bool _forceZip64;
  final List<_Record> _records = [];
  int _position = 0;
  bool _closed = false;

  static const _chunk = 4 << 20;
  static const _max32 = 0xFFFFFFFF;

  /// Creates (or truncates) [file]. [forceZip64] writes zip64 records for
  /// every entry, so tests can read the zip64 path without 4 GiB of data.
  static Future<BackupZipWriter> create(
    File file, {
    DateTime? modified,
    bool forceZip64 = false,
  }) async {
    final raf = await file.open(mode: FileMode.write);
    final t = (modified ?? DateTime.now()).toLocal();
    final year = t.year < 1980 ? 1980 : (t.year > 2107 ? 2107 : t.year);
    final time = (t.hour << 11) | (t.minute << 5) | (t.second ~/ 2);
    final date = ((year - 1980) << 9) | (t.month << 5) | t.day;
    return BackupZipWriter._(raf, time, date, forceZip64);
  }

  int get position => _position;

  Future<void> _write(List<int> bytes) async {
    await _raf.writeFrom(bytes);
    _position += bytes.length;
  }

  Uint8List _localHeader({
    required List<int> name,
    required int method,
    required int crc,
    required int size,
    required int compressedSize,
  }) {
    final zip64 = _forceZip64 || size >= _max32 || compressedSize >= _max32;
    final extra = zip64 ? 20 : 0;
    final b = ByteData(30 + name.length + extra);
    b.setUint32(0, 0x04034b50, Endian.little);
    b.setUint16(4, zip64 ? 45 : 20, Endian.little);
    b.setUint16(6, 0x0800, Endian.little); // UTF-8 names
    b.setUint16(8, method, Endian.little);
    b.setUint16(10, _dosTime, Endian.little);
    b.setUint16(12, _dosDate, Endian.little);
    b.setUint32(14, crc, Endian.little);
    b.setUint32(18, zip64 ? _max32 : compressedSize, Endian.little);
    b.setUint32(22, zip64 ? _max32 : size, Endian.little);
    b.setUint16(26, name.length, Endian.little);
    b.setUint16(28, extra, Endian.little);
    final out = b.buffer.asUint8List();
    out.setRange(30, 30 + name.length, name);
    if (zip64) {
      final e = 30 + name.length;
      b.setUint16(e, 0x0001, Endian.little);
      b.setUint16(e + 2, 16, Endian.little);
      b.setUint64(e + 4, size, Endian.little);
      b.setUint64(e + 12, compressedSize, Endian.little);
    }
    return out;
  }

  /// Adds a small entry from memory. JSON is Deflate, anything else Stored.
  Future<void> addBytes(String name, List<int> data, {bool deflate = true}) async {
    _checkOpen();
    final encodedName = utf8.encode(name);
    final crc = getCrc32(data) & 0xFFFFFFFF;
    final body = deflate
        ? ZLibCodec(raw: true, level: 6).encode(data)
        : data;
    final method = deflate ? 8 : 0;
    final offset = _position;
    await _write(_localHeader(
      name: encodedName,
      method: method,
      crc: crc,
      size: data.length,
      compressedSize: body.length,
    ));
    await _write(body);
    _records.add(_Record(
      name: encodedName,
      method: method,
      crc32: crc,
      compressedSize: body.length,
      uncompressedSize: data.length,
      offset: offset,
    ));
  }

  /// Streams [source] in as a Stored entry. [expectedBytes] is its size when
  /// the backup was planned: a file that changes size meanwhile fails with
  /// [BackupSourceChanged]. Checks [context] for Cancel between chunks.
  Future<StreamedFile> addFile(
    String name,
    File source, {
    required int expectedBytes,
    BackupWorkerContext? context,
  }) async {
    _checkOpen();
    final encodedName = utf8.encode(name);
    final offset = _position;
    final header = _localHeader(
      name: encodedName,
      method: 0,
      crc: 0,
      size: expectedBytes,
      compressedSize: expectedBytes,
    );
    await _write(header);
    final input = await source.open();
    late Digest digest;
    final hash = sha256.startChunkedConversion(
      _DigestSink((value) => digest = value),
    );
    var crc = 0;
    var copied = 0;
    try {
      final buffer = Uint8List(_chunk);
      while (true) {
        context?.throwIfCancelled();
        final read = await input.readInto(buffer);
        if (read == 0) break;
        copied += read;
        if (copied > expectedBytes) throw BackupSourceChanged(source.path);
        final view = Uint8List.sublistView(buffer, 0, read);
        crc = getCrc32(view, crc);
        hash.add(view);
        await _write(view);
        context?.progress(read);
      }
    } finally {
      await input.close();
    }
    if (copied != expectedBytes) throw BackupSourceChanged(source.path);
    hash.close();
    crc &= 0xFFFFFFFF;
    // Patch the CRC into the local header, then return to the end.
    await _raf.setPosition(offset + 14);
    final crcBytes = ByteData(4)..setUint32(0, crc, Endian.little);
    await _raf.writeFrom(crcBytes.buffer.asUint8List());
    await _raf.setPosition(_position);
    _records.add(_Record(
      name: encodedName,
      method: 0,
      crc32: crc,
      compressedSize: expectedBytes,
      uncompressedSize: expectedBytes,
      offset: offset,
    ));
    return (sha256: digest.toString(), bytes: copied);
  }

  void _checkOpen() {
    if (_closed) throw StateError('The backup archive is already closed.');
  }

  /// Writes the central directory and end records and closes the file.
  Future<void> finish() async {
    _checkOpen();
    final cdOffset = _position;
    final cd = BytesBuilder(copy: false);
    var needsZip64 = _forceZip64 || _records.length >= 0xFFFF;
    for (final r in _records) {
      // Only the fields that overflow go to the zip64 extra, so an entry
      // whose sizes fit keeps them in the record (and its local header,
      // which then has no zip64 extra, agrees with it).
      final sizesBig = _forceZip64 ||
          r.uncompressedSize >= _max32 ||
          r.compressedSize >= _max32;
      final offsetBig = _forceZip64 || r.offset >= _max32;
      final big = sizesBig || offsetBig;
      needsZip64 |= big;
      final fields = BytesBuilder();
      void u64(int value) => fields.add(
        (ByteData(8)..setUint64(0, value, Endian.little)).buffer.asUint8List(),
      );
      if (sizesBig) {
        u64(r.uncompressedSize);
        u64(r.compressedSize);
      }
      if (offsetBig) u64(r.offset);
      final extraBody = fields.takeBytes();
      final extraLength = big ? 4 + extraBody.length : 0;
      final b = ByteData(46 + r.name.length + extraLength);
      b.setUint32(0, 0x02014b50, Endian.little);
      b.setUint16(4, (3 << 8) | (big ? 45 : 20), Endian.little);
      b.setUint16(6, big ? 45 : 20, Endian.little);
      b.setUint16(8, 0x0800, Endian.little);
      b.setUint16(10, r.method, Endian.little);
      b.setUint16(12, _dosTime, Endian.little);
      b.setUint16(14, _dosDate, Endian.little);
      b.setUint32(16, r.crc32, Endian.little);
      b.setUint32(20, sizesBig ? _max32 : r.compressedSize, Endian.little);
      b.setUint32(24, sizesBig ? _max32 : r.uncompressedSize, Endian.little);
      b.setUint16(28, r.name.length, Endian.little);
      b.setUint16(30, extraLength, Endian.little);
      b.setUint16(32, 0, Endian.little);
      b.setUint16(34, 0, Endian.little);
      b.setUint16(36, 0, Endian.little);
      b.setUint32(38, (0x8000 | 0x1A4) << 16, Endian.little); // regular, 0644
      b.setUint32(42, offsetBig ? _max32 : r.offset, Endian.little);
      final out = b.buffer.asUint8List();
      out.setRange(46, 46 + r.name.length, r.name);
      if (big) {
        final e = 46 + r.name.length;
        b.setUint16(e, 0x0001, Endian.little);
        b.setUint16(e + 2, extraBody.length, Endian.little);
        out.setRange(e + 4, e + 4 + extraBody.length, extraBody);
      }
      cd.add(out);
    }
    final cdBytes = cd.takeBytes();
    await _write(cdBytes);
    final cdSize = cdBytes.length;
    needsZip64 |= cdOffset >= _max32 || cdSize >= _max32;
    if (needsZip64) {
      final zip64Offset = _position;
      final record = ByteData(56)
        ..setUint32(0, 0x06064b50, Endian.little)
        ..setUint64(4, 44, Endian.little)
        ..setUint16(12, (3 << 8) | 45, Endian.little)
        ..setUint16(14, 45, Endian.little)
        ..setUint32(16, 0, Endian.little)
        ..setUint32(20, 0, Endian.little)
        ..setUint64(24, _records.length, Endian.little)
        ..setUint64(32, _records.length, Endian.little)
        ..setUint64(40, cdSize, Endian.little)
        ..setUint64(48, cdOffset, Endian.little);
      await _write(record.buffer.asUint8List());
      final locator = ByteData(20)
        ..setUint32(0, 0x07064b50, Endian.little)
        ..setUint32(4, 0, Endian.little)
        ..setUint64(8, zip64Offset, Endian.little)
        ..setUint32(16, 1, Endian.little);
      await _write(locator.buffer.asUint8List());
    }
    final count = needsZip64 ? 0xFFFF : _records.length;
    final end = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(4, 0, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, count, Endian.little)
      ..setUint16(10, count, Endian.little)
      ..setUint32(12, needsZip64 ? _max32 : cdSize, Endian.little)
      ..setUint32(16, needsZip64 ? _max32 : cdOffset, Endian.little)
      ..setUint16(20, 0, Endian.little);
    await _write(end.buffer.asUint8List());
    await _raf.flush();
    await _raf.close();
    _closed = true;
  }

  /// Closes the file without finishing it. The caller deletes it.
  Future<void> abort() async {
    if (_closed) return;
    _closed = true;
    try {
      await _raf.close();
    } catch (_) {}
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
