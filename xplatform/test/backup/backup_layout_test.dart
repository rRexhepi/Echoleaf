import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_errors.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';

import 'backup_test_support.dart';

// FORMAT.md revision 3, section 9: limits from synthetic central
// directories (declared sizes only, nothing is read).

BackupZipEntry _entry(
  String name,
  int size, {
  int method = 8,
  int? compressedSize,
}) => BackupZipEntry(
  name: name,
  method: method,
  flags: 0x800,
  crc32: 0,
  compressedSize: compressedSize ?? size,
  uncompressedSize: size,
  localHeaderOffset: 0,
  externalAttributes: 0,
);

BackupZipDirectory _dir(List<BackupZipEntry> entries) => BackupZipDirectory(
  path: '/none',
  fileLength: 0,
  centralDirectoryOffset: 0,
  entries: entries,
);

const _mib = 1 << 20;
const _gib = 1 << 30;

Matcher get _refused => throwsA(isA<BackupArchiveRefused>());

void main() {
  final keys = {for (var i = 0; i < 100; i++) 'k$i'};

  test('large sync files and covers are not totalled (2 GiB of sync, 1.5 GiB of covers)', () {
    expect(
      () => checkBackupLayout(_dir([
        _entry('manifest.json', 4 * _mib),
        for (var i = 0; i < 100; i++) ...[
          _entry('library/k$i/state.json', _mib),
          _entry('library/k$i/sync.inkecho-sync.json', 20 * _mib + 500 * 1024),
          _entry('library/k$i/cover.jpg', 15 * _mib, method: 0),
        ],
      ]), keys),
      returnsNormally,
    );
  });

  test('manifest, settings and state.json together must stay under 256 MiB', () {
    List<BackupZipEntry> states(int each) => [
      _entry('manifest.json', 4 * _mib),
      _entry('settings.json', _mib),
      for (var i = 0; i < 20; i++) _entry('library/k$i/state.json', each),
    ];
    expect(() => checkBackupLayout(_dir(states(12 * _mib)), keys), returnsNormally);
    expect(() => checkBackupLayout(_dir(states(13 * _mib)), keys), _refused);
  });

  test('unknown entries are counted, never sized', () {
    expect(
      () => checkBackupLayout(_dir([
        _entry('manifest.json', 100),
        for (var i = 0; i < 1000; i++) _entry('extra/$i.bin', 2 * _gib),
      ]), keys),
      returnsNormally,
    );
    expect(
      () => checkBackupLayout(_dir([
        _entry('manifest.json', 100),
        for (var i = 0; i < 1001; i++) _entry('extra/$i.bin', 1),
      ]), keys),
      _refused,
    );
  });

  test('20 entries per manifest key; a key not in the manifest is unknown', () {
    List<BackupZipEntry> book(String key, int n) => [
      for (var i = 0; i < n; i++) _entry('library/$key/extra$i.json', 1),
    ];
    expect(() => checkBackupLayout(_dir(book('k1', 20)), keys), returnsNormally);
    expect(() => checkBackupLayout(_dir(book('k1', 21)), keys), _refused);
    // Not a manifest key: 21 unknown entries, fine.
    expect(() => checkBackupLayout(_dir(book('stranger', 21)), keys), returnsNormally);
  });

  test('a files/* entry that is not Stored refuses the archive', () {
    expect(
      () => checkBackupLayout(_dir([_entry('files/k1/book.epub', 10, method: 8)]), keys),
      _refused,
    );
    expect(
      () => checkBackupLayout(_dir([_entry('files/k1/book.epub', 10, method: 0)]), keys),
      returnsNormally,
    );
  });

  test('a Stored files/* entry with mismatched compressed and uncompressed sizes refuses the archive', () {
    expect(
      () => checkBackupLayout(
        _dir([_entry('files/k1/book.epub', 100, method: 0, compressedSize: 10)]),
        keys,
      ),
      _refused,
    );
  });

  test('dataTotal overflowing signed 64-bit int refuses the archive', () {
    const huge = 0x7000000000000000;
    expect(
      () => checkBackupLayout(
        _dir([
          _entry('library/k0/state.json', huge),
          _entry('library/k1/state.json', huge),
        ]),
        keys,
      ),
      _refused,
    );
  });

  test('more than 5,000 books refuse the manifest', () {
    BackupManifest parse(int n) => BackupManifest.parse(
      Uint8List.fromList(encodeManifestForTest(n)),
    );
    expect(parse(5000).books.length, 5000);
    expect(() => parse(5001), _refused);
  });

  test('the writer checks the same limits before writing', () {
    expect(
      checkBackupWriteLimits(
        manifestBytes: 4 * _mib,
        settingsBytes: _mib,
        stateBytes: [for (var i = 0; i < 20; i++) 12 * _mib],
        books: 20,
      ),
      isNull,
    );
    expect(
      checkBackupWriteLimits(
        manifestBytes: 4 * _mib,
        settingsBytes: _mib,
        stateBytes: [for (var i = 0; i < 20; i++) 13 * _mib],
        books: 20,
      ),
      isNotNull,
    );
    expect(
      checkBackupWriteLimits(manifestBytes: 5 * _mib, settingsBytes: 0, stateBytes: const [], books: 1),
      isNotNull,
    );
    expect(
      checkBackupWriteLimits(manifestBytes: 100, settingsBytes: 0, stateBytes: const [], books: 5001),
      isNotNull,
    );
    // One state.json over 16 MiB leaves that book out (item 4), it does not
    // refuse the backup.
    expect(
      checkBackupWriteLimits(manifestBytes: 100, settingsBytes: 0, stateBytes: [17 * _mib], books: 1),
      isNull,
    );
  });

  group('final 11: the section 3 validation block', () {
    Map<String, dynamic> manifest({Map<String, dynamic>? book, Map<String, dynamic> extra = const {}}) => {
      'format': 'echoleaf-library-backup',
      'formatVersion': 1,
      'createdAt': '2026-12-12T10:00:00.000Z',
      'contents': 'data',
      'books': [?book],
      ...extra,
    };
    Map<String, dynamic> book([Map<String, dynamic> overrides = const {}]) => {
      'key': 'k1',
      'title': 'T',
      'author': '',
      'fingerprint': {'wordListSha256': 'a' * 64},
      'ebook': {'extension': 'epub'},
      ...overrides,
    };
    BackupManifest parse(Map<String, dynamic> m) =>
        BackupManifest.parse(Uint8List.fromList(utf8.encode(jsonEncode(m))));

    test('app is optional, settingsIncluded defaults to false', () {
      final m = parse(manifest(book: book()));
      expect(m.platform, 'unknown');
      expect(m.settingsIncluded, isFalse);
      expect(m.books.single.author, '');
    });

    test('item 3: createdAt is required and must parse', () {
      expect(() => parse({...manifest()}..remove('createdAt')), _refused);
      expect(() => parse(manifest(extra: {'createdAt': 'yesterday'})), _refused);
    });

    test('formatVersion 2.0 is malformed, 2 is newer', () {
      expect(
        () => parse(manifest(extra: {'formatVersion': 2.0})),
        throwsA(isA<BackupArchiveRefused>().having((e) => e.message, 'm', BackupMessages.notValid)),
      );
      expect(
        () => parse(manifest(extra: {'formatVersion': 2})),
        throwsA(isA<BackupArchiveRefused>().having((e) => e.message, 'm', BackupMessages.newer)),
      );
    });

    test('contents and books are required', () {
      expect(() => parse({...manifest(), 'contents': 'other'}), _refused);
      expect(() => parse({...manifest()}..remove('books')), _refused);
    });

    for (final (name, overrides) in [
      ('title missing', <String, dynamic>{'title': null}),
      ('author missing', <String, dynamic>{'author': null}),
      ('author not a string', <String, dynamic>{'author': 3}),
      ('hasSync not a bool', <String, dynamic>{'hasSync': 'yes'}),
      ('bad ebookSourceSha256', <String, dynamic>{
        'fingerprint': {'wordListSha256': 'a' * 64, 'ebookSourceSha256': 'xyz'},
      }),
      ('files.ebook.bytes missing', <String, dynamic>{
        'files': {
          'ebook': {'path': 'files/k1/book.epub', 'sha256': 'b' * 64},
        },
      }),
    ]) {
      test('a book with $name is skipped, the archive still reads', () {
        final m = parse(manifest(book: book(overrides)));
        expect(m.books, isEmpty);
        expect(m.skipped.length, 1);
      });
    }

    test('a missing audio.originalFileName stays absent', () {
      final m = parse(manifest(book: book({
        'audio': {'sha256': 'c' * 64, 'extension': 'm4b'},
        'fingerprint': {'wordListSha256': 'a' * 64, 'ebookSourceSha256': 'd' * 64},
      })));
      final entry = m.books.single;
      expect(entry.audio!.originalFileName, isNull);
      expect(entry.audio!.displayFileName, 'audiobook.m4b');
      expect(entry.fingerprint.ebookSourceSha256, 'd' * 64);
    });
  });
}
