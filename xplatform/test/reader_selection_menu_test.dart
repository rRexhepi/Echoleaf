// Brief 40 C4: on Windows and Linux, a mouse drag over words opens the range
// menu (Highlight, Add Note…, Copy) on mouse-up, and a right-click over the
// selection opens it again.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';

const _text = 'Every afternoon the children played in the garden.';

typedef _Selection = ({String type, int start, int end, String quote});

Future<List<_Selection>> _pumpRow(
  WidgetTester tester, {
  Set<Object>? holds,
}) async {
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
                onSelectionActiveChanged: (token, active) => active
                    ? holds?.add(token)
                    : holds?.remove(token),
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
  final rect = tester.getRect(find.byType(SelectableText).first);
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

bool _paragraphMenuShows() =>
    find.text('Play from Here').evaluate().isNotEmpty &&
    find.text('Bookmark').evaluate().isNotEmpty &&
    find.text('Copy Paragraph').evaluate().isNotEmpty &&
    find.text('Copy').evaluate().isEmpty;

TextSelection _selection(WidgetTester tester, [int row = 0]) => tester
    .state<EditableTextState>(find.byType(EditableText).at(row))
    .textEditingValue
    .selection;

Future<void> _rightClick(WidgetTester tester, Offset at) async {
  final click = await tester.startGesture(
    at,
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await click.up();
  await tester.pumpAndSettle();
}

/// A point inside the words a [_dragSelect] to 0.3 selected.
Offset _insideSelection(WidgetTester tester, [int row = 0]) {
  final rect = tester.getRect(find.byType(SelectableText).at(row));
  return Offset(rect.left + 20, rect.top + 8);
}

/// Picks Highlight > Sage from the open range menu.
Future<void> _highlightSage(WidgetTester tester) async {
  await tester.tap(find.text('Highlight'));
  await tester.pumpAndSettle();
  await tester.tap(find.bySemanticsLabel('Highlight Sage'));
  await tester.pumpAndSettle();
}

Future<({List<String> first, List<String> second})> _pumpTwoRows(
  WidgetTester tester,
) async {
  final first = <String>[];
  final second = <String>[];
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReaderParagraphRowTestHarness(
                    text: _text,
                    wordCount: 8,
                    onAction: (type, {color, id}) => first.add(type),
                    onSelectionAction: (type, start, end, quote, color) =>
                        first.add('range $type'),
                  ),
                  // Room for the range menu, which opens below the first row.
                  const SizedBox(height: 400),
                  ReaderParagraphRowTestHarness(
                    text: 'The giant came home and found them there.',
                    segmentId: 'seg-2',
                    wordCount: 8,
                    onAction: (type, {color, id}) => second.add(type),
                    onSelectionAction: (type, start, end, quote, color) =>
                        second.add('range $type'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (first: first, second: second);
}

void main() {
  testWidgets('a mouse drag over words opens the range menu on mouse-up', (
    tester,
  ) async {
    final selections = await _pumpRow(tester);
    await _dragSelect(tester, 0.3);
    expect(_rangeMenuShows(), isTrue);

    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Highlight Sage'));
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

  // A real-window check on Windows: after a dragged selection's menu was
  // closed with Esc, a right-click inside the still-shown selection opened
  // the whole-paragraph menu and cleared the selection.
  testWidgets('right-click inside a dragged selection after Esc opens the '
      'range menu for it', (tester) async {
    final holds = <Object>{};
    final selections = await _pumpRow(tester, holds: holds);
    await _dragSelect(tester, 0.3);
    expect(_rangeMenuShows(), isTrue);
    final dragged = _selection(tester);
    expect(dragged.isCollapsed, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Add Note…'), findsNothing);
    expect(_selection(tester), dragged);
    // The kept selection holds page-follow as one without a menu does.
    expect(holds, hasLength(1));

    await _rightClick(tester, _insideSelection(tester));
    expect(_rangeMenuShows(), isTrue);
    expect(_selection(tester), dragged);

    await _highlightSage(tester);
    expect(selections, hasLength(1));
    expect(selections.single.start, dragged.start);
    expect(selections.single.end, dragged.end);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  // The same check: a right-click while the range menu was open closed it
  // and opened nothing.
  testWidgets('right-click inside the selection while its range menu is open '
      'keeps the range menu', (tester) async {
    final selections = await _pumpRow(tester);
    await _dragSelect(tester, 0.3);
    expect(_rangeMenuShows(), isTrue);
    final dragged = _selection(tester);

    await _rightClick(tester, _insideSelection(tester));
    expect(_rangeMenuShows(), isTrue);
    expect(_selection(tester), dragged);

    await _highlightSage(tester);
    expect(selections, hasLength(1));
    expect(selections.single.start, dragged.start);
    expect(selections.single.end, dragged.end);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('right-click with no selection opens the paragraph menu', (
    tester,
  ) async {
    await _pumpRow(tester);
    await _rightClick(tester, _insideSelection(tester));
    expect(_paragraphMenuShows(), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  for (final closeFirst in [false, true]) {
    testWidgets('right-click on another paragraph opens that paragraph\'s '
        'menu${closeFirst ? ' after Esc' : ' while the range menu is open'}', (
      tester,
    ) async {
      final actions = await _pumpTwoRows(tester);
      await _dragSelect(tester, 0.3);
      expect(_rangeMenuShows(), isTrue);
      if (closeFirst) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Add Note…'), findsNothing);
      }

      await _rightClick(tester, _insideSelection(tester, 1));
      expect(_paragraphMenuShows(), isTrue);
      await tester.tap(find.text('Bookmark'));
      await tester.pumpAndSettle();
      expect(actions.second, ['bookmark']);
      expect(actions.first, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
  }
}
