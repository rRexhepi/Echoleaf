import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
