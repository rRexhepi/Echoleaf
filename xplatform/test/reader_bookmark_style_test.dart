// Brief 40 C18: bookmarks that match each reading theme, and the Custom
// theme's bookmark customizer.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_test_support.dart';

typedef _Row = (ReaderBookmarkTip, int, String, ReaderBookmarkFinish);

const _f = ReaderBookmarkTip.forked;
const _p = ReaderBookmarkTip.pointed;
const _s = ReaderBookmarkTip.straight;
const _l = ReaderBookmarkTip.leaf;
const _silk = ReaderBookmarkFinish.silk;
const _flat = ReaderBookmarkFinish.flat;
const _gilt = ReaderBookmarkFinish.gilt;

/// The brief's table, written out independently of the code.
const Map<ReaderTheme, _Row> _table = {
  ReaderTheme.paper: (_f, 0x8E2F2A, 'Oxblood', _silk),
  ReaderTheme.white: (_f, 0x2E4A7A, 'Navy', _silk),
  ReaderTheme.sepia: (_s, 0x7A4B22, 'Saddle Leather', _flat),
  ReaderTheme.sage: (_l, 0x42603C, 'Forest', _silk),
  ReaderTheme.mist: (_p, 0x3B566E, 'Slate Blue', _silk),
  ReaderTheme.blush: (_p, 0x804C5D, 'Berry', _silk),
  ReaderTheme.slate: (_s, 0xF0C174, 'Gold', _gilt),
  ReaderTheme.midnight: (_f, 0xEBC177, 'Gold', _gilt),
  ReaderTheme.amberNight: (_s, 0xD08A3E, 'Copper', _flat),
  ReaderTheme.dark: (_f, 0xD4A15A, 'Antique Gold', _flat),
  ReaderTheme.black: (_p, 0xB8873F, 'Dim Amber', _flat),
};

void _expectRow(ReaderBookmarkStyle style, _Row row, {required Color paper}) {
  final (tip, rgb, name, finish) = row;
  expect(style.tip, tip);
  expect(style.chosenColor, Color(0xFF000000 | rgb));
  expect(style.color, Color(0xFF000000 | rgb), reason: 'no repair needed');
  expect(style.colorName, name);
  expect(style.finish, finish);
  expect(style.paper, paper);
}

String _hex(Color c) => CustomReaderThemeColors.formatRgbHex(c);

/// Roboto, the Android UI font, under the names the editor's captions use,
/// so caption widths match a device instead of the square test font.
Future<void> _loadRoboto() async {
  final roots = [
    Platform.environment['FLUTTER_ROOT'],
    // flutter_tester lives in <root>/bin/cache/artifacts/engine/<host>/.
    File(
      Platform.resolvedExecutable,
    ).parent.parent.parent.parent.parent.parent.path,
  ];
  for (final root in roots.whereType<String>()) {
    final file = File(
      '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    );
    if (!file.existsSync()) continue;
    final bytes = ByteData.sublistView(file.readAsBytesSync());
    for (final family in ['Roboto', 'FlutterTest']) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
    return;
  }
  fail('Roboto-Regular.ttf not found under $roots');
}

void main() {
  group('style table', () {
    for (final entry in _table.entries) {
      test('${entry.key.label} is ${entry.value.$1.title}, '
          '${entry.value.$3}, ${entry.value.$4.title}', () {
        for (final brightness in Brightness.values) {
          final palette = resolveReaderPalette(entry.key, brightness);
          _expectRow(
            resolveReaderBookmarkStyle(entry.key, brightness),
            entry.value,
            paper: palette.background,
          );
        }
      });
    }

    test('Match Device follows Parchment or Warm Charcoal', () {
      _expectRow(
        resolveReaderBookmarkStyle(ReaderTheme.system, Brightness.light),
        _table[ReaderTheme.paper]!,
        paper: ReaderPalette.paper.background,
      );
      _expectRow(
        resolveReaderBookmarkStyle(ReaderTheme.system, Brightness.dark),
        _table[ReaderTheme.dark]!,
        paper: ReaderPalette.dark.background,
      );
    });

    test('Custom defaults to Forked, its own accent, Silk', () {
      final palette = resolveReaderPalette(
        ReaderTheme.custom,
        Brightness.light,
      );
      final style = palette.bookmark;
      expect(style.tip, ReaderBookmarkTip.forked);
      expect(style.finish, ReaderBookmarkFinish.silk);
      expect(style.chosenColor, palette.accent);
      expect(style.colorName, 'Accent');
      expect(style.paper, palette.background);
      expect(style.accessibilityDescription, 'Forked, Accent, Silk');
    });

    test('names shape, colour and finish for TalkBack', () {
      expect(
        ReaderPalette.paper.bookmark.accessibilityDescription,
        'Forked, Oxblood, Silk',
      );
      expect(
        ReaderPalette.slate.bookmark.accessibilityDescription,
        'Straight, Gold, Gilt',
      );
    });

    test('Increase Contrast draws Silk and Gilt flat', () {
      for (final theme in _table.keys) {
        final style = resolveReaderBookmarkStyle(theme, Brightness.light);
        final plain = style.stops(plain: true);
        expect(plain, [ReaderBookmarkStop(style.color, 0)]);
        expect(
          style.stops().length,
          style.finish == ReaderBookmarkFinish.flat ? 1 : greaterThan(1),
        );
      }
    });
  });

  group('shapes', () {
    test('every tip stays inside its box at every size it is drawn', () {
      for (final rect in const [
        Rect.fromLTWH(0, 0, 18, 176),
        Rect.fromLTWH(10, 20, 14, 72),
        Rect.fromLTWH(0, 0, 8, 13),
        Rect.fromLTWH(3, 4, 5, 8),
      ]) {
        for (final tip in ReaderBookmarkTip.values) {
          final bounds = readerBookmarkPath(tip, rect).getBounds();
          expect(
            rect.inflate(1e-9).contains(bounds.topLeft) &&
                rect.inflate(1e-9).contains(bounds.bottomRight),
            isTrue,
            reason: '$tip in $rect drew $bounds',
          );
          for (final metric in readerBookmarkPath(tip, rect).computeMetrics()) {
            for (var d = 0.0; d <= metric.length; d += 0.25) {
              final point = metric.getTangentForOffset(d)!.position;
              expect(
                point.dx >= rect.left - 1e-6 &&
                    point.dx <= rect.right + 1e-6 &&
                    point.dy >= rect.top - 1e-6 &&
                    point.dy <= rect.bottom + 1e-6,
                isTrue,
                reason: '$tip in $rect reaches $point',
              );
            }
          }
        }
      }
    });
  });

  group('contrast', () {
    test('every table colour and every finish stop keeps 3:1 on its paper', () {
      for (final theme in ReaderTheme.values) {
        for (final brightness in Brightness.values) {
          final palette = resolveReaderPalette(theme, brightness);
          final style = palette.bookmark;
          expect(
            readerContrastRatio(style.color, palette.background),
            greaterThanOrEqualTo(3.0),
            reason: '${theme.label} ${_hex(style.color)}',
          );
          for (final stop in style.stops()) {
            expect(
              readerContrastRatio(stop.color, palette.background),
              greaterThanOrEqualTo(3.0),
              reason: '${theme.label} stop ${_hex(stop.color)}',
            );
          }
        }
      }
    });

    test('every customizer colour keeps 3:1 on any custom page', () {
      final pages = [
        for (final theme in _table.keys)
          resolveReaderPalette(theme, Brightness.light).background,
        const Color(0xFF808080),
        const Color(0xFF8E2F2A),
        const Color(0xFFEBC177),
      ];
      for (final page in pages) {
        final text = readerBestContrastColor(page);
        for (final swatch in ReaderBookmarkSwatch.customChoices) {
          for (final finish in ReaderBookmarkFinish.values) {
            final palette = CustomReaderThemeColors(
              page: page,
              text: text,
              bookmarkColor: swatch.color,
              bookmarkFinish: finish,
            ).derivePalette();
            final style = palette.bookmark;
            expect(style.colorName, swatch.name);
            for (final color in [
              style.color,
              for (final stop in style.stops()) stop.color,
            ]) {
              expect(
                readerContrastRatio(color, page),
                greaterThanOrEqualTo(3.0),
                reason: '${swatch.name} $finish on ${_hex(page)}',
              );
            }
          }
        }
      }
    });

    test('a colour too close to the page is moved just far enough', () {
      final style = const CustomReaderThemeColors(
        page: Color(0xFFF4EFE6),
        text: Color(0xFF1F1A14),
        bookmarkColor: Color(0xFFEFE8DA),
      ).derivePalette().bookmark;
      expect(style.colorName, 'Custom color');
      final ratio = readerContrastRatio(style.color, style.paper);
      expect(ratio, greaterThanOrEqualTo(3.0));
      expect(ratio, lessThan(3.2));
    });
  });

  group('stored format', () {
    test('custom themes saved before the bookmark parse to the defaults', () {
      for (final raw in ['F4EFE6:1F1A14', '14243E:DEEBFA:EBC177']) {
        final colors = CustomReaderThemeColors.tryParse(raw)!;
        expect(colors.bookmarkTip, ReaderBookmarkTip.forked);
        expect(colors.bookmarkColor, isNull);
        expect(colors.bookmarkFinish, ReaderBookmarkFinish.silk);
        expect(colors.hasDefaultBookmark, isTrue);
        expect(colors.toStorageString(), raw, reason: 'old format kept');
      }
    });

    test('an old saved custom theme loads with the default bookmark', () async {
      SharedPreferences.setMockInitialValues({
        kReaderThemePref: 'custom',
        kReaderCustomColorsPref: '14243E:DEEBFA',
      });
      final settings = loadReaderSettings(
        await SharedPreferences.getInstance(),
      );
      final palette = settings.resolvePalette(Brightness.light);
      expect(palette.background, const Color(0xFF14243E));
      expect(palette.bookmark.tip, ReaderBookmarkTip.forked);
      expect(palette.bookmark.chosenColor, palette.accent);
      expect(palette.bookmark.finish, ReaderBookmarkFinish.silk);
    });

    test('the bookmark rides a suffix in the Apple format', () {
      const colors = CustomReaderThemeColors(
        page: Color(0xFFF4EFE6),
        text: Color(0xFF1F1A14),
        bookmarkTip: ReaderBookmarkTip.leaf,
        bookmarkColor: Color(0xFF2E4A7A),
        bookmarkFinish: ReaderBookmarkFinish.gilt,
      );
      expect(colors.toStorageString(), 'F4EFE6:1F1A14/leaf/2E4A7A/gilt');
      expect(
        CustomReaderThemeColors.tryParse(colors.toStorageString()),
        colors,
      );

      final accent = colors.copyWith(matchAccentBookmark: true);
      expect(accent.toStorageString(), 'F4EFE6:1F1A14/leaf/accent/gilt');
      expect(
        CustomReaderThemeColors.tryParse(accent.toStorageString()),
        accent,
      );
    });

    test('an unreadable bookmark part falls back to its default alone', () {
      final colors = CustomReaderThemeColors.tryParse(
        'F4EFE6:1F1A14/ribbon/2E4A7A/chrome',
      )!;
      expect(colors.bookmarkTip, ReaderBookmarkTip.forked);
      expect(colors.bookmarkColor, const Color(0xFF2E4A7A));
      expect(colors.bookmarkFinish, ReaderBookmarkFinish.silk);
      expect(colors.page, const Color(0xFFF4EFE6));
    });

    test('a suffix with the wrong number of parts keeps the colours and the '
        'default bookmark', () {
      for (final raw in [
        'F4EFE6:1F1A14/leaf',
        'F4EFE6:1F1A14/leaf/2E4A7A',
        'F4EFE6:1F1A14/leaf/2E4A7A/gilt/extra',
        '14243E:DEEBFA:EBC177/leaf/2E4A7A/gilt/extra',
      ]) {
        final colors = CustomReaderThemeColors.tryParse(raw);
        expect(colors, isNotNull, reason: raw);
        expect(
          colors!.page,
          CustomReaderThemeColors.tryParse(raw.split('/').first)!.page,
          reason: raw,
        );
        expect(colors.text, isNot(colors.page));
        expect(colors.hasDefaultBookmark, isTrue, reason: raw);
        expect(colors.toStorageString(), raw.split('/').first, reason: raw);
      }
      expect(
        CustomReaderThemeColors.tryParse('14243E:DEEBFA:EBC177/leaf')!.accent,
        const Color(0xFFEBC177),
      );
    });

    test('settings save and load the bookmark with the custom theme', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const colors = CustomReaderThemeColors(
        page: Color(0xFF14243E),
        text: Color(0xFFDEEBFA),
        bookmarkTip: ReaderBookmarkTip.pointed,
        bookmarkColor: Color(0xFFD08A3E),
        bookmarkFinish: ReaderBookmarkFinish.flat,
      );
      await saveReaderSettings(
        prefs,
        const ReaderSettings(theme: ReaderTheme.custom, customColors: colors),
      );
      expect(
        prefs.getString(kReaderCustomColorsPref),
        '14243E:DEEBFA/pointed/D08A3E/flat',
      );
      final loaded = loadReaderSettings(prefs);
      expect(loaded.customColors, colors);
      expect(
        loaded
            .resolvePalette(Brightness.light)
            .bookmark
            .accessibilityDescription,
        'Pointed, Copper, Flat',
      );
    });
  });

  group('customizer at large text sizes', () {
    setUpAll(() async {
      await loadReaderTestFonts();
      await _loadRoboto();
    });

    const captions = {
      'shape_forked': 'Forked',
      'shape_pointed': 'Pointed',
      'shape_straight': 'Straight',
      'shape_leaf': 'Leaf',
      'finish_silk': 'Silk',
      'finish_flat': 'Flat',
      'finish_gilt': 'Gilt',
    };

    for (final (width, scale, columns) in const [
      (393.0, 1.0, 4),
      (393.0, 2.0, 2),
      (393.0, 3.0, 2),
      (320.0, 1.5, 2),
      (320.0, 3.0, 1),
      (480.0, 3.0, 2),
    ]) {
      testWidgets('${width.round()} wide at ${scale}x: $columns shapes a row, '
          'no caption breaks mid-word', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 3000);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 3000),
                textScaler: TextScaler.linear(scale),
              ),
              child: const Scaffold(
                body: CustomThemeEditorSheet(
                  initialColors: CustomReaderThemeColors.defaultColors,
                  font: ReaderFont.literata,
                  fontSize: 18,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(ValueKey<String>('custom_theme_bookmark_shapes_$columns')),
          findsOneWidget,
        );
        for (final entry in captions.entries) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.byKey(ValueKey('custom_theme_bookmark_${entry.key}')),
              matching: find.text(entry.value),
            ),
          );
          final painter = TextPainter(
            text: paragraph.text,
            textDirection: TextDirection.ltr,
            textScaler: paragraph.textScaler,
          )..layout(maxWidth: paragraph.constraints.maxWidth);
          expect(
            painter.computeLineMetrics(),
            hasLength(1),
            reason: '${entry.value} broke across lines',
          );
          painter.dispose();
        }
      });
    }
  });

  group('customizer', () {
    Future<CustomReaderThemeColors?> openEditor(
      WidgetTester tester,
      CustomReaderThemeColors initial,
      Future<void> Function() act, {
      Color? customPick,
    }) async {
      tester.view.physicalSize = const Size(480, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      CustomReaderThemeColors? result;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    result =
                        await showModalBottomSheet<CustomReaderThemeColors>(
                          context: context,
                          isScrollControlled: true,
                          builder: (_) => CustomThemeEditorSheet(
                            initialColors: initial,
                            font: ReaderFont.literata,
                            fontSize: 18,
                            colorPicker:
                                (
                                  context, {
                                  required title,
                                  required initialColor,
                                  required sheetPalette,
                                }) async => customPick,
                          ),
                        );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await act();
      await tester.tap(find.byKey(const ValueKey('custom_theme_apply')));
      await tester.pumpAndSettle();
      return result;
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      final finder = find.byKey(ValueKey<String>(key));
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    ReaderBookmarkStyle previewStyle(WidgetTester tester) => tester
        .widget<ReaderBookmarkRibbon>(
          find.byKey(const ValueKey('custom_theme_bookmark_preview')),
        )
        .style;

    testWidgets('picks shape, colour and finish, previews them live, and '
        'round-trips through storage', (tester) async {
      final semantics = tester.ensureSemantics();
      final result = await openEditor(
        tester,
        CustomReaderThemeColors.defaultColors,
        () async {
          expect(
            previewStyle(tester).accessibilityDescription,
            'Forked, Accent, Silk',
          );
          await tapKey(tester, 'custom_theme_bookmark_shape_leaf');
          await tapKey(tester, 'custom_theme_bookmark_color_2E4A7A');
          await tapKey(tester, 'custom_theme_bookmark_finish_gilt');
          expect(
            previewStyle(tester).accessibilityDescription,
            'Leaf, Navy, Gilt',
          );
          // The marked paragraph's mark follows too.
          expect(
            tester
                .widget<ReaderBookmarkRibbon>(
                  find.byKey(
                    const ValueKey('custom_theme_preview_bookmark_mark'),
                  ),
                )
                .style
                .tip,
            ReaderBookmarkTip.leaf,
          );
          expect(
            find.bySemanticsLabel('Bookmark: Leaf, Navy, Gilt'),
            findsOneWidget,
          );
          // Apple's labels, in the app's spelling.
          expect(find.text('Color'), findsOneWidget);
          expect(find.bySemanticsLabel('Match accent color'), findsOneWidget);
          expect(
            find.bySemanticsLabel('Custom bookmark color'),
            findsOneWidget,
          );
          for (final label in ['Leaf shape', 'Navy color', 'Gilt finish']) {
            expect(
              tester.getSemantics(find.bySemanticsLabel(label)),
              matchesSemantics(
                label: label,
                isButton: true,
                isSelected: true,
                hasSelectedState: true,
                hasTapAction: true,
                hasEnabledState: false,
              ),
              reason: label,
            );
          }
          expect(
            tester.getSemantics(find.bySemanticsLabel('Forked shape')),
            matchesSemantics(
              label: 'Forked shape',
              isButton: true,
              hasSelectedState: true,
              hasTapAction: true,
            ),
          );
          // A preset sets the colours; the bookmark choices stay.
          await tapKey(tester, 'custom_theme_start_from_midnight');
          expect(
            previewStyle(tester).accessibilityDescription,
            'Leaf, Navy, Gilt',
          );
        },
      );
      semantics.dispose();
      expect(result, isNotNull);
      expect(result!.bookmarkTip, ReaderBookmarkTip.leaf);
      expect(result.bookmarkColor, const Color(0xFF2E4A7A));
      expect(result.bookmarkFinish, ReaderBookmarkFinish.gilt);
      expect(
        CustomReaderThemeColors.tryParse(result.toStorageString()),
        result,
      );
    });

    testWidgets('swatches show each color as it draws on the page, and '
        'finishes are announced by name', (tester) async {
      const page = Color(0xFF14243E);
      final semantics = tester.ensureSemantics();
      await openEditor(
        tester,
        const CustomReaderThemeColors(page: page, text: Color(0xFFDEEBFA)),
        () async {
          for (final swatch in ReaderBookmarkSwatch.customChoices) {
            final fill =
                tester
                        .widget<Container>(
                          find.descendant(
                            of: find.byKey(
                              ValueKey<String>(
                                'custom_theme_bookmark_color_'
                                '${_hex(swatch.color)}',
                              ),
                            ),
                            matching: find.byType(Container),
                          ),
                        )
                        .decoration!
                    as BoxDecoration;
            expect(
              readerContrastRatio(fill.color!, page),
              greaterThanOrEqualTo(3.0),
              reason: swatch.name,
            );
            expect(
              fill.color,
              readerReadableColor(swatch.color, page, 3.0),
              reason: swatch.name,
            );
          }
          // Navy is too dark for Midnight's page, so its swatch shows the
          // lightened color the ribbon will use.
          final navy =
              tester
                      .widget<Container>(
                        find.descendant(
                          of: find.byKey(
                            const ValueKey(
                              'custom_theme_bookmark_color_2E4A7A',
                            ),
                          ),
                          matching: find.byType(Container),
                        ),
                      )
                      .decoration!
                  as BoxDecoration;
          expect(navy.color, isNot(const Color(0xFF2E4A7A)));
          for (final finish in ['Silk finish', 'Flat finish', 'Gilt finish']) {
            expect(find.bySemanticsLabel(finish), findsOneWidget);
          }
        },
      );
      semantics.dispose();
    });

    testWidgets('Custom… takes a picked colour, and Match accent clears it', (
      tester,
    ) async {
      final picked = await openEditor(
        tester,
        CustomReaderThemeColors.defaultColors,
        () async {
          await tapKey(tester, 'custom_theme_bookmark_color_custom');
          expect(previewStyle(tester).colorName, 'Custom color');
        },
        customPick: const Color(0xFF6A1B9A),
      );
      expect(picked!.bookmarkColor, const Color(0xFF6A1B9A));

      final cleared = await openEditor(tester, picked, () async {
        await tapKey(tester, 'custom_theme_bookmark_color_accent');
        expect(previewStyle(tester).colorName, 'Accent');
      });
      expect(cleared!.bookmarkColor, isNull);
      expect(cleared.hasDefaultBookmark, isTrue);
    });
  });
}
