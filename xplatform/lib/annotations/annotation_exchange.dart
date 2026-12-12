import 'dart:convert';
import 'dart:io';

import '../alignment/aligner.dart' show isWordSeparatorCodeUnit;
import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart'
    show bookWordListSha256, syncBackupFileStem;
import '../persistence/json_file.dart';
import '../persistence/reading_progress.dart'
    show iso8601UtcMillis, truncateToUtcMillis;
import '../reader/paginator.dart' show splitSegmentParagraphs;
import 'annotation_types.dart';

/// Cross-platform portable annotation record shared by `.inkecho-sync.json`
/// and standalone `<title> annotations.json` files.
class SharedAnnotation {
  static final _iso8601UtcPattern = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?(Z|[+-]\d{2}:\d{2})$',
  );

  final String id;
  final AnnotationKind kind;
  final HighlightColor color;
  final String? note;
  final String quote;
  final String segmentId;
  final int paragraphIndex;

  /// UTF-16 code unit offsets inside the source paragraph, end exclusive.
  /// Both null means the whole paragraph.
  final int? quoteStart;
  final int? quoteEnd;
  final DateTime createdAt;

  /// The last note or colour edit. Carried only in a library backup's
  /// `state.json` ([toStateJson]); the sync file and the annotations export
  /// never write it ([toJson]).
  final DateTime? updatedAt;

  SharedAnnotation({
    required this.id,
    required this.kind,
    required this.color,
    required String? note,
    required this.quote,
    required this.segmentId,
    required this.paragraphIndex,
    required this.quoteStart,
    required this.quoteEnd,
    required DateTime createdAt,
    DateTime? updatedAt,
  }) : note = (note == null || note.isEmpty) ? null : note,
       createdAt = createdAt.toUtc(),
       updatedAt = updatedAt?.toUtc();

  bool get isRange => quoteStart != null && quoteEnd != null;

  factory SharedAnnotation.fromAnnotation(Annotation a) {
    final validRange =
        a.quoteStart != null &&
        a.quoteEnd != null &&
        a.quoteStart! >= 0 &&
        a.quoteStart! < a.quoteEnd!;
    return SharedAnnotation(
      id: a.id,
      kind: a.kind,
      color: a.color,
      note: a.note,
      quote: a.quote,
      segmentId: a.segmentId,
      paragraphIndex: a.paragraphIndex,
      quoteStart: validRange ? a.quoteStart : null,
      quoteEnd: validRange ? a.quoteEnd : null,
      createdAt: a.createdAt,
      updatedAt: a.updatedAt,
    );
  }

  Annotation toAnnotation() => Annotation(
    id: id,
    segmentId: segmentId,
    paragraphIndex: paragraphIndex,
    kind: kind,
    color: color,
    note: note,
    quote: quote,
    quoteStart: quoteStart,
    quoteEnd: quoteEnd,
    createdAt: createdAt.toUtc(),
    updatedAt: updatedAt,
  );

  SharedAnnotation withLocation({
    int? paragraphIndex,
    required int? quoteStart,
    required int? quoteEnd,
  }) => SharedAnnotation(
    id: id,
    kind: kind,
    color: color,
    note: note,
    quote: quote,
    segmentId: segmentId,
    paragraphIndex: paragraphIndex ?? this.paragraphIndex,
    quoteStart: quoteStart,
    quoteEnd: quoteEnd,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );

  SharedAnnotation withQuoteRange({
    required int? quoteStart,
    required int? quoteEnd,
  }) => withLocation(quoteStart: quoteStart, quoteEnd: quoteEnd);

  /// Reads one portable item. [readUpdatedAt] reads the library backup's
  /// optional `updatedAt` (a `state.json` item); a bad one makes the item
  /// damaged like a bad `createdAt`. Sync files and annotations exports
  /// ignore it, as they ignore every unknown key.
  factory SharedAnnotation.fromJson(
    Map<String, dynamic> json, {
    bool readUpdatedAt = false,
  }) {
    final rawId = json['id'];
    final rawSegmentId = json['segmentId'];
    final rawParagraphIndex = json['paragraphIndex'];
    final rawQuote = json['quote'];
    final rawCreatedAt = json['createdAt'];
    final rawNote = json['note'];
    final rawQuoteStart = json['quoteStart'];
    final rawQuoteEnd = json['quoteEnd'];

    if (rawId is! String || rawId.isEmpty) {
      throw const FormatException('Invalid annotation id.');
    }
    if (rawSegmentId is! String) {
      throw const FormatException('Invalid annotation segmentId.');
    }
    if (rawParagraphIndex is! int || rawParagraphIndex < 0) {
      throw const FormatException('Invalid annotation paragraphIndex.');
    }
    if (rawQuote is! String) {
      throw const FormatException('Invalid annotation quote.');
    }
    if (rawNote != null && rawNote is! String) {
      throw const FormatException('Invalid annotation note.');
    }
    if (rawCreatedAt is! String) {
      throw const FormatException('Invalid annotation createdAt.');
    }
    final createdAt = parseWireIso8601(rawCreatedAt);
    if (createdAt == null) {
      throw const FormatException('Invalid annotation createdAt.');
    }
    DateTime? updatedAt;
    final rawUpdatedAt = readUpdatedAt ? json['updatedAt'] : null;
    if (rawUpdatedAt != null) {
      updatedAt = rawUpdatedAt is String ? parseWireIso8601(rawUpdatedAt) : null;
      if (updatedAt == null) {
        throw const FormatException('Invalid annotation updatedAt.');
      }
    }

    int? quoteStart;
    int? quoteEnd;
    if (rawQuoteStart != null || rawQuoteEnd != null) {
      if (rawQuoteStart is! int ||
          rawQuoteEnd is! int ||
          rawQuoteStart < 0 ||
          rawQuoteStart >= rawQuoteEnd) {
        throw const FormatException('Invalid annotation quote range.');
      }
      quoteStart = rawQuoteStart;
      quoteEnd = rawQuoteEnd;
    }

    final rawKind = json['kind'];
    final kind = rawKind is String
        ? AnnotationKind.values.firstWhere(
            (k) => k.name == rawKind,
            orElse: () => AnnotationKind.highlight,
          )
        : AnnotationKind.highlight;

    final rawColor = json['color'];
    final color = rawColor is String
        ? HighlightColor.values.firstWhere(
            (c) => c.name == rawColor,
            orElse: () => HighlightColor.amber,
          )
        : HighlightColor.amber;

    return SharedAnnotation(
      id: rawId,
      kind: kind,
      color: color,
      note: rawNote as String?,
      quote: rawQuote,
      segmentId: rawSegmentId,
      paragraphIndex: rawParagraphIndex,
      quoteStart: quoteStart,
      quoteEnd: quoteEnd,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  /// A library backup `state.json` item: [toJson] plus `updatedAt` when
  /// known.
  Map<String, dynamic> toStateJson() => {
    ...toJson(),
    if (updatedAt != null) 'updatedAt': iso8601UtcMillis(updatedAt!),
  };

  /// Always writes all ten keys with explicit `null` where empty, matching
  /// the cross-platform fixture shape.
  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'color': color.name,
    'note': note,
    'quote': quote,
    'segmentId': segmentId,
    'paragraphIndex': paragraphIndex,
    'quoteStart': quoteStart,
    'quoteEnd': quoteEnd,
    'createdAt': iso8601UtcMillis(createdAt),
  };

  /// Parses an ISO 8601 timestamp with or without fractional seconds into UTC.
  static DateTime? parseWireIso8601(String value) {
    final match = _iso8601UtcPattern.firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final hour = int.parse(match.group(4)!);
    final minute = int.parse(match.group(5)!);
    final second = int.parse(match.group(6)!);
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31 ||
        hour > 23 ||
        minute > 59 ||
        second > 59) {
      return null;
    }
    final fraction = match.group(7);
    var millisecond = 0;
    var microsecond = 0;
    if (fraction != null) {
      final padded = fraction.length >= 6
          ? fraction.substring(0, 6)
          : fraction.padRight(6, '0');
      millisecond = int.parse(padded.substring(0, 3));
      microsecond = int.parse(padded.substring(3, 6));
    }
    final localOrUtc = DateTime.utc(
      year,
      month,
      day,
      hour,
      minute,
      second,
      millisecond,
      microsecond,
    );
    if (localOrUtc.year != year ||
        localOrUtc.month != month ||
        localOrUtc.day != day ||
        localOrUtc.hour != hour ||
        localOrUtc.minute != minute ||
        localOrUtc.second != second ||
        localOrUtc.millisecond != millisecond ||
        localOrUtc.microsecond != microsecond) {
      return null;
    }
    final tz = match.group(8)!;
    if (tz == 'Z') return localOrUtc;
    final sign = tz.startsWith('+') ? 1 : -1;
    final tzHours = int.parse(tz.substring(1, 3));
    final tzMinutes = int.parse(tz.substring(4, 6));
    if (tzHours > 23 || tzMinutes > 59) return null;
    final offset = Duration(hours: tzHours, minutes: tzMinutes);
    return sign > 0 ? localOrUtc.subtract(offset) : localOrUtc.add(offset);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SharedAnnotation &&
          id == other.id &&
          kind == other.kind &&
          color == other.color &&
          note == other.note &&
          quote == other.quote &&
          segmentId == other.segmentId &&
          paragraphIndex == other.paragraphIndex &&
          quoteStart == other.quoteStart &&
          quoteEnd == other.quoteEnd &&
          truncateToUtcMillis(createdAt) ==
              truncateToUtcMillis(other.createdAt);

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    color,
    note,
    quote,
    segmentId,
    paragraphIndex,
    quoteStart,
    quoteEnd,
    truncateToUtcMillis(createdAt),
  );
}

/// Decoded `annotations` array where individual malformed items are skipped
/// and counted as unplaced instead of failing the whole file.
class SharedAnnotationList {
  final List<SharedAnnotation> items;
  final int malformedCount;

  const SharedAnnotationList(this.items, {this.malformedCount = 0});

  bool get isEmpty => items.isEmpty && malformedCount == 0;

  factory SharedAnnotationList.fromJsonList(
    List<dynamic> raw, {
    bool readUpdatedAt = false,
  }) {
    final items = <SharedAnnotation>[];
    var malformed = 0;
    for (final entry in raw) {
      if (entry is! Map<String, dynamic>) {
        malformed++;
        continue;
      }
      try {
        items.add(
          SharedAnnotation.fromJson(entry, readUpdatedAt: readUpdatedAt),
        );
      } catch (_) {
        malformed++;
      }
    }
    return SharedAnnotationList(
      List<SharedAnnotation>.unmodifiable(items),
      malformedCount: malformed,
    );
  }

  List<Map<String, dynamic>> toJsonList() => [
    for (final item in items) item.toJson(),
  ];
}

/// Extracted payload from either a standalone `<title> annotations.json` file
/// or a `.inkecho-sync.json` backup when importing annotations.
class SharedAnnotationImportContents {
  final String? wordListSha256;
  final SharedAnnotationList annotations;

  const SharedAnnotationImportContents({
    required this.wordListSha256,
    required this.annotations,
  });

  bool isSameBook(List<TextSegment> segments) =>
      wordListSha256 != null && wordListSha256 == bookWordListSha256(segments);
}

/// Standalone `<title> annotations.json` container.
class SharedAnnotationFile {
  final DateTime exportedAt;
  final ({String platform, String version}) app;
  final ({String title, String author, String wordListSha256}) book;
  final List<SharedAnnotation> annotations;

  const SharedAnnotationFile({
    required this.exportedAt,
    required this.app,
    required this.book,
    required this.annotations,
  });

  factory SharedAnnotationFile.forBook({
    required String platform,
    required String version,
    required String title,
    required String author,
    required List<TextSegment> segments,
    required List<Annotation> annotations,
    DateTime? exportedAt,
  }) => SharedAnnotationFile(
    exportedAt: (exportedAt ?? DateTime.now()).toUtc(),
    app: (platform: platform, version: version),
    book: (
      title: title,
      author: author,
      wordListSha256: bookWordListSha256(segments),
    ),
    annotations: exportItems(annotations, segments),
  );

  /// Portable items sorted in deterministic reading order matching Apple.
  static List<SharedAnnotation> exportItems(
    List<Annotation> annotations,
    List<TextSegment> segments,
  ) {
    final segmentOrder = <String, int>{};
    for (var i = 0; i < segments.length; i++) {
      segmentOrder.putIfAbsent(segments[i].id, () => i);
    }
    final out = <SharedAnnotation>[
      for (final a in annotations) SharedAnnotation.fromAnnotation(a),
    ];
    out.sort((a, b) {
      final ao = segmentOrder[a.segmentId] ?? 0x7fffffff;
      final bo = segmentOrder[b.segmentId] ?? 0x7fffffff;
      if (ao != bo) return ao.compareTo(bo);
      if (a.paragraphIndex != b.paragraphIndex) {
        return a.paragraphIndex.compareTo(b.paragraphIndex);
      }
      final at = a.createdAt.compareTo(b.createdAt);
      if (at != 0) return at;
      return a.id.compareTo(b.id);
    });
    return List<SharedAnnotation>.unmodifiable(out);
  }

  Map<String, dynamic> toJson() => {
    'format': 1,
    'exportedAt': iso8601UtcSeconds(exportedAt),
    'app': {'platform': app.platform, 'version': app.version},
    'book': {
      'title': book.title,
      'author': book.author,
      'wordListSha256': book.wordListSha256,
    },
    'annotations': [for (final item in annotations) item.toJson()],
  };

  Future<void> writeToFile(File file) =>
      writeJsonFileAtomically(file, toJson());

  /// Reads annotations from either a standalone annotations export or a
  /// `.inkecho-sync.json` backup file.
  static SharedAnnotationImportContents readJson(Object? decoded) {
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        'The selected file is not an annotations export or a sync backup.',
      );
    }
    final format = decoded['format'];
    if (format is! int) {
      throw const FormatException(
        'The selected file is not an annotations export or a sync backup.',
      );
    }
    if (format != 1) {
      throw FormatException(
        'This app does not support annotations format $format.',
      );
    }
    final rawAnnotations = decoded['annotations'];
    if (rawAnnotations is! List<dynamic>) {
      throw const FormatException(
        'The selected file has no bookmarks, highlights or notes.',
      );
    }
    String? wordListSha256;
    final rawBook = decoded['book'];
    if (rawBook is Map<String, dynamic> &&
        rawBook['wordListSha256'] is String) {
      wordListSha256 = rawBook['wordListSha256'] as String;
    }
    return SharedAnnotationImportContents(
      wordListSha256: wordListSha256,
      annotations: SharedAnnotationList.fromJsonList(rawAnnotations),
    );
  }

  static Future<SharedAnnotationImportContents> readFile(File file) async {
    final Object? decoded;
    try {
      decoded = jsonDecode(await file.readAsString());
    } on FormatException {
      throw const FormatException(
        'The selected file is not an annotations export or a sync backup.',
      );
    } on StateError {
      throw const FormatException(
        'The selected file is not an annotations export or a sync backup.',
      );
    }
    return readJson(decoded);
  }
}

/// Safe standalone filename `<title> annotations.json`.
String annotationsFileName(String title) =>
    '${syncBackupFileStem(title)} annotations.json';

/// Counts line shown to the user after importing annotations (identical
/// wording on Apple and Flutter).
class AnnotationImportSummary {
  final int added;
  final int alreadyHere;
  final int unplaced;

  const AnnotationImportSummary({
    required this.added,
    required this.alreadyHere,
    required this.unplaced,
  });

  String get message {
    final buffer = StringBuffer(
      added == 1
          ? 'Added 1 highlight or note'
          : 'Added $added highlights and notes',
    );
    if (alreadyHere > 0) {
      buffer.write(
        alreadyHere == 1
            ? ', 1 was already here'
            : ', $alreadyHere were already here',
      );
    }
    if (unplaced > 0) {
      buffer.write(', $unplaced could not be placed');
    }
    return buffer.toString();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AnnotationImportSummary &&
          added == other.added &&
          alreadyHere == other.alreadyHere &&
          unplaced == other.unplaced;

  @override
  int get hashCode => Object.hash(added, alreadyHere, unplaced);

  @override
  String toString() =>
      'AnnotationImportSummary(added: $added, alreadyHere: $alreadyHere, unplaced: $unplaced)';
}

class AnnotationMergePlan {
  final List<SharedAnnotation> additions;
  final AnnotationImportSummary summary;

  const AnnotationMergePlan({required this.additions, required this.summary});
}

/// Places incoming annotations in the local book and decides which items to
/// add without ever editing or deleting existing items.
class AnnotationMerge {
  static AnnotationMergePlan plan({
    required SharedAnnotationList incoming,
    required List<Annotation> existing,
    required List<TextSegment> segments,
    required bool sameBook,
  }) {
    final ids = <String>{for (final a in existing) a.id};
    final anchors = <_AnnotationAnchor>{
      for (final a in existing) _AnnotationAnchor.fromAnnotation(a),
    };
    final paragraphCache = _SegmentParagraphCache(segments);
    final additions = <SharedAnnotation>[];
    var alreadyHere = 0;
    var unplaced = incoming.malformedCount;

    for (final item in incoming.items) {
      if (ids.contains(item.id)) {
        alreadyHere++;
        continue;
      }
      final placed = _place(
        item,
        paragraphs: paragraphCache.of(item.segmentId),
        sameBook: sameBook,
      );
      if (placed == null) {
        unplaced++;
        continue;
      }
      // Mark id as seen even when its anchor is already here, so a later item
      // in the same file reusing that id is skipped as already here too.
      ids.add(placed.id);
      if (anchors.add(_AnnotationAnchor.fromShared(placed))) {
        additions.add(placed);
      } else {
        alreadyHere++;
      }
    }

    return AnnotationMergePlan(
      additions: List<SharedAnnotation>.unmodifiable(additions),
      summary: AnnotationImportSummary(
        added: additions.length,
        alreadyHere: alreadyHere,
        unplaced: unplaced,
      ),
    );
  }

  static SharedAnnotation? place(
    SharedAnnotation item, {
    required List<String> paragraphs,
    required bool sameBook,
  }) => _place(
    item,
    paragraphs: _SegmentParagraphs(paragraphs),
    sameBook: sameBook,
  );

  static SharedAnnotation? _place(
    SharedAnnotation item, {
    required _SegmentParagraphs paragraphs,
    required bool sameBook,
  }) {
    if (paragraphs.isEmpty) return null;
    final inRange =
        item.paragraphIndex >= 0 && item.paragraphIndex < paragraphs.length;
    final wanted = _collapseWhitespace(item.quote).units;

    final start = item.quoteStart;
    final end = item.quoteEnd;
    if (start == null || end == null) {
      if (inRange &&
          _unitsEqual(
            paragraphs.collapsedAt(item.paragraphIndex).units,
            wanted,
          )) {
        return item;
      }
      final bestPara = _searchOutward<int>(
        paragraphs.length,
        item.paragraphIndex,
        (i) => _unitsEqual(paragraphs.collapsedAt(i).units, wanted) ? i : null,
      );
      if (bestPara != null) {
        return item.withLocation(
          paragraphIndex: bestPara,
          quoteStart: null,
          quoteEnd: null,
        );
      }
      if (sameBook && inRange) return item;
      return null;
    }

    // A quote containing only whitespace has nothing to anchor to.
    if (!wanted.any((u) => u != 0x20)) return null;

    if (inRange) {
      final paragraph = paragraphs.raw[item.paragraphIndex];
      if (start >= 0 &&
          end <= paragraph.length &&
          start < end &&
          _unitsEqual(
            _collapseWhitespace(paragraph.substring(start, end)).units,
            wanted,
          )) {
        return item;
      }
      final rangeInSame = _findRangeInCollapsed(
        paragraphs.collapsedAt(item.paragraphIndex),
        wanted,
        targetStart: start,
      );
      if (rangeInSame != null) {
        if (rangeInSame.start == start && rangeInSame.end == end) {
          return item;
        }
        return item.withQuoteRange(
          quoteStart: rangeInSame.start,
          quoteEnd: rangeInSame.end,
        );
      }
    }

    final found = _searchOutward<({int paragraphIndex, int start, int end})>(
      paragraphs.length,
      item.paragraphIndex,
      (i) {
        final range = _findRangeInCollapsed(
          paragraphs.collapsedAt(i),
          wanted,
          targetStart: start,
        );
        if (range == null) return null;
        return (paragraphIndex: i, start: range.start, end: range.end);
      },
    );
    if (found != null) {
      return item.withLocation(
        paragraphIndex: found.paragraphIndex,
        quoteStart: found.start,
        quoteEnd: found.end,
      );
    }
    return null;
  }

  /// Visits every valid index in `[0, length)` other than [target] in order of
  /// increasing distance from [target], breaking ties in favour of the lower
  /// index, and returns the first non-null result from [match].
  static T? _searchOutward<T>(
    int length,
    int target,
    T? Function(int index) match,
  ) {
    if (target < 0) {
      for (var i = 0; i < length; i++) {
        final hit = match(i);
        if (hit != null) return hit;
      }
      return null;
    }
    if (target >= length) {
      for (var i = length - 1; i >= 0; i--) {
        final hit = match(i);
        if (hit != null) return hit;
      }
      return null;
    }
    final maxOffset = target > (length - 1 - target)
        ? target
        : (length - 1 - target);
    for (var offset = 1; offset <= maxOffset; offset++) {
      final lower = target - offset;
      if (lower >= 0) {
        final hit = match(lower);
        if (hit != null) return hit;
      }
      final upper = target + offset;
      if (upper < length) {
        final hit = match(upper);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  static ({int start, int end})? _findRangeInCollapsed(
    _CollapsedText local,
    List<int> wanted, {
    required int targetStart,
  }) {
    if (local.units.length < wanted.length) return null;

    int? bestIdx;
    var bestDistance = 0x7fffffff;
    final maxStart = local.units.length - wanted.length;
    final firstWanted = wanted[0];
    for (var i = 0; i <= maxStart; i++) {
      if (local.units[i] != firstWanted) continue;
      var matches = true;
      for (var j = 1; j < wanted.length; j++) {
        if (local.units[i + j] != wanted[j]) {
          matches = false;
          break;
        }
      }
      if (!matches) continue;
      final dist = (local.starts[i] - targetStart).abs();
      if (dist < bestDistance) {
        bestDistance = dist;
        bestIdx = i;
      }
    }
    if (bestIdx == null) return null;
    return (
      start: local.starts[bestIdx],
      end: local.ends[bestIdx + wanted.length - 1],
    );
  }

  /// Collapses every run of shared word-separator whitespace (including U+00A0
  /// and U+2009) to a single ASCII space while tracking each collapsed unit's
  /// UTF-16 `[start, end)` range in [source].
  static _CollapsedText _collapseWhitespace(String source) {
    final units = <int>[];
    final starts = <int>[];
    final ends = <int>[];
    var inRun = false;
    for (var i = 0; i < source.length; i++) {
      final unit = source.codeUnitAt(i);
      final isSpace = isWordSeparatorCodeUnit(unit);
      if (isSpace && inRun) {
        ends[ends.length - 1] = i + 1;
      } else {
        units.add(isSpace ? 0x20 : unit);
        starts.add(i);
        ends.add(i + 1);
      }
      inRun = isSpace;
    }
    return (units: units, starts: starts, ends: ends);
  }

  static bool _unitsEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

typedef _CollapsedText = ({List<int> units, List<int> starts, List<int> ends});

class _SegmentParagraphs {
  final List<String> raw;
  final List<_CollapsedText?> _collapsed;

  _SegmentParagraphs(this.raw)
    : _collapsed = List<_CollapsedText?>.filled(raw.length, null);

  int get length => raw.length;
  bool get isEmpty => raw.isEmpty;

  _CollapsedText collapsedAt(int index) =>
      _collapsed[index] ??= AnnotationMerge._collapseWhitespace(raw[index]);
}

class _SegmentParagraphCache {
  final Map<String, String> _textById;
  final Map<String, _SegmentParagraphs> _bySegmentId = {};
  static final _empty = _SegmentParagraphs(const []);

  _SegmentParagraphCache(List<TextSegment> segments)
    : _textById = {
        for (final segment in segments) segment.id: segment.text,
      };

  _SegmentParagraphs of(String segmentId) {
    return _bySegmentId.putIfAbsent(segmentId, () {
      final text = _textById[segmentId];
      if (text == null) return _empty;
      return _SegmentParagraphs(splitSegmentParagraphs(text));
    });
  }
}

class _AnnotationAnchor {
  final AnnotationKind kind;
  final String segmentId;
  final int paragraphIndex;
  final int? quoteStart;
  final int? quoteEnd;
  final String? note;

  const _AnnotationAnchor({
    required this.kind,
    required this.segmentId,
    required this.paragraphIndex,
    required this.quoteStart,
    required this.quoteEnd,
    required this.note,
  });

  factory _AnnotationAnchor.fromAnnotation(Annotation a) {
    final validRange =
        a.quoteStart != null &&
        a.quoteEnd != null &&
        a.quoteStart! >= 0 &&
        a.quoteStart! < a.quoteEnd!;
    return _AnnotationAnchor(
      kind: a.kind,
      segmentId: a.segmentId,
      paragraphIndex: a.paragraphIndex,
      quoteStart: validRange ? a.quoteStart : null,
      quoteEnd: validRange ? a.quoteEnd : null,
      note: (a.note == null || a.note!.isEmpty) ? null : a.note,
    );
  }

  factory _AnnotationAnchor.fromShared(SharedAnnotation a) => _AnnotationAnchor(
    kind: a.kind,
    segmentId: a.segmentId,
    paragraphIndex: a.paragraphIndex,
    quoteStart: a.quoteStart,
    quoteEnd: a.quoteEnd,
    note: (a.note == null || a.note!.isEmpty) ? null : a.note,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _AnnotationAnchor &&
          kind == other.kind &&
          segmentId == other.segmentId &&
          paragraphIndex == other.paragraphIndex &&
          quoteStart == other.quoteStart &&
          quoteEnd == other.quoteEnd &&
          note == other.note;

  @override
  int get hashCode =>
      Object.hash(kind, segmentId, paragraphIndex, quoteStart, quoteEnd, note);
}
