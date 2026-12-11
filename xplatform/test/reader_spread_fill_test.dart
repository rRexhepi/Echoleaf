// Brief 40 C17b on Flutter: on an Android fold spread a paragraph's first
// line may end a leaf, its last line never starts one alone, and every full
// leaf ends at its last whole line (up to 8 px more under each paragraph), so
// the gap below the text matches the gap above it and both leaves end level.
// Swept over every leaf of the sample book (The Selfish Giant) at the default
// size and at 32 pt. Every other layout paginates as before.
//
// With C17B_CAPTURE_DIR set, the spread holding the word 91% into the book
// is written there as c17b-giant-91.png (C17B_CAPTURE_NAME overrides the file
// name, C17B_CAPTURE_PAGE the page).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart' show tokenizeWords;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/reader/reader_layout.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

/// An open Fold as the C17 tests hold it: an 840x872 spread with the fold
/// between the leaves.
const _spreadSize = Size(840, 872);
const _foldX = 420.0;

/// The most a full leaf adds under a paragraph (`kSpreadMaxGapStretch`).
const _maxStretch = 8.0;

late List<TextSegment> _giant;

/// One paragraph row on a leaf, as drawn.
typedef _Row = ({
  int paragraph,
  int start,
  int words,
  bool continues,
  bool continued,
  int lines,
  Rect text,
  // The drawn space under the row (0 under a leaf's last row) and where the
  // row's own content ends above it (below its note, when it has one).
  double spacing,
  double end,
  Rect? mark,
  Rect? readAlong,
});

/// One leaf on show: its rows, top to bottom, and where its first text
/// starts (the chapter heading on the opening leaf).
class _Leaf {
  _Leaf(this.rows, this.top, this.side);
  final List<_Row> rows;
  final double top;
  final String side;

  double get bottom => rows.last.end;

  /// What each paragraph gap adds over [base], the plain paragraph spacing.
  Iterable<double> stretches(double base) =>
      [for (final row in rows.take(rows.length - 1)) row.spacing - base];
  int get gaps => rows.length - 1;
  String get key => '${rows.first.start}+${rows.first.words}';
  int get firstWord => rows.first.start;

  /// The drawn space between each paragraph and the next.
  Iterable<double> get gapHeights sync* {
    for (var i = 1; i < rows.length; i++) {
      yield rows[i].text.top - rows[i - 1].text.bottom;
    }
  }
}

/// Why a leaf keeps its leftover at the bottom, or null for a full leaf.
String? _exemption(
  _Leaf leaf, {
  required bool endsChapter,
  required double above,
  required double below,
}) {
  if (endsChapter) return 'ends the chapter';
  if (leaf.gaps == 0) return 'no paragraph gap';
  // What it would need per gap to end level, less the 3 px the two gaps
  // may differ by.
  if (below - above - 3 > _maxStretch * leaf.gaps) {
    return 'needs ${((below - above) / leaf.gaps).toStringAsFixed(1)} px '
        'per gap';
  }
  return null;
}

final _captureKey = GlobalKey();

Future<int> _openGiant(
  WidgetTester tester, {
  double? size,
  Size viewport = _spreadSize,
  TargetPlatform platform = TargetPlatform.android,
  bool fold = true,
  ReaderTwoPagesMode twoPages = ReaderTwoPagesMode.always,
  List<Annotation> annotations = const [],
  bool indent = true,
}) async {
  final player = FakeReaderPlayer();
  addTearDown(player.dispose);
  await openHostedReader(
    tester,
    segments: _giant,
    initialAnnotations: annotations,
    size: viewport,
    settings: ReaderSettings(twoPages: twoPages, size: size, indent: indent),
    platform: platform,
    player: player,
    audioPath: '/books/host/audiobook.m4a',
    editBook: (book) => StoredBook(
      id: book.id,
      title: 'The Selfish Giant',
      author: 'Oscar Wilde',
      segments: book.segments,
      audioPath: book.audioPath,
      addedAt: book.addedAt,
    ),
    wrap: (reader) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          displayFeatures: [
            if (fold)
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(_foldX, 0, 0, viewport.height),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureFlat,
              ),
          ],
        ),
        child: RepaintBoundary(key: _captureKey, child: reader),
      ),
    ),
  );
  // Playing hides the controls and floats the capsule, as on the owner's
  // Duo page.
  player.setPosition(const Duration(seconds: 1));
  await player.play();
  await tester.pumpAndSettle();
  return tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount;
}

Future<void> _turnTo(WidgetTester tester, int page) async {
  await tester
      .widget<CurlPageView>(find.byType(CurlPageView))
      .controller
      .animateToPage(page, fromUser: true);
  await tester.pumpAndSettle();
}

Rect _globalRect(RenderBox box, Rect local) =>
    MatrixUtils.transformRect(box.getTransformTo(null), local);

/// The leaves on show, left then right.
List<_Leaf> _leaves(WidgetTester tester) {
  final rows = <String, List<_Row>>{'left': [], 'right': []};
  for (final element in find
      .descendant(
        of: find.byType(CurlPageView),
        matching: find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_ParagraphRow',
        ),
      )
      .evaluate()) {
    final dynamic row = element.widget;
    Finder inRow(Finder matching) => find.descendant(
      of: find.byElementPredicate((e) => identical(e, element)),
      matching: matching,
    );
    final editable = tester
        .renderObjectList<RenderEditable>(
          inRow(
            find.byWidgetPredicate(
              (widget) => widget.runtimeType.toString() == '_Editable',
            ),
          ),
        )
        .single;
    final text = _globalRect(
      editable,
      editable
          .getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: editable.plainText.length,
            ),
          )
          .map((box) => box.toRect())
          .reduce((a, b) => a.expandToInclude(b)),
    );
    final mark = inRow(
      find.byKey(const ValueKey<String>('paragraph-bookmark-mark')),
    );
    final readAlong = inRow(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint && widget.painter is ReadAlongLayerPainter,
      ),
    );
    final spacing = (row.isLastOnPage as bool)
        ? 0.0
        : row.paragraphSpacing as double;
    final box = tester.getRect(find.byElementPredicate((e) => identical(e, element)));
    rows[text.left < _foldX ? 'left' : 'right']!.add((
      paragraph: ((row.key as ValueKey).value as (String, int, int)).$2,
      start: row.startWordIndex as int,
      words: row.wordCount as int,
      continues: row.isContinuationEnd as bool,
      continued: row.isContinuationStart as bool,
      lines: (text.height / editable.preferredLineHeight).round(),
      text: text,
      spacing: spacing,
      end: box.bottom - spacing,
      mark: mark.evaluate().isEmpty ? null : tester.getRect(mark),
      readAlong: readAlong.evaluate().isEmpty
          ? null
          : tester.getRect(readAlong.first),
    ));
  }
  final heading = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == '_ChapterOpeningHeader',
  );
  final headingTop = heading.evaluate().isEmpty
      ? null
      : tester.getRect(heading).top;
  return [
    for (final side in ['left', 'right'])
      if (rows[side]!.isNotEmpty)
        _Leaf(
          rows[side]!..sort((a, b) => a.text.top.compareTo(b.text.top)),
          side == 'left' && headingTop != null
              ? headingTop
              : rows[side]!
                    .map((r) => r.text.top)
                    .reduce((a, b) => a < b ? a : b),
          side,
        ),
  ];
}

/// Every spread of the book in order, each leaf once, with the page it opens
/// at.
Future<List<(int, List<_Leaf>)>> _sweep(
  WidgetTester tester,
  int pageCount,
) async {
  final spreads = <(int, List<_Leaf>)>[];
  final seen = <String>{};
  for (var page = 0; page < pageCount; page++) {
    await _turnTo(tester, page);
    final leaves = _leaves(tester);
    if (leaves.any((leaf) => seen.contains(leaf.key))) continue;
    seen.addAll(leaves.map((leaf) => leaf.key));
    spreads.add((page, leaves));
  }
  return spreads;
}

int get _bookWords => tokenizeWords(_giant.single.text).length;

bool _endsChapter(_Leaf leaf) =>
    leaf.rows.last.start + leaf.rows.last.words >= _bookWords;

/// A paragraph's last line alone at the top of a leaf.
bool _opensWithLoneLastLine(_Leaf leaf) =>
    leaf.rows.first.continued &&
    !leaf.rows.first.continues &&
    leaf.rows.first.lines == 1;

/// A leaf whose last row is a paragraph's first line alone.
bool _endsWithOneLineHead(_Leaf leaf) =>
    leaf.rows.last.continues &&
    !leaf.rows.last.continued &&
    leaf.rows.last.lines == 1;

Future<void> _loadUiFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font in entry['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
  final roboto = File(
    '${Platform.environment['FLUTTER_ROOT'] ?? ''}'
    '/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
  if (roboto.existsSync()) {
    final bytes = ByteData.sublistView(roboto.readAsBytesSync());
    for (final family in ['FlutterTest', 'Roboto']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
  }
}

void main() {
  setUpAll(() async {
    await loadReaderTestFonts();
    _giant = (await const EPUBImporter().importBook(
      File('../App/DemoBook/demo-book.epub'),
    )).segments;
  });

  // Size, indents, notes, and the page count after C17b (before it: 11, 30,
  // 12, 31, 13).
  for (final (size, indent, notes, pages) in [
    (null, true, false, 12),
    (32.0, true, false, 30),
    (null, false, false, 12),
    (32.0, false, false, 31),
    (null, false, true, 13),
  ]) {
    final label = [
      size == null ? 'the default size' : '${size.toInt()} pt',
      if (!indent) 'indents off',
      if (notes) 'notes',
    ].join(', ');
    testWidgets('every full leaf of the sample book ends level with equal '
        'gaps at $label', (tester) async {
      final paragraphs = splitSegmentParagraphsWithOffsets(_giant.single.text);
      final pageCount = await _openGiant(
        tester,
        size: size,
        indent: indent,
        annotations: [
          if (notes)
            for (var p = 3; p < paragraphs.length; p += 4)
              Annotation(
                id: 'note-$p',
                segmentId: _giant.single.id,
                paragraphIndex: p,
                kind: AnnotationKind.note,
                note: 'A note on paragraph $p, long enough to wrap onto a '
                    'second line of the note box.',
                quote: paragraphs[p].text,
                createdAt: DateTime.utc(2026),
              ),
        ],
      );
      final base = readerParagraphSpacing(
        fontSize: size ?? ReaderSettings.defaultRegularFontSize,
        indent: indent,
      );
      final spreads = await _sweep(tester, pageCount);
      final top = tester.getRect(find.byType(CurlPageView)).top;
      final bottom = tester
          .getRect(find.byKey(const ValueKey('reader-floating-audio-pill')))
          .top;
      final exempt = <String>[];
      var full = 0;
      var stretched = 0;
      var oneLineHeads = 0;
      for (final (page, leaves) in spreads) {
        final fullLeaves = <_Leaf>[];
        for (final leaf in leaves) {
          final above = leaf.top - top;
          final below = bottom - leaf.bottom;
          final where = 'page $page ${leaf.side} (word ${leaf.firstWord})';
          final reason = _exemption(
            leaf,
            endsChapter: _endsChapter(leaf),
            above: above,
            below: below,
          );
          if (_endsWithOneLineHead(leaf)) oneLineHeads++;
          expect(
            _opensWithLoneLastLine(leaf),
            isFalse,
            reason: "$where opens with a paragraph's last line alone",
          );
          final stretches = leaf.stretches(base);
          for (final stretch in stretches) {
            expect(stretch, inInclusiveRange(-0.01, _maxStretch + 0.01),
                reason: where);
          }
          if (stretches.any((stretch) => stretch > 0.01)) stretched++;
          // No leaf ends below the level line.
          expect(below, greaterThanOrEqualTo(above - 3), reason: where);
          if (reason == null) {
            full++;
            fullLeaves.add(leaf);
            expect(
              (below - above).abs(),
              lessThanOrEqualTo(3),
              reason: '$where: $above px above, $below px below',
            );
          } else {
            exempt.add(
              '$where: $reason (${above.toStringAsFixed(1)} above, '
              '${below.toStringAsFixed(1)} below)',
            );
            // An exempt leaf keeps its leftover at the bottom.
            expect(stretches.every((stretch) => stretch <= 0.01), isTrue,
                reason: where);
          }
        }
        if (fullLeaves.length == 2) {
          expect(
            fullLeaves.first.bottom,
            closeTo(fullLeaves.last.bottom, 1),
            reason: 'page $page: both leaves end level',
          );
        }
      }
      // ignore: avoid_print
      print(
        'C17b $label: $pageCount pages, $full full leaves '
        '($stretched stretched), $oneLineHeads end on a paragraph\'s first '
        'line, exempt:\n  ${exempt.join('\n  ')}',
      );
      expect(full, greaterThan(0));
      expect(pageCount, pages);
      // The sample book meets each rule at least once with indents.
      if (indent) expect(oneLineHeads, greaterThan(0));
      if (indent && size == null) expect(stretched, greaterThan(0));
    });
  }

  testWidgets('on a stretched leaf the marks, read-along layers and taps '
      'stay on their paragraphs', (tester) async {
    final paragraphs = splitSegmentParagraphsWithOffsets(_giant.single.text);
    final pageCount = await _openGiant(
      tester,
      annotations: [
        for (var p = 0; p < paragraphs.length; p++)
          Annotation(
            id: 'mark-$p',
            segmentId: _giant.single.id,
            paragraphIndex: p,
            kind: AnnotationKind.bookmark,
            quote: paragraphs[p].text,
            createdAt: DateTime.utc(2026),
          ),
      ],
    );
    _Leaf? stretched;
    for (var page = pageCount - 1; page >= 0 && stretched == null; page--) {
      await _turnTo(tester, page);
      for (final leaf in _leaves(tester)) {
        if (leaf.gapHeights.any((gap) => gap > 1)) stretched = leaf;
      }
    }
    expect(stretched, isNotNull, reason: 'no stretched leaf');
    final leaf = stretched!;
    final first = leaf.rows.first;
    for (final row in leaf.rows) {
      final where = 'paragraph ${row.paragraph}';
      // The mark sits beside its paragraph's first line as on the leaf's
      // first row, however far the stretch moved the paragraph.
      if (row.mark != null && first.mark != null && !row.continued) {
        expect(
          row.mark!.top - row.text.top,
          closeTo(first.mark!.top - first.text.top, 0.5),
          reason: where,
        );
      }
      // The read-along layer paints over its own text.
      expect(row.readAlong, isNotNull, reason: where);
      expect(row.readAlong!.top, closeTo(row.text.top, 1), reason: where);
      expect(row.readAlong!.bottom, closeTo(row.text.bottom, 1), reason: where);
      // A tap on a line reaches that paragraph's text and no other.
      final hits = tester.hitTestOnBinding(row.text.center).path
          .map((entry) => entry.target)
          .whereType<RenderEditable>()
          .toList();
      expect(hits, hasLength(1), reason: where);
      expect(
        _globalRect(hits.single, Offset.zero & hits.single.size)
            .contains(row.text.center),
        isTrue,
        reason: where,
      );
    }
    // A tap in a stretched gap reaches no paragraph's text.
    for (var i = 1; i < leaf.rows.length; i++) {
      final gapTop = leaf.rows[i - 1].text.bottom;
      final gapBottom = leaf.rows[i].text.top;
      if (gapBottom - gapTop < 2) continue;
      final point = Offset(
        leaf.rows[i].text.center.dx,
        (gapTop + gapBottom) / 2,
      );
      final hits = tester.hitTestOnBinding(point).path
          .map((entry) => entry.target)
          .whereType<RenderEditable>();
      expect(hits, isEmpty, reason: 'gap above row $i');
    }
  });

  // Page counts before C17b for the same book in the layouts it leaves
  // alone; none of them stretches a gap.
  for (final (name, viewport, platform, fold, twoPages, size, pages) in [
    ('an Android phone page', const Size(412, 760), TargetPlatform.android,
        false, ReaderTwoPagesMode.never, null, 12),
    ('an Android phone page at 32 pt', const Size(412, 760),
        TargetPlatform.android, false, ReaderTwoPagesMode.never, 32.0, 38),
    ('an Android spread without a fold', _spreadSize, TargetPlatform.android,
        false, ReaderTwoPagesMode.always, null, 12),
    ('a Linux spread with a fold', _spreadSize, TargetPlatform.linux, true,
        ReaderTwoPagesMode.always, null, 11),
    ('a Linux spread with a fold at 32 pt', _spreadSize, TargetPlatform.linux,
        true, ReaderTwoPagesMode.always, 32.0, 30),
  ]) {
    testWidgets('$name paginates as before', (tester) async {
      final pageCount = await _openGiant(
        tester,
        size: size,
        viewport: viewport,
        platform: platform,
        fold: fold,
        twoPages: twoPages,
      );
      expect(pageCount, pages);
      for (var page = 0; page < pageCount; page++) {
        await _turnTo(tester, page);
        for (final leaf in _leaves(tester)) {
          expect(
            leaf.gapHeights.every((gap) => gap <= 1),
            isTrue,
            reason: 'page $page',
          );
        }
      }
    });
  }

  testWidgets('renders the spread that holds the word 91% into the book', (
    tester,
  ) async {
    await tester.runAsync(_loadUiFonts);
    final pageCount = await _openGiant(tester);
    final target = (_bookWords * 0.91).floor();
    var page = 0;
    for (var p = 0; p < pageCount; p++) {
      await _turnTo(tester, p);
      if (_leaves(tester).first.firstWord > target) break;
      page = p;
    }
    // C17B_CAPTURE_PAGE shows another page instead, as the one whose
    // progress label reads 91% when C17b moves the pages.
    page = int.tryParse(Platform.environment['C17B_CAPTURE_PAGE'] ?? '') ??
        page;
    await _turnTo(tester, page);
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final bytes = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    expect(bytes, isNotEmpty);
    final dir = Platform.environment['C17B_CAPTURE_DIR'];
    if (dir != null) {
      final name =
          Platform.environment['C17B_CAPTURE_NAME'] ?? 'c17b-giant-91.png';
      File('$dir/$name').writeAsBytesSync(bytes!);
    }
  });
}
