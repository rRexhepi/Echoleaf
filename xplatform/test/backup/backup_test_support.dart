import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/backup_zip_writer.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';

/// The shared library-backup fixtures (FORMAT.md section 11), read in place
/// from the Swift package's resources.
const fixtureDir =
    '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/library-backup';

File fixtureFile(String name) => File('$fixtureDir/$name');

Map<String, dynamic> fixtureJson(String name) =>
    jsonDecode(fixtureFile(name).readAsStringSync()) as Map<String, dynamic>;

/// A library store over [root] whose audio checks always pass and which
/// never opens Whisper.
LibraryStore backupTestStore(
  Directory root, {
  DateTime Function()? clock,
  String? ebookConvert,
}) {
  final storage = LibraryStorage(root: Directory('${root.path}/Books'));
  return LibraryStore(
    alignment: AlignmentService(
      storage: storage,
      transcriptCache: TranscriptCache(
        directory: Directory('${root.path}/transcript_cache'),
      ),
      transcriberFactory: () => throw StateError('Whisper must not be opened'),
    ),
    audioProbe: (_, {fileName}) async =>
        const AudioProbeResult.playable(durationSeconds: 1.0),
    ffprobeDuration: (_) async => null,
    playerDuration: (_) async => null,
    clock: clock,
    ebookConvertBinOverride: ebookConvert,
    isAndroidOverride: false,
  );
}

/// A minimal EPUB 3 with one paragraph per chapter, in the shape the
/// fixture generator uses (segment ids `<idref>_0`).
List<int> tinyEpub(String title, List<(String, String)> chapters) {
  final items = chapters
      .map(
        (c) =>
            '<item id="${c.$1}" href="${c.$1}.xhtml" media-type="application/xhtml+xml"/>',
      )
      .join();
  final spine = chapters.map((c) => '<itemref idref="${c.$1}"/>').join();
  final opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:identifier id="uid">urn:echoleaf:test:$title</dc:identifier>'
      '<dc:title>$title</dc:title><dc:creator>Test Author</dc:creator>'
      '<dc:language>en</dc:language></metadata>'
      '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
      '$items</manifest><spine>$spine</spine></package>';
  final nav =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
      '<head><title>$title</title></head><body><nav epub:type="toc"><ol>'
      '${chapters.map((c) => '<li><a href="${c.$1}.xhtml">${c.$1}</a></li>').join()}'
      '</ol></nav></body></html>';
  const container =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
      '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
      '</rootfiles></container>';
  final archive = Archive()
    ..addFile(ArchiveFile.bytes('mimetype', ascii.encode('application/epub+zip'))
      ..compression = CompressionType.none)
    ..addFile(ArchiveFile.bytes('META-INF/container.xml', utf8.encode(container)))
    ..addFile(ArchiveFile.bytes('OEBPS/content.opf', utf8.encode(opf)))
    ..addFile(ArchiveFile.bytes('OEBPS/nav.xhtml', utf8.encode(nav)));
  for (final (id, text) in chapters) {
    archive.addFile(
      ArchiveFile.bytes(
        'OEBPS/$id.xhtml',
        utf8.encode(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title></head>'
          '<body><p>$text</p></body></html>',
        ),
      ),
    );
  }
  return ZipEncoder().encodeBytes(archive);
}

/// A book for [writeTestArchive].
class TestArchiveBook {
  const TestArchiveBook({
    required this.key,
    required this.title,
    required this.author,
    required this.wordListSha256,
    required this.state,
    this.ebookFileSha256,
  });

  final String key;
  final String title;
  final String author;
  final String wordListSha256;
  final String? ebookFileSha256;
  final BackupBookState state;
}

/// Writes a small data-only backup with [books] (and [settings]).
Future<File> writeTestArchive(
  File file, {
  required List<TestArchiveBook> books,
  Map<String, Object?>? settings,
  DateTime? createdAt,
}) async {
  final writer = await BackupZipWriter.create(file);
  if (settings != null) {
    await writer.addBytes('settings.json', utf8.encode(jsonEncode(settings)));
  }
  for (final book in books) {
    await writer.addBytes(
      BackupFormat.statePath(book.key),
      utf8.encode(jsonEncode(book.state.toJson())),
    );
  }
  final manifest = {
    'format': BackupFormat.formatName,
    'formatVersion': 1,
    'createdAt': formatBackupDate(createdAt ?? DateTime.utc(2026, 12, 12, 10)),
    'app': {'platform': 'ios', 'version': '0.9.0'},
    'contents': 'data',
    'settingsIncluded': settings != null,
    'sizes': {'dataBytes': 0, 'filesBytes': 0},
    'books': [
      for (final book in books)
        {
          'key': book.key,
          'title': book.title,
          'author': book.author,
          'fingerprint': {
            'wordListSha256': book.wordListSha256,
            'ebookFileSha256': ?book.ebookFileSha256,
          },
          'ebook': {'extension': 'epub'},
          'hasSync': false,
        },
    ],
  };
  await writer.addBytes('manifest.json', utf8.encode(jsonEncode(manifest)));
  await writer.finish();
  return file;
}

/// manifest.json bytes naming [books] minimal books.
List<int> encodeManifestForTest(int books) => utf8.encode(
  jsonEncode({
    'format': 'echoleaf-library-backup',
    'formatVersion': 1,
    'createdAt': '2026-12-12T10:00:00.000Z',
    'contents': 'data',
    'books': [
      for (var i = 0; i < books; i++)
        {
          'key': 'k$i',
          'title': 'B$i',
          'author': '',
          'fingerprint': {'wordListSha256': 'a' * 64},
          'ebook': {'extension': 'epub'},
        },
    ],
  }),
);

/// Copies archive [source] to [out], letting [edit] replace an entry's bytes
/// (return null to drop it). Media entries stay Stored, JSON Deflate.
Future<File> rewriteArchive(
  File source,
  File out,
  List<int>? Function(String name, List<int> bytes) edit,
) async {
  final dir = await BackupZipReader.open(source);
  final writer = await BackupZipWriter.create(out);
  for (final entry in dir.entries) {
    final bytes = await BackupZipReader.readBytes(dir, entry, limit: 1 << 30);
    final next = edit(entry.name, bytes);
    if (next == null) continue;
    await writer.addBytes(entry.name, next, deflate: entry.method == 8);
  }
  await writer.finish();
  return out;
}

/// [rewriteArchive] for manifest.json only.
Future<File> rewriteManifest(
  File source,
  File out,
  void Function(Map<String, dynamic> manifest) edit,
) => rewriteArchive(source, out, (name, bytes) {
  if (name != 'manifest.json') return bytes;
  final manifest = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  edit(manifest);
  return utf8.encode(jsonEncode(manifest));
});
