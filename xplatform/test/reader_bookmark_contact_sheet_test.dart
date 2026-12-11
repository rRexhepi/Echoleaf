// Renders the brief 40 C18 contact sheet: every theme's bookmark on its paper
// at the Duo spread size and the phone size, the four shapes by three
// finishes, and the Increase Contrast fallback. Always builds the sheets (so
// they stay renderable); writes PNGs only when C18_SHEET_DIR names a folder.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/theme.dart';

const _text =
    'Every afternoon, as they were coming from school, the children used to '
    'go and play in the Giant’s garden.';
const _labelFont = 'Atkinson Hyperlegible Next';
const _bodyFont = 'Literata';
const _sheetBg = Color(0xFFEDEDED);
const _labelInk = Color(0xFF1A1A1A);

/// The spine ribbon's size on a Duo spread, as C15 draws it on a full-height
/// leaf: `min(18, gutter)` wide, `min(176, 40% of the height)` tall.
const _spreadRibbon = Size(18, 176);

/// The paragraph margin mark.
const _markSize = Size(8, 13);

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
  // boxes; give this renderer Roboto there so the customizer reads.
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
  const _Entry(this.title, this.palette);
  final String title;
  final ReaderPalette palette;
}

List<_Entry> _entries() => [
  for (final theme in ReaderTheme.values)
    if (theme == ReaderTheme.system) ...[
      _Entry(
        'Match Device (light)',
        resolveReaderPalette(theme, Brightness.light),
      ),
      _Entry(
        'Match Device (dark)',
        resolveReaderPalette(theme, Brightness.dark),
      ),
    ] else if (theme == ReaderTheme.custom)
      _Entry('Custom (default)', resolveReaderPalette(theme, Brightness.light))
    else
      _Entry(theme.label, resolveReaderPalette(theme, Brightness.light)),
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

TextStyle _body(ReaderPalette p, double size) => TextStyle(
  fontFamily: _bodyFont,
  fontSize: size,
  height: 1.45,
  color: p.ink,
);

Widget _markedParagraph(ReaderPalette p, double width, double fontSize) {
  return SizedBox(
    width: width,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: -14,
          top: 5,
          child: ReaderBookmarkRibbon(style: p.bookmark, size: _markSize),
        ),
        Text(_text, style: _body(p, fontSize)),
      ],
    ),
  );
}

/// The middle of a Duo spread: two leaves, the gutter, the spine ribbon, and
/// a marked paragraph on the right leaf.
Widget _spreadTile(ReaderPalette p) {
  const height = 210.0;
  const leaf = 160.0;
  const gutter = 20.0;
  return ClipRect(
    child: Container(
      width: leaf * 2 + gutter,
      height: height,
      color: p.background,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          Positioned(
            left: leaf,
            width: gutter,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    p.background,
                    Color.alphaBlend(p.line, p.background),
                    p.background,
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 18,
            top: 24,
            child: SizedBox(
              width: leaf - 30,
              child: Text(_text, style: _body(p, 15)),
            ),
          ),
          Positioned(
            left: leaf + gutter + 14,
            top: 24,
            child: _markedParagraph(p, leaf - 26, 15),
          ),
          Positioned(
            left: leaf + gutter / 2 - _spreadRibbon.width / 2,
            top: 0,
            child: ReaderBookmarkRibbon(
              style: p.bookmark,
              size: _spreadRibbon,
              shadow: true,
            ),
          ),
        ],
      ),
    ),
  );
}

/// The top of a phone page: the top bar with the filled bookmark button in
/// the bookmark colour, and a marked paragraph.
Widget _phoneTile(ReaderPalette p) {
  const width = 250.0;
  const height = 210.0;
  return Container(
    width: width,
    height: height,
    color: p.background,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: Color.alphaBlend(p.chrome, p.background),
            border: Border(bottom: BorderSide(color: p.line)),
          ),
          child: Row(
            children: [
              Icon(Icons.chevron_left, color: p.accent, size: 24),
              const Spacer(),
              Icon(Icons.bookmark, color: p.bookmark.color, size: 20),
              const SizedBox(width: 14),
              Text(
                'Aa',
                style: TextStyle(
                  fontFamily: _labelFont,
                  color: p.ink,
                  fontSize: 15,
                ),
              ),
              const SizedBox(width: 14),
              Icon(Icons.menu, color: p.ink, size: 20),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 16, 16, 0),
          child: _markedParagraph(p, width - 42, 15),
        ),
      ],
    ),
  );
}

Widget _themeTile(_Entry entry) => Padding(
  padding: const EdgeInsets.only(bottom: 18),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _spreadTile(entry.palette),
          const SizedBox(width: 12),
          _phoneTile(entry.palette),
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
      home: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(key: key, child: sheet),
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
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 2000);
    addTearDown(tester.view.reset);

    final entries = _entries();
    final half = (entries.length + 1) ~/ 2;
    const subtitle =
        'Left: the middle of a Duo spread (spine ribbon 18 × 176 as C15 '
        'draws it, a marked paragraph on the right leaf). Right: the top of a '
        'phone page (top-bar button filled in the bookmark colour, margin '
        'mark 8 × 13). Contrast is against the theme’s paper.';
    await _capture(
      tester,
      _sheet('Bookmarks by theme (1 of 2)', subtitle, [
        for (final e in entries.take(half)) _themeTile(e),
      ]),
      out('c18-themes-1.png'),
    );
    await _capture(
      tester,
      _sheet('Bookmarks by theme (2 of 2)', subtitle, [
        for (final e in entries.skip(half)) _themeTile(e),
      ]),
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
