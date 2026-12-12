import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/free_space.dart';
import 'package:ink_and_echo/settings/backup_restore_page.dart';
import 'package:ink_and_echo/state/library_store.dart';

// FORMAT.md section 13: the shared strings, exactly, in this order.

void main() {
  test('restore end summary: every line, in order', () {
    final report = LibraryRestoreReport()
      ..restored = 3
      ..waiting = 2
      ..waitingForAudio = 1
      ..settingsRestored = true
      ..notesNotRestored = 4;
    report.skipped.add(const BackupSkip('Edge B', 'its saved data is missing from the backup'));
    report.notes.add(const BackupSkip('Fixture', "kept this device's sync"));
    expect(restoreSummaryLines(report, settingsIncluded: true), [
      'Restored 3 books.',
      '2 waiting for their files.',
      '1 here waiting for their audio.',
      'Settings and themes restored.',
      '4 notes could not be restored.',
      'Edge B: its saved data is missing from the backup',
      "Fixture: kept this device's sync",
    ]);
  });

  test('restore end summary: one book, settings not restored with a reason', () {
    final report = LibraryRestoreReport()
      ..restored = 1
      ..settingsNotRestoredReason = "its settings could not be read";
    expect(restoreSummaryLines(report, settingsIncluded: true), [
      'Restored 1 book.',
      "Settings and themes not restored: its settings could not be read.",
    ]);
    expect(restoreSummaryLines(LibraryRestoreReport(), settingsIncluded: false), [
      'Restored 0 books.',
    ]);
  });

  test('backup end summary', () {
    expect(
      backupSummaryLines(
        const LibraryBackupResult(books: 1, bytes: 1, notesNotBackedUp: 0, syncNotBackedUp: []),
      ),
      ['Backed up 1 book.'],
    );
    expect(
      backupSummaryLines(
        const LibraryBackupResult(books: 2, bytes: 1, notesNotBackedUp: 3, syncNotBackedUp: []),
      ),
      ['Backed up 2 books.', '3 notes could not be backed up.'],
    );
  });

  test('not enough space, the same words for backup and restore', () {
    expect(
      notEnoughSpaceMessage(1500000000),
      'There is not enough free space for this. It needs about 1.5 GB.',
    );
  });
}
