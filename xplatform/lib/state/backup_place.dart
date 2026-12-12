import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart';
import '../persistence/library_storage.dart';
import '../persistence/reading_progress.dart';

/// What Import Sync Backup does with the backup's reading place (brief 40
/// C9, `restore-place.md` section 5). Only Import Sync Backup decides this
/// way; every other progress merge stays newer-wins.
enum BackupPlaceDecision {
  /// No usable place: no progress block, other text, or a book without words.
  none,

  /// This device's place is the book's start: take the backup's place.
  take,

  /// The backup's place is on another page: ask Go There or Stay Here.
  ask,

  /// The backup's place is on the page showing: keep this device's place.
  keep,
}

/// What the durable place commit did (section 6.2).
enum BackupPlaceCommit {
  /// No commit was tried.
  notRun,

  /// The place was saved, then exposed.
  committed,

  /// The book, its sync or its place moved on: nothing was saved.
  stale,

  /// The save threw: nothing changed.
  failed,
}

/// The backup's place resolved against this book (section 3).
class SyncBackupPlace {
  const SyncBackupPlace({
    required this.bookId,
    required this.word,
    required this.totalWords,
    required this.segmentIndex,
    required this.wordInSegment,
    required this.audioSeconds,
    required this.chapter,
  });

  /// Resolves [progress] against [segments], or null when it is unusable
  /// (NONE): no progress block, other text, or a book without words.
  ///
  /// Wb is clamped to `0...T`; Ab is clamped to the attached duration, else
  /// the backup's own, when either is known (finite and above 0).
  static SyncBackupPlace? resolve({
    required String bookId,
    required List<TextSegment> segments,
    required SyncBackupProgress? progress,
    required bool matchesBook,
    double? attachedDurationSeconds,
    double? backupDurationSeconds,
  }) {
    if (progress == null || !matchesBook) return null;
    final total = countBookWords(segments);
    if (total <= 0) return null;
    final word = progress.wordIndex.clamp(0, total);
    final position = segmentPositionForGlobalWord(segments, word);
    bool known(double? seconds) =>
        seconds != null && seconds.isFinite && seconds > 0;
    final duration = known(attachedDurationSeconds)
        ? attachedDurationSeconds
        : (known(backupDurationSeconds) ? backupDurationSeconds : null);
    final raw = progress.audioSeconds;
    final audio = raw == null || duration == null || raw <= duration
        ? raw
        : duration;
    return SyncBackupPlace(
      bookId: bookId,
      word: word,
      totalWords: total,
      segmentIndex: position.segmentIndex,
      wordInSegment: position.wordIndex,
      audioSeconds: audio,
      chapter: backupChapterLabel(segments, position.segmentIndex),
    );
  }

  final String bookId;

  /// Wb, the book-global word.
  final int word;

  /// T, the book's word count.
  final int totalWords;
  final int segmentIndex;
  final int wordInSegment;

  /// Ab, clamped; null when the backup carries no audio place.
  final double? audioSeconds;

  /// The backup segment's name for the messages, or null for none.
  final String? chapter;

  /// n, the percent of Wb.
  int get percent => percentOfWord(word, totalWords);
}

/// The one percent every message uses: `floor(W * 100 / T)`.
int percentOfWord(int word, int totalWords) =>
    totalWords <= 0 ? 0 : (word.clamp(0, totalWords) * 100) ~/ totalWords;

/// The segment's trimmed title; otherwise "Chapter k", k counting only
/// segments with words; null when it has no title and it is the only
/// segment with words (section 5, "chapter").
String? backupChapterLabel(List<TextSegment> segments, int segmentIndex) {
  if (segmentIndex < 0 || segmentIndex >= segments.length) return null;
  final title = segments[segmentIndex].title?.trim() ?? '';
  if (title.isNotEmpty) return title;
  final offsets = bookWordOffsets(segments);
  var withWords = 0;
  var position = 0;
  for (var i = 0; i < segments.length; i++) {
    if (offsets[i + 1] > offsets[i]) {
      withWords++;
      if (i <= segmentIndex) position = withWords;
    }
  }
  if (withWords <= 1) return null;
  return 'Chapter $position';
}

/// The TAKE line of the notice.
String backupTakeLine(SyncBackupPlace place) => place.chapter == null
    ? 'Restored your place: ${place.percent}%.'
    : 'Restored your place: ${place.chapter}, ${place.percent}%.';

/// The ASK question, with [localPercent] the reader's own (m).
String backupAskQuestion(SyncBackupPlace place, int localPercent) =>
    place.chapter == null
    ? 'This backup was at ${place.percent}%. You are at $localPercent% here.'
    : 'This backup was at ${place.chapter}, ${place.percent}%. '
          'You are at $localPercent% here.';

/// The saved place fields as preflight left them (section 2, step 1.4), and
/// whether the reader showed the book's start then.
class BackupPlaceSnapshot {
  const BackupPlaceSnapshot({
    required this.isStart,
    required this.segmentIndex,
    required this.pageInChapter,
    required this.wordIndex,
    required this.globalWordIndex,
    required this.audioSeconds,
  });

  factory BackupPlaceSnapshot.of(StoredBook book, {required bool isStart}) =>
      BackupPlaceSnapshot(
        isStart: isStart,
        segmentIndex: book.currentSegmentIndex,
        pageInChapter: book.currentPageInChapter,
        wordIndex: book.currentWordIndex,
        globalWordIndex: book.currentGlobalWordIndex,
        audioSeconds: book.currentAudioSeconds,
      );

  final bool isStart;
  final int segmentIndex;
  final int pageInChapter;
  final int? wordIndex;
  final int? globalWordIndex;
  final double? audioSeconds;

  /// Section 4.3: [book]'s saved place is unchanged since this snapshot and
  /// its saved audio is still absent or 0.
  bool stillAtStartIn(StoredBook book) =>
      isStart &&
      book.currentSegmentIndex == segmentIndex &&
      book.currentPageInChapter == pageInChapter &&
      book.currentWordIndex == wordIndex &&
      book.currentGlobalWordIndex == globalWordIndex &&
      book.currentAudioSeconds == audioSeconds &&
      (book.currentAudioSeconds ?? 0) == 0;
}

/// Whether [book]'s saved place is its start: the first word (the stored
/// book-global index, else the segment and word through
/// [globalWordIndexFor]), the first page, and no audio place beyond 0. The
/// one meaning of "at the start" for Import Sync Backup (brief 40 C9) and a
/// library restore's "no local place" (FORMAT.md P1).
bool savedPlaceIsStart(StoredBook book) {
  final global =
      book.currentGlobalWordIndex ??
      globalWordIndexFor(
        book.segments,
        segmentIndex: book.currentSegmentIndex,
        wordIndex: book.currentWordIndex ?? 0,
      );
  return global == 0 &&
      book.currentPageInChapter == 0 &&
      (book.currentAudioSeconds ?? 0) == 0;
}
