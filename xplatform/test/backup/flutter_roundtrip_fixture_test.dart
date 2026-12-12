import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';

// The two Dart-written archives committed beside the shared fixtures
// (FORMAT.md section 11) for the Swift half to restore, and what they hold
// (expected-flutter-roundtrip.json). Regenerate both and the expected file
// with ECHOLEAF_WRITE_FIXTURES=1; every run checks the committed files.

const _plain = 'flutter-roundtrip.echoleaf-backup';
const _zip64 = 'flutter-roundtrip-zip64.echoleaf-backup';
const _expectedName = 'expected-flutter-roundtrip.json';
const _model = 'sherpa-onnx-whisper-base.en-int8';

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

Uint8List _tinyWav() {
  const n = 8000;
  return (BytesBuilder()
        ..add(ascii.encode('RIFF'))
        ..add(_u32(36 + n))
        ..add(ascii.encode('WAVEfmt '))
        ..add(_u32(16))
        ..add([1, 0, 1, 0])
        ..add(_u32(8000))
        ..add(_u32(8000))
        ..add([1, 0, 8, 0])
        ..add(ascii.encode('data'))
        ..add(_u32(n))
        ..add(List<int>.filled(n, 0x80)))
      .takeBytes();
}

const _note = {
  'id': 'flutter-rt-note',
  'kind': 'note',
  'color': 'plum',
  'note': 'Written on Linux',
  'quote': 'quick brown',
  'quoteStart': 4,
  'quoteEnd': 15,
  'paragraphIndex': 0,
  'createdAt': '2026-12-10T10:00:00.000Z',
  'updatedAt': '2026-12-11T09:30:00.000Z',
};
final _placeAt = DateTime.utc(2026, 12, 11, 9, 45);

/// Writes both archives from one seeded Flutter library into [out] and
/// returns the expected description.
Future<Map<String, Object?>> _generate(Directory root, Directory out) async {
  final store = backupTestStore(root, clock: () => DateTime.utc(2026, 12, 12, 8));
  try {
    await store.load();
    final src = Directory('${root.path}/src')..createSync();
    final epub = File('${src.path}/round.epub')
      ..writeAsBytesSync(
        tinyEpub('Round Trip Book', const [
          ('chapter-1', 'The quick brown fox jumps over the lazy dog.'),
          ('chapter-2', 'Pack my box with five dozen liquor jugs.'),
        ]),
      );
    final audio = File('${src.path}/round.wav')..writeAsBytesSync(_tinyWav());
    var book = (await store.importBook(epub, originalFileName: 'round.epub'))!;
    final notes = await AnnotationStore.annotationsFileFor(store.storage, book.id);
    notes.writeAsStringSync(
      jsonEncode([
        {..._note, 'segmentId': book.segments.first.id},
      ]),
    );
    await store.updateProgress(
      book,
      globalWordIndex: 5,
      segmentIndex: 0,
      wordIndex: 5,
      pageInChapter: 1,
      now: _placeAt,
    );
    book = await store.attachAudio(book, audio, originalFileName: 'round.wav');
    final words = [for (final s in book.segments) ...tokenizeWords(s.text)];
    final transcript = [
      for (var i = 0; i < words.length; i++)
        AudioWord(text: words[i], startSeconds: i * 0.05, endSeconds: i * 0.05 + 0.04, confidence: 1),
    ];
    final sync = File('${src.path}/round.inkecho-sync.json');
    await SyncBackup(
      createdAt: DateTime.utc(2026, 12, 11, 10),
      app: (platform: 'linux', version: '0.2.5'),
      audio: (sha256: _sha(audio.readAsBytesSync()), durationSeconds: 1, originalFileName: 'round.wav'),
      transcript: AudioTranscript(modelIdentifier: _model, words: transcript),
      alignment: const Aligner()
          .align(audio: transcript, segments: book.segments, transcriptModelIdentifier: _model)
          .toJson(),
      book: (title: book.title, author: book.author, wordListSha256: bookWordListSha256(book.segments)),
    ).writeToFile(sync);
    await store.importSyncBackup(book, sync);
    final settings = buildSettingsExport(
      prefs: const {
        'inkandecho.reader.font': 'atkinson',
        'inkandecho.reader.margins': 'wide',
        'inkandecho.playbackRate': 1.25,
        'inkandecho.pageTurnMode': 'slide',
      },
      kept: KeptSettings(),
    );
    for (final (name, zip64) in [(_plain, false), (_zip64, true)]) {
      await store.writeLibraryBackup(
        File('${out.path}/$name'),
        withFiles: true,
        appVersion: '0.2.5',
        platform: 'linux',
        settings: settings,
        forceZip64: zip64,
      );
    }
    final fresh = store.bookById(book.id)!;
    final ebook = File('${root.path}/Books/${fresh.id}/book.epub').readAsBytesSync();
    final audioBytes = File(fresh.audioPath!).readAsBytesSync();
    Map<String, Object?> describe(bool zip64) => {
      'formatVersion': 1,
      'platform': 'linux',
      'contents': 'data+files',
      'settingsIncluded': true,
      'zip64Records': zip64,
      'settings': settings,
      'books': [
        {
          'title': fresh.title,
          'author': fresh.author,
          'wordListSha256': bookWordListSha256(fresh.segments),
          'ebookExtension': 'epub',
          'ebookFileSha256': _sha(ebook),
          'ebookBytes': ebook.length,
          'audioSha256': _sha(audioBytes),
          'audioExtension': 'wav',
          'audioBytes': audioBytes.length,
          'audioOriginalFileName': 'round.wav',
          'hasSync': true,
          'cover': null,
          'annotations': [
            {..._note, 'segmentId': fresh.segments.first.id},
          ],
          'place': {
            'wordIndex': 5,
            'percent': 5 * 100 ~/ countBookWordsOf(fresh.segments),
            'updatedAt': formatBackupDate(_placeAt),
          },
        },
      ],
    };
    return {
      'about':
          'Written by the Flutter writer (writeLibraryBackup) from one seeded library: '
          'a tiny EPUB with tiny WAV audio, a sync, one note with updatedAt and a place. '
          'The zip64 file is the same backup written with zip64 records forced on every entry. '
          'Restoring either into an empty library must give this book with these files, '
          'this note (its id, colour, note, anchor and both dates), this place stored with '
          'its own updatedAt, the read-along linked (the audio is the one the sync names), '
          'and these settings. Book keys, addedAt and the sync file bytes are not fixed.',
      _plain: describe(false),
      _zip64: describe(true),
    };
  } finally {
    store.dispose();
  }
}

int countBookWordsOf(List<TextSegment> segments) =>
    segments.fold(0, (sum, s) => sum + tokenizeWords(s.text).length);

bool _hasZip64Records(List<int> bytes) {
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  for (var i = bytes.length - 22; i >= 0 && i > bytes.length - 200; i--) {
    if (data.getUint32(i, Endian.little) == 0x07064b50) return true;
  }
  return false;
}

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('flutter_rt_fixture_'));
  tearDown(() => temp.deleteSync(recursive: true));

  test('generate (ECHOLEAF_WRITE_FIXTURES=1) or check that generation still works', () async {
    final out = Directory('${temp.path}/out')..createSync();
    final expected = await _generate(Directory('${temp.path}/gen')..createSync(), out);
    expect(_hasZip64Records(File('${out.path}/$_zip64').readAsBytesSync()), isTrue);
    expect(_hasZip64Records(File('${out.path}/$_plain').readAsBytesSync()), isFalse);
    if (Platform.environment['ECHOLEAF_WRITE_FIXTURES'] == '1') {
      for (final name in [_plain, _zip64]) {
        File('${out.path}/$name').copySync('$fixtureDir/$name');
      }
      File('$fixtureDir/$_expectedName').writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(expected)}\n',
      );
    }
  });

  for (final name in [_plain, _zip64]) {
    test('the committed $name restores as $_expectedName says', () async {
      final want = fixtureJson(_expectedName)[name] as Map<String, dynamic>;
      final bytes = fixtureFile(name).readAsBytesSync();
      expect(_hasZip64Records(bytes), want['zip64Records']);
      final store = backupTestStore(temp);
      addTearDown(store.dispose);
      await store.load();
      final preview = await store.previewLibraryRestore(fixtureFile(name));
      expect(preview.manifest.platform, want['platform']);
      expect(preview.manifest.contents, want['contents']);
      expect(preview.manifest.settingsIncluded, want['settingsIncluded']);
      expect(await store.readBackupSettings(preview), want['settings']);
      final report = await store.restoreLibraryBackup(
        preview,
        placesChoice: PlacesChoice.keepMine,
      );
      final b = (want['books'] as List).single as Map<String, dynamic>;
      expect(report.restored, 1, reason: '${report.notes} ${report.skipped}');
      final book = store.books.single;
      expect(book.title, b['title']);
      expect(book.author, b['author']);
      expect(bookWordListSha256(book.segments), b['wordListSha256']);
      final dir = '${temp.path}/Books/${book.id}';
      expect(_sha(File('$dir/book.epub').readAsBytesSync()), b['ebookFileSha256']);
      expect(_sha(File(book.audioPath!).readAsBytesSync()), b['audioSha256']);
      expect(book.audioPath!.endsWith('.${b['audioExtension']}'), isTrue);
      expect(book.audioOriginalFileName, b['audioOriginalFileName']);
      expect(book.alignmentPath, isNotNull, reason: 'the sync applies');
      final notes = await AnnotationStore.readForBookStrict(store.storage, book.id);
      final note = notes.single;
      final wantNote = (b['annotations'] as List).single as Map<String, dynamic>;
      expect(note.id, wantNote['id']);
      expect(note.kind.name, wantNote['kind']);
      expect(note.color.name, wantNote['color']);
      expect(note.note, wantNote['note']);
      expect(note.segmentId, wantNote['segmentId']);
      expect(note.quoteStart, wantNote['quoteStart']);
      expect(note.quoteEnd, wantNote['quoteEnd']);
      expect(note.createdAt, parseBackupDate(wantNote['createdAt']));
      expect(note.updatedAt, parseBackupDate(wantNote['updatedAt']));
      final place = b['place'] as Map<String, dynamic>;
      expect(book.currentGlobalWordIndex, place['wordIndex']);
      expect(book.progressUpdatedAt, parseBackupDate(place['updatedAt']));
      // Every entry is readable with its CRC checked.
      final dirZip = await BackupZipReader.open(fixtureFile(name));
      for (final entry in dirZip.entries) {
        await BackupZipReader.readBytes(dirZip, entry, limit: 1 << 24);
      }
      expect(TranscriptCache.appleStandardModelIdentifier, isNotEmpty);
    });
  }
}
