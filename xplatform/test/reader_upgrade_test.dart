import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';

void main() {
  // Written for the reader's immersive start before brief 40 C1.
  setUp(() => ReaderScreen.debugOpenImmersive = true);
  tearDown(() => ReaderScreen.debugOpenImmersive = false);
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late LibraryStore store;

  setUpAll(loadReaderTestFonts);

  setUp(() {
    directory = Directory.systemTemp.createTempSync('echoleaf_reader_upgrade_');
    store = LibraryStore(storage: LibraryStorage(root: directory));
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
    store.dispose();
    directory.deleteSync(recursive: true);
  });

  Future<void> openReader(
    WidgetTester tester, {
    required Size viewport,
    TargetPlatform platform = TargetPlatform.android,
    ReaderSettings settings = const ReaderSettings(),
    int wordIndex = 0,
    StoredBook? book,
    AlignmentMap? alignment,
    GlobalKey? screenshot,
  }) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    activeReaderSettings.value = settings;
    await tester.pumpWidget(
      RepaintBoundary(
        key: screenshot,
        child: MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(platform: platform),
          home: ReaderScreen(
            store: store,
            book: book ?? _bookAt(wordIndex),
            pageTurnMode: PageTurnMode.none,
            initialAlignment: alignment,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  const viewports = {
    'phone': Size(412, 915),
    'tablet': Size(1024, 768),
    'desktop': Size(1280, 800),
    'wide-desktop': Size(1920, 1080),
  };

  for (final entry in viewports.entries) {
    for (final theme in [ReaderTheme.paper, ReaderTheme.dark]) {
      testWidgets(
        '${entry.key} ${theme.name} uses the viewport without clipping',
        (tester) async {
          final screenshot = GlobalKey();
          await openReader(
            tester,
            viewport: entry.value,
            platform: entry.key.contains('desktop')
                ? TargetPlatform.windows
                : TargetPlatform.android,
            settings: ReaderSettings(theme: theme),
            screenshot: screenshot,
          );

          final page = find.byType(CurlPageView);
          expect(page, findsOneWidget);
          expect(tester.widget<CurlPageView>(page).pageInsets, EdgeInsets.zero);
          expect(
            tester.widget<CurlPageView>(page).spread,
            entry.key != 'phone',
          );
          expect(find.byType(ReaderHeader), findsNothing);
          expect(
            tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
            resolveReaderPalette(theme, Brightness.light).background,
          );
          expect(find.byIcon(Icons.more_horiz), findsNothing);
          expect(find.textContaining('min left in chapter'), findsOneWidget);
          expect(find.text('0%'), findsOneWidget);
          _expectTextInsideViewport(tester, entry.value);

          // Capture the same widget fixture for the design comparison on demand.
          const output = String.fromEnvironment('ECHOLEAF_READER_SCREENSHOTS');
          if (output.isNotEmpty) {
            await tester.runAsync(() async {
              final boundary =
                  screenshot.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await boundary.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              image.dispose();
              final file = File('$output/${entry.key}-${theme.name}.png');
              await file.parent.create(recursive: true);
              await file.writeAsBytes(bytes!.buffer.asUint8List());
            });
          }

          await tester.tapAt(tester.getCenter(page));
          await tester.pumpAndSettle();
          expect(find.byType(ReaderHeader), findsOneWidget);
          _expectTextInsideViewport(tester, entry.value);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('each reading setting keeps the original saved word visible', (
    tester,
  ) async {
    const wordIndex = 777;
    await openReader(
      tester,
      viewport: viewports['phone']!,
      wordIndex: wordIndex,
    );

    void expectAnchor() {
      expect(
        tester
            .widgetList<SelectableText>(find.byType(SelectableText))
            .any(
              (text) =>
                  text.textSpan!.toPlainText().contains('marker$wordIndex'),
            ),
        isTrue,
        reason: 'The saved word should be visible after re-pagination.',
      );
    }

    expectAnchor();
    final pageCountByTextSize = <double, int>{};
    for (final settings in [
      const ReaderSettings(theme: ReaderTheme.dark),
      const ReaderSettings(font: ReaderFont.sourceSerif),
      const ReaderSettings(font: ReaderFont.atkinson),
      const ReaderSettings(size: 14),
      const ReaderSettings(size: 32),
      const ReaderSettings(lineSpacing: 1.2),
      const ReaderSettings(lineSpacing: 1.7),
      const ReaderSettings(lineSpacing: 2),
      const ReaderSettings(margins: ReaderMargins.narrow),
      const ReaderSettings(margins: ReaderMargins.wide),
      const ReaderSettings(justify: true),
      const ReaderSettings(indent: false),
      const ReaderSettings(dropCap: true),
      const ReaderSettings(),
    ]) {
      activeReaderSettings.value = settings;
      await tester.pumpAndSettle();
      expectAnchor();
      expect(tester.takeException(), isNull);
      final size = settings.size;
      if (size != null) {
        pageCountByTextSize[size] =
            tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount;
      }
    }
    expect(pageCountByTextSize[32], greaterThan(pageCountByTextSize[14]!));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phone landscape stays single-page at the smallest text size', (
    tester,
  ) async {
    await openReader(
      tester,
      viewport: const Size(915, 412),
      settings: const ReaderSettings(size: 14),
    );
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
      isFalse,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('the footer cycles between time left and chapter page', (
    tester,
  ) async {
    final alignment = AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'opening',
          wordIndex: 0,
          startSeconds: 0,
          endSeconds: 1,
          confidence: 1,
        ),
        WordAnchor(
          segmentId: 'opening',
          wordIndex: 1679,
          startSeconds: 599,
          endSeconds: 600,
          confidence: 1,
        ),
      ],
      sentences: const [],
      createdAt: DateTime.utc(2026),
      modelIdentifier: 'test',
    );
    await openReader(
      tester,
      viewport: viewports['phone']!,
      alignment: alignment,
    );
    final minutes = find.text('10 min left in chapter');
    expect(minutes, findsOneWidget);
    await tester.tap(minutes);
    await tester.pump();
    final pageNumber = find.textContaining('Page 1 of ');
    expect(pageNumber, findsOneWidget);
    await tester.tap(pageNumber);
    await tester.pump();
    expect(minutes, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a cover section displays the book image and no cover heading', (
    tester,
  ) async {
    final cover = File('${directory.path}/cover.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAABgAAAAgCAIAAACHPC9vAAAANElEQVR4nGPsdhVmoAZ'
          'gooopDKMGEQNGA5swGA0jwmA0jAiD0TAiDEbDiDAYDSPCYPCFEQBDuQEjMU0QtAAAAABJRU5ErkJggg==',
        ),
      );
    await openReader(
      tester,
      viewport: viewports['phone']!,
      book: StoredBook(
        id: 'cover-reader',
        title: 'The Lantern Room',
        author: 'Ada Marsh',
        addedAt: DateTime.utc(2026),
        coverPath: cover.path,
        segments: const [
          TextSegment(id: 'cover', title: 'Cover', text: 'Cover'),
          TextSegment(
            id: 'chapter',
            title: 'Arrival',
            text: 'She had arrived.',
          ),
        ],
      ),
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Image &&
            widget.image is FileImage &&
            (widget.image as FileImage).file.path == cover.path,
      ),
      findsOneWidget,
    );
    expect(find.text('Cover', findRichText: true), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('hover reveals paragraph actions and right-click opens them', (
    tester,
  ) async {
    await openReader(
      tester,
      viewport: viewports['desktop']!,
      platform: TargetPlatform.linux,
    );
    final actionButton = find.byTooltip('Paragraph actions');
    expect(actionButton, findsNothing);

    final paragraph = tester.getRect(find.byType(SelectableText).first);
    final pointer = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await pointer.addPointer(location: paragraph.center);
    await tester.pumpAndSettle();
    expect(actionButton, findsOneWidget);
    expect(tester.getRect(find.byType(SelectableText).first), paragraph);
    await pointer.removePointer();

    final rightClick = await tester.startGesture(
      paragraph.center,
      kind: ui.PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await rightClick.up();
    await tester.pumpAndSettle();
    expect(find.text('Add Note…'), findsOneWidget);
    expect(find.text('Copy Paragraph'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

StoredBook _bookAt(int wordIndex) => StoredBook(
  id: 'reader-upgrade',
  title: 'The Lantern Room',
  author: 'Ada Marsh',
  addedAt: DateTime.utc(2026),
  currentWordIndex: wordIndex,
  segments: [
    TextSegment(
      id: 'opening',
      title: 'A light on the shore',
      text: List.generate(
        28,
        (paragraph) => List.generate(60, (word) {
          final index = paragraph * 60 + word;
          if (index == 777) return 'marker$index';
          return _prose[index % _prose.length];
        }).join(' '),
      ).join('\n\n'),
    ),
  ],
);

final _prose =
    '''
At first the lantern was no more than a pinprick in the fog. It swayed
once and steadied, and a boat came into view beneath it. The tide had
carried the boat almost to the harbour wall. She stood on the steps
with a length of rope and waited for the water to bring it nearer.
'''
        .trim()
        .split(RegExp(r'\s+'));

void _expectTextInsideViewport(WidgetTester tester, Size viewport) {
  final rows = find.byType(SelectableText);
  expect(rows, findsWidgets);
  for (final element in rows.evaluate()) {
    final bounds = tester.getRect(
      find.byElementPredicate((candidate) => identical(candidate, element)),
    );
    expect(bounds.left, greaterThanOrEqualTo(0));
    expect(bounds.right, lessThanOrEqualTo(viewport.width));
  }
}
