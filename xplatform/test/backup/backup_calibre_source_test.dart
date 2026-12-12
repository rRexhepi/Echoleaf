import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';

// FORMAT.md revision 3, section 4: a Flutter desktop import that Calibre
// converts records the picked file's SHA-256 beside the book, and matching
// and waiting entries use it as a second file hash.

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  late Directory temp;
  late File pdf;
  late File converter;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('calibre_source_');
    pdf = File('${temp.path}/book.pdf')..writeAsStringSync('%PDF-1.4 apple pdf bytes');
    final epub = File('${temp.path}/converted.epub')
      ..writeAsBytesSync(
        tinyEpub('Converted', const [('chapter-1', 'Words that Calibre made from the PDF.')]),
      );
    // A stand-in for ebook-convert: copies the prepared EPUB to the output.
    converter = File('${temp.path}/ebook-convert')
      ..writeAsStringSync('#!/bin/sh\nif [ "\$1" = "--version" ]; then exit 0; fi\ncp "${epub.path}" "\$2"\n');
    Process.runSync('chmod', ['+x', converter.path]);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('a waiting entry from an Apple PDF applies to the converted import', () async {
    final store = backupTestStore(temp, ebookConvert: converter.path);
    addTearDown(store.dispose);
    await store.load();
    // The Apple backup's entry: its file hash is the PDF's, its word list
    // is Apple's (different from Calibre's text).
    await PendingBackupStore(Directory('${temp.path}/PendingBackup')).put(
      entry: PendingBackupEntry(
        receivedAt: DateTime.utc(2026, 12, 12),
        backupCreatedAt: DateTime.utc(2026, 12, 12),
        stage: PendingStage.waitingForEbook,
        title: 'Apple PDF',
        fingerprint: BackupFingerprint(
          wordListSha256: 'a' * 64,
          ebookFileSha256: _sha(pdf.readAsBytesSync()),
        ),
        placesChoice: PlacesChoice.keepMine,
      ),
      state: BackupBookState(
        annotations: SharedAnnotationList([
          SharedAnnotation(
            id: 'pdf-note',
            kind: AnnotationKind.note,
            color: HighlightColor.amber,
            note: 'from the iPhone',
            quote: 'Words that Calibre made from the PDF.',
            segmentId: 'chapter-1_0',
            paragraphIndex: 0,
            quoteStart: null,
            quoteEnd: null,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        ]),
      ),
    );
    final notices = <String>[];
    final sub = store.backupNotices.listen(notices.add);
    final book = (await store.importBook(pdf, originalFileName: 'book.pdf'))!;
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(notices, ['Restored from your library backup: Converted']);
    expect(await store.pendingBackupEntries(), isEmpty);
    final sidecar = File('${temp.path}/Books/${book.id}/ebook-source.sha256');
    expect(sidecar.readAsStringSync().trim(), _sha(pdf.readAsBytesSync()));

    // The local converted book matches a backup naming the PDF's hash.
    final out = File('${temp.path}/b.echoleaf-backup');
    await store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');
    final dir = await BackupZipReader.open(out);
    final manifest = BackupManifest.parse(
      await BackupZipReader.readBytes(dir, dir.find('manifest.json')!, limit: 1 << 22),
    );
    expect(manifest.books.single.fingerprint.ebookSourceSha256, _sha(pdf.readAsBytesSync()));
    final applePreview = await writeTestArchive(
      File('${temp.path}/apple.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'k1',
          title: 'Apple PDF',
          author: 'Someone',
          wordListSha256: 'a' * 64,
          ebookFileSha256: _sha(pdf.readAsBytesSync()),
          state: const BackupBookState(annotations: SharedAnnotationList([])),
        ),
      ],
    );
    final preview = await store.previewLibraryRestore(applePreview);
    expect(preview.books.single.match?.localId, book.id);
    expect(preview.books.single.match!.sameWordList, isFalse);
    expect(jsonEncode(manifest.books.single.fingerprint.toJson()), contains('ebookSourceSha256'));
  });

  test('a restored converted book keeps its source hash beside it', () async {
    final a = backupTestStore(Directory('${temp.path}/a')..createSync(), ebookConvert: converter.path);
    addTearDown(a.dispose);
    await a.load();
    await a.importBook(pdf, originalFileName: 'book.pdf');
    final out = File('${temp.path}/files.echoleaf-backup');
    await a.writeLibraryBackup(out, withFiles: true, appVersion: '0.9.0');

    final b = backupTestStore(Directory('${temp.path}/b')..createSync());
    addTearDown(b.dispose);
    await b.load();
    final preview = await b.previewLibraryRestore(out);
    await b.restoreLibraryBackup(preview, placesChoice: PlacesChoice.keepMine);
    final book = b.books.single;
    final sidecar = File('${temp.path}/b/Books/${book.id}/ebook-source.sha256');
    expect(sidecar.readAsStringSync().trim(), _sha(pdf.readAsBytesSync()));
  });
}
