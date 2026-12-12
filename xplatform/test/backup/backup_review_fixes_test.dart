import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_merge.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';

final _segments = [
  for (var i = 0; i < 8; i++)
    TextSegment(id: 'c$i', text: List.generate(20, (w) => 'w$i$w').join(' ')),
];

StoredBook _book({
  int segment = 0,
  int page = 0,
  int? word,
  int? global,
  double? audio,
  DateTime? stamp,
}) => StoredBook(
  id: 'b',
  title: 'T',
  author: 'A',
  segments: _segments,
  addedAt: DateTime.utc(2026),
  currentSegmentIndex: segment,
  currentPageInChapter: page,
  currentWordIndex: word,
  currentGlobalWordIndex: global,
  currentAudioSeconds: audio,
  progressUpdatedAt: stamp,
);

final _incoming = SyncBackupProgress(
  wordIndex: 40,
  audioSeconds: null,
  percent: 25,
  updatedAt: DateTime.utc(2026, 12, 3),
);

void main() {
  group('finding 1: a place without a global index is still a place', () {
    test('chapter 7 page 3, no global index, legacy stamp: P2, kept', () {
      final book = _book(segment: 7, page: 3, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
      final d = decidePlace(
        sameWordList: true,
        incoming: _incoming,
        local: book,
        choice: PlacesChoice.keepMine,
      );
      expect(d.outcome, PlaceOutcome.keptMine);
      expect(d.differs, isTrue);
    });

    test('segment start but on page 2 is not the start', () {
      final book = _book(segment: 0, page: 2, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
    });

    test('segment and word without a global index resolve through the fallback', () {
      final book = _book(segment: 2, word: 5, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
    });

    test('the real start still counts as no place', () {
      expect(hasNoLocalPlace(_book()), isTrue);
      expect(hasNoLocalPlace(_book(global: 0, stamp: DateTime.utc(2026))), isTrue);
      expect(hasNoLocalPlace(_book(global: 0, audio: 3, stamp: DateTime.utc(2026))), isFalse);
    });
  });
}
