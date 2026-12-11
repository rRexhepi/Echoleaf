// Brief 40 C18: the Custom theme editor's bookmark shapes at large text
// sizes. Its own file, because it loads Roboto for the whole isolate.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';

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
      // Within the 2 x 6 px caption inset of the 4-column boundary: the
      // widest caption fits a quarter only without the inset.
      (393.0, 1.6, 2),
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
}
