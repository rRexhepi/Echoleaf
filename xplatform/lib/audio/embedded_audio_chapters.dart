import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Reads embedded chapter markers from an MP4/M4B container using bounded,
/// seekable file reads (skipping `mdat` payloads and non-chapter track tables).
///
/// Supports:
/// - QuickTime / 3GPP chapter tracks (`tref`/`chap` -> `text`, `sbtl`, or
///   `subt` handler with `text`/`tx3g` sample entries, using `stts`, `stsz`,
///   `stsc`, `stco`/`co64`, and `elst`).
/// - Nero chapter lists (`moov`/`udta`/`chpl`, versions 0 and 1).
///
/// When both are present, a valid QuickTime chapter track takes precedence to
/// match Apple `CarPlayChapters`. Returns an empty list for unrecognized,
/// missing, or malformed files.
///
/// Intentional bounds: at most [_maxBoxes] boxes are walked, at most
/// [_maxChapters] chapters are extracted, sample tables and `chpl` payloads
/// are capped at [_maxTableBytes] / [_maxChplBytes], and individual chapter
/// text payloads are capped at [_maxTitleBytes]. Upper-bound filtering against
/// audio duration is intentionally left to the caller/loader.
Future<List<({String title, double startSeconds})>> readEmbeddedAudioChapters(
  File file,
) async {
  RandomAccessFile? raf;
  try {
    final fileLength = await file.length();
    if (fileLength < 8) return const [];

    raf = await file.open(mode: FileMode.read);
    final firstBox = await _readBoxHeader(raf, 0, fileLength);
    if (firstBox == null) return const [];

    var offset = 0;
    _BoxSpan? prefetchedBox;
    if (_topLevelBoxTypes.contains(firstBox.type)) {
      prefetchedBox = firstBox;
    } else if (firstBox.type == 'uuid' && firstBox.payloadLength >= 16) {
      // Allow a standards-valid leading UUID box (16-byte usertype) only when
      // immediately followed by a recognized top-level ISO-BMFF box.
      final nextBox = await _readBoxHeader(raf, firstBox.end, fileLength);
      if (nextBox == null || !_topLevelBoxTypes.contains(nextBox.type)) {
        return const [];
      }
      offset = firstBox.end;
      prefetchedBox = nextBox;
    } else {
      return const [];
    }

    final budget = _BoxBudget();
    while (offset + 8 <= fileLength && budget.consume()) {
      final box = prefetchedBox ?? await _readBoxHeader(raf, offset, fileLength);
      prefetchedBox = null;
      if (box == null) break;

      if (box.type == 'moov') {
        final chapters = await _parseMoov(
          raf,
          moov: box,
          fileLength: fileLength,
          budget: budget,
        );
        if (chapters.isNotEmpty) return chapters;
      }
      if (box.end <= offset) break;
      offset = box.end;
    }
    return const [];
  } catch (_) {
    return const [];
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

const _topLevelBoxTypes = {
  'ftyp',
  'moov',
  'mdat',
  'free',
  'skip',
  'wide',
  'meta',
  'moof',
  'pdin',
  'styp',
  'pnot',
};
const _textHandlerTypes = {'text', 'sbtl', 'subt'};
const _textSampleEntryTypes = {'text', 'tx3g'};

/// Intentional traversal and allocation bounds for untrusted/large containers.
const int _maxBoxes = 1024;
const int _maxChapters = 2000;
const int _maxChplBytes = 256 * 1024;
const int _maxTableBytes = 128 * 1024;
const int _maxTitleBytes = 4096;
const int _maxInt64 = 0x7FFFFFFFFFFFFFFF;

class _BoxBudget {
  int visited = 0;

  bool consume() {
    if (visited >= _maxBoxes) return false;
    visited++;
    return true;
  }
}

class _BoxSpan {
  final String type;
  final int payloadStart;
  final int end;
  const _BoxSpan(this.type, this.payloadStart, this.end);
  int get payloadLength => end - payloadStart;
}

class _TrackInfo {
  int? trackId;
  int mediaTimescale = 0;
  String? handlerType;
  final List<String> sampleEntryTypes = [];
  final List<int> chapTrackIds = [];
  _BoxSpan? elst, stts, stsz, stsc, stco, co64;

  bool get isTextChapterCandidate {
    if (mediaTimescale <= 0 || handlerType == 'vide' || handlerType == 'soun') {
      return false;
    }
    final hasTextEntry = sampleEntryTypes.any(_textSampleEntryTypes.contains);
    if (sampleEntryTypes.isNotEmpty && !hasTextEntry) return false;
    if (handlerType != null && !_textHandlerTypes.contains(handlerType)) {
      return false;
    }
    return hasTextEntry || _textHandlerTypes.contains(handlerType);
  }
}

Future<List<({String title, double startSeconds})>> _parseMoov(
  RandomAccessFile raf, {
  required _BoxSpan moov,
  required int fileLength,
  required _BoxBudget budget,
}) async {
  var movieTimescale = 0;
  _BoxSpan? chplSpan;
  final tracksById = <int, _TrackInfo>{};
  final referencedChapterIds = <int>[];
  final seenRefIds = <int>{};

  await _walkChildren(raf, moov.payloadStart, moov.end, budget, (box) async {
    switch (box.type) {
      case 'mvhd':
        movieTimescale = await _readV01Uint32(raf, box) ?? 0;
      case 'udta':
        await _walkChildren(raf, box.payloadStart, box.end, budget, (c) async {
          if (c.type == 'chpl') chplSpan ??= c;
        });
      case 'trak':
        final track = await _scanTrack(raf, box, budget);
        if (track.trackId != null) {
          tracksById.putIfAbsent(track.trackId!, () => track);
        }
        for (final id in track.chapTrackIds) {
          if (seenRefIds.add(id)) referencedChapterIds.add(id);
        }
    }
  });

  for (final chapId in referencedChapterIds) {
    final track = tracksById[chapId];
    if (track == null || !track.isTextChapterCandidate) continue;
    final chapters = await _parseQuickTimeChapterTrack(
      raf,
      track: track,
      movieTimescale: movieTimescale,
      fileLength: fileLength,
    );
    if (chapters.isNotEmpty) return chapters;
  }

  return chplSpan != null ? _parseNeroChpl(raf, chplSpan!) : const [];
}

Future<_TrackInfo> _scanTrack(
  RandomAccessFile raf,
  _BoxSpan trak,
  _BoxBudget budget,
) async {
  final info = _TrackInfo();
  await _walkChildren(raf, trak.payloadStart, trak.end, budget, (box) async {
    switch (box.type) {
      case 'tkhd':
        info.trackId = await _readV01Uint32(raf, box);
      case 'tref':
        await _walkChildren(raf, box.payloadStart, box.end, budget, (ref) async {
          if (ref.type != 'chap') return;
          final data = await _readExact(
            raf,
            ref.payloadStart,
            math.min(ref.payloadLength, 64),
          );
          final view = ByteData.sublistView(data);
          for (var i = 0; i + 4 <= data.length; i += 4) {
            info.chapTrackIds.add(view.getUint32(i, Endian.big));
          }
        });
      case 'edts':
        await _walkChildren(raf, box.payloadStart, box.end, budget, (c) async {
          if (c.type == 'elst') info.elst ??= c;
        });
      case 'mdia':
        await _walkChildren(raf, box.payloadStart, box.end, budget, (m) async {
          switch (m.type) {
            case 'mdhd':
              info.mediaTimescale = await _readV01Uint32(raf, m) ?? 0;
            case 'hdlr':
              if (m.payloadLength >= 12) {
                final h = await _readExact(raf, m.payloadStart, 12);
                if (h.length >= 12) info.handlerType = _fourCC(h, 8);
              }
            case 'minf':
              await _walkChildren(raf, m.payloadStart, m.end, budget, (c) async {
                if (c.type != 'stbl') return;
                await _walkChildren(raf, c.payloadStart, c.end, budget, (s) async {
                  switch (s.type) {
                    case 'stsd':
                      info.sampleEntryTypes.addAll(
                        await _readStsdEntryTypes(raf, s, budget),
                      );
                    case 'stts':
                      info.stts ??= s;
                    case 'stsz':
                      info.stsz ??= s;
                    case 'stsc':
                      info.stsc ??= s;
                    case 'stco':
                      info.stco ??= s;
                    case 'co64':
                      info.co64 ??= s;
                  }
                });
              });
          }
        });
    }
  });
  return info;
}

Future<List<({String title, double startSeconds})>> _parseQuickTimeChapterTrack(
  RandomAccessFile raf, {
  required _TrackInfo track,
  required int movieTimescale,
  required int fileLength,
}) async {
  final sttsSpan = track.stts;
  final stszSpan = track.stsz;
  final stscSpan = track.stsc;
  final chunkSpan = track.co64 ?? track.stco;
  if (sttsSpan == null || stszSpan == null || stscSpan == null || chunkSpan == null) {
    return const [];
  }

  final sampleSizes = await _readStsz(raf, stszSpan);
  if (sampleSizes.isEmpty) return const [];
  final startTicks = await _readStts(raf, sttsSpan, sampleSizes.length);
  final targetCount = math.min(sampleSizes.length, startTicks.length);
  if (targetCount == 0) return const [];

  final chunkOffsets = await _readChunkOffsets(raf, chunkSpan, is64: track.co64 != null);
  final stscEntries = await _readStsc(raf, stscSpan);
  if (chunkOffsets.isEmpty || stscEntries.isEmpty) return const [];

  final editOffset = track.elst != null
      ? await _readEditOffsetSeconds(
          raf,
          track.elst!,
          movieTimescale: movieTimescale,
          mediaTimescale: track.mediaTimescale,
        )
      : 0.0;

  final candidates = <({String title, double startSeconds})>[];
  var validSamples = 0;
  var sampleIndex = 0;

  for (var i = 0; i < stscEntries.length && sampleIndex < targetCount; i++) {
    final entry = stscEntries[i];
    if (entry.firstChunk < 1 || entry.samplesPerChunk < 1) break;
    if (i > 0 && entry.firstChunk <= stscEntries[i - 1].firstChunk) break;

    final nextFirst = i + 1 < stscEntries.length
        ? stscEntries[i + 1].firstChunk
        : chunkOffsets.length + 1;
    final lastChunk = math.min(nextFirst, chunkOffsets.length + 1);

    for (var chunk = entry.firstChunk;
        chunk < lastChunk && sampleIndex < targetCount;
        chunk++) {
      var sampleOffset = chunkOffsets[chunk - 1];
      for (var s = 0; s < entry.samplesPerChunk && sampleIndex < targetCount; s++) {
        final sampleSize = sampleSizes[sampleIndex];
        final ticks = startTicks[sampleIndex];
        sampleIndex++;

        if (sampleOffset < 0 ||
            sampleOffset > fileLength ||
            sampleSize < 0 ||
            sampleSize > fileLength - sampleOffset) {
          sampleIndex += entry.samplesPerChunk - s - 1;
          break;
        }

        if (sampleSize >= 2) {
          final raw = await _readExact(
            raf,
            sampleOffset,
            math.min(sampleSize, _maxTitleBytes + 2),
          );
          if (raw.length >= 2) {
            final textLen = (raw[0] << 8) | raw[1];
            if (textLen <= sampleSize - 2) {
              final sliceLen = math.min(textLen, raw.length - 2);
              final title = _decodeChapterText(
                Uint8List.sublistView(raw, 2, 2 + sliceLen),
              );
              validSamples++;
              candidates.add((
                title: title,
                startSeconds: (ticks / track.mediaTimescale) + editOffset,
              ));
            }
          }
        }
        sampleOffset += sampleSize;
      }
    }
  }

  return validSamples > 0
      ? _normalizeChapters(candidates, carryActiveBeforeZero: editOffset < 0)
      : const [];
}

Future<List<({String title, double startSeconds})>> _parseNeroChpl(
  RandomAccessFile raf,
  _BoxSpan span,
) async {
  if (span.payloadLength < 5) return const [];
  final bytes = await _readExact(
    raf,
    span.payloadStart,
    math.min(span.payloadLength, _maxChplBytes),
  );
  if (bytes.length < 5) return const [];

  final view = ByteData.sublistView(bytes);
  final version = bytes[0];
  int chapterCount;
  int cursor;

  if (version == 0) {
    chapterCount = bytes[4];
    cursor = 5;
  } else if (version == 1) {
    if (bytes.length < 9) return const [];
    // Version 1 reserves 4 bytes after version/flags before the uint8 count.
    chapterCount = bytes[8];
    cursor = 9;
  } else {
    return const [];
  }

  final targetCount = math.min(chapterCount, _maxChapters);
  final candidates = <({String title, double startSeconds})>[];
  for (var i = 0; i < targetCount; i++) {
    if (cursor + 9 > bytes.length) break;
    final rawStart = _readUint64(view, cursor);
    final titleLen = bytes[cursor + 8];
    cursor += 9;
    if (cursor + titleLen > bytes.length) break;

    final titleBytes = Uint8List.sublistView(bytes, cursor, cursor + titleLen);
    cursor += titleLen;
    if (rawStart == null) continue;
    candidates.add((
      title: _decodeChapterText(titleBytes),
      startSeconds: rawStart / 10000000.0,
    ));
  }
  return _normalizeChapters(candidates);
}

List<({String title, double startSeconds})> _normalizeChapters(
  List<({String title, double startSeconds})> raw, {
  bool carryActiveBeforeZero = false,
}) {
  final valid = <({int index, String title, double startSeconds})>[];
  ({int index, String title, double startSeconds})? latestBeforeZero;
  var hasZero = false;

  for (var i = 0; i < raw.length; i++) {
    final c = raw[i];
    if (!c.startSeconds.isFinite) continue;
    if (c.startSeconds < 0) {
      if (carryActiveBeforeZero &&
          (latestBeforeZero == null ||
              c.startSeconds >= latestBeforeZero.startSeconds)) {
        latestBeforeZero = (index: i, title: c.title, startSeconds: c.startSeconds);
      }
      continue;
    }
    final start = c.startSeconds == 0 ? 0.0 : c.startSeconds;
    if (start == 0.0) hasZero = true;
    valid.add((index: i, title: c.title, startSeconds: start));
  }

  // When an elst media_time trim shifts earlier chapters below 0 s, keep the
  // latest chapter in effect at playback time 0 unless one already starts at 0.
  if (carryActiveBeforeZero && !hasZero && latestBeforeZero != null) {
    valid.add((
      index: latestBeforeZero.index,
      title: latestBeforeZero.title,
      startSeconds: 0.0,
    ));
  }
  if (valid.isEmpty) return const [];

  valid.sort((a, b) {
    final cmp = a.startSeconds.compareTo(b.startSeconds);
    return cmp != 0 ? cmp : a.index.compareTo(b.index);
  });

  final seenStarts = <double>{};
  final result = <({String title, double startSeconds})>[];
  for (final c in valid) {
    if (!seenStarts.add(c.startSeconds)) continue;
    final title = c.title.isEmpty ? 'Chapter ${result.length + 1}' : c.title;
    result.add((title: title, startSeconds: c.startSeconds));
  }
  return result;
}

String _decodeChapterText(Uint8List bytes) {
  if (bytes.isEmpty) return '';
  String decoded;
  if (bytes.length >= 2 &&
      ((bytes[0] == 0xFE && bytes[1] == 0xFF) ||
          (bytes[0] == 0xFF && bytes[1] == 0xFE))) {
    final bigEndian = bytes[0] == 0xFE;
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(
        bigEndian
            ? ((bytes[i] << 8) | bytes[i + 1])
            : (bytes[i] | (bytes[i + 1] << 8)),
      );
    }
    decoded = String.fromCharCodes(units);
  } else {
    final slice = (bytes.length >= 3 &&
            bytes[0] == 0xEF &&
            bytes[1] == 0xBB &&
            bytes[2] == 0xBF)
        ? Uint8List.sublistView(bytes, 3)
        : bytes;
    try {
      decoded = utf8.decode(slice);
    } on FormatException {
      decoded = latin1.decode(slice);
    }
  }
  return decoded.replaceAll('\u0000', '').trim();
}

/// Reads the uint32 field at payload offset 12 (v0) or 20 (v1), which holds
/// `timescale` in `mvhd`/`mdhd` and `track_ID` in `tkhd`.
Future<int?> _readV01Uint32(RandomAccessFile raf, _BoxSpan span) async {
  if (span.payloadLength < 16) return null;
  final head = await _readExact(
    raf,
    span.payloadStart,
    math.min(span.payloadLength, 24),
  );
  if (head.length < 16) return null;
  final view = ByteData.sublistView(head);
  return switch (head[0]) {
    0 => view.getUint32(12, Endian.big),
    1 when head.length >= 24 => view.getUint32(20, Endian.big),
    _ => null,
  };
}

Future<List<String>> _readStsdEntryTypes(
  RandomAccessFile raf,
  _BoxSpan span,
  _BoxBudget budget,
) async {
  if (span.payloadLength < 8) return const [];
  final head = await _readExact(raf, span.payloadStart, 8);
  if (head.length < 8) return const [];
  final capped = math.min(ByteData.sublistView(head).getUint32(4, Endian.big), 8);

  final types = <String>[];
  var offset = span.payloadStart + 8;
  for (var i = 0; i < capped && offset + 8 <= span.end; i++) {
    if (!budget.consume()) break;
    final entry = await _readBoxHeader(raf, offset, span.end);
    if (entry == null) break;
    types.add(entry.type);
    if (entry.end <= offset) break;
    offset = entry.end;
  }
  return types;
}

Future<Uint8List?> _readTablePayload(
  RandomAccessFile raf,
  _BoxSpan span, {
  required int entrySize,
  int maxEntriesCap = _maxTableBytes,
}) async {
  if (span.payloadLength < 8) return null;
  final head = await _readExact(raf, span.payloadStart, 8);
  if (head.length < 8) return null;
  final declared = ByteData.sublistView(head).getUint32(4, Endian.big);
  final available = (span.payloadLength - 8) ~/ entrySize;
  final count = math.min(
    math.min(declared, available),
    math.min(maxEntriesCap, _maxTableBytes ~/ entrySize),
  );
  if (count <= 0) return null;
  return _readExact(raf, span.payloadStart + 8, count * entrySize);
}

Future<List<int>> _readStsz(RandomAccessFile raf, _BoxSpan span) async {
  if (span.payloadLength < 12) return const [];
  final head = await _readExact(raf, span.payloadStart, 12);
  if (head.length < 12) return const [];
  final view = ByteData.sublistView(head);
  final uniformSize = view.getUint32(4, Endian.big);
  final sampleCount = view.getUint32(8, Endian.big);
  if (sampleCount == 0) return const [];

  final capped = math.min(sampleCount, _maxChapters);
  if (uniformSize > 0) return List<int>.filled(capped, uniformSize);

  final count = math.min(capped, (span.payloadLength - 12) ~/ 4);
  if (count <= 0) return const [];
  final data = await _readExact(raf, span.payloadStart + 12, count * 4);
  final dv = ByteData.sublistView(data);
  return List<int>.generate(data.length ~/ 4, (i) => dv.getUint32(i * 4, Endian.big));
}

Future<List<int>> _readStts(
  RandomAccessFile raf,
  _BoxSpan span,
  int targetSampleCount,
) async {
  final data = await _readTablePayload(raf, span, entrySize: 8);
  if (data == null) return const [];
  final view = ByteData.sublistView(data);
  final startTicks = <int>[];
  var currentTick = 0;

  for (var i = 0; i + 8 <= data.length && startTicks.length < targetSampleCount; i += 8) {
    final runCount = view.getUint32(i, Endian.big);
    final delta = view.getUint32(i + 4, Endian.big);
    for (var j = 0; j < runCount && startTicks.length < targetSampleCount; j++) {
      startTicks.add(currentTick);
      if (delta > _maxInt64 - currentTick) return startTicks;
      currentTick += delta;
    }
  }
  return startTicks;
}

Future<List<({int firstChunk, int samplesPerChunk})>> _readStsc(
  RandomAccessFile raf,
  _BoxSpan span,
) async {
  final data = await _readTablePayload(raf, span, entrySize: 12);
  if (data == null) return const [];
  final view = ByteData.sublistView(data);
  return List.generate(
    data.length ~/ 12,
    (i) => (
      firstChunk: view.getUint32(i * 12, Endian.big),
      samplesPerChunk: view.getUint32(i * 12 + 4, Endian.big),
    ),
  );
}

Future<List<int>> _readChunkOffsets(
  RandomAccessFile raf,
  _BoxSpan span, {
  required bool is64,
}) async {
  final entrySize = is64 ? 8 : 4;
  final data = await _readTablePayload(raf, span, entrySize: entrySize);
  if (data == null) return const [];
  final view = ByteData.sublistView(data);
  final offsets = <int>[];
  for (var i = 0; i + entrySize <= data.length; i += entrySize) {
    final off = is64 ? _readUint64(view, i) : view.getUint32(i, Endian.big);
    if (off == null) break;
    offsets.add(off);
  }
  return offsets;
}

Future<double> _readEditOffsetSeconds(
  RandomAccessFile raf,
  _BoxSpan span, {
  required int movieTimescale,
  required int mediaTimescale,
}) async {
  if (span.payloadLength < 8 || mediaTimescale <= 0) return 0.0;
  final head = await _readExact(raf, span.payloadStart, 8);
  if (head.length < 8) return 0.0;
  final version = head[0];
  final entrySize = version == 0 ? 12 : (version == 1 ? 20 : 0);
  if (entrySize == 0) return 0.0;

  final data = await _readTablePayload(
    raf,
    span,
    entrySize: entrySize,
    maxEntriesCap: 16,
  );
  if (data == null) return 0.0;
  final view = ByteData.sublistView(data);

  var delaySeconds = 0.0;
  for (var base = 0; base + entrySize <= data.length; base += entrySize) {
    final int? segmentDuration = version == 0
        ? view.getUint32(base, Endian.big)
        : _readUint64(view, base);
    final int mediaTime = version == 0
        ? view.getInt32(base + 4, Endian.big)
        : view.getInt64(base + 8, Endian.big);
    if (mediaTime == -1) {
      if (movieTimescale > 0 && segmentDuration != null) {
        delaySeconds += segmentDuration / movieTimescale;
      }
      continue;
    }
    return mediaTime >= 0 ? delaySeconds - (mediaTime / mediaTimescale) : delaySeconds;
  }
  return delaySeconds;
}

Future<void> _walkChildren(
  RandomAccessFile raf,
  int start,
  int end,
  _BoxBudget budget,
  Future<void> Function(_BoxSpan box) onBox,
) async {
  var offset = start;
  while (offset + 8 <= end && budget.consume()) {
    final box = await _readBoxHeader(raf, offset, end);
    if (box == null) break;
    await onBox(box);
    if (box.end <= offset) break;
    offset = box.end;
  }
}

Future<_BoxSpan?> _readBoxHeader(
  RandomAccessFile raf,
  int offset,
  int containerEnd,
) async {
  if (offset < 0 || offset + 8 > containerEnd) return null;
  final header = await _readExact(raf, offset, 8);
  if (header.length < 8) return null;
  final size32 = ByteData.sublistView(header).getUint32(0, Endian.big);
  final type = _fourCC(header, 4);

  if (size32 == 1) {
    if (offset + 16 > containerEnd) return null;
    final ext = await _readExact(raf, offset + 8, 8);
    if (ext.length < 8) return null;
    final size64 = _readUint64(ByteData.sublistView(ext), 0);
    if (size64 == null || size64 < 16 || size64 > containerEnd - offset) {
      return null;
    }
    return _BoxSpan(type, offset + 16, offset + size64);
  }
  if (size32 == 0) {
    if (header[4] == 0 && header[5] == 0 && header[6] == 0 && header[7] == 0) {
      return null;
    }
    return _BoxSpan(type, offset + 8, containerEnd);
  }
  if (size32 < 8 || size32 > containerEnd - offset) return null;
  return _BoxSpan(type, offset + 8, offset + size32);
}

int? _readUint64(ByteData view, int offset) {
  final hi = view.getUint32(offset, Endian.big);
  if (hi >= 0x80000000) return null;
  return (hi << 32) | view.getUint32(offset + 4, Endian.big);
}

Future<Uint8List> _readExact(RandomAccessFile raf, int offset, int len) async {
  if (len <= 0) return Uint8List(0);
  await raf.setPosition(offset);
  return raf.read(len);
}

String _fourCC(Uint8List bytes, int offset) =>
    String.fromCharCodes(bytes.sublist(offset, offset + 4));
