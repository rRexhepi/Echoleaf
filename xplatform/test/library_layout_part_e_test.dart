import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/library/library_widgets.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_header.dart';
import 'support/temp_dir.dart';

/// Builds a valid solid-color RGBA PNG with arbitrary [width] x [height].
Uint8List _makePng(int width, int height, {int r = 90, int g = 120, int b = 150}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0); // filter type None
    for (var x = 0; x < width; x++) {
      raw.addByte(r);
      raw.addByte(g);
      raw.addByte(b);
      raw.addByte(255);
    }
  }
  final compressed = zlib.encode(raw.takeBytes());

  int crc32(List<int> data) {
    var crc = 0xffffffff;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (0xedb88320 ^ (crc >>> 1)) : (crc >>> 1);
      }
    }
    return crc ^ 0xffffffff;
  }

  void writeChunk(BytesBuilder out, String type, List<int> data) {
    final header = ByteData(4)..setUint32(0, data.length);
    out.add(header.buffer.asUint8List());
    final typeBytes = type.codeUnits;
    out.add(typeBytes);
    out.add(data);
    final crcInput = <int>[...typeBytes, ...data];
    final crcBytes = ByteData(4)..setUint32(0, crc32(crcInput));
    out.add(crcBytes.buffer.asUint8List());
  }

  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  final out = BytesBuilder(copy: false);
  out.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', compressed);
  writeChunk(out, 'IEND', const []);
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<LibraryStore> buildStore(
    Directory temp, {
    required bool withContinueHero,
  }) async {
    final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
    final coversDir = await Directory('${temp.path}/covers').create();
    final wideCover = File('${coversDir.path}/wide.png')
      ..writeAsBytesSync(_makePng(320, 80));
    final tallCover = File('${coversDir.path}/tall.png')
      ..writeAsBytesSync(_makePng(80, 320));
    final squareCover = File('${coversDir.path}/square.png')
      ..writeAsBytesSync(_makePng(200, 200));
    final bookCover = File('${coversDir.path}/book.png')
      ..writeAsBytesSync(_makePng(132, 200));

    const segs = [TextSegment(id: 'ch-1', text: 'Call me Ishmael.')];
    final books = [
      StoredBook(
        id: 'wide',
        title: 'A Very Wide Landscape Cover Book With Long Title',
        author: 'Wide Author Name',
        segments: segs,
        coverPath: wideCover.path,
        audioPath: '/tmp/a.m4b',
        alignmentPath: '/tmp/a.json',
        addedAt: DateTime.utc(2026, 12, 6),
        currentGlobalWordIndex: withContinueHero ? 2 : null,
        totalWordCount: withContinueHero ? 3 : null,
        lastOpenedAt: withContinueHero ? DateTime.utc(2026, 12, 7, 12) : null,
      ),
      StoredBook(
        id: 'tall',
        title: 'Tall Narrow Cover Novel',
        author: 'Tall Author',
        segments: segs,
        coverPath: tallCover.path,
        audioPath: '/tmp/b.m4b',
        addedAt: DateTime.utc(2026, 12, 5),
        currentGlobalWordIndex: withContinueHero ? 1 : null,
        totalWordCount: withContinueHero ? 3 : null,
        lastOpenedAt: withContinueHero ? DateTime.utc(2026, 12, 7, 10) : null,
      ),
      StoredBook(
        id: 'square',
        title: 'Square Album Cover Anthology',
        author: 'Square Author',
        segments: segs,
        coverPath: squareCover.path,
        addedAt: DateTime.utc(2026, 12, 4),
      ),
      StoredBook(
        id: 'standard',
        title: 'Standard Book Ratio Cover',
        author: 'Standard Author',
        segments: segs,
        coverPath: bookCover.path,
        audioPath: '/tmp/d.m4b',
        alignmentPath: '/tmp/d.json',
        addedAt: DateTime.utc(2026, 12, 3),
        currentGlobalWordIndex: withContinueHero ? 3 : null,
        totalWordCount: withContinueHero ? 3 : null,
        lastOpenedAt: withContinueHero ? DateTime.utc(2026, 12, 7, 9) : null,
      ),
      StoredBook(
        id: 'nocover',
        title: 'No Cover Classic',
        author: 'Classic Author',
        segments: segs,
        addedAt: DateTime.utc(2026, 12, 2),
      ),
    ];
    for (final b in books) {
      await storage.save(b);
    }
    final store = LibraryStore(storage: storage);
    await store.load();
    return store;
  }

  Widget buildHarness(
    LibraryStore store, {
    required TextScaler textScaler,
    EdgeInsets padding = EdgeInsets.zero,
  }) {
    return MaterialApp(
      theme: buildTheme(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: textScaler,
          padding: padding,
          viewPadding: padding,
        ),
        child: child!,
      ),
      home: LibraryScreen(
        store: store,
        currentTheme: AppThemeChoice.reading,
        onThemeChanged: (_) {},
        pageTurnMode: PageTurnMode.none,
        onPageTurnModeChanged: (_) {},
        defaultHighlightColor: HighlightColor.amber,
        onDefaultHighlightColorChanged: (_) {},
        swipeToFlipEnabled: true,
        onSwipeToFlipChanged: (_) {},
        readAlongMode: ReadAlongMode.sentence,
        onReadAlongModeChanged: (_) {},
        onOpenBook: (_) {},
      ),
    );
  }

  void assertGridGeometry(
    WidgetTester tester, {
    required Size surface,
    required bool expectContinueCard,
  }) {
    expect(tester.takeException(), isNull);

    final headerRect = tester.getRect(find.byType(AppHeader));
    expect(headerRect.height, greaterThanOrEqualTo(44));

    double minContentTop = headerRect.bottom;
    if (expectContinueCard) {
      final continueFinder = find.byKey(
        const ValueKey<String>('library_continue_card'),
      );
      expect(continueFinder, findsOneWidget);
      final continueRect = tester.getRect(continueFinder);
      expect(
        continueRect.top,
        greaterThanOrEqualTo(headerRect.bottom - 0.1),
        reason: 'Continue card must sit fully below top bar',
      );
      expect(continueRect.left, greaterThanOrEqualTo(15.5));
      expect(continueRect.right, lessThanOrEqualTo(surface.width - 15.5));
      minContentTop = continueRect.bottom;
    }

    final tileFinder = find.byType(BookTile);
    final tileCount = tileFinder.evaluate().length;
    expect(tileCount, greaterThanOrEqualTo(2));

    final tileRects = <Rect>[];
    final coverRects = <Rect>[];
    for (var i = 0; i < tileCount; i++) {
      final tile = tileFinder.at(i);
      final tileRect = tester.getRect(tile);
      tileRects.add(tileRect);

      // Every tile sits strictly inside horizontal padding and below top bar / continue card.
      expect(tileRect.left, greaterThanOrEqualTo(15.5));
      expect(tileRect.right, lessThanOrEqualTo(surface.width - 15.5));
      expect(
        tileRect.top,
        greaterThanOrEqualTo(minContentTop - 0.1),
        reason: 'First grid row must sit below top bar and Continue card',
      );

      final coverFinder = find.descendant(
        of: tile,
        matching: find.byType(AspectRatio),
      );
      expect(coverFinder, findsOneWidget);
      final coverRect = tester.getRect(coverFinder);
      coverRects.add(coverRect);

      // Cover fits strictly inside its tile and matches the 0.66 book ratio.
      expect(coverRect.left, closeTo(tileRect.left, 0.5));
      expect(coverRect.right, closeTo(tileRect.right, 0.5));
      expect(coverRect.top, greaterThanOrEqualTo(tileRect.top - 0.5));
      expect(coverRect.bottom, lessThanOrEqualTo(tileRect.bottom + 0.5));
      expect(coverRect.width / coverRect.height, closeTo(0.66, 0.01));

      // Any decoded cover image inside the tile must match the cover box (never overflow).
      final imgFinder = find.descendant(
        of: tile,
        matching: find.byType(Image),
      );
      if (imgFinder.evaluate().isNotEmpty) {
        final imgRect = tester.getRect(imgFinder.first);
        expect(imgRect.left, greaterThanOrEqualTo(coverRect.left - 0.5));
        expect(imgRect.right, lessThanOrEqualTo(coverRect.right + 0.5));
        expect(imgRect.top, greaterThanOrEqualTo(coverRect.top - 0.5));
        expect(imgRect.bottom, lessThanOrEqualTo(coverRect.bottom + 0.5));
      }
    }

    // All covers have identical dimensions regardless of image aspect ratio.
    for (final rect in coverRects) {
      expect(rect.width, closeTo(coverRects.first.width, 0.5));
      expect(rect.height, closeTo(coverRects.first.height, 0.5));
    }

    // No two tiles overlap or touch their neighbours.
    for (var i = 0; i < tileRects.length; i++) {
      for (var j = i + 1; j < tileRects.length; j++) {
        final a = tileRects[i];
        final b = tileRects[j];
        final sameRow = (a.top - b.top).abs() < 1.0;
        if (sameRow) {
          final gap = a.left < b.left ? b.left - a.right : a.left - b.right;
          expect(
            gap,
            greaterThanOrEqualTo(19.0),
            reason: 'Adjacent tiles in same row must not touch',
          );
        } else {
          final gap = a.top < b.top ? b.top - a.bottom : a.top - b.bottom;
          expect(
            gap,
            greaterThanOrEqualTo(19.0),
            reason: 'Adjacent rows must not overlap or touch',
          );
        }
      }
    }
  }

  for (final scenario in [
    (
      name: 'narrow phone 360x800, no continue, 1.0x',
      size: const Size(360, 800),
      hero: false,
      scale: 1.0,
    ),
    (
      name: 'narrow phone 360x800, with continue, 1.5x',
      size: const Size(360, 800),
      hero: true,
      scale: 1.5,
    ),
    (
      name: 'phone 412x915, with continue, 2.0x',
      size: const Size(412, 915),
      hero: true,
      scale: 2.0,
    ),
    (
      name: 'phone 360x800, with continue, 2.0x',
      size: const Size(360, 800),
      hero: true,
      scale: 2.0,
    ),
    (
      name: 'wide desktop 1440x900, with continue, 1.0x',
      size: const Size(1440, 900),
      hero: true,
      scale: 1.0,
    ),
    (
      name: 'wide desktop 1440x900, no continue, 2.0x',
      size: const Size(1440, 900),
      hero: false,
      scale: 2.0,
    ),
  ]) {
    testWidgets('Part E library layout: ${scenario.name}', (tester) async {
      final temp = await tester.runAsync(
        () => Directory.systemTemp.createTemp('echoleaf_parte_'),
      );
      addTearDown(() => deleteTempDirBestEffort(temp!));

      final store = await tester.runAsync(
        () => buildStore(temp!, withContinueHero: scenario.hero),
      );
      addTearDown(store!.dispose);

      await tester.binding.setSurfaceSize(scenario.size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        buildHarness(
          store,
          textScaler: TextScaler.linear(scenario.scale),
          padding: const EdgeInsets.only(top: 44),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();

      assertGridGeometry(
        tester,
        surface: scenario.size,
        expectContinueCard: scenario.hero,
      );
    });
  }
}
