import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:hyphenation/hyphenation.dart';

import '../import/epub_reader_presentation.dart';
import 'en_us_hyphenation_patterns.dart';

/// Soft hyphen (`U+00AD`) inserted at English break points when justification
/// is enabled.
const String kSoftHyphenChar = '\u00AD';

/// Synthetic non-breaking space (`U+00A0`) styled with explicit letter-spacing
/// to produce a ~1.3em first-line book indent without using `WidgetSpan` (which
/// `SelectableText.rich` / `EditableText` rejects) or ASCII spaces (which
/// `TextAlign.justify` stretches).
const String kIndentPlaceholderChar = '\u00A0';

/// Default body font size fallback used when [TextStyle.fontSize] is omitted.
const double _kFallbackBodyFontSize = 18.0;

/// Single shared offline US English TeX-pattern hyphenator (`ushyphmax.tex`).
///
/// Compiled lazily on first justified paragraph and reused across the app.
final Hyphenator _enUsHyphenator = Hyphenator.fromSource(
  kEnUsHyphenationPatterns,
  leftMin: 2,
  rightMin: 3,
  minWordLength: 5,
);

/// A display-side range highlight already resolved to source UTF-16 offsets and
/// fill colour.
typedef SourceRangeHighlightSpan = ({
  int start,
  int end,
  Color color,
});

/// Shared paragraph typography transform used identically by measured page
/// layout (`_ReaderPageMetrics`) and paragraph rendering (`_ParagraphRow`,
/// `_ReadAlongParagraphText`, `ReadAlongLayerPainter`).
///
/// Handles:
/// 1. Justification (`TextAlign.justify`) + offline US English soft-hyphen
///    insertion (`U+00AD`) via `package:hyphenation`.
/// 2. Book-style first-line indent (~1.3em) via a single styled non-breaking
///    space span (`\u00A0` + transparent colour + letter-spacing).
/// 3. Optional inline raised drop cap (enlarged opening glyph span) so
///    `TextPainter` and `SelectableText.rich` produce identical line metrics.
///
/// Maintains exact UTF-16 `source -> display` and `display -> source` offset
/// mappings so alignment, range highlights, read-along painting, and
/// selection/copy always preserve original source offsets and clean text.
class ParagraphTypography {
  final String sourceText;
  final String displayText;
  final TextStyle style;
  final TextAlign textAlign;
  final bool justify;
  final bool hasIndent;
  final bool hasDropCap;
  final bool hasSoftHyphens;
  final TextSpan span;

  final List<_StyledRun> _baseRuns;
  final Int32List? _sourceToDisplay;
  final Int32List? _displayToSource;

  const ParagraphTypography._({
    required this.sourceText,
    required this.displayText,
    required this.style,
    required this.textAlign,
    required this.justify,
    required this.hasIndent,
    required this.hasDropCap,
    required this.hasSoftHyphens,
    required this.span,
    required List<_StyledRun> baseRuns,
    required Int32List? sourceToDisplay,
    required Int32List? displayToSource,
  })  : _baseRuns = baseRuns,
        _sourceToDisplay = sourceToDisplay,
        _displayToSource = displayToSource;

  factory ParagraphTypography(
    String text, {
    required TextStyle style,
    required bool justify,
    required bool indent,
    required bool dropCap,
    Color? dropCapColor,
    ReaderParagraphPresentation? presentation,
    int chunkCharOffset = 0,
  }) {
    final baseFontSize = style.fontSize ?? _kFallbackBodyFontSize;
    var effectiveStyle = style;
    if (presentation != null) {
      if (presentation.isHeading) {
        effectiveStyle = effectiveStyle.copyWith(
          fontSize: baseFontSize * 1.5,
          fontWeight: style.fontWeight == FontWeight.bold
              ? FontWeight.bold
              : FontWeight.w500,
          height: 1.25,
        );
      }
      if (presentation.isItalic) {
        effectiveStyle = effectiveStyle.copyWith(fontStyle: FontStyle.italic);
      }
    }

    final effectiveJustify = presentation != null &&
            (presentation.isCentered || presentation.isHeading)
        ? false
        : justify;
    final textAlign = presentation?.isCentered == true
        ? TextAlign.center
        : (effectiveJustify ? TextAlign.justify : TextAlign.start);

    if (text.isEmpty) {
      final emptySpan = TextSpan(text: '', style: effectiveStyle);
      return ParagraphTypography._(
        sourceText: text,
        displayText: text,
        style: effectiveStyle,
        textAlign: textAlign,
        justify: effectiveJustify,
        hasIndent: false,
        hasDropCap: false,
        hasSoftHyphens: false,
        span: emptySpan,
        baseRuns: const [],
        sourceToDisplay: null,
        displayToSource: null,
      );
    }

    final dropCapSourceEnd = dropCap ? _findDropCapEnd(text) : 0;
    final effectiveDropCap = dropCapSourceEnd > 0;
    final effectiveIndent = indent && !effectiveDropCap;

    final rawLocalBreaks = presentation != null
        ? presentation.lineBreakOffsetsForChunk(chunkCharOffset, text.length)
        : const <int>[];
    final localBreakSet = rawLocalBreaks.isEmpty
        ? null
        : <int>{
            for (final o in rawLocalBreaks)
              if (o > 0 && o < text.length && text.codeUnitAt(o) == 0x20) o,
          };
    final hasLineBreaks = localBreakSet != null && localBreakSet.isNotEmpty;

    // Collect soft-hyphen insertion offsets in source UTF-16 coordinates.
    final insertionOffsets = effectiveJustify
        ? _computeSoftHyphenOffsets(text, dropCapSourceEnd)
        : const <int>[];
    final hasSoftHyphens = insertionOffsets.isNotEmpty;

    final String displayText;
    final Int32List? sourceToDisplay;
    final Int32List? displayToSource;

    if (!effectiveIndent && !hasSoftHyphens) {
      if (!hasLineBreaks) {
        displayText = text;
      } else {
        // Exact 1:1 UTF-16 substitution (`0x20` -> `0x0A`) preserves length
        // and every source<->display offset identically.
        final units = text.codeUnits.toList(growable: false);
        for (final o in localBreakSet) {
          units[o] = 0x0A;
        }
        displayText = String.fromCharCodes(units);
      }
      sourceToDisplay = null;
      displayToSource = null;
    } else {
      final sLen = text.length;
      final prefixLen = effectiveIndent ? 1 : 0;
      final dLen = prefixLen + sLen + insertionOffsets.length;
      final s2d = Int32List(sLen + 1);
      final d2s = Int32List(dLen + 1);
      final buf = StringBuffer();

      var dCursor = 0;
      if (effectiveIndent) {
        buf.write(kIndentPlaceholderChar);
        d2s[0] = 0;
        dCursor = 1;
      }

      var insIdx = 0;
      for (var s = 0; s < sLen; s++) {
        while (insIdx < insertionOffsets.length && insertionOffsets[insIdx] == s) {
          buf.write(kSoftHyphenChar);
          d2s[dCursor] = s;
          dCursor++;
          insIdx++;
        }
        s2d[s] = dCursor;
        d2s[dCursor] = s;
        final unit = (hasLineBreaks && localBreakSet.contains(s))
            ? 0x0A
            : text.codeUnitAt(s);
        buf.writeCharCode(unit);
        dCursor++;
      }
      s2d[sLen] = dCursor;
      d2s[dCursor] = sLen;

      displayText = buf.toString();
      sourceToDisplay = s2d;
      displayToSource = d2s;
    }

    final effectiveFontSize = effectiveStyle.fontSize ?? _kFallbackBodyFontSize;
    final baseRuns = <_StyledRun>[];

    if (effectiveIndent) {
      // Space width in typical serif/sans faces is ~0.25-0.30em; adding ~1.0em
      // of letter-spacing produces the ~1.3em book indent from the design spec.
      final indentStyle = effectiveStyle.copyWith(
        letterSpacing: effectiveFontSize * 1.0,
        color: const Color(0x00000000),
      );
      baseRuns.add(_StyledRun(0, 1, indentStyle));
      if (displayText.length > 1) {
        baseRuns.add(_StyledRun(1, displayText.length, effectiveStyle));
      }
    } else if (effectiveDropCap) {
      final dEnd = sourceToDisplay == null
          ? dropCapSourceEnd
          : (sourceToDisplay[dropCapSourceEnd - 1] + 1);
      final dropCapStyle = effectiveStyle.copyWith(
        fontSize: effectiveFontSize * 2.4,
        height: 1.0,
        fontWeight: effectiveStyle.fontWeight == FontWeight.bold
            ? FontWeight.bold
            : FontWeight.w500,
        color: dropCapColor ?? effectiveStyle.color,
      );
      baseRuns.add(_StyledRun(0, dEnd, dropCapStyle));
      if (dEnd < displayText.length) {
        baseRuns.add(_StyledRun(dEnd, displayText.length, effectiveStyle));
      }
    } else {
      baseRuns.add(_StyledRun(0, displayText.length, effectiveStyle));
    }

    final TextSpan span;
    if (baseRuns.length == 1 && baseRuns.first.style == effectiveStyle) {
      span = TextSpan(text: displayText, style: effectiveStyle);
    } else {
      span = TextSpan(
        style: effectiveStyle,
        children: [
          for (final run in baseRuns)
            TextSpan(
              text: displayText.substring(run.start, run.end),
              style: run.style,
            ),
        ],
      );
    }

    return ParagraphTypography._(
      sourceText: text,
      displayText: displayText,
      style: effectiveStyle,
      textAlign: textAlign,
      justify: effectiveJustify,
      hasIndent: effectiveIndent,
      hasDropCap: effectiveDropCap,
      hasSoftHyphens: hasSoftHyphens,
      span: span,
      baseRuns: baseRuns,
      sourceToDisplay: sourceToDisplay,
      displayToSource: displayToSource,
    );
  }

  /// Whether [displayText] has identical UTF-16 coordinates to [sourceText].
  bool get isIdentityMapping => _sourceToDisplay == null;

  /// Maps a source UTF-16 offset `[0, sourceText.length]` to the display UTF-16
  /// offset of that source code unit (skipping any preceding synthetic indent
  /// or soft hyphen).
  int sourceToDisplayStart(int sourceOffset) {
    final clamped = sourceOffset.clamp(0, sourceText.length);
    final map = _sourceToDisplay;
    if (map == null) return clamped;
    return map[clamped];
  }

  /// Maps an exclusive source UTF-16 end offset `[0, sourceText.length]` to the
  /// exclusive display UTF-16 end offset immediately after the last included
  /// source character (excluding any trailing synthetic soft hyphen).
  int sourceToDisplayEnd(int sourceEnd) {
    final clamped = sourceEnd.clamp(0, sourceText.length);
    final map = _sourceToDisplay;
    if (map == null) return clamped;
    if (clamped == 0) return map[0];
    return map[clamped - 1] + 1;
  }

  /// Maps a half-open source UTF-16 span `[start, end)` to display coordinates.
  ({int start, int end}) sourceRangeToDisplay(int start, int end) {
    final s = start.clamp(0, sourceText.length);
    final e = end.clamp(s, sourceText.length);
    if (s == e) {
      final mapped = sourceToDisplayStart(s);
      return (start: mapped, end: mapped);
    }
    return (
      start: sourceToDisplayStart(s),
      end: sourceToDisplayEnd(e),
    );
  }

  /// Maps a display UTF-16 offset `[0, displayText.length]` back to its exact
  /// source UTF-16 offset `[0, sourceText.length]`.
  int displayToSource(int displayOffset) {
    final clamped = displayOffset.clamp(0, displayText.length);
    final map = _displayToSource;
    if (map == null) return clamped;
    return map[clamped];
  }

  /// Maps a half-open display UTF-16 range `[start, end)` back to source
  /// coordinates. Synthetic-only selections (e.g. only the indent space or a
  /// soft hyphen) collapse to an empty source range (`start == end`).
  ({int start, int end}) displayRangeToSource(int start, int end) {
    final lo = math.min(start, end).clamp(0, displayText.length);
    final hi = math.max(start, end).clamp(0, displayText.length);
    return (
      start: displayToSource(lo),
      end: displayToSource(hi),
    );
  }

  /// Extracts the clean original source text corresponding to display UTF-16
  /// range `[displayStart, displayEnd)`, free of synthetic indent spaces and
  /// inserted soft hyphens.
  String copySourceTextForDisplayRange(int displayStart, int displayEnd) {
    final mapped = displayRangeToSource(displayStart, displayEnd);
    if (mapped.start >= mapped.end) return '';
    return sourceText.substring(mapped.start, mapped.end);
  }

  /// Builds the child `TextSpan` list for `SelectableText.rich` by overlaying
  /// source-coordinate manual range highlights onto the transformed typography
  /// runs (preserving indent, drop-cap styling, and soft hyphens with identical
  /// metrics to [span]).
  List<TextSpan> composeSpans(List<SourceRangeHighlightSpan> rangeHighlights) {
    if (rangeHighlights.isEmpty) {
      if (_baseRuns.isEmpty) {
        return [TextSpan(text: '', style: style)];
      }
      return [
        for (final run in _baseRuns)
          TextSpan(
            text: displayText.substring(run.start, run.end),
            style: run.style,
          ),
      ];
    }

    // Project source ranges into display coordinates, sort, and resolve
    // overlaps deterministically (first sorted range wins, matching legacy
    // `_composeSpans`).
    final raw = <({int start, int end, Color color})>[];
    for (final h in rangeHighlights) {
      final mapped = sourceRangeToDisplay(h.start, h.end);
      if (mapped.start < mapped.end) {
        raw.add((start: mapped.start, end: mapped.end, color: h.color));
      }
    }
    if (raw.isEmpty) {
      return composeSpans(const []);
    }
    raw.sort((a, b) => a.start.compareTo(b.start));

    final normalized = <({int start, int end, Color color})>[];
    var hlCursor = 0;
    for (final r in raw) {
      if (r.end <= hlCursor) continue;
      final s = math.max(r.start, hlCursor);
      normalized.add((start: s, end: r.end, color: r.color));
      hlCursor = r.end;
    }

    final spans = <TextSpan>[];
    var hlIdx = 0;
    for (final run in _baseRuns) {
      var pos = run.start;
      while (pos < run.end) {
        while (hlIdx < normalized.length && normalized[hlIdx].end <= pos) {
          hlIdx++;
        }
        if (hlIdx >= normalized.length || normalized[hlIdx].start >= run.end) {
          spans.add(TextSpan(
            text: displayText.substring(pos, run.end),
            style: run.style,
          ));
          break;
        }
        final hl = normalized[hlIdx];
        if (hl.start > pos) {
          final next = math.min(hl.start, run.end);
          spans.add(TextSpan(
            text: displayText.substring(pos, next),
            style: run.style,
          ));
          pos = next;
          continue;
        }
        final next = math.min(hl.end, run.end);
        spans.add(TextSpan(
          text: displayText.substring(pos, next),
          style: run.style.copyWith(backgroundColor: hl.color),
        ));
        pos = next;
      }
    }
    return spans;
  }

  /// Computes sorted source UTF-16 insertion offsets for soft hyphens (`U+00AD`)
  /// using the offline US English TeX pattern engine.
  static List<int> _computeSoftHyphenOffsets(
    String text,
    int dropCapSourceEnd,
  ) {
    final out = <int>[];
    final len = text.length;
    var start = 0;
    while (start < len) {
      if (_isWhitespaceUnit(text.codeUnitAt(start))) {
        start++;
        continue;
      }
      var end = start + 1;
      while (end < len && !_isWhitespaceUnit(text.codeUnitAt(end))) {
        end++;
      }
      if (end - start >= 5) {
        final word = text.substring(start, end);
        final offsets = _enUsHyphenator.breakOffsets(word);
        for (final rel in offsets) {
          final ins = start + rel;
          if (ins <= start || ins >= end) continue;
          if (dropCapSourceEnd > 0 && ins <= dropCapSourceEnd) continue;
          final prevUnit = text.codeUnitAt(ins - 1);
          final nextUnit = text.codeUnitAt(ins);
          // Skip existing soft hyphens and hard hyphens/dashes (the engine
          // emits `i + 1` after hard hyphens for line-breaking, which should
          // not receive a redundant soft hyphen).
          if (prevUnit == 0x00AD || nextUnit == 0x00AD) continue;
          if (_isHyphenOrDashUnit(prevUnit) || _isHyphenOrDashUnit(nextUnit)) {
            continue;
          }
          out.add(ins);
        }
      }
      start = end;
    }
    return out;
  }

  /// Returns the UTF-16 end index of the drop-cap opening slice (an optional
  /// single opening quote/bracket followed by the first letter cluster), or 0
  /// if [text] does not begin with a drop-cap-eligible letter.
  static int _findDropCapEnd(String text) {
    if (text.isEmpty) return 0;
    var i = 0;
    final first = text.codeUnitAt(0);
    if (_isOpeningQuoteUnit(first)) {
      if (text.length < 2) return 0;
      i = 1;
    }
    final letterEnd = _consumeLetterCluster(text, i);
    if (letterEnd <= i) return 0;
    return letterEnd;
  }

  static int _consumeLetterCluster(String text, int start) {
    if (start >= text.length) return start;
    final unit = text.codeUnitAt(start);
    int codePoint;
    int end;
    if (unit >= 0xD800 && unit <= 0xDBFF && start + 1 < text.length) {
      final low = text.codeUnitAt(start + 1);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        codePoint = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
        end = start + 2;
      } else {
        codePoint = unit;
        end = start + 1;
      }
    } else {
      codePoint = unit;
      end = start + 1;
    }
    if (!_isLetterCodePoint(codePoint)) return start;
    // Include any trailing combining diacritical marks on the initial letter.
    while (end < text.length) {
      final next = text.codeUnitAt(end);
      if ((next >= 0x0300 && next <= 0x036F) ||
          (next >= 0x1AB0 && next <= 0x1AFF) ||
          (next >= 0x1DC0 && next <= 0x1DFF) ||
          (next >= 0x20D0 && next <= 0x20FF) ||
          (next >= 0xFE20 && next <= 0xFE2F)) {
        end++;
      } else {
        break;
      }
    }
    return end;
  }

  static bool _isLetterCodePoint(int cp) {
    if ((cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A)) return true;
    // Latin-1 Supplement / Extended letters (excluding × 0xD7 and ÷ 0xF7).
    if (cp >= 0xC0 && cp <= 0x024F && cp != 0xD7 && cp != 0xF7) return true;
    // Greek & Cyrillic letters.
    if ((cp >= 0x0370 && cp <= 0x03FF) || (cp >= 0x0400 && cp <= 0x052F)) {
      return true;
    }
    return false;
  }

  static bool _isOpeningQuoteUnit(int unit) =>
      unit == 0x22 || // "
      unit == 0x27 || // '
      unit == 0x201C || // “
      unit == 0x2018 || // ‘
      unit == 0x00AB || // «
      unit == 0x2039; // ‹

  static bool _isWhitespaceUnit(int unit) =>
      unit == 0x20 ||
      unit == 0x09 ||
      unit == 0x0A ||
      unit == 0x0B ||
      unit == 0x0C ||
      unit == 0x0D ||
      (unit >= 0x2000 && unit <= 0x200A) ||
      unit == 0x2028 ||
      unit == 0x2029 ||
      unit == 0x3000;

  static bool _isHyphenOrDashUnit(int unit) =>
      unit == 0x2D || // -
      unit == 0x2010 || // ‐
      unit == 0x2011 || // ‑
      unit == 0x2012 || // ‒
      unit == 0x2013 || // –
      unit == 0x2014; // —
}

class _StyledRun {
  final int start;
  final int end;
  final TextStyle style;

  const _StyledRun(this.start, this.end, this.style);
}
