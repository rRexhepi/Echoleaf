import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_file_io.dart';

import 'reader_test_support.dart';

final _standaloneFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/annotations-shared.json',
);

final _backupAnnotationsFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-annotations.inkecho-sync.json',
);

final _legacyFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup.inkecho-sync.json',
);

const _fixtureSegments = [
  TextSegment(id: 'chapter-1', title: 'Chapter 1', text: 'Call me Ishmael.'),
  TextSegment(
    id: 'appendix-🌿',
    title: 'Appendix',
    text: 'Café\u2009déjà\u00a0vu.',
  ),
];

Object? _sortKeys(Object? value) {
  if (value is Map<String, dynamic>) {
    final sorted = <String, Object?>{};
    final keys = value.keys.toList()..sort();
    for (final key in keys) {
      sorted[key] = _sortKeys(value[key]);
    }
    return sorted;
  }
  if (value is List) {
    return value.map(_sortKeys).toList(growable: false);
  }
  return value;
}

String _canonicalPrettyJson(Map<String, dynamic> value) =>
    '${const JsonEncoder.withIndent('  ').convert(_sortKeys(value))}\n';

void main() {
  // Written for the reader's immersive start before brief 40 C1.
  setUp(() => ReaderScreen.debugOpenImmersive = true);
  tearDown(() => ReaderScreen.debugOpenImmersive = false);
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadReaderTestFonts();
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  group('Shared annotation fixtures and wire codec', () {
    test('decodes, reconstructs, and re-encodes annotations-shared.json byte-for-byte', () async {
      final rawText = _standaloneFixture.readAsStringSync();
      final rawJson = jsonDecode(rawText) as Map<String, dynamic>;

      final contents = await SharedAnnotationFile.readFile(_standaloneFixture);
      expect(contents.annotations.malformedCount, 0);
      expect(contents.annotations.items, hasLength(4));
      expect(contents.isSameBook(_fixtureSegments), isTrue);

      final ids = contents.annotations.items.map((a) => a.id).toList();
      expect(ids, [
        '6F1B2C34-9A1D-4E5B-8C7F-0123456789AB',
        'lq3f9k2note',
        'B0000000-0000-4000-8000-000000000003',
        'lq3f9k2range',
      ]);

      final reconstructed = SharedAnnotationFile(
        exportedAt: DateTime.utc(2026, 12, 7, 13, 15, 0),
        app: (platform: 'ios', version: '0.2.2'),
        book: (
          title: 'Fixture',
          author: 'Test Author',
          wordListSha256: bookWordListSha256(_fixtureSegments),
        ),
        annotations: contents.annotations.items,
      );
      expect(reconstructed.toJson(), rawJson);
      expect(_canonicalPrettyJson(reconstructed.toJson()), rawText);

      // Every item always carries all 10 keys including explicit nulls.
      for (final rawItem in reconstructed.toJson()['annotations'] as List) {
        final map = rawItem as Map<String, dynamic>;
        expect(map.keys.toSet(), {
          'id',
          'kind',
          'color',
          'note',
          'quote',
          'segmentId',
          'paragraphIndex',
          'quoteStart',
          'quoteEnd',
          'createdAt',
        });
      }
    });

    test('decodes and re-encodes sync-backup-annotations.inkecho-sync.json byte-for-byte', () async {
      final rawText = _backupAnnotationsFixture.readAsStringSync();
      final rawJson = jsonDecode(rawText) as Map<String, dynamic>;

      final backup = await SyncBackup.read(_backupAnnotationsFixture);
      expect(backup.annotations, isNotNull);
      expect(backup.annotations!.malformedCount, 0);
      expect(backup.annotations!.items, hasLength(4));
      expect(backup.progress!.wordIndex, 2);
      expect(backup.toJson(), rawJson);
      expect(_canonicalPrettyJson(backup.toJson()), rawText);

      // Standalone reader also reads only annotations from a .inkecho-sync.json.
      final standalone = await SharedAnnotationFile.readFile(
        _backupAnnotationsFixture,
      );
      expect(standalone.annotations.items, hasLength(4));
      expect(standalone.isSameBook(_fixtureSegments), isTrue);

      // Legacy backup without annotations keeps omitting the key.
      final legacy = await SyncBackup.read(_legacyFixture);
      expect(legacy.annotations, isNull);
      expect(legacy.toJson().containsKey('annotations'), isFalse);
    });

    test('handles unknown keys, fallback kind/color, no-fraction dates, malformed items, and bad containers', () {
      final parsed = SharedAnnotationFile.readJson({
        'format': 1,
        'extraTopLevel': true,
        'annotations': [
          {
            'id': 'ok-1',
            'kind': 'futureKind',
            'color': 'ultraviolet',
            'note': '',
            'quote': 'me',
            'segmentId': 'chapter-1',
            'paragraphIndex': 0,
            'quoteStart': 5,
            'quoteEnd': 7,
            'createdAt': '2026-12-06T18:30:00Z',
            'unknownField': 42,
          },
          // Malformed: empty id
          {
            'id': '',
            'kind': 'highlight',
            'color': 'amber',
            'note': null,
            'quote': 'me',
            'segmentId': 'chapter-1',
            'paragraphIndex': 0,
            'quoteStart': 5,
            'quoteEnd': 7,
            'createdAt': '2026-12-06T18:30:00.000Z',
          },
          // Malformed: half-null range
          {
            'id': 'bad-range',
            'kind': 'highlight',
            'color': 'amber',
            'note': null,
            'quote': 'me',
            'segmentId': 'chapter-1',
            'paragraphIndex': 0,
            'quoteStart': 5,
            'quoteEnd': null,
            'createdAt': '2026-12-06T18:30:00.000Z',
          },
          'not-a-map',
        ],
      });
      expect(parsed.annotations.items, hasLength(1));
      expect(parsed.annotations.malformedCount, 3);
      final item = parsed.annotations.items.single;
      expect(item.kind, AnnotationKind.highlight);
      expect(item.color, HighlightColor.amber);
      expect(item.note, isNull);
      expect(item.toJson()['createdAt'], '2026-12-06T18:30:00.000Z');

      expect(
        () => SharedAnnotationFile.readJson({'format': 2, 'annotations': []}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'This app does not support annotations format 2.',
          ),
        ),
      );
      expect(
        () => SharedAnnotationFile.readJson({'format': 1}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'The selected file has no bookmarks, highlights or notes.',
          ),
        ),
      );
      expect(
        () => SharedAnnotationFile.readJson('bad'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'The selected file is not an annotations export or a sync backup.',
          ),
        ),
      );
    });
  });

  group('Placement, merge, dedup, and counts line', () {
    test('collapses whitespace, relocates shifted range to closest occurrence, and handles different book hash', () {
      const segments = [
        TextSegment(
          id: 'ch-1',
          text: 'Alpha\u2009beta gamma alpha beta delta alpha\u00a0beta.',
        ),
      ];
      // Two occurrences of "alpha beta" (at 18..28 and 35..45); shifted quoteStart=32 should pick 35..45!
      final incoming = SharedAnnotationList([
        SharedAnnotation(
          id: 'shifted',
          kind: AnnotationKind.highlight,
          color: HighlightColor.sage,
          note: null,
          quote: 'alpha beta',
          segmentId: 'ch-1',
          paragraphIndex: 0,
          quoteStart: 32,
          quoteEnd: 42,
          createdAt: DateTime.utc(2026, 12, 6, 18, 30),
        ),
        // Whole-paragraph item with matching text (collapsed whitespace) on different book hash -> placed.
        SharedAnnotation(
          id: 'whole-ok',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Alpha beta gamma alpha beta delta alpha beta.',
          segmentId: 'ch-1',
          paragraphIndex: 0,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 31),
        ),
        // Whole-paragraph item with non-matching text on different book hash -> unplaced.
        SharedAnnotation(
          id: 'whole-mismatch',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Completely different paragraph.',
          segmentId: 'ch-1',
          paragraphIndex: 0,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 32),
        ),
        // Missing segment -> unplaced.
        SharedAnnotation(
          id: 'missing-seg',
          kind: AnnotationKind.highlight,
          color: HighlightColor.rose,
          note: null,
          quote: 'alpha',
          segmentId: 'missing',
          paragraphIndex: 0,
          quoteStart: 0,
          quoteEnd: 5,
          createdAt: DateTime.utc(2026, 12, 6, 18, 33),
        ),
      ], malformedCount: 1);

      final plan = AnnotationMerge.plan(
        incoming: incoming,
        existing: const [],
        segments: segments,
        sameBook: false,
      );
      expect(plan.additions, hasLength(2));
      expect(plan.additions.first.id, 'shifted');
      expect(plan.additions.first.quoteStart, 34);
      expect(plan.additions.first.quoteEnd, 44);
      expect(plan.additions[1].id, 'whole-ok');
      expect(
        plan.summary,
        const AnnotationImportSummary(added: 2, alreadyHere: 0, unplaced: 3),
      );
      expect(
        plan.summary.message,
        'Added 2 highlights and notes, 3 could not be placed',
      );
    });

    test('off-by-one and out-of-range paragraphIndex finds closest matching paragraph in the same segment', () {
      const segments = [
        TextSegment(
          id: 'ch-1',
          text:
              'Intro paragraph.\n\n'
              'Target paragraph with alpha beta inside.\n\n'
              'Middle filler paragraph.\n\n'
              'Target paragraph with alpha\u00a0beta inside.',
        ),
      ];

      final incoming = SharedAnnotationList([
        // Whole-paragraph item whose paragraphIndex is off by one (0 instead of 1)
        // — even with sameBook=true, paragraph 0 does not match, so it lands on 1 (closest to 0)!
        SharedAnnotation(
          id: 'whole-off-by-1',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Target paragraph with alpha beta inside.',
          segmentId: 'ch-1',
          paragraphIndex: 0,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 30),
        ),
        // Range item whose paragraphIndex is off by one (2 instead of 3, and closest to 2 is 1 vs 3 -> tie goes to 1;
        // use paragraphIndex: 4 (out of range!) so closest matching is paragraph 3!)
        SharedAnnotation(
          id: 'range-out-of-range',
          kind: AnnotationKind.highlight,
          color: HighlightColor.sage,
          note: null,
          quote: 'alpha beta',
          segmentId: 'ch-1',
          paragraphIndex: 4,
          quoteStart: 20,
          quoteEnd: 30,
          createdAt: DateTime.utc(2026, 12, 6, 18, 31),
        ),
        // Range item off by one (paragraphIndex: 2, quote only in paragraph 0 -> lands on 0)
        SharedAnnotation(
          id: 'range-off-by-2',
          kind: AnnotationKind.highlight,
          color: HighlightColor.rose,
          note: null,
          quote: 'Intro',
          segmentId: 'ch-1',
          paragraphIndex: 1,
          quoteStart: 0,
          quoteEnd: 5,
          createdAt: DateTime.utc(2026, 12, 6, 18, 32),
        ),
        // Whole-paragraph item with sameBook=true whose quote matches NO paragraph,
        // but paragraphIndex (2) is in range -> falls back to trusting anchor!
        SharedAnnotation(
          id: 'whole-trust-samebook',
          kind: AnnotationKind.note,
          color: HighlightColor.plum,
          note: 'Kept via sameBook trust',
          quote: 'Unmatched edited quote text',
          segmentId: 'ch-1',
          paragraphIndex: 2,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 33),
        ),
        // Whole-paragraph item with sameBook=true whose quote matches NO paragraph
        // AND paragraphIndex (9) is out of range -> unplaced!
        SharedAnnotation(
          id: 'whole-oob-unmatched',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Nonexistent paragraph',
          segmentId: 'ch-1',
          paragraphIndex: 9,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 34),
        ),
      ]);

      final plan = AnnotationMerge.plan(
        incoming: incoming,
        existing: const [],
        segments: segments,
        sameBook: true,
      );
      expect(
        plan.summary,
        const AnnotationImportSummary(added: 4, alreadyHere: 0, unplaced: 1),
      );
      final byId = {for (final a in plan.additions) a.id: a};
      expect(byId['whole-off-by-1']!.paragraphIndex, 1);
      expect(byId['range-out-of-range']!.paragraphIndex, 3);
      expect(byId['range-out-of-range']!.quoteStart, 22);
      expect(byId['range-out-of-range']!.quoteEnd, 32);
      expect(byId['range-off-by-2']!.paragraphIndex, 0);
      expect(byId['range-off-by-2']!.quoteStart, 0);
      expect(byId['range-off-by-2']!.quoteEnd, 5);
      expect(byId['whole-trust-samebook']!.paragraphIndex, 2);
      expect(byId.containsKey('whole-oob-unmatched'), isFalse);
    });

    test('Clarification (b): item skipped by anchor still records its id as seen for later items', () {
      final existing = [
        Annotation(
          id: 'local-existing',
          segmentId: 'chapter-1',
          paragraphIndex: 0,
          kind: AnnotationKind.highlight,
          color: HighlightColor.amber,
          note: '',
          quote: 'me',
          quoteStart: 5,
          quoteEnd: 7,
          createdAt: DateTime.utc(2026, 12, 1),
        ),
      ];

      final incoming = SharedAnnotationList([
        // Different id, SAME anchor as local-existing -> skipped as already here,
        // AND 'dup-id' must be recorded as seen!
        SharedAnnotation(
          id: 'dup-id',
          kind: AnnotationKind.highlight,
          color: HighlightColor.rose,
          note: null,
          quote: 'me',
          segmentId: 'chapter-1',
          paragraphIndex: 0,
          quoteStart: 5,
          quoteEnd: 7,
          createdAt: DateTime.utc(2026, 12, 6, 18, 30),
        ),
        // Later item reusing 'dup-id' at a DIFFERENT anchor -> MUST be skipped as already here!
        SharedAnnotation(
          id: 'dup-id',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.sage,
          note: null,
          quote: 'Café déjà vu.',
          segmentId: 'appendix-🌿',
          paragraphIndex: 0,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 6, 18, 31),
        ),
      ]);

      final plan = AnnotationMerge.plan(
        incoming: incoming,
        existing: existing,
        segments: _fixtureSegments,
        sameBook: true,
      );
      expect(plan.additions, isEmpty);
      expect(
        plan.summary,
        const AnnotationImportSummary(added: 0, alreadyHere: 2, unplaced: 0),
      );
      expect(
        plan.summary.message,
        'Added 0 highlights and notes, 2 were already here',
      );
    });

    test('outward search breaks equidistant ties to lower index and handles out-of-range indices', () {
      const paragraphs = [
        'Repeated line here.',
        'Repeated line here.',
        'Different middle paragraph.',
        'Repeated line here.',
        'Repeated line here.',
      ];

      // Equidistant tie (1 vs 3 around target 2) -> lower index (1) wins.
      final wholeTie = AnnotationMerge.place(
        SharedAnnotation(
          id: 'whole-tie',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Repeated line here.',
          segmentId: 'ch1',
          paragraphIndex: 2,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 7),
        ),
        paragraphs: paragraphs,
        sameBook: false,
      );
      expect(wholeTie?.paragraphIndex, 1);

      final rangeTie = AnnotationMerge.place(
        SharedAnnotation(
          id: 'range-tie',
          kind: AnnotationKind.highlight,
          color: HighlightColor.sage,
          note: null,
          quote: 'Repeated line',
          segmentId: 'ch1',
          paragraphIndex: 2,
          quoteStart: 0,
          quoteEnd: 13,
          createdAt: DateTime.utc(2026, 12, 7),
        ),
        paragraphs: paragraphs,
        sameBook: false,
      );
      expect(rangeTie?.paragraphIndex, 1);
      expect(rangeTie?.quoteStart, 0);
      expect(rangeTie?.quoteEnd, 13);

      // Negative paragraphIndex searches upward from 0 -> picks 0.
      final belowRange = AnnotationMerge.place(
        SharedAnnotation(
          id: 'below-range',
          kind: AnnotationKind.highlight,
          color: HighlightColor.sage,
          note: null,
          quote: 'Repeated line',
          segmentId: 'ch1',
          paragraphIndex: -5,
          quoteStart: 0,
          quoteEnd: 13,
          createdAt: DateTime.utc(2026, 12, 7),
        ),
        paragraphs: paragraphs,
        sameBook: false,
      );
      expect(belowRange?.paragraphIndex, 0);

      // Past-end paragraphIndex searches downward from end -> picks 4.
      final aboveRange = AnnotationMerge.place(
        SharedAnnotation(
          id: 'above-range',
          kind: AnnotationKind.bookmark,
          color: HighlightColor.amber,
          note: null,
          quote: 'Repeated line here.',
          segmentId: 'ch1',
          paragraphIndex: 99,
          quoteStart: null,
          quoteEnd: null,
          createdAt: DateTime.utc(2026, 12, 7),
        ),
        paragraphs: paragraphs,
        sameBook: false,
      );
      expect(aboveRange?.paragraphIndex, 4);
    });

    test('exact-offset check returns at once when given offsets match', () {
      const p = 'whale one, whale two, whale three';
      final secondStart = p.indexOf('whale', 6);
      final secondEnd = secondStart + 'whale'.length;
      final item = SharedAnnotation(
        id: 'exact-hit',
        kind: AnnotationKind.highlight,
        color: HighlightColor.rose,
        note: null,
        quote: 'whale',
        segmentId: 'ch1',
        paragraphIndex: 1,
        quoteStart: secondStart,
        quoteEnd: secondEnd,
        createdAt: DateTime.utc(2026, 12, 7),
      );

      final placed = AnnotationMerge.place(
        item,
        paragraphs: const ['whale zero', p, 'whale four'],
        sameBook: true,
      );
      expect(identical(placed, item), isTrue);
    });

    test('large one-segment merge caches collapsed paragraphs and places off-by-one items', () {
      final paragraphs = List<String>.generate(
        600,
        (i) => 'Paragraph number $i with unique marker token_$i and filler prose.',
      );
      final segments = [
        TextSegment(
          id: 'novel',
          title: 'Novel',
          text: paragraphs.join('\n\n'),
        ),
      ];
      final incoming = <SharedAnnotation>[
        for (var i = 0; i < 250; i++)
          SharedAnnotation(
            id: 'miss-$i',
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            note: null,
            quote: 'nonexistent phrase $i',
            segmentId: 'novel',
            paragraphIndex: i,
            quoteStart: 0,
            quoteEnd: 10,
            createdAt: DateTime.utc(2026, 12, 7),
          ),
        for (var i = 0; i < 10; i++)
          SharedAnnotation(
            id: 'shift-$i',
            kind: AnnotationKind.highlight,
            color: HighlightColor.sage,
            note: null,
            quote: 'marker token_${i * 50 + 25}',
            segmentId: 'novel',
            paragraphIndex: i * 50 + 24, // off by 1
            quoteStart: 0,
            quoteEnd: 10,
            createdAt: DateTime.utc(2026, 12, 7),
          ),
      ];

      final plan = AnnotationMerge.plan(
        incoming: SharedAnnotationList(incoming),
        existing: const [],
        segments: segments,
        sameBook: false,
      );
      expect(
        plan.summary,
        const AnnotationImportSummary(added: 10, alreadyHere: 0, unplaced: 250),
      );
      for (var i = 0; i < 10; i++) {
        expect(plan.additions[i].paragraphIndex, i * 50 + 25);
      }
    });

    test('counts line singular and plural forms match spec word-for-word', () {
      expect(
        const AnnotationImportSummary(
          added: 1,
          alreadyHere: 0,
          unplaced: 0,
        ).message,
        'Added 1 highlight or note',
      );
      expect(
        const AnnotationImportSummary(
          added: 1,
          alreadyHere: 1,
          unplaced: 0,
        ).message,
        'Added 1 highlight or note, 1 was already here',
      );
      expect(
        const AnnotationImportSummary(
          added: 12,
          alreadyHere: 3,
          unplaced: 0,
        ).message,
        'Added 12 highlights and notes, 3 were already here',
      );
      expect(
        const AnnotationImportSummary(
          added: 0,
          alreadyHere: 1,
          unplaced: 2,
        ).message,
        'Added 0 highlights and notes, 1 was already here, 2 could not be placed',
      );
    });
  });

  group('Real AnnotationStore, disk persistence, and corrupt file protection', () {
    test('round-trips Apple UUID and Flutter base36 ids unchanged through real store and disk', () async {
      final temp = await Directory.systemTemp.createTemp('echoleaf_ann_disk_');
      addTearDown(() => temp.delete(recursive: true));

      final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      final book = StoredBook(
        id: 'book-1',
        title: 'Fixture',
        author: 'Test Author',
        segments: _fixtureSegments,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);

      final store = AnnotationStore(storage: storage, book: book);
      addTearDown(store.dispose);
      await store.load();

      final contents = await SharedAnnotationFile.readFile(_standaloneFixture);
      final first = await store.mergeImported(
        contents.annotations,
        sameBook: contents.isSameBook(book.segments),
      );
      expect(first.message, 'Added 4 highlights and notes');
      expect(store.items, hasLength(4));

      // Re-open fresh store from disk and verify exact IDs persisted unchanged.
      final reloaded = AnnotationStore(storage: storage, book: book);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(
        reloaded.items.map((a) => a.id).toSet(),
        {
          '6F1B2C34-9A1D-4E5B-8C7F-0123456789AB',
          'lq3f9k2note',
          'B0000000-0000-4000-8000-000000000003',
          'lq3f9k2range',
        },
      );

      // Export right after import preserves exact IDs and matches shared shape.
      final outFile = File('${temp.path}/exported.json');
      final exported = SharedAnnotationFile.forBook(
        platform: 'android',
        version: '0.2.4',
        title: book.title,
        author: book.author,
        segments: book.segments,
        annotations: reloaded.items,
        exportedAt: DateTime.utc(2026, 12, 7, 15, 0),
      );
      await exported.writeToFile(outFile);
      final reread = await SharedAnnotationFile.readFile(outFile);
      expect(
        reread.annotations.items.map((a) => a.id).toList(),
        [
          '6F1B2C34-9A1D-4E5B-8C7F-0123456789AB',
          'lq3f9k2note',
          'B0000000-0000-4000-8000-000000000003',
          'lq3f9k2range',
        ],
      );

      // Re-importing the same file skips all 4 without modifying existing items.
      final second = await reloaded.mergeImported(
        contents.annotations,
        sameBook: true,
      );
      expect(second.message, 'Added 0 highlights and notes, 4 were already here');
      expect(reloaded.items, hasLength(4));
    });

    test('import never overwrites a corrupt annotations.json on disk', () async {
      final temp = await Directory.systemTemp.createTemp('echoleaf_ann_corrupt_');
      addTearDown(() => temp.delete(recursive: true));

      final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      final book = StoredBook(
        id: 'corrupt-book',
        title: 'Fixture',
        author: 'Test Author',
        segments: _fixtureSegments,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      final dir = await storage.bookDir(book.id);
      const corruptBytes = '{broken json: [';
      final annFile = await File(
        '${dir.path}/annotations.json',
      ).writeAsString(corruptBytes);

      final store = AnnotationStore(storage: storage, book: book);
      addTearDown(store.dispose);
      await store.load();
      expect(store.isLoaded, isTrue);
      expect(store.items, isEmpty);
      expect(store.hasCorruptFile, isTrue);

      final contents = await SharedAnnotationFile.readFile(_standaloneFixture);
      await expectLater(
        store.mergeImported(contents.annotations, sameBook: true),
        throwsA(isA<FormatException>()),
      );
      // Corrupt file on disk MUST remain completely untouched!
      expect(await annFile.readAsString(), corruptBytes);
      expect(store.items, isEmpty);

      // Direct disk merge helper must also refuse to overwrite corrupt file.
      await expectLater(
        AnnotationStore.mergeIntoBookOnDisk(
          storage: storage,
          book: book,
          incoming: contents.annotations,
          sameBook: true,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(await annFile.readAsString(), corruptBytes);
    });
  });

  group('Sync backup annotations integration and Clarifications (a) & export-after-import', () {
    late Directory temp;
    late LibraryStorage storage;
    late TranscriptCache cache;
    late AlignmentService alignment;
    late LibraryStore store;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('echoleaf_sync_ann_');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      cache = TranscriptCache(
        directory: Directory('${temp.path}/transcript_cache'),
      );
      alignment = AlignmentService(
        storage: storage,
        transcriptCache: cache,
        transcriberFactory: () => throw StateError('Whisper must not be opened'),
      );
      store = LibraryStore(
        alignment: alignment,
        audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
      );
    });

    tearDown(() async {
      store.dispose();
      await temp.delete(recursive: true);
    });

    Future<StoredBook> createBook({
      String id = 'book',
      List<TextSegment> segments = _fixtureSegments,
      String audioContent = 'fixture audio',
      DateTime? progressUpdatedAt,
    }) async {
      final dir = await storage.bookDir(id);
      final audio = await File(
        '${dir.path}/audiobook.m4b',
      ).writeAsString(audioContent);
      final book = StoredBook(
        id: id,
        title: 'Fixture',
        author: 'Test Author',
        segments: segments,
        audioPath: audio.path,
        addedAt: DateTime.utc(2026),
        progressUpdatedAt: progressUpdatedAt,
      );
      await storage.save(book);
      await store.load();
      return store.bookById(id)!;
    }

    test('imports sync-backup-annotations fixture, keeps local newer progress without stopping merge, and re-exports imported annotations immediately', () async {
      final book = await createBook(
        progressUpdatedAt: DateTime.utc(2026, 12, 8, 12, 0),
      );
      final annStore = AnnotationStore(storage: storage, book: book);
      addTearDown(annStore.dispose);
      await annStore.load();

      final restored = await store.importSyncBackup(
        book,
        _backupAnnotationsFixture,
        annotationStore: annStore,
      );
      // Local progress is newer, yet annotations STILL merge!
      expect(restored.progressOutcome, SyncProgressOutcome.keptLocalNewer);
      expect(
        restored.annotationSummary,
        const AnnotationImportSummary(added: 4, alreadyHere: 0, unplaced: 0),
      );
      expect(annStore.items, hasLength(4));

      // Notice shows restore + kept-local + annotation counts line (none replaces another).
      final notice = formatSyncBackupRestoreNotice(
        transcriptCacheFailed: restored.transcriptCacheFailed,
        progressOutcome: restored.progressOutcome,
        annotationSummary: restored.annotationSummary,
      );
      expect(
        notice,
        'Sync backup restored.\n'
        'Kept your place on this device, it was newer\n'
        'Added 4 highlights and notes',
      );

      // Export immediately after import MUST contain all 4 imported annotations with exact IDs!
      final exported = File('${temp.path}/reexport.inkecho-sync.json');
      await store.exportSyncBackup(
        restored.book,
        exported,
        appVersion: '0.2.4',
        durationSeconds: 3.5,
        annotationStore: annStore,
      );
      final decoded = await SyncBackup.read(exported);
      expect(decoded.annotations, isNotNull);
      expect(
        decoded.annotations!.items.map((a) => a.id).toList(),
        [
          '6F1B2C34-9A1D-4E5B-8C7F-0123456789AB',
          'lq3f9k2note',
          'B0000000-0000-4000-8000-000000000003',
          'lq3f9k2range',
        ],
      );
    });

    test('Clarification (a): matching audio + differing text edition without usable transcript still merges annotations and surfaces both lines', () async {
      // Different edition: chapter-1 has slightly altered text, appendix-🌿 matches, no transcript in backup.
      const differentEdition = [
        TextSegment(id: 'chapter-1', text: 'Please call me Ishmael today.'),
        TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
      ];
      final book = await createBook(id: 'diff', segments: differentEdition);
      final annStore = AnnotationStore(storage: storage, book: book);
      addTearDown(annStore.dispose);
      await annStore.load();

      final raw =
          jsonDecode(_backupAnnotationsFixture.readAsStringSync())
              as Map<String, dynamic>;
      raw.remove('transcript');
      final noTranscriptBackup = await File(
        '${temp.path}/no-transcript.inkecho-sync.json',
      ).writeAsString(jsonEncode(raw));

      late SyncBackupPartialImportException caught;
      try {
        await store.importSyncBackup(
          book,
          noTranscriptBackup,
          annotationStore: annStore,
        );
        fail('Expected SyncBackupPartialImportException');
      } on SyncBackupPartialImportException catch (e) {
        caught = e;
      }

      // Alignment error AND annotation counts line are both reported!
      // Items:
      // 1) highlight "me" in chapter-1 -> relocated to 12..14 (placed!)
      // 2) whole-paragraph note "Call me Ishmael." in chapter-1 -> sameBook=false & text differs (unplaced!)
      // 3) whole-paragraph bookmark "Café déjà vu." in appendix-🌿 -> text matches (placed!)
      // 4) range highlight "déjà vu." in appendix-🌿 -> placed!
      expect(caught.alignmentError, contains('book text differs'));
      expect(
        caught.annotationSummary,
        const AnnotationImportSummary(added: 3, alreadyHere: 0, unplaced: 1),
      );
      expect(annStore.items, hasLength(3));
      expect(
        formatSyncBackupRestoreNotice(
          transcriptCacheFailed: false,
          progressOutcome: SyncProgressOutcome.none,
          alignmentError: caught.alignmentError,
          annotationSummary: caught.annotationSummary,
        ),
        'Could not import sync backup. The book text differs and this sync backup has no usable transcript.\n'
        'Added 3 highlights and notes, 1 could not be placed',
      );
    });

    test('Clarification (a): mismatched audio imports NOTHING (0 annotations)', () async {
      final book = await createBook(
        id: 'wrong-audio',
        audioContent: 'completely different audio file',
      );
      final annStore = AnnotationStore(storage: storage, book: book);
      addTearDown(annStore.dispose);
      await annStore.load();

      await expectLater(
        store.importSyncBackup(
          book,
          _backupAnnotationsFixture,
          annotationStore: annStore,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('different audiobook file'),
          ),
        ),
      );
      expect(annStore.items, isEmpty);
    });
  });

  group('Annotations panel UI (Export/Import side by side & live reader update)', () {
    testWidgets(
      'empty list keeps Import reachable, imports immediately into open reader and list, exports right after import, and reports dedup counts',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_ann_ui_'),
        );
        addTearDown(() => temp!.delete(recursive: true));

        final storage = LibraryStorage(root: Directory('${temp!.path}/Books'));
        final store = LibraryStore(storage: storage);
        addTearDown(store.dispose);

        final book = StoredBook(
          id: 'ui-book',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026),
        );
        await tester.runAsync(() async {
          await storage.save(book);
          await store.load();
        });

        final annStore = AnnotationStore(storage: storage, book: book);
        await tester.runAsync(() => annStore.load());

        var pickCalls = 0;
        File? nextPickFile = _standaloneFixture;
        File? exportedFile;

        await tester.binding.setSurfaceSize(const Size(412, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: store.latestBook(book),
              annotationStore: annStore,
              pageTurnMode: PageTurnMode.none,
              appVersionOverride: '0.2.4',
              pickFileOverride: ({
                required dialogTitle,
                required allowedExtensions,
              }) async {
                pickCalls++;
                return nextPickFile;
              },
              exportFileOverride: ({
                required context,
                required dialogTitle,
                required fileName,
                required mimeType,
                required allowedExtensions,
                required writeFile,
              }) async {
                final dest = File('${temp.path}/$fileName');
                await writeFile(dest);
                exportedFile = dest;
                return AppFileExportOutcome.saved;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap center of page to show reader chrome, then open overflow -> All annotations.
        await tester.tapAt(const Offset(206, 430));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('All annotations'));
        await tester.pumpAndSettle();

        // When empty: Import is reachable & enabled; Export is disabled side by side.
        final exportBtn = find.byKey(
          const ValueKey<String>('annotations_export_button'),
        );
        final importBtn = find.byKey(
          const ValueKey<String>('annotations_import_button'),
        );
        expect(exportBtn, findsOneWidget);
        expect(importBtn, findsOneWidget);
        expect(tester.widget<ButtonStyleButton>(exportBtn).onPressed, isNull);
        expect(
          tester.widget<ButtonStyleButton>(importBtn).onPressed,
          isNotNull,
        );

        Future<void> drainIo() async {
          for (var i = 0; i < 40; i++) {
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
            if (tester.widget<ButtonStyleButton>(importBtn).onPressed != null) {
              break;
            }
          }
          await tester.pumpAndSettle();
        }

        // Tap Import: merges all 4 fixture items at once!
        await tester.tap(importBtn);
        await drainIo();

        expect(pickCalls, 1);
        expect(annStore.items, hasLength(4));
        expect(
          find.byKey(const ValueKey<String>('annotations_import_result')),
          findsOneWidget,
        );
        expect(find.text('Added 4 highlights and notes'), findsOneWidget);
        expect(annStore.items, hasLength(4));
        // Export button is now enabled right away!
        expect(
          tester.widget<ButtonStyleButton>(exportBtn).onPressed,
          isNotNull,
        );

        // Tap Export immediately after Import -> exported file contains all 4 imported items!
        await tester.tap(exportBtn);
        await drainIo();

        expect(exportedFile, isNotNull);
        expect(exportedFile!.path, endsWith('Fixture annotations.json'));
        final exportedContents = await tester.runAsync(
          () => SharedAnnotationFile.readFile(exportedFile!),
        );
        expect(exportedContents!.annotations.items, hasLength(4));
        expect(
          exportedContents.annotations.items.map((a) => a.id).toSet(),
          {
            '6F1B2C34-9A1D-4E5B-8C7F-0123456789AB',
            'lq3f9k2note',
            'B0000000-0000-4000-8000-000000000003',
            'lq3f9k2range',
          },
        );

        // Tap Import again -> all 4 reported as already here!
        nextPickFile = _backupAnnotationsFixture;
        await tester.tap(importBtn);
        await drainIo();
        expect(
          find.text('Added 0 highlights and notes, 4 were already here'),
          findsOneWidget,
        );

        // Close sheet and verify the imported inline note is ALREADY visible in the open reader without reopening!
        Navigator.of(tester.element(importBtn)).pop();
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Opening line, with "quotes"'),
          findsOneWidget,
        );
      },
    );
  });
}
