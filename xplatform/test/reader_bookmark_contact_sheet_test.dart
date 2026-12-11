// Renders the brief 40 C18 contact sheets: every theme's bookmark as the
// real reader draws it (a Duo spread with its spine ribbon, and a phone page
// with the filled top-bar button and a marked paragraph), the four shapes by
// three finishes, the Increase Contrast fallback, and the customizer. Always
// builds the sheets (so they stay renderable); writes PNGs only when
// C18_SHEET_DIR names a folder.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/theme.dart';

import 'support/reader_host.dart';

const _labelFont = 'Atkinson Hyperlegible Next';
const _sheetBg = Color(0xFFEDEDED);
const _labelInk = Color(0xFF1A1A1A);

/// The paragraph margin mark, as the reader draws it.
const _markSize = Size(8, 13);

/// An open Duo as the C15 spine tests hold it: a spread with the fold
/// between the leaves.
const _duoSpread = Size(840, 900);
const _fold = 420.0;

/// An iPhone-sized phone page.
const _phone = Size(393, 852);

/// What each tile shows of a capture, in logical pixels.
const _spreadCrop = Rect.fromLTWH(_fold - 200, 0, 400, 470);
const _phoneCrop = Rect.fromLTWH(0, 0, 393, 470);

final _segments = [
  TextSegment(
    id: 'giant',
    title: 'The Selfish Giant',
    text: [
      'Every afternoon, as they were coming from school, the children used '
          'to go and play in the Giant’s garden.',
      'It was a large lovely garden, with soft green grass. Here and there '
          'over the grass stood beautiful flowers like stars, and there were '
          'twelve peach-trees that in the spring-time broke out into delicate '
          'blossoms of pink and pearl.',
      'The birds sat on the trees and sang so sweetly that the children used '
          'to stop their games in order to listen to them. “How happy we '
          'are here!” they cried to each other.',
      'One day the Giant came back. He had been to visit his friend the '
          'Cornish ogre, and had stayed with him for seven years.',
      'After the seven years were over he had said all that he had to say, '
          'for his conversation was limited, and he determined to return to '
          'his own castle.',
    ].join('\n\n'),
  ),
];

/// The bookmarked paragraph: the one opening the right leaf of the spread
/// (beside the spine), and the first paragraph on the phone page.
Annotation _markOn(int paragraph) => Annotation(
  id: 'c18-mark',
  segmentId: 'giant',
  paragraphIndex: paragraph,
  kind: AnnotationKind.bookmark,
  quote: _segments.single.text.split('\n\n')[paragraph],
  createdAt: DateTime.utc(2026),
);

Future<void> _loadFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font in entry['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
  // The app's UI text uses the platform default font, which tests draw as
  // boxes; give this renderer Roboto there so the chrome reads.
  final roboto = File(
    '${Platform.environment['FLUTTER_ROOT'] ?? ''}'
    '/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
  );
  if (roboto.existsSync()) {
    final bytes = roboto.readAsBytesSync();
    await (FontLoader(
      'FlutterTest',
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
    await (FontLoader(
      'Roboto',
    )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
  }
}

class _Entry {
  const _Entry(this.title, this.theme, this.brightness);
  final String title;
  final ReaderTheme theme;
  final Brightness brightness;

  ReaderPalette get palette => resolveReaderPalette(theme, brightness);
}

List<_Entry> _entries() => [
  for (final theme in ReaderTheme.values)
    if (theme == ReaderTheme.system) ...[
      _Entry('Match Device (light)', theme, Brightness.light),
      _Entry('Match Device (dark)', theme, Brightness.dark),
    ] else if (theme == ReaderTheme.custom)
      _Entry('Custom (default)', theme, Brightness.light)
    else
      _Entry(theme.label, theme, Brightness.light),
];

String _hex(Color c) => '#${CustomReaderThemeColors.formatRgbHex(c)}';

String _ratio(double r) => '${r.toStringAsFixed(2)}:1';

String _label(_Entry entry) {
  final style = entry.palette.bookmark;
  final paper = entry.palette.background;
  final drawn = style.color;
  final adjusted = drawn != style.chosenColor
      ? ' (adjusted from ${_hex(style.chosenColor)})'
      : '';
  final lowest = style
      .stops()
      .map((s) => readerContrastRatio(s.color, paper))
      .reduce((a, b) => a < b ? a : b);
  return '${entry.title} · ${style.tip.title} · ${style.colorName} '
      '${_hex(drawn)}$adjusted · ${style.finish.title} · '
      '${_ratio(readerContrastRatio(drawn, paper))} '
      '(lowest stop ${_ratio(lowest)})';
}

class _Shot {
  const _Shot(this.image, this.pixelRatio);
  final ui.Image image;
  final double pixelRatio;
}

/// Opens the real reader on [entry]'s theme at [size] with the bookmark in
/// [_marks], and captures the screen.
Future<_Shot> _shootReader(
  WidgetTester tester,
  _Entry entry,
  Size size, {
  bool spread = false,
}) async {
  const pixelRatio = 2.0;
  tester.platformDispatcher.platformBrightnessTestValue = entry.brightness;
  final key = GlobalKey();
  await openHostedReader(
    tester,
    segments: _segments,
    size: size,
    settings: ReaderSettings(
      theme: entry.theme,
      twoPages: spread ? ReaderTwoPagesMode.auto : ReaderTwoPagesMode.never,
    ),
    initialAnnotations: [_markOn(spread ? 4 : 0)],
    wrap: (reader) => RepaintBoundary(
      key: key,
      child: spread
          ? Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  displayFeatures: const [
                    ui.DisplayFeature(
                      bounds: Rect.fromLTWH(_fold, 0, 0, 900),
                      type: ui.DisplayFeatureType.fold,
                      state: ui.DisplayFeatureState.postureFlat,
                    ),
                  ],
                ),
                child: reader,
              ),
            )
          : reader,
    ),
  );
  expect(
    find.byKey(const ValueKey<String>('paragraph-bookmark-mark')),
    findsOneWidget,
    reason: '${entry.title}: the marked paragraph is on screen',
  );
  if (spread) {
    expect(
      find.byKey(const ValueKey<String>('reader-spine-ribbon')),
      findsOneWidget,
      reason: '${entry.title}: the spine ribbon shows',
    );
  } else {
    expect(find.byTooltip('Remove bookmark'), findsOneWidget);
  }
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await tester.runAsync(
    () => boundary.toImage(pixelRatio: pixelRatio),
  );
  await tester.pumpWidget(const SizedBox.shrink());
  tester.platformDispatcher.clearPlatformBrightnessTestValue();
  return _Shot(image!, pixelRatio);
}

/// Draws the [crop] of a capture at its logical size.
class _CropPainter extends CustomPainter {
  const _CropPainter(this.shot, this.crop);
  final _Shot shot;
  final Rect crop;

  @override
  void paint(Canvas canvas, Size size) {
    final r = shot.pixelRatio;
    canvas.drawImageRect(
      shot.image,
      Rect.fromLTRB(
        crop.left * r,
        crop.top * r,
        crop.right * r,
        crop.bottom * r,
      ),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(covariant _CropPainter oldDelegate) => false;
}

Widget _crop(_Shot shot, Rect crop) => DecoratedBox(
  decoration: BoxDecoration(border: Border.all(color: const Color(0x33000000))),
  child: CustomPaint(size: crop.size, painter: _CropPainter(shot, crop)),
);

Widget _themeTile(_Entry entry, _Shot spread, _Shot phone) => Padding(
  padding: const EdgeInsets.only(bottom: 18),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _crop(spread, _spreadCrop),
          const SizedBox(width: 12),
          _crop(phone, _phoneCrop),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        _label(entry),
        style: const TextStyle(
          fontFamily: _labelFont,
          fontSize: 12,
          color: _labelInk,
        ),
      ),
    ],
  ),
);

Widget _sheet(String title, String subtitle, List<Widget> children) =>
    Container(
      color: _sheetBg,
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: _labelFont,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: _labelInk,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(
              fontFamily: _labelFont,
              fontSize: 12,
              color: Color(0xFF666666),
            ),
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );

Widget _shapesPanel(ReaderBookmarkStyle base, ReaderBookmarkFinish finish) {
  final ink = readerBestContrastColor(base.paper);
  return Container(
    color: base.paper,
    padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final tip in ReaderBookmarkTip.values)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        ReaderBookmarkRibbon(
                          style: _restyle(base, tip: tip, finish: finish),
                          size: const Size(18, 130),
                          shadow: true,
                        ),
                        const SizedBox(width: 8),
                        ReaderBookmarkRibbon(
                          style: _restyle(base, tip: tip, finish: finish),
                          size: _markSize,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tip.title,
                      style: TextStyle(
                        fontFamily: _labelFont,
                        fontSize: 12,
                        color: ink,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          finish.title,
          style: TextStyle(
            fontFamily: _labelFont,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: ink,
          ),
        ),
      ],
    ),
  );
}

ReaderBookmarkStyle _restyle(
  ReaderBookmarkStyle base, {
  ReaderBookmarkTip? tip,
  ReaderBookmarkFinish? finish,
}) => ReaderBookmarkStyle(
  tip: tip ?? base.tip,
  chosenColor: base.chosenColor,
  colorName: base.colorName,
  finish: finish ?? base.finish,
  paper: base.paper,
);

Widget _sectionTitle(String text) => Padding(
  padding: const EdgeInsets.only(top: 6, bottom: 8),
  child: Text(
    text,
    style: const TextStyle(
      fontFamily: _labelFont,
      fontSize: 15,
      fontWeight: FontWeight.w700,
      color: _labelInk,
    ),
  ),
);

Widget _shapesSheet() => _sheet(
  'Four shapes × three finishes',
  'Ribbon 18 × 130 (the top of the 176 spread ribbon cut away) and the '
      'margin mark (8 × 13) beside it, on a light and a dark paper.',
  [
    for (final base in [
      ReaderBookmarkStyle.parchment,
      ReaderBookmarkStyle.midnightBlue,
    ]) ...[
      _sectionTitle(
        '${base == ReaderBookmarkStyle.parchment ? 'Parchment' : 'Midnight Blue'}'
        ' paper, ${base.colorName}',
      ),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final finish in ReaderBookmarkFinish.values) ...[
            _shapesPanel(base, finish),
            const SizedBox(width: 12),
          ],
        ],
      ),
      const SizedBox(height: 8),
    ],
  ],
);

/// Each Silk or Gilt theme as normally drawn and as Increase Contrast draws
/// it: the right half sits under a MediaQuery with highContrast on, so it
/// goes through the same switch the reader uses.
Widget _fallbackSheet() {
  final entries = _entries()
      .where((e) => e.palette.bookmark.finish != ReaderBookmarkFinish.flat)
      .toList();
  Widget pair(_Entry e) {
    final style = e.palette.bookmark;
    Widget ribbons() => Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        ReaderBookmarkRibbon(
          style: style,
          size: const Size(18, 110),
          shadow: true,
        ),
        const SizedBox(width: 6),
        ReaderBookmarkRibbon(style: style, size: _markSize),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(right: 12, bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            color: e.palette.background,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ribbons(),
                const SizedBox(width: 18),
                Builder(
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(highContrast: true),
                    child: ribbons(),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '${e.title}\n${style.finish.title} | Flat',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontFamily: _labelFont,
              fontSize: 11,
              color: _labelInk,
            ),
          ),
        ],
      ),
    );
  }

  return _sheet(
    'Increase Contrast fallback',
    'Left of each pair: the theme’s finish. Right: the same ribbon under '
        'Increase Contrast, drawn Flat. Flutter exposes no Reduce '
        'Transparency setting, so Increase Contrast is the only switch.',
    [
      Wrap(children: [for (final e in entries) pair(e)]),
    ],
  );
}

Future<void> _capture(WidgetTester tester, Widget sheet, String? path) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      // A Material gives the sheet's text a real DefaultTextStyle.
      home: Material(
        color: _sheetBg,
        child: Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(key: key, child: sheet),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  if (path == null) return;
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  });
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes!);
}

void main() {
  final outDir = Platform.environment['C18_SHEET_DIR'];
  String? out(String name) => outDir == null ? null : '$outDir/$name';

  setUpAll(_loadFonts);

  testWidgets('the C18 contact sheets render', (tester) async {
    addTearDown(tester.view.reset);

    final entries = _entries();
    final tiles = <Widget>[];
    for (final entry in entries) {
      final spread = await _shootReader(
        tester,
        entry,
        _duoSpread,
        spread: true,
      );
      final phone = await _shootReader(tester, entry, _phone);
      tiles.add(_themeTile(entry, spread, phone));
    }

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(860, 3800);
    final half = (tiles.length + 1) ~/ 2;
    const subtitle =
        'The real reader, captured. Left: the middle of an open Duo spread '
        '(840 × 900, the C15 spine ribbon under the top bar, the paragraph '
        'opening the right leaf marked). Right: the top of an iPhone-sized '
        'page (393 × 852: the filled top-bar button in the bookmark color, the '
        'margin mark on the marked paragraph). Contrast is against the '
        'theme’s paper.';
    await _capture(
      tester,
      _sheet(
        'Bookmarks by theme (1 of 2)',
        subtitle,
        tiles.take(half).toList(),
      ),
      out('c18-themes-1.png'),
    );
    await _capture(
      tester,
      _sheet(
        'Bookmarks by theme (2 of 2)',
        subtitle,
        tiles.skip(half).toList(),
      ),
      out('c18-themes-2.png'),
    );
    tester.view.physicalSize = const Size(1200, 900);
    await _capture(tester, _shapesSheet(), out('c18-shapes-finishes.png'));
    await _capture(tester, _fallbackSheet(), out('c18-contrast-fallback.png'));
    tester.view.physicalSize = const Size(1000, 1500);
    await _capture(
      tester,
      Container(
        color: _sheetBg,
        padding: const EdgeInsets.all(20),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final colors in const [
              CustomReaderThemeColors.defaultColors,
              CustomReaderThemeColors(
                page: Color(0xFF14243E),
                text: Color(0xFFDEEBFA),
                bookmarkTip: ReaderBookmarkTip.leaf,
                bookmarkColor: Color(0xFFD08A3E),
                bookmarkFinish: ReaderBookmarkFinish.gilt,
              ),
            ]) ...[
              SizedBox(
                width: 440,
                height: 1400,
                child: CustomThemeEditorSheet(
                  initialColors: colors,
                  font: ReaderFont.literata,
                  fontSize: 17,
                ),
              ),
              const SizedBox(width: 20),
            ],
          ],
        ),
      ),
      out('c18-customizer.png'),
    );
  });
}
