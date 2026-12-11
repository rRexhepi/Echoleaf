import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/import/epub_reader_presentation.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/reader/paragraph_typography.dart';
import 'package:ink_and_echo/reader/reader_layout.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'support/temp_dir.dart';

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
  }) =>
      const Stream.empty();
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

class _GatedLibraryStorage extends LibraryStorage {
  Completer<void>? bookDirGate;
  int bookDirCalls = 0;

  _GatedLibraryStorage({required super.root});

  @override
  Future<Directory> bookDir(String id) async {
    bookDirCalls++;
    final gate = bookDirGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    return super.bookDir(id);
  }
}

class _PendingAudioLibraryStore extends LibraryStore {
  final Map<String, Future<void>> _pendingOps = {};
  final Map<String, StoredBook> _latestOverrides = {};

  _PendingAudioLibraryStore({required super.storage});

  void setPendingAudioOp(String bookId, Future<void> op) {
    _pendingOps[bookId] = op;
  }

  void setLatestBook(StoredBook book) {
    _latestOverrides[book.id] = book;
  }

  @override
  Future<void>? pendingAudioOperation(String bookId) => _pendingOps[bookId];

  @override
  StoredBook latestBook(StoredBook fallback) =>
      _latestOverrides[fallback.id] ?? super.latestBook(fallback);
}

/// Builds a tiny valid EPUB ZIP archive in memory. [files] maps paths relative
/// to `OEBPS/` to UTF-8 text contents; [spineHrefs] lists manifest/spine hrefs.
Uint8List _buildTestEpub({
  required Map<String, String> files,
  required List<String> spineHrefs,
  String title = 'Test Novel',
  String author = 'Jane Author',
  String language = 'en-GB',
  String extraManifest = '',
  String guide = '',
}) {
  final archive = Archive();
  void addText(String path, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  }

  addText('mimetype', 'application/epub+zip');
  addText(
    'META-INF/container.xml',
    '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''',
  );

  final manifestBuf = StringBuffer();
  final spineBuf = StringBuffer();
  for (var i = 0; i < spineHrefs.length; i++) {
    final id = 's$i';
    manifestBuf.writeln(
      '    <item id="$id" href="${spineHrefs[i]}" media-type="application/xhtml+xml"/>',
    );
    spineBuf.writeln('    <itemref idref="$id"/>');
  }
  if (extraManifest.isNotEmpty) {
    manifestBuf.writeln('    $extraManifest');
  }

  addText(
    'OEBPS/content.opf',
    '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>$title</dc:title>
    <dc:creator>$author</dc:creator>
    <dc:language>$language</dc:language>
  </metadata>
  <manifest>
$manifestBuf  </manifest>
  <spine>
$spineBuf  </spine>
  $guide
</package>''',
  );

  for (final entry in files.entries) {
    addText('OEBPS/${entry.key}', entry.value);
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  group('EPUB reader presentation extraction', () {
    test('extracts front-matter heading, italic, centered, and <br> offsets without altering segments', () async {
      final epubBytes = _buildTestEpub(
        files: {
          'book.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <section id="front" epub:type="dedication" xml:lang="fr-CA">
    <h2 style="text-align: center">Dédicace</h2>
    <p><em>À mon<br/>cher ami</em></p>
  </section>
  <section id="story" epub:type="bodymatter">
    <h1>One</h1>
    <p>Story &amp; text.</p>
  </section>
</body>
</html>''',
          'Navigation/nav.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc"><ol>
    <li><a href="../book.xhtml#front">Dedication</a></li>
    <li><a href="../book.xhtml#story">Chapter One</a></li>
  </ol></nav>
  <nav epub:type="landmarks"><ol>
    <li><a href="../book.xhtml#front" epub:type="dedication">Dedication</a></li>
    <li><a href="../book.xhtml#story" epub:type="bodymatter">Story</a></li>
  </ol></nav>
</body>
</html>''',
        },
        spineHrefs: ['book.xhtml'],
        extraManifest:
            '<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
      );

      final tmp = Directory.systemTemp.createTempSync('epub_pres_test_');
      addTearDown(() => deleteTempDirBestEffort(tmp));
      final epubFile = File('${tmp.path}/book.epub')..writeAsBytesSync(epubBytes);

      final imported = await const EPUBImporter().importBook(epubFile);
      expect(imported.segments.length, 2);
      expect(imported.segments[0].id, 's0_front');
      expect(imported.segments[0].title, 'Dedication');
      expect(imported.segments[0].text, 'Dédicace\n\nÀ mon\ncher ami');
      expect(imported.segments[1].id, 's0_story');
      expect(imported.segments[1].title, 'Chapter One');
      expect(imported.segments[1].text, 'One\n\nStory & text.');

      final presentation = await extractEpubReaderPresentation(epubFile);
      expect(
        presentation['s0_front'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'fr-CA',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true, isCentered: true),
            1: ReaderParagraphPresentation(isItalic: true, lineBreakOffsets: [5]),
          },
        ),
      );
      expect(
        presentation['s0_story'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.body,
          hasDeclaredKind: true,
          language: 'en-GB',
        ),
      );

      // Source paragraphs and tokenizeWords offsets remain 100% untouched.
      final frontParas = splitSegmentParagraphsWithOffsets(imported.segments[0].text);
      expect(frontParas[0].text, 'Dédicace');
      expect(frontParas[0].startWordIndex, 0);
      expect(frontParas[1].text, 'À mon cher ami');
      expect(frontParas[1].startWordIndex, 1);
      expect(frontParas[1].text.codeUnitAt(5), 0x20); // space at offset 5
      expect(tokenizeWords(imported.segments[0].text), ['Dédicace', 'À', 'mon', 'cher', 'ami']);
    });

    test('skips repeated ambiguous paragraphs, mixed inline italics, comments/scripts, and mismatched <br>', () {
      final epubBytes = _buildTestEpub(
        files: {
          'Text/front.xhtml': '''<html><body>
            <h2>Before the story</h2>
            <p><i>Repeated</i></p>
            <p>Repeated</p>
            <p>This is <em>partly italic</em>.</p>
            <p align="center">First<br title="break"/>Line</p>
          </body></html>''',
          'Text/story.xhtml': '''<html xml:lang="invalid tag"><body>
            <!-- <section epub:type="cover"> -->
            <script>const markup = '<section epub:type="cover">';</script>
            <style>.x { font-style: italic; }</style>
            <h1>Cover</h1><p>This is a real chapter body with enough words to read.</p>
          </body></html>''',
          'Navigation/nav.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <nav epub:type="toc"><ol><li><a href="../Text/story.xhtml">Cover</a></li></ol></nav>
            <nav epub:type="landmarks"><ol>
              <li><a href="../Text/front.xhtml" epub:type="foreword">Foreword</a></li>
            </ol></nav>
          </body></html>''',
        },
        spineHrefs: ['Text/front.xhtml', 'Text/story.xhtml'],
        extraManifest:
            '<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
      );

      final presentation = extractEpubReaderPresentationFromBytes(epubBytes);
      expect(
        presentation['s0'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true),
            4: ReaderParagraphPresentation(isCentered: true),
          },
        ),
      );
      expect(
        presentation['s1'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.body,
          hasDeclaredKind: false,
          language: 'en-GB',
          paragraphs: {
            // `stripHTML` leaves `-->` from the comment as paragraph 0 so
            // `<h1>Cover</h1>` is paragraph 1; `<style>` italic does not bleed
            // onto paragraph 2.
            1: ReaderParagraphPresentation(isHeading: true),
          },
        ),
      );
      // And when resolved as a chapter, `paragraphPresentations` is empty.
      final chapterSeg = const TextSegment(
        id: 's1',
        title: 'Chapter 1',
        text: 'Cover\n\nThis is a real chapter body with enough words to read.',
      );
      final chapterOpening = resolveChapterOpening(
        segments: [chapterSeg],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(chapterSeg.text),
        bookTitle: 'Test Novel',
        bookAuthor: 'Jane Author',
        readerPresentation: presentation,
      );
      expect(chapterOpening.kind, ReaderSegmentKind.chapter);
      expect(chapterOpening.paragraphPresentations, isEmpty);
    });

    test('skips stale hints when stored segment text differs from scanned EPUB or IDs are duplicated', () async {
      final epubBytes = _buildTestEpub(
        files: {
          'Text/front.xhtml': '''<html><body>
            <section epub:type="dedication">
              <h1 style="text-align: center">Dedication</h1>
              <p style="text-align: center; font-style: italic">For the quiet reader<br/>on rainy afternoons</p>
            </section>
          </body></html>''',
          'Text/preface.xhtml': '''<html><body>
            <section epub:type="preface">
              <h2>Preface</h2>
              <p><em>Written in winter</em></p>
            </section>
          </body></html>''',
        },
        spineHrefs: ['Text/front.xhtml', 'Text/preface.xhtml'],
      );

      final tmp = Directory.systemTemp.createTempSync('epub_pres_legacy_');
      addTearDown(() => deleteTempDirBestEffort(tmp));
      final epubFile = File('${tmp.path}/book.epub')..writeAsBytesSync(epubBytes);
      final imported = await const EPUBImporter().importBook(epubFile);

      // Legacy stored `s0` has the same ID but different text/paragraph layout
      // (e.g., imported by an older parser); `s1` matches verbatim.
      final legacySegments = [
        TextSegment(
          id: imported.segments[0].id,
          title: 'Dedication',
          text: 'Legacy prepended title\n\nFor the quiet reader on rainy afternoons',
        ),
        imported.segments[1],
      ];

      final presentation = extractEpubReaderPresentationFromBytes(
        epubBytes,
        storedSegments: legacySegments,
      );
      expect(presentation.containsKey('s0'), isFalse);
      expect(
        presentation['s1'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true),
            1: ReaderParagraphPresentation(isItalic: true),
          },
        ),
      );

      // Duplicate IDs in storedSegments are treated as ambiguous and skipped.
      final duplicateIdPresentation = extractEpubReaderPresentationFromBytes(
        epubBytes,
        storedSegments: [imported.segments[1], imported.segments[1]],
      );
      expect(duplicateIdPresentation, isEmpty);
    });

    test('supports legacy EPUB 2 front matter without landmarks/guide and falls back cleanly when file missing', () async {
      final epubBytes = _buildTestEpub(
        files: {
          'titlepage.xhtml': '''<html><body>
            <center><h1>THE GREAT TALE</h1></center>
            <p style="text-align: center; font-style: italic">First Edition<br/>London 1901</p>
          </body></html>''',
          'ch1.xhtml': '<html><body><h1>Chapter 1</h1><p>It began on a quiet morning.</p></body></html>',
        },
        spineHrefs: ['titlepage.xhtml', 'ch1.xhtml'],
      );
      final tmp = Directory.systemTemp.createTempSync('epub_pres_ep2_');
      addTearDown(() => deleteTempDirBestEffort(tmp));
      final epubFile = File('${tmp.path}/book.epub')..writeAsBytesSync(epubBytes);

      final imported = await const EPUBImporter().importBook(epubFile);
      final pres = await extractEpubReaderPresentation(epubFile);

      // Even without EPUB 3 landmarks, segment 0 titled "Title Page" (or via
      // OPF guide) resolves as frontMatter and applies its publisher hints.
      final titleSeg = imported.segments[0];
      final frontSeg = TextSegment(
        id: titleSeg.id,
        title: 'Title Page',
        text: titleSeg.text,
      );
      final opening = resolveChapterOpening(
        segments: [frontSeg, imported.segments[1]],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(frontSeg.text),
        bookTitle: imported.title,
        bookAuthor: imported.author,
        readerPresentation: pres,
      );
      expect(opening.kind, ReaderSegmentKind.frontMatter);
      expect(
        opening.presentationForParagraph(0),
        const ReaderParagraphPresentation(isHeading: true, isCentered: true),
      );
      expect(
        opening.presentationForParagraph(1),
        const ReaderParagraphPresentation(
          isItalic: true,
          isCentered: true,
          lineBreakOffsets: [13],
        ),
      );

      // Missing or corrupt EPUB files degrade gracefully to empty map.
      expect(
        await extractEpubReaderPresentation(File('${tmp.path}/missing.epub')),
        isEmpty,
      );
      final badFile = File('${tmp.path}/bad.epub')..writeAsStringSync('not a zip');
      expect(await extractEpubReaderPresentation(badFile), isEmpty);
    });
  });

  group('ParagraphTypography front-matter presentation & offset parity', () {
    test('applies heading, italic, centered, and 1:1 <br> substitution without shifting UTF-16 offsets', () {
      const baseStyle = TextStyle(fontSize: 18, height: 1.5);
      const source = 'À mon cher ami';
      final typo = ParagraphTypography(
        source,
        style: baseStyle,
        justify: true, // centered front matter overrides justify
        indent: false,
        dropCap: false,
        presentation: const ReaderParagraphPresentation(
          isHeading: true,
          isItalic: true,
          isCentered: true,
          lineBreakOffsets: [5],
        ),
      );

      expect(typo.style.fontSize, 27.0); // 18 * 1.5
      expect(typo.style.fontStyle, FontStyle.italic);
      expect(typo.textAlign, TextAlign.center);
      expect(typo.displayText, 'À mon\ncher ami');
      expect(typo.displayText.length, source.length);
      expect(typo.isIdentityMapping, isTrue);
      expect(typo.sourceToDisplayStart(6), 6); // 'cher' starts at exact index 6
      expect(typo.displayToSource(6), 6);
      // Copying across the rendered line break returns clean original source text.
      expect(typo.copySourceTextForDisplayRange(0, source.length), source);
      expect(typo.copySourceTextForDisplayRange(6, 10), 'cher');
    });

    test('projects lineBreakOffsets accurately across split chunks', () {
      const pres = ReaderParagraphPresentation(
        isCentered: true,
        lineBreakOffsets: [5, 14, 25],
      );
      expect(pres.lineBreakOffsetsForChunk(0, 12), [5]);
      expect(pres.lineBreakOffsetsForChunk(10, 10), [4]);
      expect(pres.lineBreakOffsetsForChunk(20, 10), [5]);
    });
  });

  group('ReaderScreen front-matter rendering & measurement parity (paginated and scroll)', () {
    late Directory tempDir;
    late LibraryStore store;
    late _StubPlayer player;
    late ReaderSettings savedSettings;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('echoleaf_fm_widget_');
      store = LibraryStore(storage: LibraryStorage(root: tempDir));
      player = _StubPlayer();
      savedSettings = activeReaderSettings.value;
    });

    tearDown(() async {
      activeReaderSettings.value = savedSettings;
      store.dispose();
      await player.dispose();
      if (tempDir.existsSync()) {
        await deleteTempDirBestEffort(tempDir);
      }
    });

    Future<StoredBook> installFixtureBook({required bool includeEpubFile}) async {
      final epubBytes = _buildTestEpub(
        files: {
          'front.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <section epub:type="dedication">
    <h1 style="text-align: center">Dedication</h1>
    <p align="center"><i>For the quiet reader<br/>on rainy afternoons</i></p>
    <p>Published in London, 1924.</p>
  </section>
</body>
</html>''',
          'ch1.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <section epub:type="bodymatter">
    <h1>Chapter 1</h1>
    <p>The train pulled out of the station at dawn.</p>
  </section>
</body>
</html>''',
          'Navigation/nav.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops">
<body>
  <nav epub:type="toc"><ol>
    <li><a href="../front.xhtml">Dedication</a></li>
    <li><a href="../ch1.xhtml">Chapter 1</a></li>
  </ol></nav>
  <nav epub:type="landmarks"><ol>
    <li><a href="../front.xhtml" epub:type="dedication">Dedication</a></li>
    <li><a href="../ch1.xhtml" epub:type="bodymatter">Chapter 1</a></li>
  </ol></nav>
</body>
</html>''',
        },
        spineHrefs: ['front.xhtml', 'ch1.xhtml'],
        extraManifest:
            '<item id="nav" href="Navigation/nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>',
      );

      final tmpEpub = File('${tempDir.path}/src.epub')..writeAsBytesSync(epubBytes);
      final imported = await const EPUBImporter().importBook(tmpEpub);
      final book = StoredBook(
        id: 'fm-book-1',
        title: imported.title,
        author: imported.author,
        segments: imported.segments,
        addedAt: DateTime.utc(2026),
        currentSegmentIndex: 0,
      );
      await store.storage.save(book);
      if (includeEpubFile) {
        final dir = await store.storage.bookDir(book.id);
        File('${dir.path}/book.epub').writeAsBytesSync(epubBytes);
      }
      await store.load();
      return store.books.single;
    }

    testWidgets('paginated and scroll modes render publisher front-matter styles from book.epub with zero overflow and intact annotations', (tester) async {
      const phoneSize = Size(412, 915);
      await tester.binding.setSurfaceSize(phoneSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final book = await tester.runAsync(() => installFixtureBook(includeEpubFile: true));
      expect(book, isNotNull);

      // Attach a bookmark and a range highlight on the dedication paragraph
      // using exact source UTF-16 offsets ("rainy" starts at index 24 in
      // "For the quiet reader on rainy afternoons").
      final dedPara = splitSegmentParagraphsWithOffsets(book!.segments[0].text)[1].text;
      final rainyStart = dedPara.indexOf('rainy');
      expect(rainyStart, 24);
      final annotations = AnnotationStore(storage: store.storage, book: book);
      await tester.runAsync(() async {
        await annotations.add(Annotation(
          id: 'bm-ded',
          segmentId: book.segments[0].id,
          paragraphIndex: 1,
          kind: AnnotationKind.bookmark,
          quote: dedPara,
          createdAt: DateTime.utc(2026),
        ));
        await annotations.add(Annotation(
          id: 'hl-rainy',
          segmentId: book.segments[0].id,
          paragraphIndex: 1,
          kind: AnnotationKind.highlight,
          color: HighlightColor.amber,
          quote: 'rainy',
          quoteStart: rainyStart,
          quoteEnd: rainyStart + 5,
          createdAt: DateTime.utc(2026),
        ));
      });

      activeReaderSettings.value = const ReaderSettings(
        size: 18.0,
        scroll: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              annotationStore: annotations,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      // Let Isolate.run EPUB presentation extraction complete.
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();

      final selectableList =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(selectableList.length, 3);

      // Paragraph 0: centered heading at 1.5x body size (27 pt).
      expect(selectableList[0].textSpan!.toPlainText(), 'Dedication');
      expect(selectableList[0].textAlign, TextAlign.center);
      expect(selectableList[0].style!.fontSize, 27.0);

      // Paragraph 1: centered, italic, with <br/> rendered as '\n' and exact
      // range highlight on "rainy" + bookmark icon preserved!
      expect(
        selectableList[1].textSpan!.toPlainText(),
        'For the quiet reader\non rainy afternoons',
      );
      expect(selectableList[1].textAlign, TextAlign.center);
      expect(selectableList[1].style!.fontStyle, FontStyle.italic);
      expect(
        find.byKey(const ValueKey<String>('paragraph-bookmark-mark')),
        findsOneWidget,
      );

      // Verify the range highlight painted on the exact word "rainy".
      final highlightedRuns = <String>[];
      void collectHighlighted(InlineSpan span) {
        if (span is TextSpan) {
          if (span.style?.backgroundColor == HighlightColor.amber.fill &&
              span.text != null) {
            highlightedRuns.add(span.text!);
          }
          span.children?.forEach(collectHighlighted);
        }
      }
      collectHighlighted(selectableList[1].textSpan!);
      expect(highlightedRuns.join(), 'rainy');

      // Zero vertical overflow in paginated mode (measurement == rendering).
      final scrollFinder = find.byType(SingleChildScrollView);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: scrollFinder, matching: find.byType(Scrollable)).first,
      );
      expect(scrollable.position.maxScrollExtent, 0.0);

      // Switch to scroll mode: identical publisher front-matter styling renders.
      activeReaderSettings.value = activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();
      final scrollSelectables =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(scrollSelectables.length, 3);
      expect(scrollSelectables[0].textAlign, TextAlign.center);
      expect(scrollSelectables[0].style!.fontSize, 27.0);
      expect(
        scrollSelectables[1].textSpan!.toPlainText(),
        'For the quiet reader\non rainy afternoons',
      );
      expect(scrollSelectables[1].style!.fontStyle, FontStyle.italic);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('falls back cleanly to plain front matter when book.epub is absent', (tester) async {
      const phoneSize = Size(412, 915);
      await tester.binding.setSurfaceSize(phoneSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final book = await tester.runAsync(() => installFixtureBook(includeEpubFile: false));
      activeReaderSettings.value = const ReaderSettings(
        size: 18.0,
        scroll: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book!,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final selectableList =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(selectableList.length, 3);
      expect(selectableList[0].style!.fontSize, 18.0);
      expect(selectableList[0].textAlign, TextAlign.start);
      expect(
        selectableList[1].textSpan!.toPlainText(),
        'For the quiet reader on rainy afternoons',
      );

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('ignores stale book.epub hints when legacy stored segment text differs', (tester) async {
      const phoneSize = Size(412, 915);
      await tester.binding.setSurfaceSize(phoneSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final epubBytes = _buildTestEpub(
        files: {
          'Text/dedication.xhtml': '''<html><body>
            <section epub:type="dedication">
              <h1 style="text-align: center">Dedication</h1>
              <p style="text-align: center; font-style: italic">For the quiet reader<br/>on rainy afternoons</p>
            </section>
          </body></html>''',
          'Text/ch1.xhtml':
              '<html><body><h1>Chapter 1</h1><p>Morning light fell across the floor.</p></body></html>',
        },
        spineHrefs: ['Text/dedication.xhtml', 'Text/ch1.xhtml'],
      );

      final legacyBook = await tester.runAsync(() async {
        final book = StoredBook(
          id: 'legacy-mismatch-book',
          title: 'Test Novel',
          author: 'Jane Author',
          segments: const [
            TextSegment(
              id: 's0',
              title: 'Dedication',
              // Same ID `s0`, but legacy text shifted/altered compared to
              // current scanner output so `lineBreakOffsets` and paragraph
              // indexes from `book.epub` must NOT be applied.
              text: 'Old Title\n\nFor the quiet reader on rainy afternoons',
            ),
            TextSegment(
              id: 's1',
              title: 'Chapter 1',
              text: 'Chapter 1\n\nMorning light fell across the floor.',
            ),
          ],
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 0,
        );
        await store.storage.save(book);
        final dir = await store.storage.bookDir(book.id);
        File('${dir.path}/book.epub').writeAsBytesSync(epubBytes);
        await store.load();
        return store.books.single;
      });

      activeReaderSettings.value = const ReaderSettings(
        size: 18.0,
        scroll: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: legacyBook!,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();

      final selectableList =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(selectableList.length, 2);
      // Plain fallback: no heading scale, no center align, no italic, no `<br>`
      // substitution from the mismatched scan.
      expect(selectableList[0].textSpan!.toPlainText(), 'Old Title');
      expect(selectableList[0].style!.fontSize, 18.0);
      expect(selectableList[0].textAlign, TextAlign.start);
      expect(
        selectableList[1].textSpan!.toPlainText(),
        'For the quiet reader on rainy afternoons',
      );
      expect(selectableList[1].style!.fontStyle, isNot(FontStyle.italic));
      expect(selectableList[1].textAlign, TextAlign.start);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('async presentation load survives audio-only StoredBook replacement', (tester) async {
      const phoneSize = Size(412, 915);
      await tester.binding.setSurfaceSize(phoneSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final gatedDir = Directory.systemTemp.createTempSync('reader_pres_gated_');
      addTearDown(() => deleteTempDirBestEffort(gatedDir));
      final gatedStorage = _GatedLibraryStorage(root: gatedDir);
      final gatedStore = _PendingAudioLibraryStore(storage: gatedStorage);
      addTearDown(gatedStore.dispose);

      final epubBytes = _buildTestEpub(
        files: {
          'Text/dedication.xhtml': '''<html><body>
            <section epub:type="dedication">
              <h1 style="text-align: center">Dedication</h1>
              <p style="text-align: center; font-style: italic">For the quiet reader<br/>on rainy afternoons</p>
            </section>
          </body></html>''',
          'Text/ch1.xhtml':
              '<html><body><h1>Chapter 1</h1><p>Morning light fell across the floor.</p></body></html>',
        },
        spineHrefs: ['Text/dedication.xhtml', 'Text/ch1.xhtml'],
      );

      final initialBook = await tester.runAsync(() async {
        final tmpEpub = File('${gatedDir.path}/src.epub')..writeAsBytesSync(epubBytes);
        final imported = await const EPUBImporter().importBook(tmpEpub);
        final book = StoredBook(
          id: 'audio-race-book',
          title: imported.title,
          author: imported.author,
          segments: imported.segments,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 0,
        );
        await gatedStorage.save(book);
        final dir = await gatedStorage.bookDir(book.id);
        File('${dir.path}/book.epub').writeAsBytesSync(epubBytes);
        await gatedStore.load();
        return gatedStore.books.single;
      });

      // Audio-only replacement: new StoredBook instance with updated audioPath
      // but the exact same `id` and identical `segments` list reference.
      final audioUpdatedBook = initialBook!.copyWith(
        audioPath: '${gatedDir.path}/audiobook.m4b',
      );
      expect(identical(audioUpdatedBook, initialBook), isFalse);
      expect(identical(audioUpdatedBook.segments, initialBook.segments), isTrue);

      final audioPending = Completer<void>();
      final presentationGate = Completer<void>();
      gatedStore.setPendingAudioOp(initialBook.id, audioPending.future);
      gatedStorage.bookDirGate = presentationGate;

      activeReaderSettings.value = const ReaderSettings(
        size: 18.0,
        scroll: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: gatedStore,
              book: initialBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.pump();

      // Complete the pending audio operation BEFORE the in-flight presentation
      // load finishes so `_book` is replaced with `audioUpdatedBook`.
      gatedStore.setLatestBook(audioUpdatedBook);
      audioPending.complete();
      await tester.pump();
      await tester.pump();

      // Now let `_loadReaderPresentation()` proceed and complete.
      presentationGate.complete();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();

      final selectableList =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(selectableList.length, 2);
      expect(selectableList[0].textSpan!.toPlainText(), 'Dedication');
      expect(selectableList[0].textAlign, TextAlign.center);
      expect(selectableList[0].style!.fontSize, 27.0);
      expect(
        selectableList[1].textSpan!.toPlainText(),
        'For the quiet reader\non rainy afternoons',
      );
      expect(selectableList[1].textAlign, TextAlign.center);
      expect(selectableList[1].style!.fontStyle, FontStyle.italic);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    test('matches sorted <br> offsets accurately across many interleaved blocks', () {
      final buf = StringBuffer('<html><body><section epub:type="frontmatter">');
      for (var i = 0; i < 12; i++) {
        if (i % 3 == 0) {
          buf.writeln('<p>Plain paragraph number $i without breaks.</p>');
        } else if (i % 3 == 1) {
          buf.writeln('<p>Block $i first<br/>Block $i second</p>');
        } else {
          buf.writeln('<p>Verse $i one<br/>Verse $i two<br/>Verse $i three</p>');
        }
      }
      buf.writeln('</section></body></html>');

      final epubBytes = _buildTestEpub(
        files: {'Text/front.xhtml': buf.toString()},
        spineHrefs: ['Text/front.xhtml'],
      );

      final pres = extractEpubReaderPresentationFromBytes(epubBytes)['s0']!;
      expect(pres.kind, ReaderSectionKind.frontMatter);
      for (var i = 0; i < 12; i++) {
        if (i % 3 == 0) {
          expect(pres.paragraphs.containsKey(i), isFalse);
        } else if (i % 3 == 1) {
          final firstLen = 'Block $i first'.length;
          expect(pres.paragraphs[i]?.lineBreakOffsets, [firstLen]);
        } else {
          final firstLen = 'Verse $i one'.length;
          final secondEnd = firstLen + 1 + 'Verse $i two'.length;
          expect(pres.paragraphs[i]?.lineBreakOffsets, [firstLen, secondEnd]);
        }
      }
    });

    test('extracts publisher hints for explicit prologue, epilogue, appendix, and backmatter while child chapter stays body', () {
      final epubBytes = _buildTestEpub(
        files: {
          'Text/prologue.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="prologue">
              <h2 style="text-align: center">Prologue</h2>
              <p style="text-align: center; font-style: italic">Before the first bell<br/>in winter</p>
              <p>Rain fell steadily against the narrow windowpanes.</p>
            </section>
          </body></html>''',
          'Text/epilogue.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="epilogue">
              <h2>Epilogue</h2>
              <p><em>Years later the harbor fell quiet.</em></p>
            </section>
          </body></html>''',
          'Text/appendix.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="appendix">
              <h2>Appendix</h2>
              <p align="center">1899–1904</p>
            </section>
          </body></html>''',
          'Text/colophon.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="backmatter">
              <h2 style="text-align: center">Colophon</h2>
              <p style="text-align: center; font-style: italic">Set in Literata<br/>Bound in cloth</p>
            </section>
          </body></html>''',
          'Text/wrapped_chapter.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body epub:type="backmatter">
            <section epub:type="chapter">
              <h1>Bonus Chapter</h1>
              <p>The lantern flickered once across the stone corridor.</p>
            </section>
          </body></html>''',
        },
        spineHrefs: [
          'Text/prologue.xhtml',
          'Text/epilogue.xhtml',
          'Text/appendix.xhtml',
          'Text/colophon.xhtml',
          'Text/wrapped_chapter.xhtml',
        ],
      );

      final pres = extractEpubReaderPresentationFromBytes(epubBytes);

      expect(
        pres['s0'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true, isCentered: true),
            1: ReaderParagraphPresentation(
              isItalic: true,
              isCentered: true,
              lineBreakOffsets: [21],
            ),
          },
        ),
      );
      expect(
        pres['s1'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true),
            1: ReaderParagraphPresentation(isItalic: true),
          },
        ),
      );
      expect(
        pres['s2'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true),
            1: ReaderParagraphPresentation(isCentered: true),
          },
        ),
      );
      expect(
        pres['s3'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {
            0: ReaderParagraphPresentation(isHeading: true, isCentered: true),
            1: ReaderParagraphPresentation(
              isItalic: true,
              isCentered: true,
              lineBreakOffsets: [15],
            ),
          },
        ),
      );
      // More-specific child chapter inside a backmatter wrapper stays body.
      expect(
        pres['s4'],
        const ReaderSectionPresentation(
          kind: ReaderSectionKind.body,
          hasDeclaredKind: true,
          language: 'en-GB',
          paragraphs: {},
        ),
      );
    });

    testWidgets('declared prologue and backmatter colophon preserve publisher markup and styled-row indent gaps in paginated and scroll modes', (tester) async {
      const phoneSize = Size(412, 915);
      await tester.binding.setSurfaceSize(phoneSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final epubBytes = _buildTestEpub(
        files: {
          'Text/prologue.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="prologue">
              <h2 style="text-align: center">Prologue</h2>
              <p style="text-align: center; font-style: italic">Before the first bell<br/>in winter</p>
              <p>Rain fell steadily against the narrow windowpanes of the old house through the long evening.</p>
              <p>Nobody spoke until the clock on the mantle struck twelve and the embers sank low in the grate.</p>
            </section>
          </body></html>''',
          'Text/colophon.xhtml': '''<html xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <section epub:type="backmatter">
              <h2 style="text-align: center">Colophon</h2>
              <p style="text-align: center; font-style: italic">Typeset in Literata<br/>Bound in cloth.</p>
            </section>
          </body></html>''',
        },
        spineHrefs: ['Text/prologue.xhtml', 'Text/colophon.xhtml'],
      );

      final book = await tester.runAsync(() async {
        final tmpEpub = File('${tempDir.path}/narrative.epub')
          ..writeAsBytesSync(epubBytes);
        final imported = await const EPUBImporter().importBook(tmpEpub);
        final stored = StoredBook(
          id: 'narrative-prologue-book',
          title: imported.title,
          author: imported.author,
          segments: imported.segments,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 0,
        );
        await store.storage.save(stored);
        final dir = await store.storage.bookDir(stored.id);
        File('${dir.path}/book.epub').writeAsBytesSync(epubBytes);
        await store.load();
        return store.books.single;
      });

      activeReaderSettings.value = const ReaderSettings(
        size: 18.0,
        justify: true,
        indent: true,
        dropCap: true,
        scroll: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book!,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();

      void assertPrologueRendering() {
        final selectables =
            tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
        expect(selectables.length, 4);

        // Paragraph 0: explicit centered heading (27pt, not justified, no indent).
        expect(selectables[0].textSpan!.toPlainText(), 'Prologue');
        expect(selectables[0].style!.fontSize, 27.0);
        expect(selectables[0].textAlign, TextAlign.center);

        // Paragraph 1: explicit centered italic epigraph with `<br/>` preserved.
        expect(
          selectables[1].textSpan!.toPlainText(),
          'Before the first bell\nin winter',
        );
        expect(selectables[1].textAlign, TextAlign.center);
        expect(selectables[1].style!.fontStyle, FontStyle.italic);

        // Paragraph 2 & 3: ordinary unstyled prose retain Aa justify + indent
        // and keep drop caps off (drop caps stay tied to chapter openings).
        expect(selectables[2].textAlign, TextAlign.justify);
        expect(selectables[2].textSpan!.toPlainText().startsWith('\u00A0'), isTrue);
        final p2Children = selectables[2].textSpan!.children ?? const [];
        expect(
          p2Children.any((s) => s is TextSpan && (s.style?.fontSize ?? 0) > 30),
          isFalse,
        );
        expect(selectables[3].textAlign, TextAlign.justify);
        expect(selectables[3].textSpan!.toPlainText().startsWith('\u00A0'), isTrue);

        // Check actual visual gaps between rows: 9.0px (0.5em) after styled
        // rows 0 & 1, 0.0px between ordinary prose rows 2 & 3.
        final rects = [
          for (var i = 0; i < 4; i++)
            tester.getRect(find.byType(SelectableText).at(i)),
        ];
        expect(rects[1].top - rects[0].bottom, closeTo(9.0, 0.5));
        expect(rects[2].top - rects[1].bottom, closeTo(9.0, 0.5));
        expect(rects[3].top - rects[2].bottom, closeTo(0.0, 0.5));

        // Verify the last row on the page/segment carries zero trailing bottom padding.
        final lastSelectable = find.byType(SelectableText).at(3);
        final lastRowPadding = tester.widget<Padding>(
          find
              .ancestor(of: lastSelectable, matching: find.byType(Padding))
              .first,
        );
        expect((lastRowPadding.padding as EdgeInsets).bottom, 0.0);
      }

      // Paginated mode: zero vertical overflow + exact spacing parity.
      assertPrologueRendering();
      final scrollFinder = find.byType(SingleChildScrollView);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: scrollFinder, matching: find.byType(Scrollable)).first,
      );
      expect(scrollable.position.maxScrollExtent, 0.0);

      // Scroll mode: identical prologue styling and styled-row spacing parity.
      activeReaderSettings.value = activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();
      assertPrologueRendering();

      await tester.pumpWidget(const SizedBox.shrink());

      // Now open directly on the declared backmatter colophon segment: verifies
      // centered heading + centered italic `<br>` survive without a CHAPTER kicker.
      final colophonBook = await tester.runAsync(() async {
        final updated = book.copyWith(currentSegmentIndex: 1);
        await store.storage.save(updated);
        await store.load();
        return store.books.single;
      });
      activeReaderSettings.value = activeReaderSettings.value.copyWith(scroll: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: MediaQuery(
            data: const MediaQueryData(size: phoneSize),
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: colophonBook!,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
      await tester.pumpAndSettle();

      final colSelectables =
          tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();
      expect(colSelectables.length, 2);
      expect(colSelectables[0].textSpan!.toPlainText(), 'Colophon');
      expect(colSelectables[0].style!.fontSize, 27.0);
      expect(colSelectables[0].textAlign, TextAlign.center);
      expect(
        colSelectables[1].textSpan!.toPlainText(),
        'Typeset in Literata\nBound in cloth.',
      );
      expect(colSelectables[1].textAlign, TextAlign.center);
      expect(colSelectables[1].style!.fontStyle, FontStyle.italic);
      expect(find.textContaining('CHAPTER'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
