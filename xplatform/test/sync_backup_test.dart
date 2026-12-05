import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';

final fixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup.inkecho-sync.json',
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
    expect(backup.transcript!.words.first.confidence, 1);
    expect(backup.transcript!.words.last.text, 'vu.');
    expect(backup.alignment['wordTimes'], hasLength(2));
    expect(bookWordListSha256(fixtureSegments), backup.book.wordListSha256);
  });

  test('hashes exact tokens and length-frames Unicode segment IDs', () {
    final equivalent = [
      const TextSegment(id: 'chapter-1', text: '\ufeffCall me\nIshmael.'),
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
        const TextSegment(id: 'chapter-1', text: 'Call\u0085me Ishmael.'),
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
    'rejects unsupported versions, unsafe model IDs and invalid timings',
    () {
      expect(
        () => SyncBackup.fromJson({...fixtureJson(), 'format': 2}),
        throwsFormatException,
      );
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

  test('suggests a filename portable across the export platforms', () {
    expect(
      syncBackupFileName('  Café / déjà: vu?  '),
      'Café _ déjà_ vu_.inkecho-sync.json',
    );
    expect(syncBackupFileName('NUL'), '_NUL.inkecho-sync.json');
    expect(syncBackupFileName('...'), 'Book.inkecho-sync.json');
    expect(utf8.encode(syncBackupFileName('🌿' * 100)).length, lessThan(256));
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
      store = LibraryStore(alignment: alignment);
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
  });
}
