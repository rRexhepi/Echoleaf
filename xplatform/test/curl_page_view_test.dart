import 'package:flutter/material.dart';
import 'package:flutter_shaders/flutter_shaders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';

Widget _buildPager({
  required CurlPageController controller,
  required PageTurnMode mode,
  int pageCount = 6,
  bool spread = false,
  bool swipeEnabled = true,
  ValueChanged<int>? onPageChanged,
  VoidCallback? onMiddleTap,
  VoidCallback? onUserTurnInteraction,
  Size size = const Size(400, 700),
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: size.width,
          height: size.height,
          child: CurlPageView(
            controller: controller,
            pageCount: pageCount,
            spread: spread,
            pageTurnMode: mode,
            swipeEnabled: swipeEnabled,
            onPageChanged: onPageChanged,
            onMiddleTap: onMiddleTap,
            onUserTurnInteraction: onUserTurnInteraction,
            pageBuilder: (_, idx) => Container(
              color: Colors.white,
              alignment: Alignment.center,
              child: Text('Page $idx'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('PageTurnMode.none', () {
    testWidgets('edge taps and middle tap work instantly without animations',
        (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];
      var middleTaps = 0;

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.none,
        onPageChanged: changes.add,
        onMiddleTap: () => middleTaps++,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));

      // Right edge tap -> instant advance without needing animation settle.
      await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
      await tester.pump();
      expect(controller.page, 2);
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.byType(ShaderBuilder), findsNothing);
      expect(changes, [2]);

      // Left edge tap -> instant back.
      await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
      await tester.pump();
      expect(controller.page, 1);
      expect(changes, [2, 1]);

      // Middle tap -> chrome toggle callback.
      await tester.tapAt(rect.center);
      await tester.pump();
      expect(middleTaps, 1);
      expect(controller.page, 1);
    });

    testWidgets(
        'drag commits past threshold or fast flick with no curl/slide layer',
        (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.none,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));

      // Slow drag below threshold stays on page 1.
      final shortDrag = await tester.startGesture(rect.center);
      await shortDrag.moveBy(const Offset(-60, 0));
      await tester.pump();
      expect(find.byType(ShaderBuilder), findsNothing);
      expect(find.text('Page 2'), findsNothing);
      await shortDrag.up();
      await tester.pump();
      expect(controller.page, 1);
      expect(changes, isEmpty);

      // Slow drag past 35% threshold commits immediately on release.
      final longDrag = await tester.startGesture(Offset(rect.right - 40, rect.center.dy));
      await longDrag.moveBy(const Offset(-180, 0));
      await tester.pump();
      expect(find.byType(ShaderBuilder), findsNothing);
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Page 2'), findsNothing);
      await longDrag.up();
      await tester.pump();
      expect(controller.page, 2);
      expect(changes, [2]);

      // Fast interior flick (88 logical px in ~55ms) turns forward immediately.
      await tester.flingFrom(
        Offset(rect.center.dx + 40, rect.center.dy),
        const Offset(-88, 0),
        1600,
      );
      await tester.pump();
      expect(controller.page, 3);
      expect(changes, [2, 3]);
    });

    testWidgets('animateToPage switches immediately including non-adjacent target',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.none,
        onPageChanged: changes.add,
      ));

      await controller.animateToPage(4);
      await tester.pump();
      expect(controller.page, 4);
      expect(find.text('Page 4'), findsOneWidget);
      expect(changes, [4]);

      controller.jumpToPage(1);
      await tester.pump();
      expect(controller.page, 1);
      expect(find.text('Page 1'), findsOneWidget);
      // jumpToPage remains instant navigation without firing onPageChanged.
      expect(changes, [4]);
    });
  });

  group('PageTurnMode.slide', () {
    testWidgets('drag follows finger, commits past threshold, and springs back below',
        (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));

      // Drag left 100px (< 35% of 400): incoming page 2 is visible mid-drag.
      final drag = await tester.startGesture(Offset(rect.center.dx + 40, rect.center.dy));
      await drag.moveBy(const Offset(-20, 0)); // cross slop
      await tester.pump();
      await drag.moveBy(const Offset(-80, 0));
      await tester.pump();
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.byType(ShaderBuilder), findsNothing);

      // Release slowly -> springs back to page 1.
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Page 2'), findsNothing);
      expect(changes, isEmpty);

      // Drag left past threshold (200px) -> commits to page 2.
      final commitDrag = await tester.startGesture(Offset(rect.right - 40, rect.center.dy));
      await commitDrag.moveBy(const Offset(-20, 0));
      await tester.pump();
      await commitDrag.moveBy(const Offset(-200, 0));
      await tester.pump();
      await commitDrag.up();
      await tester.pumpAndSettle();
      expect(controller.page, 2);
      expect(find.text('Page 2'), findsOneWidget);
      expect(changes, [2]);
    });

    testWidgets('fast interior flick commits and drag cancel resets cleanly',
        (tester) async {
      final controller = CurlPageController(initialPage: 2);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));

      // Fast interior flick (~88 logical px, 1600 px/s) turns to page 3.
      await tester.flingFrom(
        Offset(rect.center.dx + 40, rect.center.dy),
        const Offset(-88, 0),
        1600,
      );
      await tester.pumpAndSettle();
      expect(controller.page, 3);
      expect(changes, [3]);

      // Mid-drag cancel even past commit threshold (e.g. Android system back
      // gesture canceling the pointer) clears incoming slide layer and stays
      // on page 3 without committing.
      final canceled = await tester.startGesture(Offset(rect.right - 20, rect.center.dy));
      await canceled.moveBy(const Offset(-25, 0));
      await tester.pump();
      await canceled.moveBy(const Offset(-180, 0));
      await tester.pump();
      expect(find.text('Page 4'), findsOneWidget);
      await canceled.cancel();
      await tester.pump();
      expect(controller.page, 3);
      expect(find.text('Page 4'), findsNothing);
      expect(changes, [3]);
    });

    testWidgets('boundary drag on first page does not expose a blank incoming page',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      final drag = await tester.startGesture(rect.center);
      await drag.moveBy(const Offset(120, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('slide-incoming--1')), findsNothing);
      expect(find.text('Page 0'), findsOneWidget);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.page, 0);
      expect(changes, isEmpty);
    });

    testWidgets(
        'programmatic animateToPage slides non-adjacent targets and jumpToPage cancels in-flight turn',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        onPageChanged: changes.add,
      ));

      // Non-adjacent jump (e.g. read-along following audio ahead to page 4).
      final turn = controller.animateToPage(4);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Page 0'), findsOneWidget);
      expect(find.text('Page 4'), findsOneWidget);
      await tester.pumpAndSettle();
      await turn;
      expect(controller.page, 4);
      expect(changes, [4]);

      // Start another animated turn, then cancel it with jumpToPage mid-flight.
      final interrupted = controller.animateToPage(1);
      await tester.pump(const Duration(milliseconds: 60));
      controller.jumpToPage(5);
      await tester.pumpAndSettle();
      await interrupted;
      expect(controller.page, 5);
      expect(find.text('Page 5'), findsOneWidget);
      // Interrupted animateToPage must NOT overwrite jumpToPage or fire callback.
      expect(changes, [4]);
    });

    testWidgets('re-entrant animateToPage commits in-flight turn and progresses cleanly',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        onPageChanged: changes.add,
      ));

      final first = controller.animateToPage(1);
      await tester.pump(const Duration(milliseconds: 60));
      final second = controller.animateToPage(3);
      await tester.pump(const Duration(milliseconds: 40));
      // Must progress from committed page 1 -> 3, never snap back to page 0.
      expect(find.text('Page 0'), findsNothing);
      expect(find.text('Page 1'), findsOneWidget);
      expect(find.text('Page 3'), findsOneWidget);
      await tester.pumpAndSettle();
      await Future.wait([first, second]);

      expect(controller.page, 3);
      expect(changes, [1, 3]);
    });

    testWidgets('spread mode slides two-page spreads cleanly', (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        spread: true,
        size: const Size(800, 600),
        onPageChanged: changes.add,
      ));

      expect(find.text('Page 0'), findsOneWidget);
      expect(find.text('Page 1'), findsOneWidget);

      final rect = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('Page 2'), findsOneWidget);
      expect(find.text('Page 3'), findsOneWidget);
      await tester.pumpAndSettle();

      expect(controller.page, 2);
      expect(changes, [2]);
    });
  });

  group('PageTurnMode.curl', () {
    testWidgets(
        'boundary drag on page 0 stays flat without spawning curl layer',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      final drag = await tester.startGesture(rect.center);
      await drag.moveBy(const Offset(120, 0));
      await tester.pump();
      await tester.pump();
      expect(find.byType(ShaderBuilder), findsNothing);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.page, 0);
      expect(changes, isEmpty);
    });

    testWidgets(
        'reversing drag past origin does not commit forward page turn',
        (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      final drag = await tester.startGesture(rect.center);
      // Lock forward direction, then drag far right past origin.
      await drag.moveBy(const Offset(-40, 0));
      await tester.pump();
      await drag.moveBy(const Offset(240, 0));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();

      expect(controller.page, 1);
      expect(changes, isEmpty);
    });

    testWidgets('drag cancel aborts active curl cleanly', (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      final drag = await tester.startGesture(Offset(rect.right - 40, rect.center.dy));
      await drag.moveBy(const Offset(-25, 0));
      await tester.pump();
      await drag.moveBy(const Offset(-80, 0));
      await tester.pump();
      await drag.cancel();
      await tester.pump();

      expect(controller.page, 1);
      expect(find.byType(ShaderBuilder), findsNothing);
      expect(changes, isEmpty);
    });

    testWidgets('fast interior flick commits in Curl mode', (tester) async {
      final controller = CurlPageController(initialPage: 2);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      await tester.flingFrom(
        Offset(rect.center.dx + 40, rect.center.dy),
        const Offset(-88, 0),
        1600,
      );
      await tester.pumpAndSettle();

      expect(controller.page, 3);
      expect(changes, [3]);
    });

    testWidgets('jumpToPage cancels in-flight animateToPage in Curl mode',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        onPageChanged: changes.add,
      ));

      final turn = controller.animateToPage(3);
      await tester.pump(const Duration(milliseconds: 50));
      controller.jumpToPage(5);
      await tester.pumpAndSettle();
      await turn;

      expect(controller.page, 5);
      expect(changes, isEmpty);
    });

    testWidgets('spread mode Curl animates non-adjacent spreads cleanly',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.curl,
        spread: true,
        size: const Size(800, 600),
        onPageChanged: changes.add,
      ));

      final turn = controller.animateToPage(4);
      await tester.pumpAndSettle();
      await turn;

      expect(controller.page, 4);
      expect(find.text('Page 4'), findsOneWidget);
      expect(find.text('Page 5'), findsOneWidget);
      expect(changes, [4]);
    });

    testWidgets(
      'spread mode Curl fast backward flick waits for frame capture and respects jumpToPage cancel',
      (tester) async {
        final controller = CurlPageController(initialPage: 2);
        addTearDown(controller.dispose);
        final changes = <int>[];

        await tester.pumpWidget(_buildPager(
          controller: controller,
          mode: PageTurnMode.curl,
          spread: true,
          size: const Size(800, 600),
          onPageChanged: changes.add,
        ));

        final rect = tester.getRect(find.byType(CurlPageView));
        // Fast backward flick: direction lock and release can land before the
        // spread flipping/back-leaf slots rebuild.
        await tester.flingFrom(
          Offset(rect.left + 120, rect.center.dy),
          const Offset(88, 0),
          1600,
        );
        await tester.pumpAndSettle();

        expect(controller.page, 0);
        expect(find.text('Page 0'), findsOneWidget);
        expect(find.text('Page 1'), findsOneWidget);
        expect(changes, [0]);

        // Cancel a pending same-frame spread commit before endOfFrame via
        // jumpToPage: drag past the 35% leaf threshold without pumping so
        // `_finishCurlDragCommit` is awaiting `endOfFrame` for page 2.
        final gesture = await tester.startGesture(
          Offset(rect.right - 40, rect.center.dy),
        );
        await gesture.moveBy(const Offset(-25, 0));
        await gesture.moveBy(const Offset(-175, 0));
        await gesture.up();
        expect(controller.effectivePage, 2);
        expect(controller.isUserInteracting, isTrue);
        controller.jumpToPage(4);
        await tester.pumpAndSettle();

        expect(controller.page, 4);
        expect(controller.isUserInteracting, isFalse);
        expect(changes, [0]);
      },
    );
  });

  group('Shared input rules', () {
    testWidgets('swipeEnabled=false blocks drags while keeping edge taps',
        (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final changes = <int>[];

      await tester.pumpWidget(_buildPager(
        controller: controller,
        mode: PageTurnMode.slide,
        swipeEnabled: false,
        onPageChanged: changes.add,
      ));

      final rect = tester.getRect(find.byType(CurlPageView));
      await tester.flingFrom(rect.center, const Offset(-150, 0), 1400);
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      expect(changes, isEmpty);

      await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
      await tester.pumpAndSettle();
      expect(controller.page, 2);
      expect(changes, [2]);
    });

    testWidgets('switching pageTurnMode mid-transition resets cleanly',
        (tester) async {
      final controller = CurlPageController(initialPage: 0);
      addTearDown(controller.dispose);
      final changes = <int>[];
      var mode = PageTurnMode.slide;
      late StateSetter updateMode;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) {
                updateMode = setState;
                return SizedBox(
                  width: 400,
                  height: 700,
                  child: CurlPageView(
                    controller: controller,
                    pageCount: 6,
                    pageTurnMode: mode,
                    onPageChanged: changes.add,
                    pageBuilder: (_, idx) => Center(child: Text('Page $idx')),
                  ),
                );
              },
            ),
          ),
        ),
      );

      final pending = controller.animateToPage(2);
      await tester.pump(const Duration(milliseconds: 60));
      updateMode(() => mode = PageTurnMode.none);
      await tester.pumpAndSettle();
      await pending;

      expect(controller.page, 0);
      expect(changes, isEmpty);

      // Subsequent turn uses the new None mode instantly.
      await controller.animateToPage(2);
      await tester.pump();
      expect(controller.page, 2);
      expect(changes, [2]);
    });
  });

  group('User turn interaction hooks (read-along compatibility)', () {
    for (final mode in PageTurnMode.values) {
      testWidgets(
        '${mode.name}: edge tap and drag fire onUserTurnInteraction while middle tap and programmatic follow do not',
        (tester) async {
          final controller = CurlPageController(initialPage: 1);
          addTearDown(controller.dispose);
          var userTurns = 0;
          var middleTaps = 0;

          await tester.pumpWidget(_buildPager(
            controller: controller,
            mode: mode,
            onMiddleTap: () => middleTaps++,
            onUserTurnInteraction: () => userTurns++,
          ));

          final rect = tester.getRect(find.byType(CurlPageView));
          expect(controller.isUserInteracting, isFalse);

          // Middle tap does not trigger onUserTurnInteraction.
          await tester.tapAt(rect.center);
          await tester.pump();
          expect(middleTaps, 1);
          expect(userTurns, 0);
          expect(controller.isUserInteracting, isFalse);

          // Programmatic read-along follow (fromUser: false) leaves
          // isUserInteracting false and does not fire onUserTurnInteraction.
          final follow = controller.animateToPage(2);
          await tester.pump(const Duration(milliseconds: 50));
          expect(controller.isUserInteracting, isFalse);
          expect(userTurns, 0);
          await tester.pumpAndSettle();
          await follow;
          expect(controller.page, 2);
          expect(controller.isUserInteracting, isFalse);

          // User edge tap fires onUserTurnInteraction and sets
          // isUserInteracting while animated transitions are in flight.
          await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 50));
          expect(userTurns, 1);
          expect(
            controller.isUserInteracting,
            mode == PageTurnMode.none ? isFalse : isTrue,
          );
          await tester.pumpAndSettle();
          expect(controller.page, 3);
          expect(controller.isUserInteracting, isFalse);

          // Programmatic user turn (keyboard fromUser: true) fires
          // onUserTurnInteraction once (suspending read-along follow across all
          // modes including None) and marks isUserInteracting while animated.
          final keyTurn = controller.animateToPage(2, fromUser: true);
          await tester.pump(const Duration(milliseconds: 50));
          expect(userTurns, 2);
          expect(
            controller.isUserInteracting,
            mode == PageTurnMode.none ? isFalse : isTrue,
          );
          await tester.pumpAndSettle();
          await keyTurn;
          expect(controller.page, 2);
          expect(controller.isUserInteracting, isFalse);

          // Invalid / no-op fromUser turns do not fire onUserTurnInteraction.
          await controller.animateToPage(2, fromUser: true);
          await controller.animateToPage(-1, fromUser: true);
          await controller.animateToPage(99, fromUser: true);
          await tester.pump();
          expect(userTurns, 2);

          // Drag fires onUserTurnInteraction, holds isUserInteracting while
          // active, and clears immediately on pointer cancel.
          final drag = await tester.startGesture(
            Offset(rect.right - 30, rect.center.dy),
          );
          await drag.moveBy(const Offset(-40, 0));
          await tester.pump();
          expect(userTurns, 3);
          expect(controller.isUserInteracting, isTrue);
          await drag.cancel();
          await tester.pump();
          expect(controller.isUserInteracting, isFalse);
          expect(controller.page, 2);

          // Fast interior flick fires onUserTurnInteraction once, keeps
          // isUserInteracting true while settling (for animated modes), and
          // clears when settled.
          await tester.flingFrom(
            Offset(rect.center.dx + 40, rect.center.dy),
            const Offset(-88, 0),
            1600,
          );
          await tester.pump(const Duration(milliseconds: 40));
          expect(userTurns, 4);
          expect(
            controller.isUserInteracting,
            mode == PageTurnMode.none ? isFalse : isTrue,
          );
          await tester.pumpAndSettle();
          expect(controller.page, 3);
          expect(controller.isUserInteracting, isFalse);
        },
      );

      testWidgets(
        '${mode.name}: jumpToPage clears isUserInteracting on interrupted user turn',
        (tester) async {
          final controller = CurlPageController(initialPage: 1);
          addTearDown(controller.dispose);

          await tester.pumpWidget(_buildPager(
            controller: controller,
            mode: mode,
          ));

          final turn = controller.animateToPage(3, fromUser: true);
          await tester.pump(const Duration(milliseconds: 40));
          if (mode != PageTurnMode.none) {
            expect(controller.isUserInteracting, isTrue);
          }
          controller.jumpToPage(5);
          await tester.pumpAndSettle();
          await turn;

          expect(controller.page, 5);
          expect(controller.isUserInteracting, isFalse);
        },
      );
    }
  });

  group('Review regressions', () {
    test('snapshotPixelRatioFor caps high-DPR Android at 2.0x and keeps desktop full',
        () {
      expect(snapshotPixelRatioFor(3.5, isAndroid: true), 2.0);
      expect(snapshotPixelRatioFor(2.625, isAndroid: true), 2.0);
      expect(snapshotPixelRatioFor(1.5, isAndroid: true), 1.5);
      expect(snapshotPixelRatioFor(0.75, isAndroid: true), 1.0);
      expect(snapshotPixelRatioFor(3.0, isAndroid: false), 3.0);
    });

    testWidgets(
      'rapid edge taps and keyboard turns progress forward without snapping back',
      (tester) async {
        for (final mode in [PageTurnMode.slide, PageTurnMode.curl]) {
          final controller = CurlPageController(initialPage: 0);
          addTearDown(controller.dispose);
          final changes = <int>[];

          await tester.pumpWidget(_buildPager(
            controller: controller,
            mode: mode,
            onPageChanged: changes.add,
          ));

          final rect = tester.getRect(find.byType(CurlPageView));

          // Rapid double edge tap: 0 -> 1 -> 2 without snapping back to 0.
          await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 40));
          expect(controller.page, 1);
          expect(controller.effectivePage, 2);
          await tester.pumpAndSettle();
          expect(controller.page, 2);
          expect(changes, [1, 2]);

          // Rapid keyboard-style consecutive turns using effectivePage: 2 -> 3 -> 4.
          final k1 = controller.animateToPage(
            controller.effectivePage + 1,
            fromUser: true,
          );
          await tester.pump(const Duration(milliseconds: 50));
          final k2 = controller.animateToPage(
            controller.effectivePage + 1,
            fromUser: true,
          );
          await tester.pumpAndSettle();
          await Future.wait([k1, k2]);
          expect(controller.page, 4);
          expect(changes, [1, 2, 3, 4]);
        }
      },
    );

    testWidgets(
      'late programmatic follow is ignored during committed drag settle in Slide and Curl, and drag during programmatic turn commits first',
      (tester) async {
        for (final mode in [PageTurnMode.slide, PageTurnMode.curl]) {
          final controller = CurlPageController(initialPage: 1);
          addTearDown(controller.dispose);
          final changes = <int>[];

          await tester.pumpWidget(_buildPager(
            controller: controller,
            mode: mode,
            onPageChanged: changes.add,
          ));

          final rect = tester.getRect(find.byType(CurlPageView));

          // Commit a forward drag (1 -> 2), then fire a late programmatic follow
          // mid-settle; it must not cancel or revert the user's committed turn.
          final drag = await tester.startGesture(
            Offset(rect.right - 30, rect.center.dy),
          );
          await drag.moveBy(const Offset(-200, 0));
          await tester.pump();
          await drag.up();
          await tester.pump(const Duration(milliseconds: 50));
          expect(controller.isUserInteracting, isTrue);

          await controller.animateToPage(0); // fromUser: false
          await tester.pumpAndSettle();
          expect(controller.page, 2);
          expect(changes, [2]);

          // Start a programmatic turn (2 -> 3), then grab to drag mid-flight:
          // page 3 should commit first so the drag begins from page 3, not 2.
          final follow = controller.animateToPage(3);
          await tester.pump(const Duration(milliseconds: 50));
          final grab = await tester.startGesture(
            Offset(rect.right - 30, rect.center.dy),
          );
          await grab.moveBy(const Offset(-200, 0));
          await tester.pump();
          expect(controller.page, 3);
          await grab.up();
          await tester.pumpAndSettle();
          await follow;

          expect(controller.page, 4);
          expect(changes, [2, 3, 4]);
        }
      },
    );

    testWidgets(
      'returning to turn origin reverses or springs back without recording the intermediate page',
      (tester) async {
        for (final mode in [PageTurnMode.slide, PageTurnMode.curl]) {
          final controller = CurlPageController(initialPage: 1);
          addTearDown(controller.dispose);
          final changes = <int>[];
          var userTurns = 0;

          await tester.pumpWidget(_buildPager(
            controller: controller,
            mode: mode,
            onPageChanged: changes.add,
            onUserTurnInteraction: () => userTurns++,
          ));

          final rect = tester.getRect(find.byType(CurlPageView));

          // Edge tap forward (1 -> 2), then tap back to origin (1) mid-flight.
          await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 60));
          expect(controller.effectivePage, 2);
          await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
          await tester.pump(const Duration(milliseconds: 40));
          expect(controller.effectivePage, 1);
          expect(controller.isUserInteracting, isTrue);
          await tester.pumpAndSettle();

          expect(controller.page, 1);
          expect(changes, isEmpty);
          expect(userTurns, 2);
          expect(controller.isUserInteracting, isFalse);

          // Programmatic follow (1 -> 2) reversed by keyboard back (fromUser: true)
          // suspends follow once and never records page 2.
          final follow = controller.animateToPage(2);
          await tester.pump(const Duration(milliseconds: 60));
          final backKey = controller.animateToPage(1, fromUser: true);
          await tester.pumpAndSettle();
          await Future.wait([follow, backKey]);

          expect(controller.page, 1);
          expect(changes, isEmpty);
          expect(userTurns, 3);

          // Committed drag settle (1 -> 2) reversed by tap back to origin (1).
          final drag = await tester.startGesture(
            Offset(rect.right - 30, rect.center.dy),
          );
          await drag.moveBy(const Offset(-200, 0));
          await tester.pump();
          await drag.up();
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tapAt(Offset(rect.left + 20, rect.center.dy));
          await tester.pumpAndSettle();

          expect(controller.page, 1);
          expect(changes, isEmpty);
        }
      },
    );

    testWidgets(
      'tap and keyboard turn during a committed drag settle chain cleanly, and effectivePage works in spread mode',
      (tester) async {
        final controller = CurlPageController(initialPage: 0);
        addTearDown(controller.dispose);
        final changes = <int>[];

        await tester.pumpWidget(_buildPager(
          controller: controller,
          mode: PageTurnMode.slide,
          onPageChanged: changes.add,
        ));

        final rect = tester.getRect(find.byType(CurlPageView));

        // Drag commit 0 -> 1, then tap right edge mid-settle to chain 1 -> 2.
        final drag1 = await tester.startGesture(
          Offset(rect.right - 30, rect.center.dy),
        );
        await drag1.moveBy(const Offset(-200, 0));
        await tester.pump();
        await drag1.up();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(Offset(rect.right - 20, rect.center.dy));
        await tester.pumpAndSettle();
        expect(controller.page, 2);
        expect(changes, [1, 2]);

        // Drag commit 2 -> 3, then keyboard turn mid-settle to chain 3 -> 4.
        final drag2 = await tester.startGesture(
          Offset(rect.right - 30, rect.center.dy),
        );
        await drag2.moveBy(const Offset(-200, 0));
        await tester.pump();
        await drag2.up();
        await tester.pump(const Duration(milliseconds: 50));
        expect(controller.effectivePage, 3);
        final keyChain = controller.animateToPage(
          controller.effectivePage + 1,
          fromUser: true,
        );
        await tester.pumpAndSettle();
        await keyChain;
        expect(controller.page, 4);
        expect(changes, [1, 2, 3, 4]);

        // Spread mode effectivePage chaining: 0 -> 2 -> 4.
        final spreadController = CurlPageController(initialPage: 0);
        addTearDown(spreadController.dispose);
        final spreadChanges = <int>[];
        await tester.pumpWidget(_buildPager(
          controller: spreadController,
          mode: PageTurnMode.slide,
          spread: true,
          size: const Size(800, 600),
          onPageChanged: spreadChanges.add,
        ));

        final s1 = spreadController.animateToPage(2, fromUser: true);
        await tester.pump(const Duration(milliseconds: 50));
        expect(spreadController.effectivePage, 2);
        final s2 = spreadController.animateToPage(
          spreadController.effectivePage + 2,
          fromUser: true,
        );
        await tester.pumpAndSettle();
        await Future.wait([s1, s2]);
        expect(spreadController.page, 4);
        expect(spreadChanges, [2, 4]);
      },
    );

    testWidgets(
      'Slide moves Transform without rebuilding page subtrees every frame and preserves incoming page State on landing',
      (tester) async {
        final controller = CurlPageController(initialPage: 0);
        addTearDown(controller.dispose);
        var buildCount = 0;
        final stateTokens = <int, Object>{};

        const testSlideDuration = Duration(milliseconds: 260);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 700,
                child: CurlPageView(
                  controller: controller,
                  pageCount: 4,
                  pageTurnMode: PageTurnMode.slide,
                  slideDuration: testSlideDuration,
                  pageBuilder: (_, idx) {
                    buildCount++;
                    return _StatefulProbePage(
                      index: idx,
                      onInit: (token) => stateTokens[idx] = token,
                    );
                  },
                ),
              ),
            ),
          ),
        );

        final rect = tester.getRect(find.byType(CurlPageView));
        final drag = await tester.startGesture(Offset(rect.right - 20, rect.center.dy));
        // Cross into forward slide so incoming page 1 mounts once.
        await drag.moveBy(const Offset(-30, 0));
        await tester.pump();
        final incomingTokenMidDrag = stateTokens[1];
        expect(incomingTokenMidDrag, isNotNull);

        // Multiple drag moves must NOT rebuild pageBuilder at all.
        final buildsAfterLock = buildCount;
        for (var i = 0; i < 8; i++) {
          await drag.moveBy(const Offset(-20, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(buildCount, buildsAfterLock);

        // Release to commit and step through animation frames; pageBuilder must
        // not run on per-frame ticks (only once on final commit setState).
        await drag.up();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pump(const Duration(milliseconds: 80));
        expect(buildCount, buildsAfterLock);

        await tester.pumpAndSettle();
        expect(controller.page, 1);
        // Incoming page 1 kept its exact State instance through landing.
        expect(identical(stateTokens[1], incomingTokenMidDrag), isTrue);
      },
    );

    testWidgets(
      'Slide spread uses single-leaf commit threshold and avoids key churn on backward drag reversal',
      (tester) async {
        final controller = CurlPageController(initialPage: 2);
        addTearDown(controller.dispose);
        final changes = <int>[];
        final stateTokens = <int, Object>{};

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 600,
                child: CurlPageView(
                  controller: controller,
                  pageCount: 6,
                  spread: true,
                  pageTurnMode: PageTurnMode.slide,
                  onPageChanged: changes.add,
                  pageBuilder: (_, idx) => _StatefulProbePage(
                    index: idx,
                    onInit: (token) => stateTokens[idx] = token,
                  ),
                ),
              ),
            ),
          ),
        );

        final leftTokenBefore = stateTokens[2];
        final rightTokenBefore = stateTokens[3];
        expect(leftTokenBefore, isNotNull);
        expect(rightTokenBefore, isNotNull);

        final rect = tester.getRect(find.byType(CurlPageView));
        // Drag backward then reverse forward: current spread leaves keep State.
        final reversal = await tester.startGesture(rect.center);
        await reversal.moveBy(const Offset(50, 0));
        await tester.pump();
        await reversal.moveBy(const Offset(-100, 0));
        await tester.pump();
        expect(identical(stateTokens[2], leftTokenBefore), isTrue);
        expect(identical(stateTokens[3], rightTokenBefore), isTrue);
        await reversal.cancel();
        await tester.pump();

        // 160px is 40% of a 400px leaf (> 35% threshold), though only 20% of
        // the 800px spread viewport. Must commit just like Curl and None.
        final commitDrag = await tester.startGesture(Offset(rect.right - 40, rect.center.dy));
        await commitDrag.moveBy(const Offset(-160, 0));
        await tester.pump();
        await commitDrag.up();
        await tester.pumpAndSettle();

        expect(controller.page, 4);
        expect(changes, [4]);
      },
    );
  });
}

class _StatefulProbePage extends StatefulWidget {
  const _StatefulProbePage({required this.index, required this.onInit});
  final int index;
  final ValueChanged<Object> onInit;

  @override
  State<_StatefulProbePage> createState() => _StatefulProbePageState();
}

class _StatefulProbePageState extends State<_StatefulProbePage> {
  final Object _token = Object();

  @override
  void initState() {
    super.initState();
    widget.onInit(_token);
  }

  @override
  Widget build(BuildContext context) => Center(child: Text('Page ${widget.index}'));
}
