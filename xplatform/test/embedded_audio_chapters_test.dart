import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/embedded_audio_chapters.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('echoleaf-chapters-test-');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  File writeFixture(String name, Uint8List bytes) {
    final file = File('${temp.path}/$name');
    file.writeAsBytesSync(bytes);
    return file;
  }

  group('Nero chpl chapters', () {
    test('parses version 1 chpl (FFmpeg/mp4chaps layout) with UTF-8, NULs, fallback titles, and trailing udta zeros', () async {
      final chpl = _buildNeroChplV1([
        (0, utf8.encode('  Prologue — Café\u0000 ')),
        (1255000000, Uint8List(0)), // 125.5s, empty title -> "Chapter 2"
        (36000000000, utf8.encode('Part II')), // 3600.0s
      ]);
      final file = writeFixture(
        'nero_v1.m4b',
        _concat([
          _ftypBox(),
          _box('moov', _concat([
            _mvhdBox(timescale: 1000, duration: 5400000), // 90 min book, last ch @ 60 min
            _box('udta', _concat([chpl, Uint8List(4)])),
          ])),
          _box('mdat', Uint8List(32)),
        ]),
      );

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(3));
      expect(chapters[0].title, 'Prologue — Café');
      expect(chapters[0].startSeconds, closeTo(0.0, 1e-6));
      expect(chapters[1].title, 'Chapter 2');
      expect(chapters[1].startSeconds, closeTo(125.5, 1e-6));
      expect(chapters[2].title, 'Part II');
      expect(chapters[2].startSeconds, closeTo(3600.0, 1e-6));
    });

    test('parses version 0 chpl, sorts out-of-order entries, deduplicates timestamps, and falls back to Latin-1', () async {
      // Latin-1 bytes for "Chapitre 1: Résumé" (0xE9 = é, invalid UTF-8).
      final latin1Title = Uint8List.fromList([
        ...ascii.encode('Chapitre 1: R'),
        0xE9,
        ...ascii.encode('sum'),
        0xE9,
      ]);
      final chpl = _buildNeroChplV0([
        (600000000, utf8.encode('Second')), // 60.0s
        (0, latin1Title), // 0.0s
        (600000000, utf8.encode('Duplicate at 60s')), // duplicate -> dropped
      ]);
      final file = writeFixture(
        'nero_v0.m4b',
        _concat([
          _ftypBox(),
          _box('moov', _box('udta', chpl)),
        ]),
      );

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(2));
      expect(chapters[0], (title: 'Chapitre 1: Résumé', startSeconds: 0.0));
      expect(chapters[1], (title: 'Second', startSeconds: 60.0));
    });
  });

  group('QuickTime and 3GPP chapter text tracks', () {
    test('parses classic QuickTime text track with modifier atoms, packed chunks, and run-length stts', () async {
      final samples = [
        _qtTextSample(utf8.encode('Opening'), trailingModifier: _encdAtom()),
        _qtTextSample(utf8.encode('The Journey')),
        _qtTextSample(utf8.encode('   ')), // whitespace -> "Chapter 3"
        _qtTextSample(utf8.encode('Epilogue')),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [
          (2, 30000), // Ch 1: 0s, Ch 2: 30s (duration 30s each)
          (2, 45000), // Ch 3: 60s, Ch 4: 105s (duration 45s each)
        ],
        mediaTimescale: 1000,
        handlerType: 'text',
        sampleEntryType: 'text',
        samplesPerChunk: 2, // 2 chunks of 2 packed samples each
      );
      final file = writeFixture('qt_text.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(4));
      expect(chapters[0], (title: 'Opening', startSeconds: 0.0));
      expect(chapters[1], (title: 'The Journey', startSeconds: 30.0));
      expect(chapters[2], (title: 'Chapter 3', startSeconds: 60.0));
      expect(chapters[3], (title: 'Epilogue', startSeconds: 105.0));
    });

    test('parses 3GPP tx3g (sbtl) chapter track with UTF-16 BE/LE and UTF-8 BOMs', () async {
      final utf16Be = _encodeUtf16WithBom('Alpha — α', bigEndian: true);
      final utf16Le = _encodeUtf16WithBom('Beta — β', bigEndian: false);
      final utf8Bom = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('Gamma')]);

      final samples = [
        _qtTextSample(utf16Be),
        _qtTextSample(utf16Le),
        _qtTextSample(utf8Bom),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [
          (1, 12000),
          (1, 24000),
          (1, 18000),
        ],
        mediaTimescale: 600,
        handlerType: 'sbtl',
        sampleEntryType: 'tx3g',
      );
      final file = writeFixture('qt_tx3g.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(3));
      expect(chapters[0], (title: 'Alpha — α', startSeconds: 0.0));
      expect(chapters[1], (title: 'Beta — β', startSeconds: 20.0));
      expect(chapters[2], (title: 'Gamma', startSeconds: 60.0));
    });

    test('parses tref-linked tx3g chapter track under subt handler', () async {
      final samples = [
        _qtTextSample(utf8.encode('Book I')),
        _qtTextSample(utf8.encode('Book II')),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [(2, 45000)],
        mediaTimescale: 1000,
        handlerType: 'subt',
        sampleEntryType: 'tx3g',
      );
      final file = writeFixture('qt_subt_tx3g.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, [
        (title: 'Book I', startSeconds: 0.0),
        (title: 'Book II', startSeconds: 45.0),
      ]);
    });

    test('skips non-text artwork chapter track referenced ahead of text chapter track in tref/chap', () async {
      final samples = [
        _qtTextSample(utf8.encode('Chapter One')),
        _qtTextSample(utf8.encode('Chapter Two')),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [(2, 90000)],
        mediaTimescale: 1000,
        handlerType: 'sbtl',
        sampleEntryType: 'tx3g',
        includeLeadingArtworkChapTrack: true,
      );
      final file = writeFixture('qt_art_and_text.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(2));
      expect(chapters[0], (title: 'Chapter One', startSeconds: 0.0));
      expect(chapters[1], (title: 'Chapter Two', startSeconds: 90.0));
    });

    test('applies elst empty-edit delay and supports version 1 64-bit headers', () async {
      final samples = [
        _qtTextSample(utf8.encode('Intro')),
        _qtTextSample(utf8.encode('Chapter 1')),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [(2, 60000)],
        movieTimescale: 1000,
        mediaTimescale: 1000,
        handlerType: 'text',
        sampleEntryType: 'text',
        useVersion1Boxes: true,
        emptyEditDuration: 12500, // 12.5s delay before first chapter
      );
      final file = writeFixture('qt_elst_v1.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(2));
      expect(chapters[0].title, 'Intro');
      expect(chapters[0].startSeconds, closeTo(12.5, 1e-6));
      expect(chapters[1].title, 'Chapter 1');
      expect(chapters[1].startSeconds, closeTo(72.5, 1e-6));
    });

    test('keeps active chapter at playback time 0 after elst media_time trim without duplicate zero bins', () async {
      final samples = [
        _qtTextSample(utf8.encode('Intro')),
        _qtTextSample(utf8.encode('Part I')),
        _qtTextSample(utf8.encode('Part II')),
      ];

      // Mid-chapter trim: chapters at 0s, 30s, 90s shifted by -45s ->
      // -45s (dropped), -15s (active at 0s -> clamped to 0.0s), 45s.
      final midTrim = writeFixture(
        'qt_elst_mid_trim.m4b',
        _buildQuickTimeChapterM4b(
          samples: samples,
          sttsEntries: [
            (1, 30000),
            (1, 60000),
            (1, 60000),
          ],
          mediaTimescale: 1000,
          handlerType: 'text',
          sampleEntryType: 'text',
          mediaTimeTrim: 45000,
        ),
      );
      expect(await readEmbeddedAudioChapters(midTrim), [
        (title: 'Part I', startSeconds: 0.0),
        (title: 'Part II', startSeconds: 45.0),
      ]);

      // Exact boundary trim: chapters at 0s, 30s, 90s shifted by -30s ->
      // -30s (superseded by Part I at 0.0s), 0.0s, 60.0s (no duplicate 0 bin).
      final exactTrim = writeFixture(
        'qt_elst_exact_trim.m4b',
        _buildQuickTimeChapterM4b(
          samples: samples,
          sttsEntries: [
            (1, 30000),
            (1, 60000),
            (1, 60000),
          ],
          mediaTimescale: 1000,
          handlerType: 'text',
          sampleEntryType: 'text',
          mediaTimeTrim: 30000,
        ),
      );
      expect(await readEmbeddedAudioChapters(exactTrim), [
        (title: 'Part I', startSeconds: 0.0),
        (title: 'Part II', startSeconds: 60.0),
      ]);
    });

    test('accepts standards-valid leading uuid box and rejects malformed leading uuid inputs', () async {
      final validUuid = _box('uuid', Uint8List(20)); // 16-byte usertype + 4-byte payload
      final chpl = _buildNeroChplV1([
        (0, utf8.encode('First')),
        (300000000, utf8.encode('Second')),
      ]);
      final validFile = writeFixture(
        'leading_uuid_valid.m4b',
        _concat([
          validUuid,
          _ftypBox(),
          _box('moov', _box('udta', chpl)),
        ]),
      );
      expect(await readEmbeddedAudioChapters(validFile), [
        (title: 'First', startSeconds: 0.0),
        (title: 'Second', startSeconds: 30.0),
      ]);

      // Too short for 16-byte usertype UUID.
      final shortUuidFile = writeFixture(
        'leading_uuid_short.m4b',
        _concat([
          _box('uuid', Uint8List(8)),
          _ftypBox(),
          _box('moov', _box('udta', chpl)),
        ]),
      );
      expect(await readEmbeddedAudioChapters(shortUuidFile), isEmpty);

      // Valid UUID header followed by non-ISO-BMFF garbage.
      final garbageAfterUuid = writeFixture(
        'leading_uuid_garbage.bin',
        _concat([validUuid, Uint8List.fromList(ascii.encode('NOT_MP4_DATA!!!!'))]),
      );
      expect(await readEmbeddedAudioChapters(garbageAfterUuid), isEmpty);
    });

    test('seeks past a multi-megabyte 64-bit mdat to moov at EOF and resolves co64 offsets', () async {
      final samples = [
        _qtTextSample(utf8.encode('Start')),
        _qtTextSample(utf8.encode('Middle')),
        _qtTextSample(utf8.encode('Finish')),
      ];
      final bytes = _buildQuickTimeChapterM4b(
        samples: samples,
        sttsEntries: [(3, 120000)],
        mediaTimescale: 1000,
        handlerType: 'sbtl',
        sampleEntryType: 'tx3g',
        moovAfterMdat: true,
        mdatPaddingBytes: 2 * 1024 * 1024, // 2 MiB audio payload before moov
        useExtended64MdatHeader: true,
        useCo64: true,
      );
      final file = writeFixture('large_tail_moov.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, hasLength(3));
      expect(chapters[0], (title: 'Start', startSeconds: 0.0));
      expect(chapters[1], (title: 'Middle', startSeconds: 120.0));
      expect(chapters[2], (title: 'Finish', startSeconds: 240.0));
    });
  });

  group('Precedence and subtitle isolation', () {
    test('prefers QuickTime chapter track over Nero chpl when both are present', () async {
      final nero = _buildNeroChplV1([
        (0, utf8.encode('Nero 1')),
        (100000000, utf8.encode('Nero 2')),
      ]);
      final bytes = _buildQuickTimeChapterM4b(
        samples: [
          _qtTextSample(utf8.encode('QuickTime 1')),
          _qtTextSample(utf8.encode('QuickTime 2')),
        ],
        sttsEntries: [(2, 15000)],
        mediaTimescale: 1000,
        handlerType: 'sbtl',
        sampleEntryType: 'tx3g',
        extraMoovChildren: [_box('udta', nero)],
      );
      final file = writeFixture('both_formats.m4b', bytes);

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, [
        (title: 'QuickTime 1', startSeconds: 0.0),
        (title: 'QuickTime 2', startSeconds: 15.0),
      ]);
    });

    test('falls back to Nero chpl when tref/chap points to a corrupt or missing chapter track', () async {
      final nero = _buildNeroChplV1([
        (0, utf8.encode('Fallback 1')),
        (450000000, utf8.encode('Fallback 2')),
      ]);
      final audioTrak = _box('trak', _concat([
        _tkhdBox(trackId: 1),
        _box('tref', _box('chap', _u32List([99]))), // nonexistent track 99
        _box('mdia', _concat([
          _mdhdBox(timescale: 44100),
          _hdlrBox('soun'),
        ])),
      ]));
      final file = writeFixture(
        'fallback_nero.m4b',
        _concat([
          _ftypBox(),
          _box('moov', _concat([
            _mvhdBox(timescale: 1000),
            audioTrak,
            _box('udta', nero),
          ])),
        ]),
      );

      final chapters = await readEmbeddedAudioChapters(file);
      expect(chapters, [
        (title: 'Fallback 1', startSeconds: 0.0),
        (title: 'Fallback 2', startSeconds: 45.0),
      ]);
    });

    test('ignores unreferenced tx3g subtitle tracks (no tref/chap)', () async {
      final bytes = _buildQuickTimeChapterM4b(
        samples: [_qtTextSample(utf8.encode('Subtitle line 1'))],
        sttsEntries: [(1, 5000)],
        mediaTimescale: 1000,
        handlerType: 'sbtl',
        sampleEntryType: 'tx3g',
        includeTrefChap: false,
      );
      final file = writeFixture('subtitles_not_chapters.mp4', bytes);

      expect(await readEmbeddedAudioChapters(file), isEmpty);
    });
  });

  group('Unrecognized, missing, and malformed inputs', () {
    test('returns empty for missing, empty, tiny, and non-MP4 files', () async {
      expect(
        await readEmbeddedAudioChapters(File('${temp.path}/does_not_exist.m4b')),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(writeFixture('empty.m4b', Uint8List(0))),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(
          writeFixture('tiny.m4b', Uint8List.fromList([0, 0, 0, 4, 1, 2])),
        ),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(
          writeFixture('track.mp3', Uint8List.fromList([
            ...ascii.encode('ID3'),
            3, 0, 0, 0, 0, 0, 10, 0, 0, 0, 0,
          ])),
        ),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(
          writeFixture('track.ogg', Uint8List.fromList(ascii.encode('OggS00000000'))),
        ),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(
          writeFixture('track.flac', Uint8List.fromList(ascii.encode('fLaC00000000'))),
        ),
        isEmpty,
      );
      expect(
        await readEmbeddedAudioChapters(
          writeFixture('notes.txt', Uint8List.fromList(utf8.encode('plain text'))),
        ),
        isEmpty,
      );
    });

    test('returns empty for valid MP4 without chapters and for truncated or overflowing box headers', () async {
      final plainMp4 = writeFixture(
        'no_chapters.m4b',
        _concat([
          _ftypBox(),
          _box('moov', _mvhdBox(timescale: 1000)),
          _box('mdat', Uint8List(64)),
        ]),
      );
      expect(await readEmbeddedAudioChapters(plainMp4), isEmpty);

      // Box claiming size past EOF.
      final truncated = writeFixture(
        'truncated.m4b',
        _concat([
          _ftypBox(),
          _u32List([0x00FFFFFF]),
          Uint8List.fromList(ascii.encode('moov')),
          Uint8List(16),
        ]),
      );
      expect(await readEmbeddedAudioChapters(truncated), isEmpty);

      // Extended 64-bit box header with bit 63 set (signed overflow guard).
      final overflow64 = writeFixture(
        'overflow64.m4b',
        _concat([
          _ftypBox(),
          _u32List([1]),
          Uint8List.fromList(ascii.encode('mdat')),
          Uint8List.fromList([0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]),
        ]),
      );
      expect(await readEmbeddedAudioChapters(overflow64), isEmpty);

      // Corrupt box with size < 8.
      final tinyBox = writeFixture(
        'tiny_box.m4b',
        _concat([
          _ftypBox(),
          _u32List([4]),
          Uint8List.fromList(ascii.encode('moov')),
        ]),
      );
      expect(await readEmbeddedAudioChapters(tinyBox), isEmpty);
    });

    test('handles truncated/corrupt chpl and out-of-bounds or adversarial QuickTime tables safely', () async {
      // Truncated chpl declaring 1 chapter with titleLen=200 but only 4 bytes left.
      final badChpl = _box('chpl', Uint8List.fromList([
        1, 0, 0, 0, // version 1 + flags
        0, 0, 0, 0, 1, // reserved + count=1
        0, 0, 0, 0, 0, 0, 0, 0, // timestamp=0
        200, // titleLen=200 (past box end!)
        65, 66, 67, 68,
      ]));
      final badChplFile = writeFixture(
        'bad_chpl.m4b',
        _concat([_ftypBox(), _box('moov', _box('udta', badChpl))]),
      );
      expect(await readEmbeddedAudioChapters(badChplFile), isEmpty);

      // QuickTime chapter track with out-of-bounds stco offset and adversarial stts run count.
      final badQt = _concat([
        _ftypBox(),
        _box('moov', _concat([
          _mvhdBox(timescale: 1000),
          _box('trak', _concat([
            _tkhdBox(trackId: 1),
            _box('tref', _box('chap', _u32List([2]))),
            _box('mdia', _concat([
              _mdhdBox(timescale: 44100),
              _hdlrBox('soun'),
            ])),
          ])),
          _box('trak', _concat([
            _tkhdBox(trackId: 2),
            _box('mdia', _concat([
              _mdhdBox(timescale: 1000),
              _hdlrBox('text'),
              _box('minf', _box('stbl', _concat([
                _stsdBox('text'),
                _sttsBox([(0xFFFFFFFF, 1000)]), // adversarial 4B sample_count
                _stszBox([12]),
                _stscBox([(1, 1)]),
                _stcoBox([0x7FFFFFFF]), // way past EOF
              ]))),
            ])),
          ])),
        ])),
      ]);
      final badQtFile = writeFixture('bad_qt.m4b', badQt);
      expect(await readEmbeddedAudioChapters(badQtFile), isEmpty);

      // QuickTime sample with declared textLen larger than sampleSize - 2.
      final badSample = Uint8List.fromList([0x00, 0xFF, 0x41, 0x42]); // len=255 in 4-byte sample
      final corruptLenBytes = _buildQuickTimeChapterM4b(
        samples: [badSample],
        sttsEntries: [(1, 1000)],
        mediaTimescale: 1000,
        handlerType: 'text',
        sampleEntryType: 'text',
      );
      expect(
        await readEmbeddedAudioChapters(writeFixture('bad_len.m4b', corruptLenBytes)),
        isEmpty,
      );
    });
  });
}

// ---------------------------------------------------------------------------
// Minimal synthetic ISO-BMFF / MP4 fixture builders
// ---------------------------------------------------------------------------

Uint8List _concat(List<Uint8List> parts) {
  final builder = BytesBuilder(copy: false);
  for (final part in parts) {
    builder.add(part);
  }
  return builder.takeBytes();
}

Uint8List _u32List(List<int> values) {
  final out = ByteData(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    out.setUint32(i * 4, values[i], Endian.big);
  }
  return out.buffer.asUint8List();
}

Uint8List _u64(int value) {
  final out = ByteData(8);
  out.setUint32(0, (value >> 32) & 0xFFFFFFFF, Endian.big);
  out.setUint32(4, value & 0xFFFFFFFF, Endian.big);
  return out.buffer.asUint8List();
}

Uint8List _box(String type, Uint8List payload, {bool extended64 = false}) {
  final typeBytes = Uint8List.fromList(ascii.encode(type));
  if (extended64) {
    final total = 16 + payload.length;
    return _concat([_u32List([1]), typeBytes, _u64(total), payload]);
  }
  return _concat([_u32List([8 + payload.length]), typeBytes, payload]);
}

Uint8List _ftypBox() {
  return _box(
    'ftyp',
    Uint8List.fromList([
      ...ascii.encode('M4B '),
      0, 0, 0, 0,
      ...ascii.encode('M4B '),
      ...ascii.encode('isom'),
    ]),
  );
}

Uint8List _mvhdBox({required int timescale, int duration = 0, bool version1 = false}) {
  if (version1) {
    final data = ByteData(32);
    data.setUint8(0, 1); // version 1
    data.setUint32(20, timescale, Endian.big);
    data.setUint64(24, duration, Endian.big);
    return _box('mvhd', data.buffer.asUint8List());
  }
  final data = ByteData(20);
  data.setUint32(12, timescale, Endian.big);
  data.setUint32(16, duration, Endian.big);
  return _box('mvhd', data.buffer.asUint8List());
}

Uint8List _tkhdBox({required int trackId, bool version1 = false}) {
  if (version1) {
    final data = ByteData(32);
    data.setUint8(0, 1);
    data.setUint32(20, trackId, Endian.big);
    return _box('tkhd', data.buffer.asUint8List());
  }
  final data = ByteData(24);
  data.setUint32(12, trackId, Endian.big);
  return _box('tkhd', data.buffer.asUint8List());
}

Uint8List _mdhdBox({required int timescale, bool version1 = false}) {
  if (version1) {
    final data = ByteData(32);
    data.setUint8(0, 1);
    data.setUint32(20, timescale, Endian.big);
    return _box('mdhd', data.buffer.asUint8List());
  }
  final data = ByteData(20);
  data.setUint32(12, timescale, Endian.big);
  return _box('mdhd', data.buffer.asUint8List());
}

Uint8List _hdlrBox(String handlerType) {
  return _box(
    'hdlr',
    Uint8List.fromList([
      0, 0, 0, 0, // version/flags
      0, 0, 0, 0, // pre_defined
      ...ascii.encode(handlerType),
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // reserved
      0, // empty name
    ]),
  );
}

Uint8List _stsdBox(String sampleEntryType) {
  final sampleEntry = _box(sampleEntryType, Uint8List(8));
  return _box(
    'stsd',
    _concat([
      _u32List([0, 1]), // version/flags + entry_count=1
      sampleEntry,
    ]),
  );
}

Uint8List _sttsBox(List<(int count, int delta)> entries) {
  final ints = <int>[0, entries.length];
  for (final (count, delta) in entries) {
    ints.add(count);
    ints.add(delta);
  }
  return _box('stts', _u32List(ints));
}

Uint8List _stszBox(List<int> sizes) {
  return _box('stsz', _u32List([0, 0, sizes.length, ...sizes]));
}

Uint8List _stscBox(List<(int firstChunk, int samplesPerChunk)> entries) {
  final ints = <int>[0, entries.length];
  for (final (firstChunk, spc) in entries) {
    ints.add(firstChunk);
    ints.add(spc);
    ints.add(1); // sample_description_index
  }
  return _box('stsc', _u32List(ints));
}

Uint8List _stcoBox(List<int> offsets) {
  return _box('stco', _u32List([0, offsets.length, ...offsets]));
}

Uint8List _co64Box(List<int> offsets) {
  return _box(
    'co64',
    _concat([
      _u32List([0, offsets.length]),
      for (final off in offsets) _u64(off),
    ]),
  );
}

Uint8List _elstEmptyDelayBox({
  required int emptySegmentDuration,
  required int mediaDuration,
  bool version1 = false,
}) {
  if (version1) {
    final body = ByteData(8 + 2 * 20);
    body.setUint8(0, 1); // version 1
    body.setUint32(4, 2, Endian.big); // 2 entries
    // Entry 0: empty edit (media_time = -1)
    body.setUint64(8, emptySegmentDuration, Endian.big);
    body.setInt64(16, -1, Endian.big);
    body.setInt16(24, 1, Endian.big);
    // Entry 1: media starting at 0
    body.setUint64(28, mediaDuration, Endian.big);
    body.setInt64(36, 0, Endian.big);
    body.setInt16(44, 1, Endian.big);
    return _box('elst', body.buffer.asUint8List());
  }
  final body = ByteData(8 + 2 * 12);
  body.setUint32(4, 2, Endian.big);
  body.setUint32(8, emptySegmentDuration, Endian.big);
  body.setInt32(12, -1, Endian.big);
  body.setInt16(16, 1, Endian.big);
  body.setUint32(20, mediaDuration, Endian.big);
  body.setInt32(24, 0, Endian.big);
  body.setInt16(28, 1, Endian.big);
  return _box('elst', body.buffer.asUint8List());
}

Uint8List _elstTrimBox({
  required int mediaTime,
  required int mediaDuration,
  bool version1 = false,
}) {
  if (version1) {
    final body = ByteData(8 + 20);
    body.setUint8(0, 1);
    body.setUint32(4, 1, Endian.big);
    body.setUint64(8, mediaDuration, Endian.big);
    body.setInt64(16, mediaTime, Endian.big);
    body.setInt16(24, 1, Endian.big);
    return _box('elst', body.buffer.asUint8List());
  }
  final body = ByteData(8 + 12);
  body.setUint32(4, 1, Endian.big);
  body.setUint32(8, mediaDuration, Endian.big);
  body.setInt32(12, mediaTime, Endian.big);
  body.setInt16(16, 1, Endian.big);
  return _box('elst', body.buffer.asUint8List());
}

Uint8List _qtTextSample(Uint8List textBytes, {Uint8List? trailingModifier}) {
  final lenHeader = Uint8List.fromList([
    (textBytes.length >> 8) & 0xFF,
    textBytes.length & 0xFF,
  ]);
  return _concat([
    lenHeader,
    textBytes,
    ?trailingModifier,
  ]);
}

Uint8List _encdAtom() => _box('encd', _u32List([0x00000100]));

Uint8List _encodeUtf16WithBom(String text, {required bool bigEndian}) {
  final units = text.codeUnits;
  final out = Uint8List(2 + units.length * 2);
  out[0] = bigEndian ? 0xFE : 0xFF;
  out[1] = bigEndian ? 0xFF : 0xFE;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    out[2 + i * 2] = bigEndian ? ((u >> 8) & 0xFF) : (u & 0xFF);
    out[3 + i * 2] = bigEndian ? (u & 0xFF) : ((u >> 8) & 0xFF);
  }
  return out;
}

Uint8List _buildNeroChplV0(List<(int start100ns, List<int> titleBytes)> items) {
  final builder = BytesBuilder();
  builder.add([0, 0, 0, 0, items.length]);
  for (final (start, title) in items) {
    builder.add(_u64(start));
    builder.addByte(title.length);
    builder.add(title);
  }
  return _box('chpl', builder.takeBytes());
}

Uint8List _buildNeroChplV1(List<(int start100ns, List<int> titleBytes)> items) {
  final builder = BytesBuilder();
  builder.add([1, 0, 0, 0, 0, 0, 0, 0, items.length]);
  for (final (start, title) in items) {
    builder.add(_u64(start));
    builder.addByte(title.length);
    builder.add(title);
  }
  return _box('chpl', builder.takeBytes());
}

Uint8List _buildQuickTimeChapterM4b({
  required List<Uint8List> samples,
  required List<(int, int)> sttsEntries,
  required int mediaTimescale,
  required String handlerType,
  required String sampleEntryType,
  int movieTimescale = 1000,
  int samplesPerChunk = 1,
  bool useCo64 = false,
  bool useVersion1Boxes = false,
  int? emptyEditDuration,
  int? mediaTimeTrim,
  bool includeTrefChap = true,
  bool includeLeadingArtworkChapTrack = false,
  bool moovAfterMdat = false,
  int mdatPaddingBytes = 0,
  bool useExtended64MdatHeader = false,
  List<Uint8List> extraMoovChildren = const [],
}) {
  final ftyp = _ftypBox();
  final chunkCount = (samples.length + samplesPerChunk - 1) ~/ samplesPerChunk;

  // Build mdat payload: optional padding + sample bytes packed per chunk.
  final mdatBody = BytesBuilder();
  if (mdatPaddingBytes > 0) {
    mdatBody.add(Uint8List(mdatPaddingBytes));
  }
  final relativeChunkOffsets = <int>[];
  for (var c = 0; c < chunkCount; c++) {
    relativeChunkOffsets.add(mdatBody.length);
    final startIdx = c * samplesPerChunk;
    final endIdx = (startIdx + samplesPerChunk) < samples.length
        ? (startIdx + samplesPerChunk)
        : samples.length;
    for (var i = startIdx; i < endIdx; i++) {
      mdatBody.add(samples[i]);
    }
  }
  final mdatPayload = mdatBody.takeBytes();
  final mdatHeaderSize = useExtended64MdatHeader ? 16 : 8;
  final mdat = _box('mdat', mdatPayload, extended64: useExtended64MdatHeader);

  Uint8List buildMoov(int mdatPayloadBaseOffset) {
    final absOffsets = [
      for (final rel in relativeChunkOffsets) mdatPayloadBaseOffset + rel,
    ];
    final chapTrackId = includeLeadingArtworkChapTrack ? 3 : 2;
    final trefTrackIds = includeLeadingArtworkChapTrack
        ? [2, chapTrackId]
        : [chapTrackId];

    final audioTrak = _box('trak', _concat([
      _tkhdBox(trackId: 1, version1: useVersion1Boxes),
      if (includeTrefChap) _box('tref', _box('chap', _u32List(trefTrackIds))),
      _box('mdia', _concat([
        _mdhdBox(timescale: 44100, version1: useVersion1Boxes),
        _hdlrBox('soun'),
        _box('minf', _box('stbl', _stsdBox('mp4a'))),
      ])),
    ]));

    final artworkTrak = includeLeadingArtworkChapTrack
        ? _box('trak', _concat([
            _tkhdBox(trackId: 2, version1: useVersion1Boxes),
            _box('mdia', _concat([
              _mdhdBox(timescale: 1000, version1: useVersion1Boxes),
              _hdlrBox('vide'),
              _box('minf', _box('stbl', _concat([
                _stsdBox('jpeg'),
                _sttsBox([(1, 1000)]),
                _stszBox([4]),
                _stscBox([(1, 1)]),
                _stcoBox([mdatPayloadBaseOffset]),
              ]))),
            ])),
          ]))
        : Uint8List(0);

    final sampleSizes = [for (final s in samples) s.length];
    final textTrak = _box('trak', _concat([
      _tkhdBox(trackId: chapTrackId, version1: useVersion1Boxes),
      if (emptyEditDuration != null)
        _box(
          'edts',
          _elstEmptyDelayBox(
            emptySegmentDuration: emptyEditDuration,
            mediaDuration: 600000,
            version1: useVersion1Boxes,
          ),
        )
      else if (mediaTimeTrim != null)
        _box(
          'edts',
          _elstTrimBox(
            mediaTime: mediaTimeTrim,
            mediaDuration: 600000,
            version1: useVersion1Boxes,
          ),
        ),
      _box('mdia', _concat([
        _mdhdBox(timescale: mediaTimescale, version1: useVersion1Boxes),
        _hdlrBox(handlerType),
        _box('minf', _box('stbl', _concat([
          _stsdBox(sampleEntryType),
          _sttsBox(sttsEntries),
          _stszBox(sampleSizes),
          _stscBox([(1, samplesPerChunk)]),
          useCo64 ? _co64Box(absOffsets) : _stcoBox(absOffsets),
        ]))),
      ])),
    ]));

    return _box('moov', _concat([
      _mvhdBox(timescale: movieTimescale, version1: useVersion1Boxes),
      audioTrak,
      if (includeLeadingArtworkChapTrack) artworkTrak,
      textTrak,
      ...extraMoovChildren,
    ]));
  }

  if (moovAfterMdat) {
    final mdatPayloadStart = ftyp.length + mdatHeaderSize;
    final moov = buildMoov(mdatPayloadStart);
    return _concat([ftyp, mdat, moov]);
  }

  // Two-pass offset computation when moov precedes mdat (chunk offset table
  // size is fixed regardless of offset values).
  final dummyMoov = buildMoov(0);
  final mdatPayloadStart = ftyp.length + dummyMoov.length + mdatHeaderSize;
  final moov = buildMoov(mdatPayloadStart);
  assert(moov.length == dummyMoov.length);
  return _concat([ftyp, moov, mdat]);
}
