import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_merge.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';

const _segments = [
  TextSegment(
    id: 'chapter-1',
    text: 'Hello world again.\n\nSecond paragraph here.\n\nThird one now.',
  ),
  TextSegment(id: 'chapter-2', text: 'Other chapter words.'),
];

DateTime _date(String raw) => parseBackupDate(raw)!;

({String segmentId, int paragraph, int start, int end}) _anchor(String raw) {
  final parts = raw.split('/');
  final range = parts[2].split('-');
  return (
    segmentId: parts[0],
    paragraph: int.parse(parts[1]),
    start: int.parse(range[0]),
    end: int.parse(range[1]),
  );
}

String _quoteFor(String raw) {
  final a = _anchor(raw);
  final segment = _segments.where((s) => s.id == a.segmentId).firstOrNull;
  if (segment == null) return 'gone';
  final paragraphs = splitSegmentParagraphs(segment.text);
  if (a.paragraph >= paragraphs.length) return 'gone';
  final p = paragraphs[a.paragraph];
  return p.substring(a.start, a.end.clamp(a.start, p.length));
}

Annotation _local(Map<String, dynamic> j) {
  final a = _anchor(j['anchor'] as String);
  return Annotation(
    id: j['id'] as String,
    segmentId: a.segmentId,
    paragraphIndex: a.paragraph,
    kind: AnnotationKind.values.byName(j['kind'] as String),
    color: HighlightColor.values.byName(j['color'] as String),
    note: j['note'] as String?,
    quote: _quoteFor(j['anchor'] as String),
    quoteStart: a.start,
    quoteEnd: a.end,
    createdAt: _date(j['createdAt'] as String),
    updatedAt: j['updatedAt'] == null ? null : _date(j['updatedAt'] as String),
  );
}

SharedAnnotation _incoming(Map<String, dynamic> j) {
  final a = _anchor(j['anchor'] as String);
  return SharedAnnotation(
    id: j['id'] as String,
    kind: AnnotationKind.values.byName(j['kind'] as String),
    color: HighlightColor.values.byName(j['color'] as String),
    note: j['note'] as String?,
    quote: _quoteFor(j['anchor'] as String),
    segmentId: a.segmentId,
    paragraphIndex: a.paragraph,
    quoteStart: a.start,
    quoteEnd: a.end,
    createdAt: _date(j['createdAt'] as String),
    updatedAt: j['updatedAt'] == null ? null : _date(j['updatedAt'] as String),
  );
}

Map<String, Object?> _shape(Annotation a) => {
  'id': a.id,
  'kind': a.kind.name,
  'color': a.color.name,
  'note': a.note,
  'anchor': '${a.segmentId}/${a.paragraphIndex}/${a.quoteStart}-${a.quoteEnd}',
  'createdAt': a.createdAt.toUtc().millisecondsSinceEpoch,
  'updatedAt': a.updatedAt?.toUtc().millisecondsSinceEpoch,
};

Map<String, Object?> _shapeJson(Map<String, dynamic> j) => {
  'id': j['id'],
  'kind': j['kind'],
  'color': j['color'],
  'note': j['note'],
  'anchor': j['anchor'],
  'createdAt': _date(j['createdAt'] as String).millisecondsSinceEpoch,
  'updatedAt': j['updatedAt'] == null
      ? null
      : _date(j['updatedAt'] as String).millisecondsSinceEpoch,
};

StoredBook _book({
  String id = 'b1',
  List<TextSegment> segments = _segments,
  int? word,
  double? audio,
  DateTime? updatedAt,
  String? audioPath,
  String? alignmentPath,
}) => StoredBook(
  id: id,
  title: 'Fixture',
  author: 'Test Author',
  segments: segments,
  addedAt: DateTime.utc(2026, 12, 1),
  currentGlobalWordIndex: word,
  currentAudioSeconds: audio,
  progressUpdatedAt: updatedAt,
  audioPath: audioPath,
  alignmentPath: alignmentPath,
);

void main() {
  final cases = fixtureJson('merge-cases.json');
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('backup_merge_'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('annotations (M1, M2, M3)', () {
    for (final raw in cases['annotations'] as List) {
      final c = raw as Map<String, dynamic>;
      test(c['id'] as String, () async {
        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final book = _book();
        await storage.save(book);
        final file = await AnnotationStore.annotationsFileFor(storage, book.id);
        final local = [
          for (final j in c['local'] as List) _local(j as Map<String, dynamic>),
        ];
        await file.writeAsString(
          '[${local.map((a) => _encode(a.toJson())).join(',')}]',
        );
        await AnnotationStore.mergeBackupIntoBookOnDisk(
          storage: storage,
          book: book,
          incoming: SharedAnnotationList([
            for (final j in c['incoming'] as List)
              _incoming(j as Map<String, dynamic>),
          ]),
          sameBook: true,
        );
        final after = await AnnotationStore.readForBookStrict(storage, book.id);
        final got = {for (final a in after) a.id: _shape(a)};
        final want = {
          for (final j in c['expect'] as List)
            (j as Map<String, dynamic>)['id']: _shapeJson(j),
        };
        expect(got, want);
      });
    }
  });

  group('places (P0 to P3)', () {
    test('a saved time with microseconds ties a backup of the same millisecond', () {
      final saved = DateTime.utc(2026, 12, 1, 10, 0, 0, 5, 700);
      final decision = decidePlace(
        sameWordList: true,
        incoming: SyncBackupProgress(
          wordIndex: 7,
          audioSeconds: null,
          percent: 40,
          updatedAt: DateTime.utc(2026, 12, 1, 10, 0, 0, 5),
        ),
        local: _book(word: 3, updatedAt: saved),
        choice: PlacesChoice.keepMine,
        newerWins: true,
      );
      expect(decision.outcome, PlaceOutcome.usedBackup);
    });

    final hundred = [
      TextSegment(
        id: 'c1',
        text: List.generate(100, (i) => 'word$i').join(' '),
      ),
    ];
    for (final raw in cases['places'] as List) {
      final c = raw as Map<String, dynamic>;
      test(c['id'] as String, () async {
        final local = c['local'] as Map<String, dynamic>?;
        final incoming = c['incoming'] as Map<String, dynamic>;
        final book = _book(
          segments: hundred,
          word: local?['wordIndex'] as int?,
          audio: (local?['audioSeconds'] as num?)?.toDouble(),
          updatedAt: local == null ? null : _date(local['updatedAt'] as String),
        );
        final progress = SyncBackupProgress(
          wordIndex: incoming['wordIndex'] as int,
          audioSeconds: null,
          percent: incoming['wordIndex'] as int,
          updatedAt: _date(incoming['updatedAt'] as String),
        );
        final decision = decidePlace(
          sameWordList: c['sameWordList'] as bool,
          incoming: progress,
          local: book,
          choice: PlacesChoice.values.byName(c['choice'] as String),
        );
        final expectPlace = c['expect'] as Map<String, dynamic>?;
        if (c.containsKey('choiceShown')) {
          expect(decision.differs, c['choiceShown']);
        }
        if (expectPlace == null) {
          expect(decision.writes, isFalse);
          return;
        }
        final wantWord = expectPlace['wordIndex'] as int;
        final wantStamp = _date(expectPlace['updatedAt'] as String);
        if (decision.writes) {
          expect(decision.wordIndex, wantWord);
          expect(decision.progress!.updatedAt, wantStamp);
        } else {
          expect(book.currentGlobalWordIndex, wantWord);
          expect(book.progressUpdatedAt, wantStamp);
        }

        // Through the library: the place is stored with the backup's
        // timestamp, not now.
        final store = backupTestStore(
          temp,
          clock: () => DateTime.utc(2030),
        );
        addTearDown(store.dispose);
        await store.storage.save(book);
        await store.load();
        final dir = Directory('${temp.path}/archive')..createSync();
        final ebook = File('${(await store.storage.bookDir(book.id)).path}/book.epub')
          ..writeAsBytesSync(utf8.encode('stored ebook'));
        final archive = await _archiveWithPlace(
          dir,
          book,
          progress,
          c,
          sha256.convert(ebook.readAsBytesSync()).toString(),
        );
        final preview = await store.previewLibraryRestore(archive);
        expect(preview.placesDiffer, c['choiceShown'] ?? false);
        await store.restoreLibraryBackup(
          preview,
          placesChoice: PlacesChoice.values.byName(c['choice'] as String),
        );
        final stored = store.bookById(book.id)!;
        if (c['sameWordList'] as bool) {
          expect(stored.currentGlobalWordIndex ?? 0, wantWord);
          expect(stored.progressUpdatedAt, wantStamp);
        }
      });
    }
  });

  group('sync (S1 to S3)', () {
    for (final raw in cases['sync'] as List) {
      final c = raw as Map<String, dynamic>;
      if (c['hasAudio'] == false || c['audioVerifies'] == false) continue;
      test(c['id'] as String, () async {
        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cacheDir = Directory('${temp.path}/transcript_cache');
        final service = AlignmentService(
          storage: storage,
          transcriptCache: TranscriptCache(directory: cacheDir),
        );
        final dir = await storage.bookDir('b1');
        final audio = File('${dir.path}/audiobook.wav')
          ..writeAsBytesSync(List<int>.generate(2000, (i) => i % 256));
        final digest = sha256.convert(audio.readAsBytesSync()).toString();
        String? localPath;
        if (c['localAlignment'] == true) {
          localPath = '${dir.path}/alignment.json';
          File(localPath).writeAsStringSync('{"local":true}');
        }
        const model = 'sherpa-onnx-whisper-base.en-int8';
        if (c['cacheHasEntry'] == true) {
          await TranscriptCache.writeToDirectory(
            cacheDir,
            digest,
            const AudioTranscript(
              modelIdentifier: model,
              words: [AudioWord(text: 'cached', startSeconds: 0, endSeconds: 1, confidence: 1)],
            ),
          );
        }
        final book = _book(audioPath: audio.path, alignmentPath: localPath);
        final sync = File('${temp.path}/s.inkecho-sync.json');
        await _syncBackupFor(book, digest, model).writeToFile(sync);
        final result = await service.restoreLibrarySync(
          book,
          sync,
          keepLocalAlignment: localPath != null,
        );
        final want = c['expect'] as Map<String, dynamic>;
        if (want['alignment'] == 'local') {
          expect(result.kind, LibrarySyncRestoreKind.keptLocal);
          expect(result.message, want['summary']);
          expect(File(localPath!).readAsStringSync(), '{"local":true}');
        } else {
          expect(result.kind, LibrarySyncRestoreKind.applied);
          expect(File(result.alignmentPath!).existsSync(), isTrue);
        }
        expect(result.cacheWritten, want['cacheWritten']);
        expect(
          await TranscriptCache.hasEntryInDirectory(cacheDir, digest, model),
          isTrue,
        );
      });
    }
  });

  group('matching (section 4)', () {
    for (final raw in cases['matching'] as List) {
      final c = raw as Map<String, dynamic>;
      test(c['id'] as String, () {
        final locals = [
          for (final (i, j) in (c['local'] as List).indexed)
            _identity(i, j as Map<String, dynamic>),
        ];
        final backupBooks = [
          for (final b in (c['backupBooks'] as List?) ?? [c['backup']])
            (b as Map<String, dynamic>),
        ];
        final matches = matchBackupBooks([
          for (final b in backupBooks)
            (
              title: b['title'] as String? ?? 'Same',
              author: b['author'] as String? ?? 'Same',
              fingerprint: BackupFingerprint(
                wordListSha256: b['wordList'] as String? ?? 'W1',
                ebookFileSha256: b['ebookFileSha256'] as String?,
              ),
            ),
        ], locals);
        final match = matches.first;
        final want = c['expect'] as String;
        switch (want) {
          case 'match':
            expect(match, isNotNull);
          case 'no match':
            expect(match, isNull);
          case 'match, place and sync skipped, annotations merged':
            expect(match, isNotNull);
            expect(match!.sameWordList, isFalse);
          case 'both merge into L1 in manifest order, nothing imported again':
            expect(matches.length, 2);
            expect(matches.map((m) => m?.localId), ['L1', 'L1']);
          default:
            expect(match?.localId, want);
        }
      });
    }
  });
}

LocalBookIdentity _identity(int index, Map<String, dynamic> j) =>
    LocalBookIdentity(
      id: j['id'] as String? ?? 'local$index',
      title: j['title'] as String? ?? 'Same',
      author: j['author'] as String? ?? 'Same',
      addedAt: j['addedAt'] == null
          ? DateTime.utc(2026)
          : parseBackupDate(j['addedAt'])!,
      ebookFileSha256: j['ebookFileSha256'] as String?,
      ebookSourceSha256: j['ebookSourceSha256'] as String?,
      lastReadAt: j['lastRead'] == null ? null : parseBackupDate(j['lastRead']),
      wordListSha256: () => j['wordList'] as String? ?? 'W1',
    );

String _encode(Map<String, dynamic> json) => jsonEncode(json);

SyncBackup _syncBackupFor(StoredBook book, String digest, String model) {
  final words = tokenizeWords(book.segments.first.text);
  return SyncBackup(
    createdAt: DateTime.utc(2026, 12, 12, 10),
    app: (platform: 'linux', version: '0.9.0'),
    audio: (sha256: digest, durationSeconds: 0, originalFileName: 'a.wav'),
    transcript: AudioTranscript(
      modelIdentifier: model,
      words: [
        for (var i = 0; i < words.length; i++)
          AudioWord(
            text: words[i],
            startSeconds: i * 0.5,
            endSeconds: i * 0.5 + 0.4,
            confidence: 1,
          ),
      ],
    ),
    alignment: AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'chapter-1',
          wordIndex: 0,
          startSeconds: 0,
          endSeconds: 0.4,
          confidence: 1,
        ),
      ],
      sentences: const [],
      createdAt: DateTime.utc(2026, 12, 12),
      modelIdentifier: model,
    ).toJson(),
    book: (
      title: book.title,
      author: book.author,
      wordListSha256: bookWordListSha256(book.segments),
    ),
  );
}

Future<File> _archiveWithPlace(
  Directory dir,
  StoredBook book,
  SyncBackupProgress progress,
  Map<String, dynamic> c,
  String ebookSha,
) async {
  final same = c['sameWordList'] as bool;
  return writeTestArchive(
    File('${dir.path}/p.echoleaf-backup'),
    books: [
      TestArchiveBook(
        key: 'k1',
        title: book.title,
        author: book.author,
        wordListSha256: same
            ? bookWordListSha256(book.segments)
            : sha256.convert([1]).toString(),
        ebookFileSha256: same ? null : ebookSha,
        state: BackupBookState(
          annotations: const SharedAnnotationList([]),
          place: progress,
        ),
      ),
    ],
  );
}
