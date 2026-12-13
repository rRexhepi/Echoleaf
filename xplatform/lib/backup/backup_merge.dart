import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart' show SyncBackupProgress;
import '../annotations/annotation_exchange.dart';
import '../annotations/annotation_types.dart';
import '../persistence/library_storage.dart';
import '../persistence/reading_progress.dart';
import '../state/backup_place.dart' show savedPlaceIsStart;
import 'backup_format.dart';

/// The M2 pre-pass (FORMAT.md section 7): incoming items whose id is here
/// already. Only colour, note and kind are compared; the incoming
/// `updatedAt ?? createdAt` must be strictly newer (milliseconds) to replace
/// them, and the anchor always stays local.
class AnnotationIdMerge {
  const AnnotationIdMerge({
    required this.merged,
    required this.remaining,
    required this.updatedIds,
  });

  /// The local list with the replacements applied, same order.
  final List<Annotation> merged;

  /// The incoming items whose id is not here: they go to M1
  /// (`AnnotationMerge.plan`).
  final SharedAnnotationList remaining;

  final List<String> updatedIds;

  static int _millis(DateTime value) => value.toUtc().millisecondsSinceEpoch;

  static AnnotationIdMerge apply({
    required List<Annotation> local,
    required SharedAnnotationList incoming,
  }) {
    final byId = <String, int>{
      for (var i = 0; i < local.length; i++) local[i].id: i,
    };
    final merged = List<Annotation>.of(local);
    final rest = <SharedAnnotation>[];
    final updated = <String>[];
    for (final item in incoming.items) {
      final index = byId[item.id];
      if (index == null) {
        rest.add(item);
        continue;
      }
      final mine = merged[index];
      final theirTime = item.updatedAt ?? item.createdAt;
      final myTime = mine.updatedAt ?? mine.createdAt;
      // Strictly newer: take its colour, note and kind and its updatedAt,
      // also when the three already agree (a later restore is idempotent).
      if (_millis(theirTime) > _millis(myTime)) {
        merged[index] = Annotation(
          id: mine.id,
          segmentId: mine.segmentId,
          paragraphIndex: mine.paragraphIndex,
          kind: item.kind,
          color: item.color,
          note: item.note,
          quote: mine.quote,
          quoteStart: mine.quoteStart,
          quoteEnd: mine.quoteEnd,
          createdAt: mine.createdAt,
          updatedAt: theirTime,
        );
        updated.add(mine.id);
      }
    }
    return AnnotationIdMerge(
      merged: merged,
      remaining: SharedAnnotationList(
        List.unmodifiable(rest),
        malformedCount: incoming.malformedCount,
      ),
      updatedIds: updated,
    );
  }

  /// Merges two portable lists when neither book is here (a second backup
  /// for a waiting entry): M2 by id, then items whose anchor and note are
  /// already present are dropped, never anything deleted.
  static List<SharedAnnotation> mergePortable(
    List<SharedAnnotation> existing,
    List<SharedAnnotation> incoming,
  ) {
    final out = List<SharedAnnotation>.of(existing);
    final byId = <String, int>{
      for (var i = 0; i < out.length; i++) out[i].id: i,
    };
    String anchor(SharedAnnotation a) =>
        '${a.kind.name}|${a.segmentId}|${a.paragraphIndex}|'
        '${a.quoteStart}|${a.quoteEnd}|${a.note ?? ''}';
    final anchors = {for (final a in out) anchor(a)};
    for (final item in incoming) {
      final index = byId[item.id];
      if (index != null) {
        final mine = out[index];
        final theirTime = item.updatedAt ?? item.createdAt;
        final myTime = mine.updatedAt ?? mine.createdAt;
        if (_millis(theirTime) > _millis(myTime)) {
          out[index] = SharedAnnotation(
            id: mine.id,
            kind: item.kind,
            color: item.color,
            note: item.note,
            quote: mine.quote,
            segmentId: mine.segmentId,
            paragraphIndex: mine.paragraphIndex,
            quoteStart: mine.quoteStart,
            quoteEnd: mine.quoteEnd,
            createdAt: mine.createdAt,
            updatedAt: theirTime,
          );
        }
        continue;
      }
      if (anchors.add(anchor(item))) {
        byId[item.id] = out.length;
        out.add(item);
      }
    }
    return out;
  }
}

/// What a restore does with one book's place (section 7, P0 to P3).
enum PlaceOutcome {
  /// P0, or the backup has no place: nothing.
  skipped,

  /// P1: no place here, the backup's is taken.
  taken,

  /// P2 with "Keep my places here".
  keptMine,

  /// P2 with "Use the backup's places".
  usedBackup,

  /// P3: the same place.
  same,
}

/// The place decision for one book, from stored data (no reader open).
class PlaceDecision {
  const PlaceDecision(this.outcome, {this.wordIndex, this.progress});

  final PlaceOutcome outcome;

  /// The book-global word to store, clamped to this book's words.
  final int? wordIndex;

  /// The backup's place, stored with its own `updatedAt`.
  final SyncBackupProgress? progress;

  bool get writes =>
      outcome == PlaceOutcome.taken || outcome == PlaceOutcome.usedBackup;

  /// Whether the places choice is about this book (P2).
  bool get differs =>
      outcome == PlaceOutcome.keptMine || outcome == PlaceOutcome.usedBackup;
}

/// "No local place" (P1): no saved progress, or a saved place that is the
/// book's start by [savedPlaceIsStart] (the stored global index, else the
/// segment and word; the first page; audio 0), never the global index alone.
bool hasNoLocalPlace(StoredBook book) {
  final noProgress = book.progressUpdatedAt == null && !book.hasLegacyProgress;
  return noProgress || savedPlaceIsStart(book);
}

PlaceDecision decidePlace({
  required bool sameWordList,
  required SyncBackupProgress? incoming,
  required StoredBook local,
  required PlacesChoice choice,
  List<TextSegment>? segments,
  bool newerWins = false,
}) {
  if (!sameWordList || incoming == null) {
    return const PlaceDecision(PlaceOutcome.skipped);
  }
  final total = countBookWords(segments ?? local.segments);
  int clamp(int word) => total <= 0 ? 0 : word.clamp(0, total);
  final theirs = clamp(incoming.wordIndex);
  if (hasNoLocalPlace(local)) {
    return PlaceDecision(
      PlaceOutcome.taken,
      wordIndex: theirs,
      progress: incoming,
    );
  }
  final mine = clamp(
    local.currentGlobalWordIndex ??
        globalWordIndexFor(
          segments ?? local.segments,
          segmentIndex: local.currentSegmentIndex,
          wordIndex: local.currentWordIndex ?? 0,
        ),
  );
  // A book this restore just imported holds only what waiting entries put
  // there: two backups of one book, so the newer place wins (section 8), with
  // its audio position even on the same word. [choice] is not asked.
  final saved = local.progressUpdatedAt;
  final newer =
      newerWins &&
      (saved == null ||
          !truncateToUtcMillis(incoming.updatedAt)
              .isBefore(truncateToUtcMillis(saved)));
  if (mine == theirs && !newer) return const PlaceDecision(PlaceOutcome.same);
  return newer || (!newerWins && choice == PlacesChoice.useBackup)
      ? PlaceDecision(
          PlaceOutcome.usedBackup,
          wordIndex: theirs,
          progress: incoming,
        )
      : const PlaceDecision(PlaceOutcome.keptMine);
}

/// A local book as the matcher sees it (section 4).
class LocalBookIdentity {
  const LocalBookIdentity({
    required this.id,
    required this.title,
    required this.author,
    required this.addedAt,
    this.ebookFileSha256,
    this.ebookSourceSha256,
    this.lastReadAt,
    required this.wordListSha256,
  });

  final String id;
  final String title;
  final String author;
  final DateTime addedAt;
  final String? ebookFileSha256;

  /// The file the person picked when Calibre converted it (a PDF stored as
  /// an EPUB on Flutter desktop): a second file hash for step 1.
  final String? ebookSourceSha256;

  /// The latest saved position time or `lastOpenedAt`.
  final DateTime? lastReadAt;

  /// Computed only for title and author candidates (step 2).
  final String Function() wordListSha256;
}

/// How one backup book matched.
class BookMatch {
  const BookMatch({required this.localId, required this.sameWordList});

  final String localId;

  /// False when it matched by the file hash alone: the place and sync data
  /// are skipped, the annotations still merge (step 6).
  final bool sameWordList;
}

/// Lowercase, whitespace runs collapsed to one space, trimmed. No NFC.
String normalizeForMatch(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();

/// Matches every backup book against [local] by section 4, identical on
/// both platforms. Returns one entry per backup book, null for no match.
List<BookMatch?> matchBackupBooks(
  List<({String title, String author, BackupFingerprint fingerprint})> backup,
  List<LocalBookIdentity> local,
) {
  final wordLists = <String, String>{};
  String wordsOf(LocalBookIdentity book) =>
      wordLists.putIfAbsent(book.id, book.wordListSha256);

  final out = <BookMatch?>[];
  for (final entry in backup) {
    // Step 1: file hashes, the stored copy's and (Calibre) the source's.
    final backupHashes = {
      ?entry.fingerprint.ebookFileSha256,
      ?entry.fingerprint.ebookSourceSha256,
    };
    final candidates = <LocalBookIdentity>[
      for (final book in local)
        if ({?book.ebookFileSha256, ?book.ebookSourceSha256}
            .any(backupHashes.contains))
          book,
    ];
    // Steps 2 and 4: every other local book with the same normalized title
    // and author and the same word list, even one another backup book
    // matched already (rule 5 lets both merge into it).
    final title = normalizeForMatch(entry.title);
    final author = normalizeForMatch(entry.author);
    for (final book in local) {
      if (candidates.contains(book)) continue;
      if (normalizeForMatch(book.title) == title &&
          normalizeForMatch(book.author) == author &&
          wordsOf(book) == entry.fingerprint.wordListSha256) {
        candidates.add(book);
      }
    }
    if (candidates.isEmpty) {
      out.add(null);
      continue;
    }
    candidates.sort((a, b) {
      final ar = a.lastReadAt?.millisecondsSinceEpoch;
      final br = b.lastReadAt?.millisecondsSinceEpoch;
      if (ar != br) {
        if (ar == null) return 1;
        if (br == null) return -1;
        return br.compareTo(ar);
      }
      return a.addedAt.compareTo(b.addedAt);
    });
    final pick = candidates.first;
    out.add(
      BookMatch(
        localId: pick.id,
        sameWordList: wordsOf(pick) == entry.fingerprint.wordListSha256,
      ),
    );
  }
  return out;
}

/// The latest of a book's saved position time and `lastOpenedAt` (step 4).
DateTime? lastReadOf(StoredBook book) {
  final a = book.progressUpdatedAt;
  final b = book.lastOpenedAt;
  if (a == null) return b;
  if (b == null) return a;
  return a.isAfter(b) ? a : b;
}
