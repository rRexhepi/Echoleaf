import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'reader_test_support.dart';

class _StubPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  @override
  bool get isReady => false;
  @override
  bool get isPlaying => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.idle;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get rate => 1.0;
  @override
  String? get currentPath => null;
  @override
  Duration? get sleepRemaining => null;
  @override
  bool get hasSleepTimer => false;
  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => const Stream.empty();
  @override
  Future<void> initSession() async {}
  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {}
  @override
  Duration? readyDurationFor(String? path) => null;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> togglePlay() async {}
  @override
  Future<void> seekSeconds(double seconds) async {}
  @override
  Future<void> skip(Duration delta) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  void setSleepTimer(Duration? duration) {}
  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _InMemoryStorage extends LibraryStorage {
  final Map<String, StoredBook> _books = {};
  final Directory _tempDir = Directory.systemTemp.createTempSync(
    'echoleaf_hover_test_',
  );

  void cleanUp() {
    if (_tempDir.existsSync()) _tempDir.deleteSync(recursive: true);
  }

  @override
  Future<List<StoredBook>> loadAll() async => _books.values.toList();
  @override
  Future<StoredBook?> find(String id) async => _books[id];
  @override
  Future<Directory> bookDir(String id) async {
    final dir = Directory('${_tempDir.path}/$id');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  @override
  Future<void> save(StoredBook book) async {
    _books[book.id] = book;
  }

  @override
  Future<void> delete(String id) async {
    _books.remove(id);
  }
}

StoredBook _makeDenseBook() {
  const p1 =
      'When the harbor master returned to the stone pier after the autumn storm, '
      'he carried three brass chronometers and a weathered chart wrapped tightly '
      'in oiled canvas so the salt spray would never smudge the sounding lines.';
  const p2 =
      'Across the narrow channel, carpenters were already fitting fresh cedar '
      'planks into the ribs of the mail schooner while apprentices sorted coils '
      'of hemp rigging beside the lantern shed and the granite seawall.';
  const p3 =
      'Every afternoon the tide slipped further past the timber pilings, '
      'revealing rows of barnacled mooring rings and old iron ballast stones '
      'left behind by coastal traders half a century earlier.';
  final body = [
    for (var i = 0; i < 18; i++) i % 3 == 0 ? p1 : (i % 3 == 1 ? p2 : p3),
  ].join('\n\n');
  return StoredBook(
    id: 'dense-hover-book',
    title: 'Harbor Lanterns',
    author: 'Clara Finch',
    segments: [
      TextSegment(id: 'ch1', title: 'Chapter 1', text: body),
    ],
    addedAt: DateTime.utc(2026, 12, 6),
    currentSegmentIndex: 0,
    currentPageInChapter: 0,
    currentWordIndex: 0,
  );
}

/// Computes the global bounding [Rect] of every visual text line rendered by
/// [selectableElement] using its underlying [RenderEditable] text layout.
List<Rect> _textLineGlobalRects(
  WidgetTester tester,
  Finder selectableFinder,
) {
  final editableFinder = find.descendant(
    of: selectableFinder,
    matching: find.byType(EditableText),
  );
  final editableState = tester.state<EditableTextState>(editableFinder);
  final renderEditable = editableState.renderEditable;
  final origin = renderEditable.localToGlobal(Offset.zero);
  final textLen = editableState.textEditingValue.text.length;
  final boxes = renderEditable.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: textLen),
  );
  if (boxes.isNotEmpty) {
    return [
      for (final b in boxes)
        Rect.fromLTRB(
          origin.dx + b.left,
          origin.dy + b.top,
          origin.dx + b.right,
          origin.dy + b.bottom,
        ),
    ];
  }
  return [tester.getRect(selectableFinder)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadReaderTestFonts();
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  testWidgets(
    'hover ⋯ never intersects any text line rect across all 3 fonts, 14/19/32 pt, all 3 margins, spreads and scroll',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeDenseBook();
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _StubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      // Test spreads (1280x800, covering BOTH left/gutter and right/outer pages)
      // and scroll mode (1280x800), plus a tight 900x800 desktop spread/single
      // window across all 3 fonts, 14/19/32 pt, and all 3 margin presets.
      const sizes = [14.0, 19.0, 32.0];
      const modes = [
        (label: 'spread-1280', surface: Size(1280, 800), scroll: false),
        (label: 'scroll-1280', surface: Size(1280, 800), scroll: true),
        (label: 'narrow-desktop-900', surface: Size(900, 800), scroll: false),
        (label: 'narrow-500-page', surface: Size(500, 800), scroll: false),
        (label: 'narrow-500-scroll', surface: Size(500, 800), scroll: true),
      ];

      var checkedParagraphs = 0;

      for (final mode in modes) {
        tester.view.physicalSize = mode.surface;
        for (final font in ReaderFont.values) {
          for (final fontSize in sizes) {
            for (final margins in ReaderMargins.values) {
              // Always cover 14pt and 32pt everywhere, and 19pt on 1280 spread/scroll.
              if (!mode.label.endsWith('-1280') && fontSize == 19.0) {
                continue;
              }
              activeReaderSettings.value = ReaderSettings(
                font: font,
                size: fontSize,
                margins: margins,
                justify: true,
                indent: true,
                scroll: mode.scroll,
              );

              await mouse.moveTo(const Offset(1, 1));
              await tester.pumpWidget(
                MaterialApp(
                  key: ValueKey(
                    '${mode.label}-${font.name}-$fontSize-${margins.name}',
                  ),
                  theme: buildTheme(Brightness.light),
                  home: ReaderScreen(
                    // Written for the immersive start before brief 40 C1.
                    openImmersive: true,
                    store: store,
                    book: book,
                    player: player,
                    pageTurnMode: PageTurnMode.none,
                  ),
                ),
              );
              await tester.pump();
              await tester.pump();

              final selectables = find.byType(SelectableText);
              expect(
                selectables,
                findsWidgets,
                reason:
                    'expected body paragraphs for ${mode.label} ${font.name} $fontSize ${margins.name}',
              );

              // Pick paragraphs whose top is visible inside the reading surface
              // (handles tall 32pt wide-margin paragraphs in narrow scroll too).
              // On spreads, pick one on the left leaf AND one on the right leaf.
              final count = selectables.evaluate().length;
              final midX = mode.surface.width / 2.0;
              int? leftIdx;
              int? rightIdx;
              for (var i = 0; i < count; i++) {
                final rect = tester.getRect(selectables.at(i));
                if (rect.top < 0 || rect.top > mode.surface.height - 96) {
                  continue;
                }
                if (rect.height < 16) continue;
                if (!mode.scroll && rect.center.dx < midX) {
                  leftIdx ??= i;
                } else if (!mode.scroll && rect.center.dx >= midX) {
                  rightIdx ??= i;
                } else {
                  leftIdx ??= i;
                }
              }
              final indicesToProbe = <int>{
                ?leftIdx,
                ?rightIdx,
              };
              expect(
                indicesToProbe,
                isNotEmpty,
                reason:
                    'no visible paragraph for ${mode.label} ${font.name} $fontSize ${margins.name}',
              );

              for (final idx in indicesToProbe) {
                final targetFinder = selectables.at(idx);
                final textRect = tester.getRect(targetFinder);
                final lineRects = _textLineGlobalRects(tester, targetFinder);
                expect(lineRects, isNotEmpty);

                final hoverY = math.min(
                  textRect.center.dy,
                  math.max(textRect.top + 8.0, mode.surface.height - 100.0),
                );
                await mouse.moveTo(Offset(textRect.center.dx, hoverY));
                await tester.pump();

                final buttonFinder = find.byTooltip('Paragraph actions');
                expect(
                  buttonFinder,
                  findsOneWidget,
                  reason:
                      'hover ⋯ missing for ${mode.label} ${font.name} $fontSize ${margins.name} idx=$idx',
                );
                final buttonRect = tester.getRect(buttonFinder);

                // Strictly outside the text column (no overlap with text box or any line).
                expect(
                  buttonRect.left,
                  greaterThanOrEqualTo(textRect.right),
                  reason:
                      'hover ⋯ overlaps text column in ${mode.label} ${font.name} $fontSize ${margins.name}: '
                      'button=$buttonRect text=$textRect',
                );
                for (final lineRect in lineRects) {
                  expect(
                    buttonRect.overlaps(lineRect),
                    isFalse,
                    reason:
                        'hover ⋯ intersects line $lineRect in ${mode.label} ${font.name} $fontSize ${margins.name}: '
                        'button=$buttonRect',
                  );
                }

                // Strictly inside its containing leaf (or viewport in scroll mode).
                final isSpread =
                    !mode.scroll &&
                    tester
                        .widget<CurlPageView>(find.byType(CurlPageView))
                        .spread;
                final maxRight = isSpread && textRect.center.dx < midX
                    ? midX
                    : mode.surface.width;
                expect(
                  buttonRect.right,
                  lessThanOrEqualTo(maxRight + 0.5),
                  reason:
                      'hover ⋯ clipped outside leaf in ${mode.label} ${font.name} $fontSize ${margins.name}: '
                      'button=$buttonRect maxRight=$maxRight',
                );

                // Moving the pointer straight across the gap to the ⋯ button must
                // keep it mounted and clickable (no hover drop across the margin).
                await mouse.moveTo(buttonRect.center);
                await tester.pump();
                expect(
                  buttonFinder,
                  findsOneWidget,
                  reason:
                      'hover ⋯ vanished when moving pointer into margin (${mode.label} ${font.name} $fontSize ${margins.name})',
                );

                checkedParagraphs++;
              }
            }
          }
        }
      }

      expect(checkedParagraphs, greaterThan(45));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'hover ⋯ in margin is reachable and clickable by pointer and reachable by keyboard Tab/Enter and Shift+F10',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      activeReaderSettings.value = const ReaderSettings(
        font: ReaderFont.sourceSerif,
        size: 19.0,
        margins: ReaderMargins.normal,
        justify: true,
        indent: true,
        scroll: false,
      );

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeDenseBook();
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _StubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // 1. Pointer reachability on the right spread page (the Windows repro case).
      final selectables = find.byType(SelectableText);
      Finder? rightPagePara;
      for (var i = 0; i < selectables.evaluate().length; i++) {
        final f = selectables.at(i);
        if (tester.getRect(f).center.dx > 640) {
          rightPagePara = f;
          break;
        }
      }
      expect(rightPagePara, isNotNull);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      final paraRect = tester.getRect(rightPagePara!);
      await mouse.moveTo(paraRect.center);
      await tester.pump();

      final buttonFinder = find.byTooltip('Paragraph actions');
      expect(buttonFinder, findsOneWidget);
      final buttonRect = tester.getRect(buttonFinder);
      expect(buttonRect.left, greaterThanOrEqualTo(paraRect.right));

      // Move pointer into the margin onto the button and click it to open menu.
      await mouse.moveTo(buttonRect.center);
      await tester.pump();
      await tester.tapAt(buttonRect.center);
      await tester.pumpAndSettle();

      expect(find.text('Highlight'), findsOneWidget);
      expect(find.text('Add Note…'), findsOneWidget);
      expect(find.text('Copy Paragraph'), findsOneWidget);
      expect(find.text('Bookmark'), findsOneWidget);

      // Dismiss menu and move pointer away -> ⋯ hides cleanly.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsNothing);

      await mouse.moveTo(const Offset(1, 1));
      await tester.pump();
      expect(buttonFinder, findsNothing);

      // 2. Keyboard reachability: switch to traditional focus navigation via Tab.
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
      });

      // Tab into the first paragraph -> ⋯ appears in margin; Tab onto ⋯ -> Enter opens menu.
      for (var step = 0; step < 6 && buttonFinder.evaluate().isEmpty; step++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(
        buttonFinder,
        findsOneWidget,
        reason: 'Keyboard Tab focus onto a paragraph must reveal ⋯ in the margin',
      );

      // Tab once more onto the ⋯ InkWell itself and activate with Enter.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsNothing);

      // 3. Shift+F10 on a focused paragraph opens the paragraph menu directly.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PageTurnMode.curl spread keeps left-gutter and right-margin hover ⋯ non-overlapping, clickable, and keyboard reachable',
    (tester) async {
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);

      activeReaderSettings.value = const ReaderSettings(
        font: ReaderFont.sourceSerif,
        size: 19.0,
        margins: ReaderMargins.normal,
        justify: true,
        indent: true,
        scroll: false,
      );

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeDenseBook();
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _StubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            pageTurnMode: PageTurnMode.curl,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(curl.pageTurnMode, PageTurnMode.curl);
      expect(curl.spread, isTrue);

      final selectables = find.byType(SelectableText);
      Finder? leftPagePara;
      Finder? rightPagePara;
      for (var i = 0; i < selectables.evaluate().length; i++) {
        final f = selectables.at(i);
        final rect = tester.getRect(f);
        if (rect.top < 0 || rect.top > 700 || rect.height < 16) continue;
        if (rect.center.dx < 640) {
          leftPagePara ??= f;
        } else {
          rightPagePara ??= f;
        }
      }
      expect(leftPagePara, isNotNull);
      expect(rightPagePara, isNotNull);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      final buttonFinder = find.byTooltip('Paragraph actions');
      for (final entry in [
        (label: 'left-gutter', finder: leftPagePara!, maxRight: 640.0),
        (label: 'right-outer', finder: rightPagePara!, maxRight: 1280.0),
      ]) {
        final textRect = tester.getRect(entry.finder);
        final lineRects = _textLineGlobalRects(tester, entry.finder);
        await mouse.moveTo(textRect.center);
        await tester.pump();
        expect(buttonFinder, findsOneWidget, reason: entry.label);
        final buttonRect = tester.getRect(buttonFinder);
        expect(buttonRect.left, greaterThanOrEqualTo(textRect.right));
        expect(buttonRect.right, lessThanOrEqualTo(entry.maxRight + 0.5));
        for (final lineRect in lineRects) {
          expect(buttonRect.overlaps(lineRect), isFalse, reason: entry.label);
        }

        // Move across the gap into the gutter/outer margin and click ⋯.
        await mouse.moveTo(buttonRect.center);
        await tester.pump();
        await tester.tapAt(buttonRect.center);
        await tester.pumpAndSettle();
        expect(find.text('Highlight'), findsOneWidget, reason: entry.label);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Highlight'), findsNothing);
      }

      await mouse.moveTo(const Offset(1, 1));
      await tester.pump();
      expect(buttonFinder, findsNothing);

      // Keyboard reachability in curl mode: Tab reveals ⋯, Shift+F10 opens menu.
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      addTearDown(() {
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic;
      });
      for (var step = 0; step < 6 && buttonFinder.evaluate().isEmpty; step++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(buttonFinder, findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('Highlight'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'hover paragraph actions button paints opaque readerSurfaceChrome across themes',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final previousSettings = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previousSettings);

      final book = _makeDenseBook();
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _StubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      const customColors = CustomReaderThemeColors(
        page: Color(0xFFF0F6FB),
        text: Color(0xFF1D3046),
        accent: Color(0xFF31728A),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);

      for (final entry in [
        (
          settings: const ReaderSettings(theme: ReaderTheme.paper),
          palette: ReaderPalette.paper,
        ),
        (
          settings: const ReaderSettings(theme: ReaderTheme.midnight),
          palette: ReaderPalette.midnight,
        ),
        (
          settings: const ReaderSettings(
            theme: ReaderTheme.custom,
            customColors: customColors,
          ),
          palette: customColors.derivePalette(),
        ),
      ]) {
        activeReaderSettings.value = entry.settings;
        await tester.pumpAndSettle();

        final textRect = tester.getRect(find.byType(SelectableText).first);
        await mouse.moveTo(textRect.center);
        await tester.pump();

        final buttonFinder = find.byTooltip('Paragraph actions');
        expect(buttonFinder, findsOneWidget);
        final material = tester.widget<Material>(
          find
              .descendant(of: buttonFinder, matching: find.byType(Material))
              .first,
        );
        expect(material.color, readerSurfaceChrome(entry.palette));
        expect(material.color!.a, 1.0);
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
