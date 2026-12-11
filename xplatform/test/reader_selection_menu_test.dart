// Brief 40 C4: on Windows and Linux, a mouse drag over words opens the range
// menu (Highlight, Add Note…, Copy) on mouse-up, and a right-click over the
// selection opens it again.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';

const _text = 'Every afternoon the children played in the garden.';

typedef _Selection = ({String type, int start, int end, String quote});

Future<List<_Selection>> _pumpRow(WidgetTester tester) async {
  final selections = <_Selection>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.linux),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: 600,
              child: ReaderParagraphRowTestHarness(
                text: _text,
                wordCount: 8,
                onSelectionAction: (type, start, end, quote, color) =>
                    selections.add((
                      type: type,
                      start: start,
                      end: end,
                      quote: quote,
                    )),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return selections;
}

/// Drags the mouse from the first word's middle to [toFraction] of the
/// line's width.
Future<TestGesture> _dragSelect(WidgetTester tester, double toFraction) async {
  final rect = tester.getRect(find.byType(SelectableText));
  final mouse = await tester.startGesture(
    Offset(rect.left + 4, rect.top + 8),
    kind: PointerDeviceKind.mouse,
  );
  for (var step = 1; step <= 5; step++) {
    await mouse.moveTo(
      Offset(rect.left + 4 + rect.width * toFraction * step / 5, rect.top + 8),
    );
    await tester.pump();
  }
  await mouse.up();
  await tester.pumpAndSettle();
  return mouse;
}

bool _rangeMenuShows() =>
    find.text('Highlight').evaluate().isNotEmpty &&
    find.text('Add Note…').evaluate().isNotEmpty &&
    find.text('Copy').evaluate().isNotEmpty &&
    find.text('Play from Here').evaluate().isEmpty &&
    find.text('Bookmark').evaluate().isEmpty;

void main() {
  testWidgets('a mouse drag over words opens the range menu on mouse-up', (
    tester,
  ) async {
    final selections = await _pumpRow(tester);
    await _dragSelect(tester, 0.3);
    expect(_rangeMenuShows(), isTrue);

    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Highlight sage'));
    await tester.pumpAndSettle();
    expect(selections, hasLength(1));
    final picked = selections.single;
    expect(picked.type, 'highlight');
    expect(picked.start, 0);
    expect(picked.end, greaterThan(5));
    expect(_text.substring(picked.start, picked.end), picked.quote);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a click without a drag opens no menu', (tester) async {
    await _pumpRow(tester);
    final rect = tester.getRect(find.byType(SelectableText));
    final mouse = await tester.startGesture(
      Offset(rect.left + 40, rect.top + 8),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('Add Note…'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('right-click over a selection opens the range menu', (
    tester,
  ) async {
    await _pumpRow(tester);
    final rect = tester.getRect(find.byType(SelectableText));
    final word = Offset(rect.left + 30, rect.top + 8);
    // A double-click selects a word without opening a menu.
    for (var i = 0; i < 2; i++) {
      final click = await tester.startGesture(
        word,
        kind: PointerDeviceKind.mouse,
      );
      await click.up();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    final selection = tester
        .state<EditableTextState>(find.byType(EditableText))
        .textEditingValue
        .selection;
    expect(selection.isCollapsed, isFalse);
    expect(find.text('Add Note…'), findsNothing);

    final rightClick = await tester.startGesture(
      word,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await rightClick.up();
    await tester.pumpAndSettle();
    expect(_rangeMenuShows(), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
