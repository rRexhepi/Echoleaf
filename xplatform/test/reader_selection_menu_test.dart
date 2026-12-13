// Brief 40 C4: on Windows and Linux, a mouse drag over words opens the range
// menu (Highlight, Add Note…, Copy) on mouse-up, and a right-click over the
// selection opens it again.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/platform/form_factor.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';

const _text = 'Every afternoon the children played in the garden.';

typedef _Selection = ({String type, int start, int end, String quote});

Future<List<_Selection>> _pumpRow(
  WidgetTester tester, {
  Set<Object>? holds,
  bool indent = false,
  bool dropCap = false,
  TargetPlatform platform = TargetPlatform.linux,
  double width = 600,
}) async {
  final selections = <_Selection>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: width,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ReaderParagraphRowTestHarness(
                    text: _text,
                    wordCount: 8,
                    indent: indent,
                    dropCap: dropCap,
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
                  // Somewhere for Tab to go, below the range menu.
                  const SizedBox(height: 300),
                  TextButton(onPressed: () {}, child: const Text('Next')),
                ],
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

/// A point on the page outside every paragraph and menu.
const _blank = Offset(700, 560);

/// Drags the mouse from the first word's middle to [toFraction] of the
/// line's width.
Future<TestGesture> _dragSelect(
  WidgetTester tester,
  double toFraction, {
  int row = 0,
}) async {
  final rect = tester.getRect(find.byType(SelectableText).at(row));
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

/// A point on unselected text in the same paragraph after a [_dragSelect] to 0.3.
Offset _outsideSelection(WidgetTester tester, [int row = 0]) {
  final rect = tester.getRect(find.byType(SelectableText).at(row));
  return Offset(rect.left + rect.width * 0.75, rect.top + 8);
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

  // Round 2 review: every way the field loses focus must clear the painted
  // selection, or a right-click on what still looks selected opens the
  // paragraph menu and clears it (the Windows failure by its commonest route).
  group('a selection the paragraph no longer holds is not painted', () {
    Future<void> expectCleared(WidgetTester tester, Set<Object> holds) async {
      expect(_selection(tester).isCollapsed, isTrue);
      expect(holds, isEmpty);
      // A cleared selection is no selection: the paragraph menu opens.
      await _rightClick(tester, _insideSelection(tester));
      expect(_paragraphMenuShows(), isTrue);
    }

    testWidgets(
      'after a click on blank space',
      (tester) async {
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        expect(_rangeMenuShows(), isTrue);
        await tester.tapAt(_blank, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        expect(find.text('Add Note…'), findsNothing);
        await expectCleared(tester, holds);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'after Esc and then a click on blank space',
      (tester) async {
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_selection(tester).isCollapsed, isFalse);
        await tester.tapAt(_blank, kind: PointerDeviceKind.mouse);
        await tester.pumpAndSettle();
        await expectCleared(tester, holds);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'after Tab moves focus on',
      (tester) async {
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.context?.widget,
          isNot(isA<EditableText>()),
        );
        await expectCleared(tester, holds);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'a second Esc drops the kept selection',
      (tester) async {
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(holds, hasLength(1));
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Add Note…'), findsNothing);
        await expectCleared(tester, holds);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      'only the paragraph selected last stays painted',
      (tester) async {
        await _pumpTwoRows(tester);
        await _dragSelect(tester, 0.3);
        expect(_rangeMenuShows(), isTrue);
        await _dragSelect(tester, 0.3, row: 1);
        expect(_rangeMenuShows(), isTrue);
        expect(_selection(tester, 0).isCollapsed, isTrue);
        expect(_selection(tester, 1).isCollapsed, isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  });

  testWidgets('a switch to another app keeps the kept selection', (
    tester,
  ) async {
    await _pumpRow(tester);
    await _dragSelect(tester, 0.3);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final kept = _selection(tester);
    for (final state in [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pumpAndSettle();
      expect(_selection(tester), kept);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('right-click while the range menu is open keeps the menu as it '
      'is', (tester) async {
    await _pumpRow(tester);
    await _dragSelect(tester, 0.3);
    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Highlight Sage'), findsOneWidget);

    await _rightClick(tester, _insideSelection(tester));
    // The same card: its open Highlight swatches did not collapse.
    expect(find.bySemanticsLabel('Highlight Sage'), findsOneWidget);
    expect(_rangeMenuShows(), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'Ctrl+C copies the source words, as the menu\'s Copy does',
    (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      // The first-line indent is display text only.
      await _pumpRow(tester, indent: true);
      await _dragSelect(tester, 0.3);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(copied.single, startsWith('Every'));

      await _dragSelect(tester, 0.3);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(copied, hasLength(2));
      expect(copied.last, copied.first);

      // Ctrl+X on read-only text copies nothing, as before.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(copied, hasLength(2));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final closeFirst in [false, true]) {
    testWidgets(
      'right-click on unselected text in the same paragraph clears the '
      'selection and opens the paragraph menu'
      '${closeFirst ? ' after Esc' : ' while the range menu is open'}',
      (tester) async {
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        expect(_rangeMenuShows(), isTrue);
        if (closeFirst) {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Add Note…'), findsNothing);
          expect(_selection(tester).isCollapsed, isFalse);
        }

        await _rightClick(tester, _outsideSelection(tester));
        expect(_paragraphMenuShows(), isTrue);
        expect(_selection(tester).isCollapsed, isTrue);
        expect(holds, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  testWidgets(
    'a switch to another app keeps the kept selection live for right-click',
    (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final holds = <Object>{};
      await _pumpRow(tester, holds: holds);
      await _dragSelect(tester, 0.3);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final kept = _selection(tester);
      expect(holds, hasLength(1));

      for (final state in [
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pumpAndSettle();
        expect(_selection(tester), kept);
      }
      expect(holds, hasLength(1));

      await _rightClick(tester, _insideSelection(tester));
      expect(_rangeMenuShows(), isTrue);
      expect(_selection(tester), kept);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  for (final path in [
    (
      name: 'inactive',
      enter: const [AppLifecycleState.resumed, AppLifecycleState.inactive],
      exit: const [AppLifecycleState.resumed],
    ),
    (
      name: 'hidden',
      enter: const [
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
      ],
      exit: const [AppLifecycleState.inactive, AppLifecycleState.resumed],
    ),
    (
      name: 'paused',
      enter: const [
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ],
      exit: const [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ],
    ),
  ]) {
    testWidgets(
      'blur while ${path.name} clears the painted selection',
      (tester) async {
        addTearDown(() {
          for (final s in path.exit) {
            tester.binding.handleAppLifecycleStateChanged(s);
          }
        });
        final holds = <Object>{};
        await _pumpRow(tester, holds: holds);
        await _dragSelect(tester, 0.3);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_selection(tester).isCollapsed, isFalse);

        for (final s in path.enter) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        await tester.pump();
        final focusNode = tester
            .widget<SelectableText>(find.byType(SelectableText))
            .focusNode!;
        focusNode.requestFocus();
        await tester.pump();
        focusNode.unfocus();
        await tester.pump();

        expect(_selection(tester).isCollapsed, isTrue);
        expect(holds, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  testWidgets(
    'focus moving to another widget while inactive clears the selection on resume',
    (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      final holds = <Object>{};
      await _pumpRow(tester, holds: holds);
      await _dragSelect(tester, 0.3);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_selection(tester).isCollapsed, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();

      // Another widget takes focus while the app is inactive.
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(_selection(tester).isCollapsed, isTrue);
      expect(holds, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  // Review finding 1: the secondary-button branch of the pointer-down handler
  // ran on every platform, so a mouse right-click on Android or an iPad
  // dismissed the open range menu and opened the desktop paragraph menu.
  testWidgets(
    'right-click outside the selection on a phone opens no paragraph menu',
    (tester) async {
      debugFormFactorOverride = FormFactor.mobile;
      addTearDown(() => debugFormFactorOverride = null);
      await _pumpRow(tester, platform: TargetPlatform.android);
      final rect = tester.getRect(find.byType(SelectableText));
      final word = Offset(rect.left + 10, rect.top + 8);
      await tester.tapAt(word);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(word);
      await tester.pumpAndSettle();
      expect(_selection(tester).isCollapsed, isFalse);
      expect(_rangeMenuShows(), isTrue);

      await _rightClick(
        tester,
        Offset(rect.left + rect.width * 0.75, rect.top + 8),
      );
      expect(_paragraphMenuShows(), isFalse);
      expect(_selection(tester).isCollapsed, isFalse);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  // Review finding 2: only the glyph boxes counted as the selection, so a
  // right-click in the gap between two selected lines opened the paragraph
  // menu and dropped the range menu.
  testWidgets('right-click between two selected lines keeps the range menu', (
    tester,
  ) async {
    await _pumpRow(tester, width: 160, dropCap: true);
    final rect = tester.getRect(find.byType(SelectableText));
    final mouse = await tester.startGesture(
      Offset(rect.left + 4, rect.top + 8),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(Offset(rect.left + 100, rect.bottom - 6));
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(_rangeMenuShows(), isTrue);
    final dragged = _selection(tester);

    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final boxes = editable.renderEditable.getBoxesForSelection(dragged);
    expect(boxes.length, greaterThan(2));
    // The drop cap's tall first line leaves a gap above the second line.
    final firstLineBottom = boxes.first.bottom;
    final secondLineTop = boxes
        .map((b) => b.top)
        .firstWhere((top) => top > firstLineBottom);
    final gapY = (firstLineBottom + secondLineTop) / 2;
    final gap = editable.renderEditable.localToGlobal(
      Offset(boxes[0].left + 20, gapY),
    );

    await _rightClick(tester, gap);
    expect(_rangeMenuShows(), isTrue);
    expect(_paragraphMenuShows(), isFalse);
    expect(_selection(tester), dragged);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
