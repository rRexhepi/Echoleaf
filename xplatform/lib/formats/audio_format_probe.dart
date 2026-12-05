import 'dart:io';
import 'dart:typed_data';

import '../whisper/android_native_decoder.dart';
import '../whisper/ffmpeg_runner.dart';
import 'supported_formats.dart';

enum AudioProbeStatus {
  playable,
  drmProtected,
  unsupportedFormat,
  unsupportedCodec,
  unreadable,
}

class AudioProbeResult {
  final AudioProbeStatus status;
  final double? durationSeconds;
  final String? detail;

  const AudioProbeResult._(this.status, {this.durationSeconds, this.detail});

  const AudioProbeResult.playable({double? durationSeconds, String? detail})
    : this._(
        AudioProbeStatus.playable,
        durationSeconds: durationSeconds,
        detail: detail,
      );

  const AudioProbeResult.drmProtected({String? detail})
    : this._(AudioProbeStatus.drmProtected, detail: detail);

  const AudioProbeResult.unsupportedFormat({String? detail})
    : this._(AudioProbeStatus.unsupportedFormat, detail: detail);

  const AudioProbeResult.unsupportedCodec({String? detail})
    : this._(AudioProbeStatus.unsupportedCodec, detail: detail);

  const AudioProbeResult.unreadable({String? detail})
    : this._(AudioProbeStatus.unreadable, detail: detail);

  bool get isPlayable => status == AudioProbeStatus.playable;
}

typedef AudioProbeCallback =
    Future<AudioProbeResult> Function(File file, {String? fileName});

/// Probes [file] before attaching it to a book.
///
/// Prefers platform probes (`MediaExtractor`/`MediaCodec` on Android;
/// `ffprobe`/`ffmpeg` on desktop) and always corroborates with bounded
/// ISO-BMFF / Audible container protection inspection so DRM-protected `.m4p`,
/// `.m4b`, `.m4a`, `.mp4`, `.aax`, and `.aa` files are reported accurately as
/// DRM regardless of which host tools are installed. Extensionless picked names
/// (for example from Android cloud/document providers) fall through to the
/// platform probe rather than being rejected before probing.
Future<AudioProbeResult> probeAudioFile(
  File file, {
  String? fileName,
  Future<AudioProbeResult> Function(String path)? platformProbeOverride,
}) async {
  final ext = SupportedFormats.extensionOf(fileName ?? file.path);

  if (ext.isNotEmpty && !SupportedFormats.isSupportedAudioExtension(ext)) {
    if (await hasContainerDrmEvidence(file)) {
      return const AudioProbeResult.drmProtected(
        detail: 'Protected container metadata',
      );
    }
    return AudioProbeResult.unsupportedFormat(detail: ext);
  }

  final AudioProbeResult platformResult;
  if (platformProbeOverride != null) {
    platformResult = await platformProbeOverride(file.path);
  } else if (FfmpegRunner.instance.useNativeAndroid) {
    platformResult = await AndroidNativeDecoder.probe(file.path);
  } else {
    platformResult = await FfmpegRunner.instance.probeAudio(file.path);
  }

  if (platformResult.status == AudioProbeStatus.drmProtected) {
    return platformResult;
  }

  // Always run the bounded ISO-BMFF / Audible protection scan so DRM is still
  // caught even if ffmpeg is absent on desktop or MediaExtractor misses
  // protection metadata on Android.
  if (await hasContainerDrmEvidence(file)) {
    return const AudioProbeResult.drmProtected(
      detail: 'Protected container metadata',
    );
  }

  return platformResult;
}

/// Bounded container metadata inspection for DRM protection evidence.
///
/// Walks ISO-BMFF boxes via seeking (skipping `mdat` payload completely) and
/// checks Audible `.aa` magic headers so even multi-gigabyte audiobooks are
/// inspected in a few kilobytes of reads with zero full-file scans.
Future<bool> hasContainerDrmEvidence(File file) async {
  RandomAccessFile? raf;
  try {
    final length = await file.length();
    if (length < 8) return false;
    raf = await file.open(mode: FileMode.read);

    final head = await _readExact(raf, 0, length < 16 ? length : 16);
    if (head.length < 8) return false;

    // Audible .aa binary container magic (0x57907536 at offset 4).
    if (head[4] == 0x57 &&
        head[5] == 0x90 &&
        head[6] == 0x75 &&
        head[7] == 0x36) {
      return true;
    }

    // Only walk ISO-BMFF boxes when the file starts with a plausible box type.
    final firstType = _fourCC(head, 4);
    if (!_topLevelIsoBmffTypes.contains(firstType)) {
      return false;
    }

    final budget = _BoxBudget();
    return await _scanBoxes(
      raf,
      start: 0,
      end: length,
      depth: 0,
      budget: budget,
    );
  } catch (_) {
    return false;
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

const _topLevelIsoBmffTypes = {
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
};

const _encryptedSampleEntryTypes = {'drms', 'drmi', 'enca', 'encv', 'aavd'};

const _audibleBrands = {'aax ', 'aaxc'};

const _containerBoxTypes = {'moov', 'trak', 'mdia', 'minf', 'stbl', 'moof', 'traf'};

const _audioSampleEntryTypes = {
  'mp4a',
  'enca',
  'drms',
  'aavd',
  'alac',
  'fLaC',
  'Opus',
  'ac-3',
  'ec-3',
  'samr',
  'sawb',
};

class _BoxBudget {
  static const int maxBoxes = 512;
  static const int maxDepth = 10;
  int visited = 0;

  bool consume() {
    if (visited >= maxBoxes) return false;
    visited++;
    return true;
  }
}

Future<bool> _scanBoxes(
  RandomAccessFile raf, {
  required int start,
  required int end,
  required int depth,
  required _BoxBudget budget,
}) async {
  if (depth > _BoxBudget.maxDepth) return false;
  var offset = start;
  while (offset + 8 <= end) {
    if (!budget.consume()) return false;
    final header = await _readExact(raf, offset, 8);
    if (header.length < 8) return false;
    final view = ByteData.sublistView(header);
    var boxSize = view.getUint32(0, Endian.big);
    final type = _fourCC(header, 4);
    var headerSize = 8;

    if (boxSize == 1) {
      if (offset + 16 > end) return false;
      final extBytes = await _readExact(raf, offset + 8, 8);
      if (extBytes.length < 8) return false;
      final extView = ByteData.sublistView(extBytes);
      final hi = extView.getUint32(0, Endian.big);
      final lo = extView.getUint32(4, Endian.big);
      boxSize = (hi << 32) | lo;
      headerSize = 16;
    } else if (boxSize == 0) {
      boxSize = end - offset;
    }

    if (boxSize < headerSize || offset + boxSize > end) {
      return false;
    }

    final payloadStart = offset + headerSize;
    final boxEnd = offset + boxSize;

    if (type == 'pssh' || type == 'senc' || type == 'adrm') {
      return true;
    }

    if (type == 'ftyp') {
      final readLen = (boxEnd - payloadStart).clamp(0, 512);
      final data = await _readExact(raf, payloadStart, readLen);
      if (_ftypHasDrmBrand(data)) return true;
    } else if (type == 'stsd') {
      if (await _scanStsd(
        raf,
        payloadStart: payloadStart,
        boxEnd: boxEnd,
        depth: depth + 1,
        budget: budget,
      )) {
        return true;
      }
    } else if (type == 'sinf') {
      if (await _scanSinf(
        raf,
        payloadStart: payloadStart,
        boxEnd: boxEnd,
        budget: budget,
      )) {
        return true;
      }
    } else if (_containerBoxTypes.contains(type)) {
      if (await _scanBoxes(
        raf,
        start: payloadStart,
        end: boxEnd,
        depth: depth + 1,
        budget: budget,
      )) {
        return true;
      }
    }

    offset = boxEnd;
  }
  return false;
}

bool _ftypHasDrmBrand(Uint8List data) {
  if (data.length < 4) return false;
  if (_audibleBrands.contains(_fourCC(data, 0))) return true;
  // Compatible brands begin at byte 8 (after 4-byte major brand + 4-byte version).
  for (var i = 8; i + 4 <= data.length; i += 4) {
    if (_audibleBrands.contains(_fourCC(data, i))) return true;
  }
  return false;
}

Future<bool> _scanStsd(
  RandomAccessFile raf, {
  required int payloadStart,
  required int boxEnd,
  required int depth,
  required _BoxBudget budget,
}) async {
  // FullBox: 4-byte version/flags + 4-byte entry_count.
  if (payloadStart + 8 > boxEnd) return false;
  final head = await _readExact(raf, payloadStart, 8);
  if (head.length < 8) return false;
  final entryCount = ByteData.sublistView(head).getUint32(4, Endian.big);
  final cappedEntries = entryCount.clamp(0, 32);

  var offset = payloadStart + 8;
  for (var i = 0; i < cappedEntries && offset + 8 <= boxEnd; i++) {
    if (!budget.consume()) return false;
    final entryHeader = await _readExact(raf, offset, 8);
    if (entryHeader.length < 8) return false;
    final size = ByteData.sublistView(entryHeader).getUint32(0, Endian.big);
    final type = _fourCC(entryHeader, 4);
    if (size < 8 || offset + size > boxEnd) return false;

    if (_encryptedSampleEntryTypes.contains(type)) {
      return true;
    }

    // Inspect child boxes inside an audio sample entry for `sinf` / `adrm`.
    if (_audioSampleEntryTypes.contains(type)) {
      final childStart = await _audioSampleEntryChildOffset(
        raf,
        entryStart: offset,
        entryEnd: offset + size,
      );
      if (childStart != null && childStart + 8 <= offset + size) {
        if (await _scanBoxes(
          raf,
          start: childStart,
          end: offset + size,
          depth: depth + 1,
          budget: budget,
        )) {
          return true;
        }
      }
    }

    offset += size;
  }
  return false;
}

Future<int?> _audioSampleEntryChildOffset(
  RandomAccessFile raf, {
  required int entryStart,
  required int entryEnd,
}) async {
  // SampleEntry base: 8-byte header + 6 reserved + 2 data_ref_index = 16 bytes.
  // SoundSampleEntry version is uint16 right after base (at entryStart + 16).
  if (entryStart + 36 > entryEnd) return null;
  final versionBytes = await _readExact(raf, entryStart + 16, 2);
  if (versionBytes.length < 2) return null;
  final version = ByteData.sublistView(versionBytes).getUint16(0, Endian.big);
  return switch (version) {
    0 => entryStart + 36,
    1 => entryStart + 52,
    2 => entryStart + 72,
    _ => null,
  };
}

Future<bool> _scanSinf(
  RandomAccessFile raf, {
  required int payloadStart,
  required int boxEnd,
  required _BoxBudget budget,
}) async {
  var offset = payloadStart;
  while (offset + 8 <= boxEnd) {
    if (!budget.consume()) return false;
    final header = await _readExact(raf, offset, 8);
    if (header.length < 8) return false;
    final size = ByteData.sublistView(header).getUint32(0, Endian.big);
    final type = _fourCC(header, 4);
    if (size < 8 || offset + size > boxEnd) return false;
    if (type == 'schm' || type == 'tenc' || type == 'schi' || type == 'adrm') {
      return true;
    }
    offset += size;
  }
  return false;
}

Future<Uint8List> _readExact(RandomAccessFile raf, int offset, int len) async {
  if (len <= 0) return Uint8List(0);
  await raf.setPosition(offset);
  return raf.read(len);
}

String _fourCC(Uint8List bytes, int offset) => String.fromCharCodes(
  bytes.sublist(offset, offset + 4),
);
