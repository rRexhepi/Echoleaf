import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

Future<void> loadReaderTestFonts() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  final bodyFamilies = {for (final font in ReaderFont.values) font.family};
  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final family = entry['family'] as String;
    if (!bodyFamilies.contains(family)) continue;
    final loader = FontLoader(family);
    for (final font in entry['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
    bodyFamilies.remove(family);
  }
  expect(bodyFamilies, isEmpty, reason: 'Every reading font must be bundled.');
}

Future<void> pickReaderChapter(WidgetTester tester, int index) async {
  final page = find.byType(CurlPageView);
  final startedImmersive = find.byType(ReaderHeader).evaluate().isEmpty;
  if (startedImmersive) {
    final rect = tester.getRect(page);
    await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
    await tester.pumpAndSettle();
  }
  final rail = find.byType(ReaderChapterRail);
  if (rail.evaluate().isNotEmpty) {
    tester.widget<ReaderChapterRail>(rail).onPickChapter(index);
  } else {
    await tester.tap(find.byTooltip('Contents'));
    await tester.pumpAndSettle();
    final sheet = find.byType(DraggableScrollableSheet);
    final chapters = find.descendant(
      of: sheet,
      matching: find.byType(Scrollable),
    );
    final chapter = find.descendant(
      of: sheet,
      matching: find.text('Chapter ${index + 1}'),
    );
    await tester.scrollUntilVisible(chapter, 240, scrollable: chapters);
    await tester.tap(chapter);
  }
  await tester.pumpAndSettle();
  if (startedImmersive) {
    // The header covers the page top while it shows (brief 40 C1), so hide
    // the controls from lower on the page, a double-tap interval later.
    final rect = tester.getRect(page);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.4));
    await tester.pumpAndSettle();
  }
}
