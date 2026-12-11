import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/persistence/json_file.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/state/library_store.dart';

final _backupAnnotationsFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-annotations.inkecho-sync.json',
);

const _fixtureSegments = [
  TextSegment(id: 'chapter-1', title: 'Chapter 1', text: 'Call me Ishmael.'),
  TextSegment(
    id: 'appendix-🌿',
    title: 'Appendix',
    text: 'Café\u2009déjà\u00a0vu.',
  ),
];

/// Holds a sync import after its isolate parse and before it returns to
/// [LibraryStore.importSyncBackup], which then merges the annotations.
class _GatedImportAlignmentService extends AlignmentService {
  _GatedImportAlignmentService({
    required super.storage,
    required super.transcriptCache,
    required super.transcriberFactory,
    required this.reached,
    required this.release,
  });

  final Completer<void> reached;
  final Completer<void> release;

  @override
  Future<
    ({
      AlignmentMap? map,
      String? path,
      bool transcriptCacheFailed,
      SyncBackupProgress? progress,
      bool matchesBook,
      double audioDurationSeconds,
      SharedAnnotationList? annotations,
      String? alignmentError,
    })
  >
  importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
  }) async {
    final result = await super.importSyncBackup(
      book,
      source,
      attachedDurationSeconds: attachedDurationSeconds,
    );
    reached.complete();
    await release.future;
    return result;
  }
}

void main() {
  group('Part D review findings 1-5', () {
    test(
      'Finding 1: closing and reopening reader mid-sync-import preserves newer edits, keeps deletions deleted, and refreshes the new open store',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_d1_');
        addTearDown(() => temp.delete(recursive: true));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        // The import parses in an isolate and then merges annotations. Hold
        // it between the two so Reader 2's edits always land mid-import,
        // before the merge, whatever the machine's load.
        final importReachedMerge = Completer<void>();
        final releaseImport = Completer<void>();
        final alignment = _GatedImportAlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
          reached: importReachedMerge,
          release: releaseImport,
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await storage.bookDir('b1');
        final audio = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final book = StoredBook(
          id: 'b1',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audio.path,
          addedAt: DateTime.utc(2026),
        );
        await storage.save(book);
        await store.load();

        // Seed two local highlights before opening Reader 1.
        final reader1Store = AnnotationStore(storage: storage, book: book);
        await reader1Store.load();
        await reader1Store.add(
          Annotation(
            id: 'h-to-delete',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            quote: 'Call',
            quoteStart: 0,
            quoteEnd: 4,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        );
        await reader1Store.add(
          Annotation(
            id: 'h-keep',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.slate,
            quote: 'Ishmael.',
            quoteStart: 8,
            quoteEnd: 16,
            createdAt: DateTime.utc(2026, 12, 2),
          ),
        );

        // Start sync import while Reader 1 is open (hashing/parsing runs in isolate).
        final importFuture = store.importSyncBackup(
          store.bookById('b1')!,
          _backupAnnotationsFixture,
          annotationStore: reader1Store,
        );

        // Reader 1 closes & disposes mid-import; Reader 2 opens a fresh store,
        // deletes h-to-delete, and adds h-new!
        reader1Store.dispose();
        final reader2Store = AnnotationStore(storage: storage, book: book);
        addTearDown(reader2Store.dispose);
        var reader2Notifications = 0;
        reader2Store.addListener(() => reader2Notifications++);
        await reader2Store.load();
        await reader2Store.remove('h-to-delete');
        await reader2Store.add(
          Annotation(
            id: 'h-new',
            segmentId: 'appendix-🌿',
            paragraphIndex: 0,
            kind: AnnotationKind.note,
            color: HighlightColor.plum,
            note: 'Added in Reader 2',
            quote: 'Café\u2009déjà\u00a0vu.',
            createdAt: DateTime.utc(2026, 12, 7, 17, 0),
          ),
        );
        final notificationsBeforeImportDone = reader2Notifications;

        // Let the parsed import go on to its merge, then wait for it.
        await importReachedMerge.future;
        releaseImport.complete();
        final restored = await importFuture;
        expect(restored.annotationSummary?.added, 4);

        // Disk MUST have: h-keep, h-new, + the 4 imported items, and NOT h-to-delete!
        final onDisk = await AnnotationStore.readForBookStrict(storage, 'b1');
        final diskIds = onDisk.map((a) => a.id).toSet();
        expect(diskIds, contains('h-keep'));
        expect(diskIds, contains('h-new'));
        expect(diskIds, isNot(contains('h-to-delete')));
        expect(diskIds, contains('6F1B2C34-9A1D-4E5B-8C7F-0123456789AB'));
        expect(diskIds, contains('lq3f9k2note'));
        expect(diskIds, contains('B0000000-0000-4000-8000-000000000003'));
        expect(diskIds, contains('lq3f9k2range'));

        // Reader 2's open store MUST ALSO have been refreshed with all 4 imported items!
        expect(reader2Notifications, greaterThan(notificationsBeforeImportDone));
        final memIds = reader2Store.items.map((a) => a.id).toSet();
        expect(memIds, diskIds);
      },
    );

    test(
      'Finding 2: concurrent add and remove during mergeImported are never dropped or resurrected',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_d2_');
        addTearDown(() => temp.delete(recursive: true));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final book = StoredBook(
          id: 'b2',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026),
        );
        await storage.save(book);

        final mergeWriteEntered = Completer<void>();
        final mergeWriteRelease = Completer<void>();
        var gateMergeWrite = false;
        final annStore = AnnotationStore(
          storage: storage,
          book: book,
          writeJsonOverride: (file, value) async {
            if (gateMergeWrite) {
              gateMergeWrite = false;
              mergeWriteEntered.complete();
              await mergeWriteRelease.future;
            }
            await writeJsonFileAtomically(file, value);
          },
        );
        addTearDown(annStore.dispose);
        await annStore.load();
        await annStore.add(
          Annotation(
            id: 'existing-to-remove',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            quote: 'Call',
            quoteStart: 0,
            quoteEnd: 4,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        );

        final incoming = SharedAnnotationList([
          SharedAnnotation(
            id: 'imported-1',
            kind: AnnotationKind.highlight,
            color: HighlightColor.sage,
            note: null,
            quote: 'me',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            quoteStart: 5,
            quoteEnd: 7,
            createdAt: DateTime.utc(2026, 12, 6, 18, 30),
          ),
        ]);

        // Pause mergeImported right inside its atomic disk write, then issue
        // remove + add while the merge write is still in flight!
        gateMergeWrite = true;
        final mergeFuture = annStore.mergeImported(incoming, sameBook: true);
        await mergeWriteEntered.future;

        final removeFuture = annStore.remove('existing-to-remove');
        final addFuture = annStore.add(
          Annotation(
            id: 'added-during-merge',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.rose,
            quote: 'Ishmael.',
            quoteStart: 8,
            quoteEnd: 16,
            createdAt: DateTime.utc(2026, 12, 7, 18, 0),
          ),
        );

        mergeWriteRelease.complete();
        await Future.wait([mergeFuture, removeFuture, addFuture]);
        await annStore.flushPendingWrites();

        final memIds = annStore.items.map((a) => a.id).toSet();
        expect(memIds, {'imported-1', 'added-during-merge'});

        final onDisk = await AnnotationStore.readForBookStrict(storage, 'b2');
        expect(onDisk.map((a) => a.id).toSet(), {
          'imported-1',
          'added-during-merge',
        });
      },
    );

    test(
      'Finding 3: first user save after a corrupt annotations.json renames the unreadable file aside to annotations.json.corrupt',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_d3_');
        addTearDown(() => temp.delete(recursive: true));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final book = StoredBook(
          id: 'b3',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026),
        );
        await storage.save(book);
        final dir = await storage.bookDir('b3');
        const corruptContent = '{corrupt-annotations-payload';
        final annFile = await File(
          '${dir.path}/annotations.json',
        ).writeAsString(corruptContent);

        final annStore = AnnotationStore(storage: storage, book: book);
        addTearDown(annStore.dispose);
        await annStore.load();
        expect(annStore.hasCorruptFile, isTrue);

        // First user highlight saves cleanly AND preserves the unreadable file aside.
        await annStore.add(
          Annotation(
            id: 'fresh-1',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            quote: 'me',
            quoteStart: 5,
            quoteEnd: 7,
            createdAt: DateTime.utc(2026, 12, 7, 18, 0),
          ),
        );

        final backupCorrupt = File('${dir.path}/annotations.json.corrupt');
        expect(backupCorrupt.existsSync(), isTrue);
        expect(await backupCorrupt.readAsString(), corruptContent);

        // Active annotations.json now holds the new highlight cleanly.
        final parsed = await AnnotationStore.readFileStrict(annFile);
        expect(parsed.map((a) => a.id).toList(), ['fresh-1']);
      },
    );

    test(
      'Finding 4: non-array annotations value in sync backup is treated as no annotations',
      () async {
        final raw =
            jsonDecode(_backupAnnotationsFixture.readAsStringSync())
                as Map<String, dynamic>;
        raw['annotations'] = {'not': 'a list'};

        final decoded = SyncBackup.fromJson(raw);
        expect(decoded.annotations, isNull);
        expect(decoded.progress!.wordIndex, 2);
      },
    );

    test(
      'Finding 5: annotation save failure keeps restore/transcript header and matches Apple line',
      () {
        expect(
          formatSyncBackupRestoreNotice(
            transcriptCacheFailed: false,
            progressOutcome: SyncProgressOutcome.none,
            annotationError: 'Disk full',
          ),
          'Sync backup restored.\n'
          'Highlights and notes could not be saved. Disk full',
        );
        expect(
          formatSyncBackupRestoreNotice(
            transcriptCacheFailed: true,
            progressOutcome: SyncProgressOutcome.keptLocalNewer,
            annotationError: 'Unreadable file',
          ),
          'Sync restored. The transcript could not be cached.\n'
          'Kept your place on this device, it was newer\n'
          'Highlights and notes could not be saved. Unreadable file',
        );
      },
    );

    test(
      'Open question: stripHTML strips ASCII space/tab after newline, but CRLF and NBSP between newlines can survive',
      () {
        // ASCII spaces/tabs after newline are stripped by _newlineSpaceRe -> exact "\n\n".
        final asciiSpaced = stripHTML('<p>First</p>\n   \n<p>Second</p>');
        expect(asciiSpaced, 'First\n\nSecond');
        expect(splitSegmentParagraphs(asciiSpaced), ['First', 'Second']);
        expect(asciiSpaced.split('\n\n'), ['First', 'Second']);

        // CRLF blank lines inside HTML leave "\n\r\n" which Dart splits on \n\s*\n
        // while a strict "\n\n" split does not.
        final crlfBlank = stripHTML('<p>First\r\n\r\nSecond</p>');
        expect(crlfBlank, contains('\n\r\n'));
        expect(splitSegmentParagraphs(crlfBlank), ['First', 'Second']);
        expect(crlfBlank.split('\n\n'), hasLength(1));

        // Numeric NBSP between <br/> leaves "\n\u00A0\n" which Dart splits on \n\s*\n
        // while a strict "\n\n" split does not.
        final nbspBr = stripHTML('<p>First<br/>&#160;<br/>Second</p>');
        expect(nbspBr, 'First\n\u00A0\nSecond');
        expect(splitSegmentParagraphs(nbspBr), ['First', 'Second']);
        expect(nbspBr.split('\n\n'), hasLength(1));
      },
    );

    test(
      'load() runs through the per-path queue so reopening mid-write sees the committed list',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_dload_');
        addTearDown(() => temp.delete(recursive: true));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final book = StoredBook(
          id: 'bload',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026),
        );
        await storage.save(book);

        final writeEntered = Completer<void>();
        final writeRelease = Completer<void>();
        var gateWrite = false;
        final oldStore = AnnotationStore(
          storage: storage,
          book: book,
          writeJsonOverride: (file, value) async {
            if (gateWrite) {
              gateWrite = false;
              writeEntered.complete();
              await writeRelease.future;
            }
            await writeJsonFileAtomically(file, value);
          },
        );
        await oldStore.load();

        // Start a save in the old reader and pause mid-write.
        gateWrite = true;
        final saveFuture = oldStore.add(
          Annotation(
            id: 'last-save',
            segmentId: 'chapter-1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            quote: 'me',
            quoteStart: 5,
            quoteEnd: 7,
            createdAt: DateTime.utc(2026, 12, 7, 19, 0),
          ),
        );
        await writeEntered.future;
        oldStore.dispose();

        // Reopen the book while the old reader's last save is still writing!
        final newStore = AnnotationStore(storage: storage, book: book);
        addTearDown(newStore.dispose);
        final loadFuture = newStore.load();

        writeRelease.complete();
        await Future.wait([saveFuture, loadFuture]);

        expect(newStore.items.map((a) => a.id).toList(), ['last-save']);
      },
    );
  });
}
