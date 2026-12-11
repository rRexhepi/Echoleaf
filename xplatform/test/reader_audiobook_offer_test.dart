// Brief 40 C7, the reader half: after importing an ebook without its
// audiobook, the opened reader asks once "Add the audiobook for this book?".
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/library/audiobook_offer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_test_support.dart';
import 'support/fake_file_picker.dart';
import 'support/reader_host.dart';

const _segments = [
  TextSegment(id: 'one', title: 'Chapter 1', text: 'Imported words.'),
];
const _question = 'Add the audiobook for this book?';

void main() {
  setUpAll(loadReaderTestFonts);

  late FakeFilePicker picker;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    picker = FakeFilePicker();
    FilePicker.platform = picker;
  });

  Future<void> open(WidgetTester tester, {bool justImported = true}) async {
    await openHostedReader(
      tester,
      segments: _segments,
      justImportedWithoutAudio: justImported,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Later never asks again for that book', (tester) async {
    await open(tester);
    expect(find.text(_question), findsOneWidget);
    expect(find.text('Choose File'), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.text(_question), findsNothing);
    expect(picker.pickedExtensions, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(audiobookOfferedPrefKey('host-book')), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('Choose File opens the audiobook picker', (tester) async {
    await open(tester);
    await tester.tap(find.text('Choose File'));
    await tester.pumpAndSettle();
    expect(picker.pickedExtensions, hasLength(1));
  });

  testWidgets('no question for a book opened any other way', (tester) async {
    await open(tester, justImported: false);
    expect(find.text(_question), findsNothing);
  });
}
