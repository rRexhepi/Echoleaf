import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../alignment/alignment_types.dart';
import '../reader/paginator.dart';
import 'ebook_importer.dart';

/// Best-effort publisher section classification extracted locally from an EPUB
/// archive. Mirrors Apple's `ReaderSectionPresentation.Kind` in
/// `InkAndEchoCore/Sources/InkAndEchoCore/Import/EPUBReaderPresentation.swift`.
enum ReaderSectionKind { cover, frontMatter, body }

/// Best-effort per-paragraph publisher styling hints for front matter.
///
/// Never alters persisted `TextSegment` source text, word offsets, or
/// alignment JSON; `lineBreakOffsets` records exact UTF-16 offsets of ASCII
/// space (`0x20`) characters in the normalized paragraph that can be rendered
/// as line breaks (`\n`) with 1:1 UTF-16 length preservation.
class ReaderParagraphPresentation {
  final bool isHeading;
  final bool isItalic;
  final bool isCentered;

  /// Sorted UTF-16 positions of spaces inside the normalized source paragraph
  /// (`splitSegmentParagraphsWithOffsets(segment.text)[paragraphIndex].text`)
  /// where the publisher had a `<br>` element.
  final List<int> lineBreakOffsets;

  const ReaderParagraphPresentation({
    this.isHeading = false,
    this.isItalic = false,
    this.isCentered = false,
    this.lineBreakOffsets = const [],
  });

  bool get isEmpty =>
      !isHeading && !isItalic && !isCentered && lineBreakOffsets.isEmpty;

  /// Projects paragraph-relative [lineBreakOffsets] into chunk-local UTF-16
  /// coordinates for a chunk spanning `[chunkCharOffset, chunkCharOffset + chunkLength)`.
  List<int> lineBreakOffsetsForChunk(int chunkCharOffset, int chunkLength) {
    if (lineBreakOffsets.isEmpty || chunkLength <= 1) return const [];
    final chunkEnd = chunkCharOffset + chunkLength;
    List<int>? local;
    for (final offset in lineBreakOffsets) {
      if (offset <= chunkCharOffset) continue;
      if (offset >= chunkEnd - 1) break;
      (local ??= <int>[]).add(offset - chunkCharOffset);
    }
    return local ?? const [];
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ReaderParagraphPresentation) return false;
    if (other.isHeading != isHeading ||
        other.isItalic != isItalic ||
        other.isCentered != isCentered ||
        other.lineBreakOffsets.length != lineBreakOffsets.length) {
      return false;
    }
    for (var i = 0; i < lineBreakOffsets.length; i++) {
      if (other.lineBreakOffsets[i] != lineBreakOffsets[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        isHeading,
        isItalic,
        isCentered,
        Object.hashAll(lineBreakOffsets),
      );

  @override
  String toString() =>
      'ReaderParagraphPresentation(isHeading: $isHeading, isItalic: $isItalic, '
      'isCentered: $isCentered, lineBreakOffsets: $lineBreakOffsets)';
}

/// Best-effort presentation metadata for one EPUB `TextSegment`.
class ReaderSectionPresentation {
  final ReaderSectionKind kind;

  /// Whether [kind] came from explicit EPUB metadata (`epub:type`, DPUB-ARIA
  /// `role`, `<nav epub:type="landmarks">`, or OPF `<guide>`) rather than
  /// defaulting to [ReaderSectionKind.body].
  final bool hasDeclaredKind;

  final String? language;

  /// Keyed by 0-based paragraph index in
  /// `splitSegmentParagraphsWithOffsets(segment.text)`.
  final Map<int, ReaderParagraphPresentation> paragraphs;

  const ReaderSectionPresentation({
    required this.kind,
    this.hasDeclaredKind = false,
    this.language,
    this.paragraphs = const {},
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ReaderSectionPresentation) return false;
    if (other.kind != kind ||
        other.hasDeclaredKind != hasDeclaredKind ||
        other.language != language ||
        other.paragraphs.length != paragraphs.length) {
      return false;
    }
    for (final entry in paragraphs.entries) {
      if (other.paragraphs[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        kind,
        hasDeclaredKind,
        language,
        Object.hashAllUnordered(
          paragraphs.entries.map((e) => Object.hash(e.key, e.value)),
        ),
      );

  @override
  String toString() =>
      'ReaderSectionPresentation(kind: $kind, hasDeclaredKind: $hasDeclaredKind, '
      'language: $language, paragraphs: $paragraphs)';
}

/// Best-effort local read-only scan of an existing `book.epub` file on disk.
/// Runs off the UI isolate via [Isolate.run]. Returns an empty map if the file
/// is missing, corrupt, DRM-encrypted, or not an EPUB.
///
/// When [storedSegments] is provided, hints are emitted only for segments whose
/// ID is unique in both [storedSegments] and the scanned archive and whose
/// exact `text` matches the scanner's reconstructed [TextSegment.text], so
/// stale scan hints can never apply paragraph indexes or `<br>` offsets to
/// legacy stored segment text.
Future<Map<String, ReaderSectionPresentation>> extractEpubReaderPresentation(
  File epubFile, {
  List<TextSegment>? storedSegments,
}) async {
  if (!epubFile.existsSync()) return const {};
  final expectedTextById = storedSegments == null
      ? null
      : _uniqueSegmentTextById(storedSegments);
  try {
    final path = epubFile.path;
    return await Isolate.run(() {
      final f = File(path);
      if (!f.existsSync()) return const <String, ReaderSectionPresentation>{};
      final bytes = f.readAsBytesSync();
      return _extractEpubReaderPresentationFromBytes(
        bytes,
        expectedTextById: expectedTextById,
      );
    });
  } catch (_) {
    return const {};
  }
}

/// Pure in-memory counterpart of [extractEpubReaderPresentation] for unit
/// testing and isolate execution.
///
/// Reuses [scanEpubArchiveForPresentation] (`EPUBImporter`'s ZIP, DRM, OPF,
/// TOC, and spine-splitting logic) so `TextSegment` IDs and segment text stay
/// 100% identical to persisted books. When [storedSegments] is provided,
/// reconstructed `TextSegment`s are matched by unique ID and exact `text`.
///
/// Supported publisher markup (matching Apple's `EPUBReaderPresentation.swift`):
/// - Landmarks: EPUB 3 `<nav epub:type="landmarks">`, OPF `<guide>`, `epub:type`,
///   and DPUB-ARIA `role="doc-..."`.
/// - Front-matter paragraph hints (exact single-occurrence normalized matches):
///   - Headings: `<h1>`..`<h6>`
///   - Italic: `<em>`, `<i>`, inline `style="font-style: italic|oblique|normal"`
///   - Centered: `<center>`, `align="center"`, inline `style="text-align: center|..."`
///   - Line breaks: `<br>` inside a matched block when splitting on `<br>`
///     reconstructs the normalized paragraph 1:1.
///
/// Unsupported publisher CSS (intentionally out of scope):
/// - External `.css` stylesheets and embedded `<style>` selector/class rules
/// - Mixed partial-paragraph inline italics/bold/spans
/// - Custom font families, colors, borders, margins, floats, and tables
Map<String, ReaderSectionPresentation> extractEpubReaderPresentationFromBytes(
  Uint8List bytes, {
  List<TextSegment>? storedSegments,
}) =>
    _extractEpubReaderPresentationFromBytes(
      bytes,
      expectedTextById: storedSegments == null
          ? null
          : _uniqueSegmentTextById(storedSegments),
    );

Map<String, String?> _uniqueSegmentTextById(List<TextSegment> segments) {
  final map = <String, String?>{};
  for (final seg in segments) {
    if (map.containsKey(seg.id)) {
      map[seg.id] = null;
    } else {
      map[seg.id] = seg.text;
    }
  }
  return map;
}

Map<String, ReaderSectionPresentation> _extractEpubReaderPresentationFromBytes(
  Uint8List bytes, {
  Map<String, String?>? expectedTextById,
}) {
  final parsed = scanEpubArchiveForPresentation(bytes);
  if (parsed == null) return const {};

  final landmarks = <_ReaderLandmark>[];
  if (parsed.navPath != null && parsed.navXhtml != null) {
    final navDir = _dirname(parsed.navPath!);
    for (final lm in _parseReaderLandmarks(parsed.navXhtml!)) {
      final resolvedHref = lm.href.isEmpty
          ? parsed.navPath!
          : _resolvePath(lm.href, navDir);
      landmarks.add(_ReaderLandmark(
        href: resolvedHref,
        fragment: lm.fragment,
        kind: lm.kind,
      ));
    }
  }

  final guideLandmarks = <_ReaderLandmark>[];
  for (final ref in parsed.guide) {
    final lm = _ReaderLandmark.fromRawHref(
      ref.href,
      readerSectionKindFromTypes(ref.type),
    );
    if (lm == null) continue;
    final resolvedHref = _resolvePath(lm.href, parsed.opfDir);
    guideLandmarks.add(_ReaderLandmark(
      href: resolvedHref,
      fragment: lm.fragment,
      kind: lm.kind,
    ));
  }

  final reconstructedIdCounts = <String, int>{};
  for (final doc in parsed.spineDocuments) {
    for (final span in doc.segments) {
      reconstructedIdCounts[span.segment.id] =
          (reconstructedIdCounts[span.segment.id] ?? 0) + 1;
    }
  }

  final result = <String, ReaderSectionPresentation>{};
  var segmentIndex = 0;
  for (final doc in parsed.spineDocuments) {
    final docLandmarks = <_ReaderLandmark>[
      for (final lm in landmarks)
        if (lm.href == doc.path) lm,
      for (final lm in guideLandmarks)
        if (lm.href == doc.path) lm,
    ];
    final readerDoc = _EPUBReaderDocument(
      xhtml: doc.xhtml,
      landmarks: docLandmarks,
      language: _readerLanguageTag(parsed.language),
    );
    for (final span in doc.segments) {
      final segId = span.segment.id;
      final currentIndex = segmentIndex++;
      if ((reconstructedIdCounts[segId] ?? 0) != 1) continue;
      if (expectedTextById != null) {
        final expectedText = expectedTextById[segId];
        if (expectedText == null || expectedText != span.segment.text) {
          continue;
        }
      }
      result[segId] = readerDoc.presentationForRange(
        span.xhtmlStart,
        span.xhtmlEnd,
        text: span.segment.text,
        segmentIndex: currentIndex,
      );
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// Landmarks, language tags, and markup scanning (Apple parity)
// ---------------------------------------------------------------------------

class _ReaderLandmark {
  final String href;
  final String? fragment;
  final ReaderSectionKind kind;

  const _ReaderLandmark({
    required this.href,
    required this.fragment,
    required this.kind,
  });

  static _ReaderLandmark? fromRawHref(String rawHref, ReaderSectionKind? kind) {
    if (kind == null) return null;
    final hashIdx = rawHref.indexOf('#');
    final rawPath = hashIdx < 0 ? rawHref : rawHref.substring(0, hashIdx);
    final rawFrag = hashIdx < 0 ? null : rawHref.substring(hashIdx + 1);
    final href = _localReaderHref(rawPath, allowsEmpty: true);
    if (href == null) return null;
    String? fragment;
    if (rawFrag != null && rawFrag.isNotEmpty) {
      try {
        fragment = Uri.decodeFull(rawFrag);
      } catch (_) {
        fragment = rawFrag;
      }
    }
    return _ReaderLandmark(href: href, fragment: fragment, kind: kind);
  }
}

const Set<String> _kSpecificFrontBackMatterTokens = {
  'titlepage',
  'title-page',
  'halftitlepage',
  'copyright-page',
  'dedication',
  'epigraph',
  'foreword',
  'preface',
  'acknowledgments',
  'acknowledgements',
  'toc',
  'prologue',
  'epilogue',
  'afterword',
  'appendix',
  'colophon',
  'glossary',
  'index',
  'bibliography',
  'endnotes',
  'imprint',
  'errata',
};

const Set<String> _kSpecificBodyTokens = {
  'chapter',
  'part',
};

const Set<String> _kContainerFrontBackMatterTokens = {
  'frontmatter',
  'backmatter',
};

const Set<String> _kContainerBodyTokens = {
  'bodymatter',
  'text',
};

final RegExp _kWsRe = RegExp(r'\s+');

/// Maps EPUB `epub:type`, OPF `<guide>` `type`, or stripped DPUB-ARIA `role`
/// tokens into a [ReaderSectionKind]. Specific front/back-matter tokens
/// (including `prologue`, `epilogue`, `appendix`, `colophon`, etc.) and
/// container `frontmatter`/`backmatter` resolve to
/// [ReaderSectionKind.frontMatter] so their explicit publisher markup is
/// extracted, while specific `chapter`/`part` declarations (including inside
/// a `backmatter` wrapper) stay [ReaderSectionKind.body].
ReaderSectionKind? readerSectionKindFromTypes(String types) {
  final trimmed = types.trim().toLowerCase();
  if (trimmed.isEmpty) return null;
  final tokens = trimmed.split(_kWsRe).toSet();
  if (tokens.contains('cover')) return ReaderSectionKind.cover;
  for (final t in tokens) {
    if (_kSpecificFrontBackMatterTokens.contains(t)) {
      return ReaderSectionKind.frontMatter;
    }
  }
  for (final t in tokens) {
    if (_kSpecificBodyTokens.contains(t)) {
      return ReaderSectionKind.body;
    }
  }
  for (final t in tokens) {
    if (_kContainerFrontBackMatterTokens.contains(t)) {
      return ReaderSectionKind.frontMatter;
    }
  }
  for (final t in tokens) {
    if (_kContainerBodyTokens.contains(t)) {
      return ReaderSectionKind.body;
    }
  }
  return null;
}

final RegExp _kLanguageTagRe = RegExp(
  r'^(?:[a-z]{2,3}(?:-[a-z]{3}){0,3}|[a-z]{4,8})(?:-[a-z]{4})?(?:-[a-z]{2}|-[0-9]{3})?(?:-[a-z0-9]{5,8}|-[0-9][a-z0-9]{3})*(?:-[a-wy-z0-9](?:-[a-z0-9]{2,8})+)*(?:-x(?:-[a-z0-9]{1,8})+)?$|^x(?:-[a-z0-9]{1,8})+$',
  caseSensitive: false,
);

String? _readerLanguageTag(String? raw) {
  final tag = raw?.trim();
  if (tag == null || tag.isEmpty || tag.length > 255) return null;
  return _kLanguageTagRe.hasMatch(tag) ? tag : null;
}

String? _localReaderHref(String raw, {bool allowsEmpty = false}) {
  final value = raw.trim();
  String decoded;
  try {
    decoded = Uri.decodeFull(value);
  } catch (_) {
    decoded = value;
  }
  if (!allowsEmpty && decoded.isEmpty) return null;
  if (decoded.startsWith('/') ||
      decoded.contains(':') ||
      decoded.contains('\\') ||
      decoded.contains('?') ||
      decoded.contains('#')) {
    return null;
  }
  return collapsePathSegments(decoded);
}

String _dirname(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? '' : path.substring(0, i);
}

String _resolvePath(String relative, String base) =>
    collapsePathSegments(base.isEmpty ? relative : '$base/$relative');

List<_ReaderLandmark> _parseReaderLandmarks(String xhtml) {
  final result = <_ReaderLandmark>[];
  var navDepth = 0;
  int? landmarksDepth;
  _scanReaderMarkup(xhtml, (tag, _, _) {
    if (tag == null) return;
    if (tag.name == 'nav') {
      if (tag.isClosing) {
        if (landmarksDepth == navDepth) landmarksDepth = null;
        navDepth = math.max(0, navDepth - 1);
      } else if (!tag.isEmpty) {
        navDepth += 1;
        if (landmarksDepth == null &&
            tag.types.toLowerCase().split(_kWsRe).contains('landmarks')) {
          landmarksDepth = navDepth;
        }
      }
    } else if (landmarksDepth != null && !tag.isClosing && tag.name == 'a') {
      final href = tag.attributes['href'];
      if (href != null) {
        final lm = _ReaderLandmark.fromRawHref(href, tag.kind);
        if (lm != null) result.add(lm);
      }
    }
  });
  return result;
}

class _Context {
  ReaderSectionKind? kind;
  String? language;
  bool isHeading;
  bool isItalic;
  bool isCentered;

  _Context({
    this.kind,
    this.language,
    this.isHeading = false,
    this.isItalic = false,
    this.isCentered = false,
  });

  _Context copy() => _Context(
        kind: kind,
        language: language,
        isHeading: isHeading,
        isItalic: isItalic,
        isCentered: isCentered,
      );
}

class _Frame {
  final String name;
  final int start;
  final _Context context;
  const _Frame({required this.name, required this.start, required this.context});
}

class _TextRun {
  final int start;
  final int end;
  final _Context context;
  const _TextRun({
    required this.start,
    required this.end,
    required this.context,
  });
}

class _SpanRange {
  final int start;
  final int end;
  const _SpanRange(this.start, this.end);
  int get length => end - start;
}

class _EPUBReaderDocument {
  static const Set<String> _headings = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};
  static const Set<String> _blocks = {
    'p',
    'div',
    'section',
    'blockquote',
    'li',
    'center',
  };

  final String xhtml;
  final ReaderSectionKind? _documentKind;
  String? _defaultLanguage;
  final List<_TextRun> _runs = [];
  final List<_SpanRange> _blockRanges = [];
  final List<_SpanRange> _breaks = [];

  _EPUBReaderDocument({
    required this.xhtml,
    required List<_ReaderLandmark> landmarks,
    String? language,
  })  : _documentKind = landmarks
            .where((l) => l.fragment == null)
            .map((l) => l.kind)
            .firstOrNull,
        _defaultLanguage = language {
    final anchorKinds = <String, ReaderSectionKind>{};
    for (final lm in landmarks) {
      final frag = lm.fragment;
      if (frag != null && !anchorKinds.containsKey(frag)) {
        anchorKinds[frag] = lm.kind;
      }
    }

    final base = _Context(kind: _documentKind, language: language);
    final stack = <_Frame>[];

    _scanReaderMarkup(xhtml, (tag, start, end) {
      final context = stack.isEmpty ? base : stack.last.context;
      if (tag == null) {
        if (xhtml.substring(start, end).trim().isNotEmpty) {
          _runs.add(_TextRun(start: start, end: end, context: context));
        }
        return;
      }
      if (tag.isClosing) {
        var index = -1;
        for (var i = stack.length - 1; i >= 0; i--) {
          if (stack[i].name == tag.name) {
            index = i;
            break;
          }
        }
        if (index < 0) return;
        final frame = stack[index];
        if (_headings.contains(tag.name) || _blocks.contains(tag.name)) {
          _blockRanges.add(_SpanRange(frame.start, end));
        }
        stack.removeRange(index, stack.length);
        return;
      }

      final attrs = tag.attributes;
      final id = attrs['id'] ?? attrs['xml:id'] ?? attrs['name'];
      final next = context.copy();
      next.kind =
          tag.kind ?? (id != null ? anchorKinds[id] : null) ?? context.kind;
      next.language = _readerLanguageTag(attrs['xml:lang']) ??
          _readerLanguageTag(attrs['lang']) ??
          context.language;
      if (tag.name == 'html' || tag.name == 'body') {
        _defaultLanguage = next.language;
      }
      next.isHeading = context.isHeading || _headings.contains(tag.name);
      next.isItalic =
          context.isItalic || tag.name == 'em' || tag.name == 'i';
      next.isCentered = context.isCentered || tag.name == 'center';
      final align = attrs['align'];
      if (align != null) {
        next.isCentered = align.trim().toLowerCase() == 'center';
      }
      final styleAttr = attrs['style'];
      if (styleAttr != null && styleAttr.isNotEmpty) {
        for (final decl in styleAttr.toLowerCase().split(';')) {
          final colon = decl.indexOf(':');
          if (colon <= 0) continue;
          final prop = decl.substring(0, colon).trim();
          final val = decl.substring(colon + 1).trim();
          if (prop == 'text-align') {
            if (val == 'center') {
              next.isCentered = true;
            } else if (val == 'left' ||
                val == 'right' ||
                val == 'justify' ||
                val == 'start' ||
                val == 'end') {
              next.isCentered = false;
            }
          } else if (prop == 'font-style') {
            if (val == 'italic' || val == 'oblique') {
              next.isItalic = true;
            } else if (val == 'normal') {
              next.isItalic = false;
            }
          }
        }
      }
      if (tag.name == 'br') {
        _breaks.add(_SpanRange(start, end));
      }
      if (!tag.isEmpty) {
        stack.add(_Frame(name: tag.name, start: start, context: next));
      }
    });
  }

  ReaderSectionPresentation presentationForRange(
    int rangeStart,
    int rangeEnd, {
    required String text,
    required int segmentIndex,
  }) {
    final sourceRuns = _textRunsIn(rangeStart, rangeEnd);
    final first = sourceRuns.isEmpty ? null : sourceRuns.first.context;

    final ReaderSectionKind? declaredKind;
    if (sourceRuns.isEmpty) {
      declaredKind = _documentKind;
    } else if (sourceRuns.every((r) => r.context.kind == first?.kind)) {
      declaredKind = first?.kind ?? _documentKind;
    } else {
      declaredKind = ReaderSectionKind.body;
    }

    final language = (sourceRuns.isNotEmpty &&
            sourceRuns.every((r) => r.context.language == first?.language))
        ? (first?.language ?? _defaultLanguage)
        : _defaultLanguage;

    final resolvedKind = declaredKind ?? ReaderSectionKind.body;
    // Extract front-matter paragraph hints when EPUB metadata declares front
    // matter, OR for short early segments with no explicit landmark so EPUB 2
    // front matter (e.g. title page / dedication / preface) still preserves
    // publisher styling when `resolveChapterOpening` classifies it as front
    // matter.
    final shouldExtractParagraphs =
        declaredKind == ReaderSectionKind.frontMatter ||
            (declaredKind == null && segmentIndex <= 5 && text.length <= 16000);

    return ReaderSectionPresentation(
      kind: resolvedKind,
      hasDeclaredKind: declaredKind != null,
      language: language,
      paragraphs: shouldExtractParagraphs
          ? _paragraphPresentation(rangeStart, rangeEnd, text)
          : const {},
    );
  }

  List<_TextRun> _textRunsIn(int rangeStart, int rangeEnd) {
    var lo = 0;
    var hi = _runs.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_runs[mid].end <= rangeStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final out = <_TextRun>[];
    for (var i = lo; i < _runs.length; i++) {
      if (_runs[i].start >= rangeEnd) break;
      out.add(_runs[i]);
    }
    return out;
  }

  List<_SpanRange> _breaksIn(int rangeStart, int rangeEnd) {
    if (_breaks.isEmpty) return const [];
    var lo = 0;
    var hi = _breaks.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_breaks[mid].start < rangeStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo >= _breaks.length || _breaks[lo].start >= rangeEnd) {
      return const [];
    }
    final out = <_SpanRange>[];
    for (var i = lo; i < _breaks.length; i++) {
      final br = _breaks[i];
      if (br.start >= rangeEnd) break;
      if (br.end <= rangeEnd) out.add(br);
    }
    return out;
  }

  Map<int, ReaderParagraphPresentation> _paragraphPresentation(
    int rangeStart,
    int rangeEnd,
    String text,
  ) {
    final paragraphs = splitSegmentParagraphsWithOffsets(text);
    if (paragraphs.isEmpty) return const {};

    // Identical repeated paragraphs cannot be mapped unambiguously by text
    // alone; keep default styling instead of applying it to the wrong row.
    final indicesByText = <String, List<int>>{};
    for (var i = 0; i < paragraphs.length; i++) {
      (indicesByText[paragraphs[i].text] ??= <int>[]).add(i);
    }

    final result = <int, ReaderParagraphPresentation>{};
    for (final block in _blockRanges) {
      final candStart = math.max(block.start, rangeStart);
      final candEnd = math.min(block.end, rangeEnd);
      if (candEnd <= candStart) continue;

      final sourceRuns = _textRunsIn(candStart, candEnd);
      if (sourceRuns.isEmpty) continue;

      final heading = sourceRuns.every((r) => r.context.isHeading);
      final italic = sourceRuns.every((r) => r.context.isItalic);
      final centered = sourceRuns.every((r) => r.context.isCentered);
      final innerBreaks = _breaksIn(candStart, candEnd);
      if (!(heading || italic || centered || innerBreaks.isNotEmpty)) {
        continue;
      }

      final normalized =
          splitSegmentParagraphs(stripHTML(xhtml.substring(candStart, candEnd)));
      if (normalized.length != 1) continue;
      final indices = indicesByText[normalized.first];
      if (indices == null || indices.length != 1) continue;

      final index = indices.first;
      final lineBreakOffsets = _matchingBreaks(
        innerBreaks,
        candStart,
        candEnd,
        paragraphs[index].text,
      );
      if (heading || italic || centered || lineBreakOffsets.isNotEmpty) {
        // Keep the innermost matching block (blocks close inner-first, and
        // inner elements already inherit outer container context).
        result.putIfAbsent(
          index,
          () => ReaderParagraphPresentation(
            isHeading: heading,
            isItalic: italic,
            isCentered: centered,
            lineBreakOffsets: lineBreakOffsets,
          ),
        );
      }
    }
    return result;
  }

  List<int> _matchingBreaks(
    List<_SpanRange> breaks,
    int rangeStart,
    int rangeEnd,
    String paragraph,
  ) {
    if (breaks.isEmpty) return const [];
    var start = rangeStart;
    final lines = <String>[];
    for (var i = 0; i <= breaks.length; i++) {
      final boundaryStart = i < breaks.length ? breaks[i].start : rangeEnd;
      final boundaryEnd = i < breaks.length ? breaks[i].end : rangeEnd;
      final source = xhtml.substring(start, boundaryStart);
      final parts = splitSegmentParagraphs(stripHTML(source));
      if (parts.length != 1) return const [];
      lines.add(parts.first);
      start = boundaryEnd;
    }
    if (lines.join(' ') != paragraph) return const [];
    var offset = -1;
    final offsets = <int>[];
    for (var i = 0; i < lines.length - 1; i++) {
      offset += lines[i].length + 1;
      offsets.add(offset);
    }
    return List<int>.unmodifiable(offsets);
  }
}

class _ReaderTag {
  final String name;
  final Map<String, String> attributes;
  final bool isClosing;
  final bool isEmpty;

  const _ReaderTag({
    required this.name,
    required this.attributes,
    required this.isClosing,
    required this.isEmpty,
  });

  String get types => attributes['epub:type'] ?? '';

  ReaderSectionKind? get kind {
    final fromTypes = readerSectionKindFromTypes(types);
    if (fromTypes != null) return fromTypes;
    final rawRole = attributes['role'];
    if (rawRole == null || rawRole.isEmpty) return null;
    final docRoles = rawRole
        .split(_kWsRe)
        .where((r) => r.toLowerCase().startsWith('doc-'))
        .map((r) => r.substring(4))
        .join(' ');
    return readerSectionKindFromTypes(docRoles);
  }
}

// Ignore comments, CDATA, processing instructions, declarations, and
// head/script/style blocks. Tag and attribute groups respect quoted `>`.
final RegExp _kReaderMarkupRe = RegExp(
  r'''<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|<!(?:[^>"'\[]|"[^"]*"|'[^']*'|\[[\s\S]*?\])*>|<(head|script|style)\b(?:[^>"']|"[^"]*"|'[^']*')*>[\s\S]*?</\1\s*>|<(/?)([a-z][\w.-]*(?::[a-z][\w.-]*)?)\b((?:[^<>"']|"[^"]*"|'[^']*')*)>''',
  caseSensitive: false,
);

final RegExp _kReaderAttributeRe = RegExp(
  r'''([^\s=/"'<>]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''',
);

const Set<String> _kReaderVoidTags = {
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

void _scanReaderMarkup(
  String xhtml,
  void Function(_ReaderTag? tag, int start, int end) visit,
) {
  var cursor = 0;
  void visitText(int upTo) {
    if (cursor < upTo) {
      visit(null, cursor, upTo);
    }
  }

  for (final match in _kReaderMarkupRe.allMatches(xhtml)) {
    visitText(match.start);
    cursor = match.end;
    final rawTagName = match.group(3);
    if (rawTagName == null) continue;

    final qualified = rawTagName.toLowerCase();
    final colon = qualified.lastIndexOf(':');
    final name = colon < 0 ? qualified : qualified.substring(colon + 1);
    final isClosing = (match.group(2) ?? '').isNotEmpty;
    final attrs = <String, String>{};
    if (!isClosing) {
      final rawAttrs = match.group(4) ?? '';
      if (rawAttrs.isNotEmpty) {
        for (final am in _kReaderAttributeRe.allMatches(rawAttrs)) {
          final key = am.group(1)!.toLowerCase();
          final val = am.group(2) ?? am.group(3) ?? '';
          attrs[key] = val;
        }
      }
    }
    final selfClosing =
        match.end >= 2 && xhtml.codeUnitAt(match.end - 2) == 0x2F;
    final isEmpty = _kReaderVoidTags.contains(name) || selfClosing;
    visit(
      _ReaderTag(
        name: name,
        attributes: attrs,
        isClosing: isClosing,
        isEmpty: isEmpty,
      ),
      match.start,
      match.end,
    );
  }
  visitText(xhtml.length);
}
