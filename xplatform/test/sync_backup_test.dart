import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/whisper/alignment_choice.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';

final fixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup.inkecho-sync.json',
);

final androidFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-android.inkecho-sync.json',
);

final tokenizerFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-tokenizer.json',
);

const fixtureSegments = [
  TextSegment(id: 'chapter-1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
];

const changedSegments = [
  TextSegment(id: 'new-chapter-1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
];

Map<String, dynamic> fixtureJson() =>
    jsonDecode(fixture.readAsStringSync()) as Map<String, dynamic>;

void main() {
  test('decodes and re-encodes the shared SwiftPM golden file', () async {
    final backup = await SyncBackup.read(fixture);
    expect(backup.toJson(), fixtureJson());
    expect(backup.app, (platform: 'ios', version: '0.2.2'));
    expect(backup.partsSha256, hasLength(2));
    expect(backup.transcript!.words.first.confidence, 1);
    expect(backup.transcript!.words.last.text, 'vu.');
    expect(backup.alignment['wordTimes'], hasLength(2));
    expect(bookWordListSha256(fixtureSegments), backup.book.wordListSha256);
  });

  test('decodes and re-encodes the Dart-generated Android fixture', () async {
    final raw =
        jsonDecode(androidFixture.readAsStringSync()) as Map<String, dynamic>;
    final backup = await SyncBackup.read(androidFixture);
    expect(backup.toJson(), raw);
    expect(backup.app.platform, 'android');
    expect(backup.partsSha256, isNull);
    expect(backup.alignment.containsKey('wordTimes'), isFalse);
    final words = backup.alignment['words'] as List<dynamic>;
    expect(words, hasLength(2));
    expect(
      words.every((w) => (w as Map<String, dynamic>)['audioIndex'] == -1),
      isTrue,
    );
    expect(bookWordListSha256(fixtureSegments), backup.book.wordListSha256);
  });

  test('matches the shared cross-platform tokenizer fixture exactly', () {
    final data =
        jsonDecode(tokenizerFixture.readAsStringSync()) as Map<String, dynamic>;
    final text = data['text'] as String;
    final expected = (data['words'] as List<dynamic>).cast<String>();
    final actual = tokenizeWords(text);
    expect(actual.length, expected.length);
    expect(actual, expected);
    final ranges = sentenceWordRanges('$text Next.');
    expect(ranges.map((r) => (r.start, r.end)).toList(), [(0, 3), (3, 4)]);
  });

  test('seekTimeForParagraph uses shared tokenizeWords for segment offsets', () {
    const segments = [
      TextSegment(id: 'seg-1', text: 'Call\u0085me\u200bIsh\ufeffmael.'),
      TextSegment(id: 'seg-2', text: 'Alpha beta gamma'),
    ];
    final map = AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'seg-1',
          wordIndex: 0,
          startSeconds: 0.0,
          endSeconds: 1.0,
          audioIndex: -1,
          confidence: 1,
        ),
        WordAnchor(
          segmentId: 'seg-2',
          wordIndex: 1,
          startSeconds: 4.0,
          endSeconds: 5.0,
          audioIndex: -1,
          confidence: 1,
        ),
      ],
      sentences: const [],
      createdAt: DateTime.utc(2026),
      modelIdentifier: Aligner.defaultModelIdentifier,
    );
    // seg-1 has 3 shared tokens (not 2 as with \s+), so seg-2 word 0 is at
    // global index 3 of [0..4] -> 3.0 s instead of 2.667 s.
    expect(
      AlignmentService.seekTimeForParagraph(
        map,
        segments: segments,
        segmentId: 'seg-2',
        wordIndex: 0,
      ),
      closeTo(3.0, 1e-9),
    );
  });

  test('hashes exact tokens and length-frames Unicode segment IDs', () {
    final equivalent = [
      const TextSegment(
        id: 'chapter-1',
        text: '\u0085Call\u200bme\nIshmael.',
      ),
      const TextSegment(id: 'appendix-🌿', text: 'Café déjà vu.\u3000'),
    ];
    final hash = bookWordListSha256(fixtureSegments);
    expect(bookWordListSha256(equivalent), hash);
    expect(bookWordListSha256(changedSegments), isNot(hash));
    expect(bookWordListSha256(fixtureSegments.reversed), isNot(hash));
    expect(
      bookWordListSha256([
        const TextSegment(id: 'chapter-1', text: 'call me Ishmael.'),
        fixtureSegments.last,
      ]),
      isNot(hash),
    );
    expect(
      bookWordListSha256([
        const TextSegment(id: 'chapter-1', text: 'Call\ufeffme Ishmael.'),
        fixtureSegments.last,
      ]),
      isNot(hash),
    );
  });

  test('accepts omitted and null transcripts and always omits on encode', () {
    final json = fixtureJson();
    for (final input in [
      json..remove('transcript'),
      {...json, 'transcript': null},
    ]) {
      final backup = SyncBackup.fromJson(input);
      expect(backup.transcript, isNull);
      expect(backup.toJson().containsKey('transcript'), isFalse);
    }
  });

  test(
    'rejects unsupported versions, invalid partsSha256, unsafe model IDs and invalid timings',
    () {
      expect(
        () => SyncBackup.fromJson({...fixtureJson(), 'format': 2}),
        throwsFormatException,
      );
      expect(
        () => SyncBackup.fromJson({'hello': 'world'}),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'This file is not an Echoleaf sync backup.',
          ),
        ),
      );
      for (final badParts in [
        <Object>[],
        ['1d731f7cc5e0f60e06ee6cf1c7ece3e71610f69591fb35230a6c80be598818f7'],
        ['not-a-hash', 'also-not-a-hash'],
        [123, 456],
      ]) {
        final bad = fixtureJson();
        (bad['audio'] as Map<String, dynamic>)['partsSha256'] = badParts;
        expect(() => SyncBackup.fromJson(bad), throwsFormatException);
      }
      final json = fixtureJson();
      final transcript = json['transcript'] as Map<String, dynamic>;
      transcript['modelIdentifier'] = '../outside-cache';
      expect(() => SyncBackup.fromJson(json), throwsFormatException);
      transcript['modelIdentifier'] = 'base.en';
      transcript['words'] = [
        ['Call', 1, 0.5],
      ];
      expect(() => SyncBackup.fromJson(json), throwsFormatException);
    },
  );

  test('reports a friendly error when reading non-backup files', () async {
    final dir = await Directory.systemTemp.createTemp('inkecho-bad-backup-');
    addTearDown(() => dir.delete(recursive: true));
    final cases = <String, List<int>>{
      'binary.bin': [0xff, 0xfe, 0x00, 0x80],
      'text.txt': utf8.encode('not valid json {'),
      'empty.json': const [],
      'array.json': utf8.encode('[1, 2, 3]'),
      'other.json': utf8.encode('{"hello": "world"}'),
    };
    for (final entry in cases.entries) {
      final file = await File(
        '${dir.path}/${entry.key}',
      ).writeAsBytes(entry.value);
      await expectLater(
        SyncBackup.read(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'This file is not an Echoleaf sync backup.',
          ),
        ),
      );
    }
  });

  test('suggests a filename portable across the export platforms', () {
    expect(
      syncBackupFileName('  Café / déjà: vu?  '),
      'Café _ déjà_ vu_.inkecho-sync.json',
    );
    expect(syncBackupFileName('NUL'), '_NUL.inkecho-sync.json');
    expect(syncBackupFileName('...'), 'Book.inkecho-sync.json');
    expect(syncBackupFileName('.hidden'), 'hidden.inkecho-sync.json');
    expect(syncBackupFileName('.. .secret. '), 'secret.inkecho-sync.json');
    expect(syncBackupFileName('..NUL..'), '_NUL.inkecho-sync.json');

    final longAscii = syncBackupFileName('a' * 220);
    final suffix = '.inkecho-sync.json';
    expect(longAscii.endsWith(suffix), isTrue);
    expect(utf8.encode(longAscii).length, 180 + suffix.length);

    final longEmoji = syncBackupFileName('🌿' * 100);
    expect(utf8.encode(longEmoji).length, 180 + suffix.length);

    final trailingDotAfterCap = syncBackupFileName('${'a' * 179}.b');
    expect(trailingDotAfterCap, '${'a' * 179}$suffix');
  });

  group('sync backup persistence', () {
    late Directory temp;
    late LibraryStorage storage;
    late Directory cacheDirectory;
    late TranscriptCache cache;
    late AlignmentService alignment;
    late LibraryStore store;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-sync-test-');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      cacheDirectory = Directory('${temp.path}/transcript_cache');
      cache = TranscriptCache(directory: cacheDirectory);
      alignment = AlignmentService(
        storage: storage,
        transcriptCache: cache,
        transcriberFactory: () =>
            throw StateError('Whisper must not be opened'),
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

    Future<StoredBook> addBook({
      List<TextSegment> segments = fixtureSegments,
      String audio = 'fixture audio',
    }) async {
      final dir = await storage.bookDir('book');
      final file = await File('${dir.path}/audiobook.m4b').writeAsString(audio);
      final book = StoredBook(
        id: 'book',
        title: 'Fixture',
        author: 'Test Author',
        segments: segments,
        audioPath: file.path,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      await store.load();
      return book;
    }

    Future<File> writeBackup(Map<String, dynamic> json) =>
        File('${temp.path}/import.json').writeAsString(jsonEncode(json));

    test(
      'refuses a different audio hash before publishing any changes',
      () async {
        final book = await addBook(audio: 'different audiobook');
        await expectLater(
          store.importSyncBackup(book, fixture),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('different audiobook'),
            ),
          ),
        );
        expect(
          await File(
            '${File(book.audioPath!).parent.path}/alignment.json',
          ).exists(),
          isFalse,
        );
        expect(await cacheDirectory.exists(), isFalse);
        expect((await storage.find(book.id))!.alignmentPath, isNull);
      },
    );

    test(
      'persists and re-exports the original JSON and imported model ID',
      () async {
        final book = await addBook();
        final data = fixtureJson();
        final map = data['alignment'] as Map<String, dynamic>;
        map['extraMetadata'] = {
          'values': [3, 'unchanged'],
        };
        (map['words'] as List).first['extraAnchorProperty'] = 8;
        final transcript = data['transcript'] as Map<String, dynamic>;
        transcript['modelIdentifier'] = 'openai_whisper-small.en';
        final restore = await store.importSyncBackup(
          book,
          await writeBackup(data),
        );
        await store.updateProgress(book, pageInChapter: 4);
        final fresh = (await storage.find(book.id))!;
        expect(fresh.alignmentPath, restore.book.alignmentPath);
        expect(fresh.currentPageInChapter, 4);
        expect(restore.map.words.first.wordIndex, 2);
        expect(
          jsonDecode(await File(fresh.alignmentPath!).readAsString()),
          map,
        );
        expect((await storage.loadAlignment(fresh))!.words, hasLength(2));

        final audioHash = await audioSha256(File(book.audioPath!));
        expect(audioHash, SyncBackup.fromJson(data).audio.sha256);
        final cached = jsonDecode(
          await File(
            '${cacheDirectory.path}/$audioHash-openai_whisper-small.en.json',
          ).readAsString(),
        );
        expect(cached['version'], 2);
        expect(cached['modelIdentifier'], 'openai_whisper-small.en');
        expect(cached['words'].first['c'], 1);

        final export = File('${temp.path}/export.json');
        await store.exportSyncBackup(
          book,
          export,
          appVersion: '1.2.3',
          durationSeconds: 3.5,
        );
        final decoded = await SyncBackup.read(export);
        expect(decoded.app.version, '1.2.3');
        expect(decoded.audio.durationSeconds, 3.5);
        expect(decoded.audio.originalFileName, 'audiobook.m4b');
        expect(decoded.alignment, map);
        expect(decoded.transcript!.modelIdentifier, 'openai_whisper-small.en');
      },
    );

    test(
      'restores matching map-only backups, including older sparse maps',
      () async {
        final book = await addBook();
        final data = fixtureJson()..remove('transcript');
        final map = data['alignment'] as Map<String, dynamic>;
        map.remove('wordTimes');
        map.remove('audioWordStarts');
        for (final word in map['words'] as List) {
          word.remove('audioIndex');
        }
        final restore = await store.importSyncBackup(
          book,
          await writeBackup(data),
        );
        expect(await cacheDirectory.exists(), isFalse);
        expect(restore.map.audioWordStarts, isEmpty);
        expect(
          AlignmentService.seekTimeForParagraph(
            restore.map,
            segments: book.segments,
            segmentId: 'chapter-1',
            wordIndex: 2,
          ),
          0.75,
        );
        final export = File('${temp.path}/export.json');
        await store.exportSyncBackup(
          book,
          export,
          appVersion: '1.2.3',
          durationSeconds: 3.5,
        );
        final decoded = await SyncBackup.read(export);
        expect(decoded.alignment, map);
        expect(decoded.transcript, isNull);
      },
    );

    test('rejects text mismatch without a usable transcript', () async {
      final book = await addBook(segments: changedSegments);
      final data = fixtureJson()..remove('transcript');
      await expectLater(
        store.importSyncBackup(book, await writeBackup(data)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('no usable transcript'),
          ),
        ),
      );
      expect(await cacheDirectory.exists(), isFalse);
      expect((await storage.find(book.id))!.alignmentPath, isNull);
    });

    test('an unsuccessful rebuild keeps the installed map and cache', () async {
      final book = await addBook(segments: changedSegments);
      final installed = await store.importSyncBackup(book, fixture);
      final alignmentFile = File(installed.book.alignmentPath!);
      final cacheFile = cacheDirectory.listSync().whereType<File>().single;
      final oldMap = await alignmentFile.readAsString();
      final oldCache = await cacheFile.readAsString();
      final unusable = fixtureJson();
      (unusable['transcript'] as Map)['words'] = [
        ['Unrelated', 0, 1],
      ];
      await expectLater(
        store.importSyncBackup(book, await writeBackup(unusable)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('could not be aligned'),
          ),
        ),
      );
      expect(await alignmentFile.readAsString(), oldMap);
      expect(await cacheFile.readAsString(), oldCache);
    });

    test(
      'realigns changed text without Whisper and keeps restored caches keyed by model',
      () async {
        final book = await addBook(segments: changedSegments);
        final audioHash = await audioSha256(File(book.audioPath!));
        await cache.write(
          audioHash,
          const AudioTranscript(
            modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
            words: [
              AudioWord(
                text: 'Original',
                startSeconds: 0,
                endSeconds: 1,
                confidence: 1,
              ),
            ],
          ),
        );

        final iosRestore = await store.importSyncBackup(book, fixture);
        expect(
          iosRestore.map.words.map((word) => word.segmentId),
          contains('new-chapter-1'),
        );
        expect(
          iosRestore.map.words.map((word) => word.segmentId),
          isNot(contains('chapter-1')),
        );
        expect(iosRestore.map.modelIdentifier, 'openai_whisper-base.en');
        // Restoring an iOS backup keeps the existing Flutter standard cache intact.
        final flutterCached = await cache.read(
          audioHash,
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
        );
        expect(flutterCached?.words.single.text, 'Original');

        // Re-exporting the iOS-restored book picks its matching iOS transcript.
        final iosExport = File('${temp.path}/ios-export.json');
        await store.exportSyncBackup(
          iosRestore.book,
          iosExport,
          appVersion: '1.2.3',
          durationSeconds: 3.5,
        );
        final iosDecoded = await SyncBackup.read(iosExport);
        expect(
          iosDecoded.alignment['modelIdentifier'],
          'openai_whisper-base.en',
        );
        expect(
          iosDecoded.transcript!.modelIdentifier,
          'openai_whisper-base.en',
        );

        // Restoring a Flutter fast backup stores under tiny.en and is reused by fast align.
        final fastData = fixtureJson();
        (fastData['transcript'] as Map<String, dynamic>)['modelIdentifier'] =
            TranscriptionModel.fast.modelIdentifier;
        (fastData['alignment'] as Map<String, dynamic>)['modelIdentifier'] =
            TranscriptionModel.fast.modelIdentifier;
        final fastRestore = await store.importSyncBackup(
          iosRestore.book,
          await writeBackup(fastData),
        );
        expect(
          fastRestore.map.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
        final stages = await alignment
            .alignBook(fastRestore.book, model: TranscriptionModel.fast)
            .toList();
        expect(
          stages
              .map((stage) => stage.label)
              .any((label) => label.startsWith('Loaded cached transcript')),
          isTrue,
        );
        final reloaded = await storage.loadAlignment(fastRestore.book);
        expect(
          reloaded!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );

        final fastExport = File('${temp.path}/fast-export.json');
        await store.exportSyncBackup(
          fastRestore.book,
          fastExport,
          appVersion: '1.2.3',
          durationSeconds: 3.5,
        );
        final fastDecoded = await SyncBackup.read(fastExport);
        expect(
          fastDecoded.alignment['modelIdentifier'],
          TranscriptionModel.fast.modelIdentifier,
        );
        expect(
          fastDecoded.transcript!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
      },
    );

    test(
      'standard align reuses restored Apple base.en cache retaining its ID, while fast does not',
      () async {
        final book = await addBook(segments: changedSegments);
        final restored = await store.importSyncBackup(book, fixture);

        final stages = await alignment
            .alignBook(restored.book, model: TranscriptionModel.standard)
            .toList();
        expect(
          stages.any((s) => s.label.startsWith('Loaded cached transcript')),
          isTrue,
        );
        final saved = await storage.loadAlignment(restored.book);
        expect(
          saved!.modelIdentifier,
          TranscriptCache.appleStandardModelIdentifier,
        );

        await expectLater(
          alignment
              .alignBook(restored.book, model: TranscriptionModel.fast)
              .toList(),
          throwsA(isA<StateError>()),
        );
      },
    );

    test(
      'restoring Apple tiny.en backup caches under Apple ID for Fast and Light and fast reuse, while Normal does not',
      () async {
        final book = await addBook(segments: changedSegments);
        final audioHash = await audioSha256(File(book.audioPath!));
        final appleFastData = fixtureJson();
        (appleFastData['transcript'] as Map<String, dynamic>)['modelIdentifier'] =
            TranscriptCache.appleFastModelIdentifier;
        (appleFastData['alignment'] as Map<String, dynamic>)['modelIdentifier'] =
            TranscriptCache.appleFastModelIdentifier;

        final restored = await store.importSyncBackup(
          book,
          await writeBackup(appleFastData),
        );
        expect(
          restored.map.modelIdentifier,
          TranscriptCache.appleFastModelIdentifier,
        );
        expect(
          File(
            '${cacheDirectory.path}/$audioHash-${TranscriptCache.appleFastModelIdentifier}.json',
          ).existsSync(),
          isTrue,
        );

        // Fast and Light and fast both reuse the restored Apple tiny.en cache
        // and preserve its actual model identifier.
        for (final choice in [AlignmentChoice.fast, AlignmentChoice.lightFast]) {
          final stages = await alignment
              .alignBook(
                restored.book,
                model: choice.model,
                performance: choice.performance,
              )
              .toList();
          expect(
            stages.any((s) => s.label.startsWith('Loaded cached transcript')),
            isTrue,
          );
          final saved = await storage.loadAlignment(restored.book);
          expect(
            saved!.modelIdentifier,
            TranscriptCache.appleFastModelIdentifier,
          );
        }

        // Normal and Light must never pick the fast Apple cache.
        for (final choice in [AlignmentChoice.normal, AlignmentChoice.light]) {
          await expectLater(
            alignment
                .alignBook(
                  restored.book,
                  model: choice.model,
                  performance: choice.performance,
                )
                .toList(),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                'Whisper must not be opened',
              ),
            ),
          );
        }
      },
    );

    test(
      'legacy v2 caches export with the Flutter transcription model',
      () async {
        final book = await addBook();
        final data = fixtureJson()..remove('transcript');
        (data['alignment'] as Map)['modelIdentifier'] =
            'openai_whisper-small.en';
        await store.importSyncBackup(book, await writeBackup(data));
        final audioHash = await audioSha256(File(book.audioPath!));
        await cacheDirectory.create();
        final cacheFile = File('${cacheDirectory.path}/$audioHash.json');
        await cacheFile.writeAsString(
          jsonEncode({
            'version': 2,
            'words': [
              {'t': 'Call', 's': 0.25, 'e': 0.2, 'c': 0.8},
            ],
          }),
        );
        final export = File('${temp.path}/export.json');
        await store.exportSyncBackup(
          book,
          export,
          appVersion: '1.2.3',
          durationSeconds: 3.5,
        );
        final decoded = await SyncBackup.read(export);
        expect(
          decoded.transcript!.modelIdentifier,
          'sherpa-onnx-whisper-base.en-int8',
        );
        expect(decoded.transcript!.words.single.confidence, 1);
        expect(decoded.transcript!.words.single.endSeconds, 0.25);
      },
    );

    test(
      'rebuilds invalid matching maps if a transcript is available',
      () async {
        final book = await addBook();
        final data = fixtureJson();
        (data['alignment']['wordTimes'] as List).first['wordIndices'] = [
          999,
          1,
          2,
        ];

        final restored = await store.importSyncBackup(
          book,
          await writeBackup(data),
        );
        expect(restored.map.words.first.wordIndex, 2);
        expect(
          jsonDecode(
            await File(restored.book.alignmentPath!).readAsString(),
          )['wordTimes'],
          isNull,
        );

        data.remove('transcript');
        await expectLater(
          store.importSyncBackup(book, await writeBackup(data)),
          throwsFormatException,
        );
      },
    );

    test(
      'restores the map and reports a failed transcript cache write',
      () async {
        final book = await addBook();
        await File(cacheDirectory.path).writeAsString('blocks cache creation');

        final restored = await store.importSyncBackup(book, fixture);

        expect(restored.transcriptCacheFailed, isTrue);
        final fresh = (await storage.find(book.id))!;
        expect((await storage.loadAlignment(fresh))!.words, hasLength(2));
      },
    );

    test(
      'blocks other book file operations while a restore is in flight',
      () async {
        final book = await addBook();
        final importing = store.importSyncBackup(book, fixture);
        expect(() => store.startAlignment(book), throwsFormatException);
        await expectLater(
          store.attachAudio(book, File(book.audioPath!)),
          throwsFormatException,
        );
        await expectLater(store.delete(book), throwsFormatException);
        expect(await store.reimportBook(book), isNull);
        expect(store.lastError, contains('already in progress'));
        await importing;
        expect(store.isAudioBusy(book.id), isFalse);
      },
    );

    test('stale progress writes cannot recreate a removed book', () async {
      final book = await addBook();
      final dir = File(book.audioPath!).parent;

      final removing = store.delete(book);
      await store.updateProgress(book, pageInChapter: 1);
      await removing;

      expect(store.books, isEmpty);
      expect(await dir.exists(), isFalse);
    });

    test('records the source basename on single-file replacement', () async {
      final book = await addBook();
      await store.importSyncBackup(book, fixture);
      final replacement = await File(
        '${temp.path}/pick.m4b',
      ).writeAsString('new audio');
      final updated = await store.attachAudio(
        book,
        replacement,
        originalFileName: 'Original.m4b',
      );
      expect(updated.alignmentPath, isNull);
      expect(
        (await storage.find(book.id))!.audioOriginalFileName,
        'Original.m4b',
      );
      final second = await File(
        '${temp.path}/Second.mp3',
      ).writeAsString('other audio');
      final replaced = await store.attachAudio(book, second);
      expect(
        (await storage.find(book.id))!.audioOriginalFileName,
        'Second.mp3',
      );
      expect(await File(updated.audioPath!).exists(), isFalse);
      expect(await File(replaced.audioPath!).readAsString(), 'other audio');
    });

    test('restores the Dart-generated Android fixture cleanly', () async {
      final book = await addBook();
      final restored = await store.importSyncBackup(book, androidFixture);
      expect(restored.transcriptCacheFailed, isFalse);
      expect(restored.map.words, hasLength(2));
      expect(restored.map.words.every((w) => w.audioIndex == -1), isTrue);
      expect(
        AlignmentService.seekTimeForParagraph(
          restored.map,
          segments: book.segments,
          segmentId: 'chapter-1',
          wordIndex: 2,
        ),
        0.75,
      );
    });

    test('refuses export when audio duration is unknown or non-positive', () async {
      final book = await addBook();
      await store.importSyncBackup(book, fixture);
      final export = File('${temp.path}/zero-duration.json');
      for (final invalid in [0.0, -1.0, double.nan, double.infinity]) {
        await expectLater(
          store.exportSyncBackup(
            book,
            export,
            appVersion: '1.2.3',
            durationSeconds: invalid,
          ),
          throwsFormatException,
        );
      }
      expect(await export.exists(), isFalse);
    });

    test(
      'restores multipart backups by ordered part hashes with strict < 1s duration check and exports partsSha256',
      () async {
        final book = await addBook(audio: 're-encoded merged audio bytes');
        final bookDir = File(book.audioPath!).parent;
        final parts = (fixtureJson()['audio'] as Map<String, dynamic>)['partsSha256']
            as List<dynamic>;
        await File('${bookDir.path}/chapters.json').writeAsString(
          jsonEncode({
            'chapters': [
              {'title': 'Part 1', 'startSeconds': 0.0},
              {'title': 'Part 2', 'startSeconds': 1.75},
            ],
            'partsSha256': parts,
          }),
        );

        // Unknown attached duration is rejected on merged-hash mismatch.
        await expectLater(
          store.importSyncBackup(book, fixture),
          throwsFormatException,
        );
        // Exact 1.0s difference is rejected (strict < 1 s).
        await expectLater(
          store.importSyncBackup(book, fixture, attachedDurationSeconds: 4.5),
          throwsFormatException,
        );
        await expectLater(
          store.importSyncBackup(book, fixture, attachedDurationSeconds: 2.5),
          throwsFormatException,
        );
        expect(await cacheDirectory.exists(), isFalse);

        // Reordered part hashes are rejected even with identical duration.
        final reordered = fixtureJson();
        (reordered['audio'] as Map<String, dynamic>)['partsSha256'] =
            parts.reversed.toList();
        await expectLater(
          store.importSyncBackup(
            book,
            await writeBackup(reordered),
            attachedDurationSeconds: 3.5,
          ),
          throwsFormatException,
        );

        // Matching ordered parts and a duration delta under 1s use the local
        // merged file's hash and the imported transcript's model cache key.
        final restored = await store.importSyncBackup(
          book,
          fixture,
          attachedDurationSeconds: 4.49,
        );
        expect(restored.transcriptCacheFailed, isFalse);
        expect(restored.map.words, hasLength(2));
        final localMergedHash = await audioSha256(File(book.audioPath!));
        final cacheKey = TranscriptCache.cacheKey(
          localMergedHash,
          TranscriptCache.appleStandardModelIdentifier,
        );
        expect(
          await File('${cacheDirectory.path}/$cacheKey.json').exists(),
          isTrue,
        );

        // Export carries partsSha256 from chapters.json.
        final exported = File('${temp.path}/multipart-export.json');
        await store.exportSyncBackup(
          restored.book,
          exported,
          appVersion: '1.2.3',
          durationSeconds: 4.49,
        );
        final decoded = await SyncBackup.read(exported);
        expect(decoded.partsSha256, parts.cast<String>());
        expect(
          decoded.transcript?.modelIdentifier,
          TranscriptCache.appleStandardModelIdentifier,
        );
      },
    );

    test(
      'reports the legacy multipart hint only when reattaching can help, and ordinary mismatch otherwise',
      () async {
        final book = await addBook(audio: 'legacy merged audio bytes');
        final bookDir = File(book.audioPath!).parent;
        final chaptersFile = File('${bookDir.path}/chapters.json');
        await chaptersFile.writeAsString(
          jsonEncode({
            'chapters': [
              {'title': 'Part 1', 'startSeconds': 0.0},
              {'title': 'Part 2', 'startSeconds': 1.75},
            ],
          }),
        );

        // Matching legacy join: backup has 2 usable part hashes and known duration.
        await expectLater(
          store.importSyncBackup(book, fixture, attachedDurationSeconds: 3.5),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This audiobook was joined from several files before backups '
                  'could recognise it. Attach the parts again, then import '
                  'the backup.',
            ),
          ),
        );

        // Single-file backup (no partsSha256) -> ordinary mismatch.
        final noParts = fixtureJson();
        (noParts['audio'] as Map<String, dynamic>).remove('partsSha256');
        await expectLater(
          store.importSyncBackup(
            book,
            await writeBackup(noParts),
            attachedDurationSeconds: 3.5,
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This sync backup belongs to a different audiobook file.',
            ),
          ),
        );

        // Backup part count differs from local chapter count -> ordinary mismatch.
        final threeParts = fixtureJson();
        final audioMap = threeParts['audio'] as Map<String, dynamic>;
        audioMap['partsSha256'] = [
          ...(audioMap['partsSha256'] as List<dynamic>),
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        ];
        await expectLater(
          store.importSyncBackup(
            book,
            await writeBackup(threeParts),
            attachedDurationSeconds: 3.5,
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This sync backup belongs to a different audiobook file.',
            ),
          ),
        );

        // Unknown backup duration (0) -> ordinary mismatch.
        final zeroDuration = fixtureJson();
        (zeroDuration['audio'] as Map<String, dynamic>)['durationSeconds'] = 0;
        await expectLater(
          store.importSyncBackup(
            book,
            await writeBackup(zeroDuration),
            attachedDurationSeconds: 3.5,
          ),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This sync backup belongs to a different audiobook file.',
            ),
          ),
        );

        // Corrupt chapters.json gives no evidence of a legacy join -> ordinary mismatch.
        await chaptersFile.writeAsString('{not valid json');
        await expectLater(
          store.importSyncBackup(book, fixture, attachedDurationSeconds: 3.5),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This sync backup belongs to a different audiobook file.',
            ),
          ),
        );

        expect(await cacheDirectory.exists(), isFalse);
      },
    );

    test(
      'single-file replacement clears previous multipart chapters.json and rolls back sidecars on swap failure',
      () async {
        final book = await addBook(audio: 'old merged audio');
        final bookDir = File(book.audioPath!).parent;
        final parts =
            (fixtureJson()['audio'] as Map<String, dynamic>)['partsSha256']
                as List<dynamic>;
        final chaptersFile = File('${bookDir.path}/chapters.json');
        final chaptersContent = jsonEncode({
          'chapters': [
            {'title': 'Part 1', 'startSeconds': 0.0},
            {'title': 'Part 2', 'startSeconds': 1.75},
          ],
          'partsSha256': parts,
        });
        await chaptersFile.writeAsString(chaptersContent);
        await store.importSyncBackup(
          book,
          fixture,
          attachedDurationSeconds: 3.5,
        );
        final alignmentFile = File('${bookDir.path}/alignment.json');
        expect(await alignmentFile.exists(), isTrue);

        // Failed staging (missing source) leaves sidecars untouched.
        await expectLater(
          store.attachAudio(book, File('${temp.path}/missing.m4b')),
          throwsA(isA<FileSystemException>()),
        );
        expect(await chaptersFile.readAsString(), chaptersContent);
        expect(await alignmentFile.exists(), isTrue);

        // Failed swap (blocked destination path) restores retired sidecars.
        final blockingDir = Directory('${bookDir.path}/audiobook.blocked');
        await blockingDir.create();
        final blockedSource = await File(
          '${temp.path}/new.blocked',
        ).writeAsString('blocked audio');
        await expectLater(
          store.attachAudio(book, blockedSource),
          throwsA(isA<FileSystemException>()),
        );
        expect(await chaptersFile.readAsString(), chaptersContent);
        expect(await alignmentFile.exists(), isTrue);
        await blockingDir.delete();

        // Successful single-file replacement clears chapters.json and alignment.json.
        final replacement = await File(
          '${temp.path}/single.m4b',
        ).writeAsString('single replacement audio');
        final updated = await store.attachAudio(book, replacement);
        expect(updated.alignmentPath, isNull);
        expect(await chaptersFile.exists(), isFalse);
        expect(await alignmentFile.exists(), isFalse);
        await expectLater(
          store.importSyncBackup(updated, fixture, attachedDurationSeconds: 3.5),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'This sync backup belongs to a different audiobook file.',
            ),
          ),
        );
      },
    );

    test(
      'reimportBook deletes alignment.json and clears alignmentPath when text hash changes, and keeps it when unchanged',
      () async {
        final sampleEpub = File('test/fixtures/sample.epub');
        final importedSample = await const EPUBImporter().importBook(sampleEpub);

        // 1) Text changes: book starts with fixtureSegments, but book.epub is sample.epub.
        final book = await addBook();
        final restored = await store.importSyncBackup(book, fixture);
        final bookDir = File(restored.book.audioPath!).parent;
        await sampleEpub.copy('${bookDir.path}/book.epub');
        expect(await File('${bookDir.path}/alignment.json').exists(), isTrue);

        final reimported = await store.reimportBook(restored.book);
        expect(reimported, isNotNull);
        expect(reimported!.alignmentPath, isNull);
        expect(await File('${bookDir.path}/alignment.json').exists(), isFalse);
        expect((await storage.find(book.id))!.alignmentPath, isNull);

        // 2) Text unchanged: segments match sample.epub, alignment is preserved.
        final fakeAlignmentPath = '${bookDir.path}/alignment.json';
        await File(fakeAlignmentPath).writeAsString('{}');
        final sameTextBook = StoredBook(
          id: book.id,
          title: importedSample.title,
          author: importedSample.author,
          segments: importedSample.segments,
          audioPath: book.audioPath,
          alignmentPath: fakeAlignmentPath,
          addedAt: book.addedAt,
        );
        await storage.save(sameTextBook);
        await store.load();

        final reimportedSame = await store.reimportBook(sameTextBook);
        expect(reimportedSame, isNotNull);
        expect(reimportedSame!.alignmentPath, fakeAlignmentPath);
        expect(await File(fakeAlignmentPath).exists(), isTrue);
        expect((await storage.find(book.id))!.alignmentPath, fakeAlignmentPath);
      },
    );

    test(
      'attachAudioParts records ordered partsSha256 in compatible chapters.json',
      () async {
        final hasFfmpeg =
            (await Process.run('ffmpeg', ['-version'])).exitCode == 0 &&
            (await Process.run('ffprobe', ['-version'])).exitCode == 0;
        if (!hasFfmpeg) return;

        final book = await addBook();
        final part1 = await File(
          '${temp.path}/Part 1.wav',
        ).writeAsBytes(_silentWavBytes(sampleCount: 1600, fillByte: 1));
        final part2 = await File(
          '${temp.path}/Part 2.wav',
        ).writeAsBytes(_silentWavBytes(sampleCount: 1600, fillByte: 2));

        final expectedHashes = [
          await audioSha256(part1),
          await audioSha256(part2),
        ];

        final updated = await store.attachAudioParts(book, [part2, part1]);
        final bookDir = File(updated.audioPath!).parent;
        final chaptersFile = File('${bookDir.path}/chapters.json');
        expect(await chaptersFile.exists(), isTrue);
        final chaptersJson =
            jsonDecode(await chaptersFile.readAsString())
                as Map<String, dynamic>;
        expect(chaptersJson['chapters'], hasLength(2));
        expect(chaptersJson['partsSha256'], expectedHashes);

        // Replacing multipart audio retires old alignment and writes fresh hashes.
        final alignmentFile = File('${bookDir.path}/alignment.json');
        await alignmentFile.writeAsString('{}');
        final part3 = await File(
          '${temp.path}/Part 1.wav',
        ).writeAsBytes(_silentWavBytes(sampleCount: 1600, fillByte: 3));
        final part4 = await File(
          '${temp.path}/Part 2.wav',
        ).writeAsBytes(_silentWavBytes(sampleCount: 1600, fillByte: 4));
        final replacementHashes = [
          await audioSha256(part3),
          await audioSha256(part4),
        ];
        final replaced = await store.attachAudioParts(updated, [part4, part3]);
        expect(replaced.alignmentPath, isNull);
        expect(await alignmentFile.exists(), isFalse);
        final replacedChapters =
            jsonDecode(await chaptersFile.readAsString())
                as Map<String, dynamic>;
        expect(replacedChapters['partsSha256'], replacementHashes);

        // Staging chapters.incoming.json failure leaves existing audio/sidecars intact.
        final incomingChaptersBlocker = Directory(
          '${bookDir.path}/chapters.incoming.json',
        );
        await incomingChaptersBlocker.create();
        await alignmentFile.writeAsString('{}');
        await expectLater(
          store.attachAudioParts(replaced, [part1, part2]),
          throwsA(isA<FileSystemException>()),
        );
        expect(
          jsonDecode(await chaptersFile.readAsString())['partsSha256'],
          replacementHashes,
        );
        expect(await alignmentFile.exists(), isTrue);
        await incomingChaptersBlocker.delete();

        // Chapters publish failure before save rolls back audio and alignment.
        await chaptersFile.delete();
        final chaptersBlocker = Directory('${bookDir.path}/chapters.json');
        await chaptersBlocker.create();
        final freshM4b = await File(
          '${temp.path}/before-publish-fail.m4b',
        ).writeAsString('before publish fail');
        final withM4b = await store.attachAudio(replaced, freshM4b);
        await store.importSyncBackup(
          withM4b,
          await writeBackup({
            ...fixtureJson(),
            'audio': {
              'sha256': await audioSha256(File(withM4b.audioPath!)),
              'durationSeconds': 3.5,
              'originalFileName': 'before-publish-fail.m4b',
            },
          }),
        );
        await expectLater(
          store.attachAudioParts(withM4b, [part1, part2]),
          throwsA(isA<FileSystemException>()),
        );
        final savedAfterPublishFail = (await storage.find(book.id))!;
        expect(savedAfterPublishFail.audioPath, '${bookDir.path}/audiobook.m4b');
        expect(
          savedAfterPublishFail.alignmentPath,
          '${bookDir.path}/alignment.json',
        );
        expect(await File('${bookDir.path}/audiobook.m4b').exists(), isTrue);
        expect(await File('${bookDir.path}/audiobook.wav').exists(), isFalse);
        expect(await File('${bookDir.path}/alignment.json').exists(), isTrue);
        expect(
          await File('${bookDir.path}/chapters.incoming.json').exists(),
          isFalse,
        );
        await chaptersBlocker.delete();
      },
    );

    test(
      'validated attach cleans stale real .retire-* dirs without touching symlinks or other dirs, and preserves old audio on failed record save',
      () async {
        final book = await addBook(audio: 'initial audio');
        final bookDir = File(book.audioPath!).parent;
        final staleRetire = await Directory(
          '${bookDir.path}/.retire-stale',
        ).create();
        await File('${staleRetire.path}/chapters.json').writeAsString('{}');
        final unrelatedDir = await Directory(
          '${bookDir.path}/.other-dir',
        ).create();
        final externalTarget = await Directory(
          '${temp.path}/external-target',
        ).create();
        final targetSentinel = await File(
          '${externalTarget.path}/keep.txt',
        ).writeAsString('keep');
        final retireLink = await Link(
          '${bookDir.path}/.retire-link',
        ).create(externalTarget.path);

        final replacement = await File(
          '${temp.path}/next.mp3',
        ).writeAsString('next audio');
        await store.attachAudio(book, replacement);

        expect(await staleRetire.exists(), isFalse);
        expect(await unrelatedDir.exists(), isTrue);
        expect(
          FileSystemEntity.typeSync(retireLink.path, followLinks: false),
          FileSystemEntityType.link,
        );
        expect(await targetSentinel.exists(), isTrue);

        // Failed record save leaves previous different-extension audio on disk.
        final failingStorage = _FailingSaveStorage(
          root: Directory('${temp.path}/Books'),
        );
        final failingStore = LibraryStore(
          storage: failingStorage,
          audioProbe: (_, {fileName}) async =>
              const AudioProbeResult.playable(),
        );
        addTearDown(failingStore.dispose);
        await failingStore.load();
        final current = (await failingStorage.find(book.id))!;
        expect(current.audioPath, '${bookDir.path}/audiobook.mp3');
        failingStorage.failNextSave = true;

        final differentExt = await File(
          '${temp.path}/another.m4b',
        ).writeAsString('another audio');
        await expectLater(
          failingStore.attachAudio(current, differentExt),
          throwsA(isA<FileSystemException>()),
        );
        expect(await File('${bookDir.path}/audiobook.mp3').exists(), isTrue);
        expect(
          (await failingStorage.find(book.id))!.audioPath,
          '${bookDir.path}/audiobook.mp3',
        );
      },
    );
  });
}

class _FailingSaveStorage extends LibraryStorage {
  bool failNextSave = false;
  _FailingSaveStorage({super.root});

  @override
  Future<void> save(StoredBook book) async {
    if (failNextSave) {
      failNextSave = false;
      throw const FileSystemException('Simulated save failure');
    }
    return super.save(book);
  }
}

Uint8List _silentWavBytes({required int sampleCount, required int fillByte}) {
  final dataLength = sampleCount * 2;
  final bytes = ByteData(44 + dataLength);
  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataLength, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little); // PCM
  bytes.setUint16(22, 1, Endian.little); // mono
  bytes.setUint32(24, 16000, Endian.little);
  bytes.setUint32(28, 32000, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  bytes.setUint32(40, dataLength, Endian.little);
  for (var i = 0; i < dataLength; i++) {
    bytes.setUint8(44 + i, fillByte);
  }
  return bytes.buffer.asUint8List();
}
