import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart';
import '../annotations/annotation_store.dart';
import '../annotations/annotation_types.dart';
import '../audio/audio_player.dart';
import '../persistence/library_storage.dart';
import '../platform/form_factor.dart';
import '../state/library_store.dart';
import '../theme.dart';
import '../whisper/transcription_model.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_file_io.dart';
import 'audio_sheet.dart';
import 'curl_page_view.dart';
import 'page_turn_mode.dart';
import 'paginator.dart';
import 'read_along_tracker.dart';

part 'reader_widgets.dart';
part 'reader_header.dart';
part 'reader_audio_bar.dart';
part 'reader_chapter_nav.dart';
part 'reader_shell.dart';

const _kHeaderHeight = 44.0;
const _kPagePadding = EdgeInsets.fromLTRB(28, 14, 28, 12);
const _kBodyFontSize = 17.0;
const _kBodyLineHeight = 25.0 / 17.0;
// Mobile pages are non-scrollable, so overflow clips. Under-fill rather
// than overflow.
const _kWordsPerPageDesktop = 170;
const _kWordsPerPageMobile = 110;
int get _kWordsPerPage => isMobile ? _kWordsPerPageMobile : _kWordsPerPageDesktop;

enum _SegmentKind { chapter, part, frontMatter }

// Heading types that group chapters (Part / Book / Volume / Section).
// Shown verbatim, never counted as a chapter.
final RegExp _partPrefixRe =
    RegExp(r'^(part|book|volume|section)\b', caseSensitive: false);

// Anything that smells like front/back matter. Substring match so e.g.
// "Author's Preface" or "Translator's Foreword" both hit.
final RegExp _frontMatterRe = RegExp(
  r'(preface|foreword|introduction|prologue|epilogue|afterword|interlude|'
  r'dedication|acknowledg|contents|cover|title\s+page|copyright|notes|'
  r'references|bibliography|glossary|index|appendix|about\s+the\s+(author|book)|'
  r'frontispiece|half\s*title|colophon|errata)',
  caseSensitive: false,
);

// Already-numbered titles (e.g. "Chapter 7") -- keep the wording, don't
// re-prefix.
final RegExp _chapterPrefixRe =
    RegExp(r'^chapter\b', caseSensitive: false);

_SegmentKind _classifySegmentTitle(String title) {
  if (_partPrefixRe.hasMatch(title)) return _SegmentKind.part;
  if (_frontMatterRe.hasMatch(title)) return _SegmentKind.frontMatter;
  return _SegmentKind.chapter;
}

class ReaderScreen extends StatefulWidget {
  final LibraryStore store;
  final StoredBook book;
  final PageTurnMode pageTurnMode;
  final HighlightColor defaultHighlightColor;
  final bool swipeToFlipEnabled;
  final ReadAlongMode readAlongMode;
  final ValueChanged<String?>? onOpened;
  @visibleForTesting
  final InkAndEchoAudioPlayer? player;
  @visibleForTesting
  final AlignmentMap? initialAlignment;
  @visibleForTesting
  final DateTime Function()? clock;
  @visibleForTesting
  final int? wordsPerPageOverride;

  const ReaderScreen({
    super.key,
    required this.store,
    required this.book,
    this.pageTurnMode = PageTurnMode.curl,
    this.defaultHighlightColor = HighlightColor.amber,
    this.swipeToFlipEnabled = true,
    this.readAlongMode = ReadAlongMode.sentence,
    this.onOpened,
    this.player,
    this.initialAlignment,
    this.clock,
    this.wordsPerPageOverride,
  });

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  static const _kManualFollowSuspend = Duration(seconds: 4);

  late StoredBook _book;
  late int _segmentIndex;
  late CurlPageController _pageController;
  int _pageInChapter = 0;
  final Map<String, List<ReaderPage>> _pagesBySegment = {};
  // Flat index across all chapters. Each entry is (segmentIndex, pageInChapter).
  // Same model as iOS `flatGlobalIndex` so a horizontal swipe past the last
  // page of a chapter lands on the first page of the next, no chevron tap.
  final List<({int seg, int page})> _flatIndex = [];
  // Inverse map: cumulative page offset per segment so chapter jumps map
  // back to a global page index in O(1).
  final List<int> _segPageOffsets = [];
  final Map<String, int> _segmentIndexById = {};

  late final InkAndEchoAudioPlayer _player;
  late final bool _ownsPlayer;
  late final AnnotationStore _annotations;
  AlignmentMap? _alignment;
  ReadAlongTracker? _tracker;
  final _readAlongController = _ReadAlongHighlightController();
  StreamSubscription<Duration>? _readAlongPosSub;
  DateTime? _followSuspendedUntil;
  ({int page, int gen})? _pendingFollowTurn;
  int? _supersededFollowCommitPage;
  int _followTurnGen = 0;
  double? _pendingSeekTargetSeconds;
  DateTime? _pendingSeekDeadline;
  final Set<Object> _activeSelectionTokens = {};
  bool _paragraphMenuOpen = false;

  bool get _isFollowHeldByUi =>
      _activeSelectionTokens.isNotEmpty || _paragraphMenuOpen;
  bool _aligning = false;
  bool _audioOperationInProgress = false;
  // First-run alignment shows a fullscreen overlay (matches iOS
  // `alignmentFullscreen`). Dismissing it via "Continue in background"
  // leaves the inline `_AlignBanner` running.
  bool _showAlignFullscreen = false;
  AlignStage? _alignStage;
  // LibraryStore owns the job; we just hold the local subscription.
  StreamSubscription<AlignStage>? _alignSub;
  Timer? _progressTimer;
  bool _chromeShown = true;

  // Desktop rail state — same model as iOS `iosSidebarVisible` / `sidebarTab`.
  bool _railExpanded = false;
  ReaderSidebarTab _railTab = ReaderSidebarTab.chapters;

  void _setRailExpanded(bool v) => setState(() => _railExpanded = v);
  void _setRailTab(ReaderSidebarTab t) => setState(() => _railTab = t);
  void _setRailTabAndExpand(ReaderSidebarTab t) => setState(() {
        _railTab = t;
        _railExpanded = true;
      });

  // Two-page spread (iPad-landscape parity, `.mid` spineLocation on iOS).
  // The PageView's controller swaps semantics between modes — single-page
  // granular vs spread-pair granular — so we recreate it on toggle.
  bool _spreadMode = false;

  @override
  void initState() {
    super.initState();
    _ownsPlayer = widget.player == null;
    _player = widget.player ?? InkAndEchoAudioPlayer();
    _player.addListener(_onPlayerChanged);
    _book = widget.store.latestBook(widget.book);
    _annotations = AnnotationStore(storage: widget.store.storage, book: _book);
    _annotations.load();
    _segmentIndex = _book.currentSegmentIndex.clamp(
      0,
      _book.segments.isEmpty ? 0 : _book.segments.length - 1,
    );
    // Pre-paginate every chapter so a single PageView can span the whole
    // book — same flat-index model the iOS pageCurl uses. Books typically
    // pre-paginate in <100ms even for long novels.
    _rebuildFlatIndex();
    final saved = _book.currentPageInChapter
        .clamp(0, _pagesForCurrentChapter().length - 1);
    _pageInChapter = saved;
    _pageController =
        CurlPageController(initialPage: _globalIndex(_segmentIndex, saved));
    if (widget.initialAlignment != null) {
      _alignment = widget.initialAlignment;
      _rebuildTracker(allowFollow: false);
      if (_player.isPlaying) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncReadAlong(allowFollow: true);
        });
      }
    }
    widget.onOpened?.call(_book.id);
    _player.initSession();
    _loadInitialAudioState();
    final existing = widget.store.alignmentJobFor(_book.id);
    if (existing != null && !existing.isCompleted) {
      _attachToAlignmentJob(existing, showFullscreen: false);
    }
    _progressTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _persistProgress());
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.readAlongMode != oldWidget.readAlongMode) {
      _syncReadAlongStream();
      _syncReadAlong(allowFollow: false);
      if (_player.isPlaying && widget.readAlongMode != ReadAlongMode.off) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncReadAlong(allowFollow: true);
        });
      }
    }
  }

  Future<void> _loadInitialAudioState() async {
    final pending = widget.store.pendingAudioOperation(_book.id);
    if (pending != null) {
      await pending;
      if (!mounted) return;
      final current = widget.store.latestBook(_book);
      final textChanged = !identical(_book.segments, current.segments);
      setState(() {
        _book = current;
        if (textChanged) {
          _pagesBySegment.clear();
          _rebuildFlatIndex();
          _segmentIndex = _segmentIndex.clamp(0, _book.segments.length - 1);
          _pageInChapter = _pageInChapter.clamp(
            0,
            _pagesForCurrentChapter().length - 1,
          );
        }
      });
      if (textChanged) {
        final page = _globalIndex(_segmentIndex, _pageInChapter);
        _pageController.jumpToPage(_spreadMode ? page & ~1 : page);
        if (_alignment != null) {
          _rebuildTracker(allowFollow: true);
        }
      }
    }
    final opened = _book;
    final audioPath = opened.audioPath;
    if (audioPath != null) {
      unawaited(
        _player
            .loadFile(
              audioPath,
              bookId: opened.id,
              title: opened.title,
              author: opened.author,
            )
            .then((_) {
              final seconds = opened.currentAudioSeconds;
              if (mounted && identical(_book, opened) && seconds != null) {
                return _player.seekSeconds(seconds);
              }
            }),
      );
    }
    if (opened.alignmentPath == null) return;
    try {
      final map = await widget.store.loadAlignment(opened);
      if (mounted && identical(_book, opened) && _alignment == null) {
        setState(() => _alignment = map);
        _rebuildTracker(allowFollow: true);
      }
    } catch (error) {
      if (mounted && identical(_book, opened) && _alignment == null) {
        _showAudioMessage('Could not load sync: $error');
      }
    }
  }

  Future<void> _persistProgress() async {
    if (!mounted) return;
    await widget.store.updateProgress(
      _book,
      segmentIndex: _segmentIndex,
      pageInChapter: _pageInChapter,
      audioSeconds: _player.position.inMilliseconds / 1000.0,
    );
  }

  @override
  void dispose() {
    _readAlongPosSub?.cancel();
    _player.removeListener(_onPlayerChanged);
    _readAlongController.markDisposed();
    _progressTimer?.cancel();
    _persistProgress();
    _alignSub?.cancel();
    _pageController.dispose();
    if (_ownsPlayer) _player.dispose();
    _annotations.dispose();
    super.dispose();
  }

  TextSegment get _segment => _book.segments[_segmentIndex];

  // Chapter-bar label. Part/Book/Volume/Section headings, front/back
  // matter, and titles already starting with "Chapter " all pass
  // through unchanged. Anything else gets a "Chapter N · " prefix where
  // N counts chapter-kind segments only (front matter and Parts don't
  // bump the counter).
  String _displayChapterLabel(int idx) {
    final seg = _book.segments[idx];
    final raw = seg.title?.trim();
    if (raw == null || raw.isEmpty) return 'Section ${idx + 1}';

    final kind = _classifySegmentTitle(raw);
    if (kind != _SegmentKind.chapter) return raw;

    if (_chapterPrefixRe.hasMatch(raw)) return raw;

    var n = 0;
    for (var i = 0; i <= idx; i++) {
      final t = _book.segments[i].title?.trim() ?? '';
      if (t.isEmpty) continue;
      if (_classifySegmentTitle(t) == _SegmentKind.chapter) n++;
    }
    return 'Chapter $n · $raw';
  }

  int get _wordsPerPage => widget.wordsPerPageOverride ?? _kWordsPerPage;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  List<ReaderPage> _pagesForSegment(TextSegment seg) {
    final cached = _pagesBySegment[seg.id];
    if (cached != null) return cached;
    final paragraphs = splitSegmentParagraphsWithOffsets(seg.text);
    final pages =
        Paginator(wordsPerPage: _wordsPerPage).paginateWithOffsets(paragraphs);
    final out = pages.isEmpty ? const [ReaderPage.emptySection()] : pages;
    _pagesBySegment[seg.id] = out;
    return out;
  }

  List<ReaderPage> _pagesForCurrentChapter() => _pagesForSegment(_segment);

  /// Build the (segmentIndex, pageInChapter) flat list once per session.
  /// Cheap — pagination is just word counting per paragraph.
  void _rebuildFlatIndex() {
    _flatIndex.clear();
    _segPageOffsets.clear();
    _segmentIndexById.clear();
    var offset = 0;
    for (var i = 0; i < _book.segments.length; i++) {
      _segPageOffsets.add(offset);
      _segmentIndexById[_book.segments[i].id] = i;
      final pages = _pagesForSegment(_book.segments[i]);
      for (var p = 0; p < pages.length; p++) {
        _flatIndex.add((seg: i, page: p));
      }
      offset += pages.length;
    }
  }

  int _globalIndex(int seg, int page) => _segPageOffsets[seg] + page;

  void _rebuildTracker({required bool allowFollow}) {
    final map = _alignment;
    _tracker =
        map == null ? null : ReadAlongTracker(map, segments: _book.segments);
    _syncReadAlongStream();
    _syncReadAlong(allowFollow: allowFollow);
  }

  bool get _shouldStreamReadAlong =>
      _player.isPlaying &&
      _tracker != null &&
      widget.readAlongMode != ReadAlongMode.off;

  void _syncReadAlongStream() {
    if (_shouldStreamReadAlong) {
      _readAlongPosSub ??= _player.createReadAlongPositionStream().listen(
        (pos) {
          if (!mounted) return;
          _syncReadAlong(position: pos, allowFollow: true);
        },
      );
    } else {
      _readAlongPosSub?.cancel();
      _readAlongPosSub = null;
    }
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    final wasStreaming = _readAlongPosSub != null;
    _syncReadAlongStream();
    final isStreaming = _readAlongPosSub != null;
    if (!isStreaming) {
      // Paused, stopped, unaligned, or read-along off: update highlight on
      // seeks/loads without driving page follow.
      _syncReadAlong(position: _player.position, allowFollow: false);
    } else if (!wasStreaming) {
      // Transitioned into active playback: sync immediately before the first
      // high-cadence stream tick arrives. Subsequent playing ticks come
      // exclusively from `_readAlongPosSub` so only one position producer
      // drives highlight and follow.
      _syncReadAlong(position: _player.position, allowFollow: true);
    }
  }

  void _syncReadAlong({Duration? position, required bool allowFollow}) {
    final tracker = _tracker;
    final mode = widget.readAlongMode;
    if (tracker == null || mode == ReadAlongMode.off) {
      _readAlongController.update(null, ReadAlongMode.off);
      return;
    }
    final pos = position ?? _player.position;
    // `just_audio`'s `position` is already actual media source time
    // (extrapolated by `elapsed * speed` since the last native snapshot) and
    // neither `just_audio` nor `just_audio_media_kit` exposes an uncompensated
    // output-latency getter (ExoPlayer's AudioTrackPositionTracker and libmpv's
    // `time-pos` already track presented audio time). Pass media seconds
    // directly without multiplying by speed, with 0 output latency.
    final positionSeconds =
        pos.inMicroseconds / Duration.microsecondsPerSecond;

    final pendingSeek = _pendingSeekTargetSeconds;
    if (pendingSeek != null) {
      final arrived = (positionSeconds - pendingSeek).abs() <= 1.5;
      final timedOut = _pendingSeekDeadline != null &&
          !_now().isBefore(_pendingSeekDeadline!);
      if (arrived) {
        _pendingSeekTargetSeconds = null;
        _pendingSeekDeadline = null;
        _followSuspendedUntil = null;
      } else if (timedOut) {
        _pendingSeekTargetSeconds = null;
        _pendingSeekDeadline = null;
      } else {
        // Ignore stale pre-seek ticks until the player reports near `t` so
        // follow cannot jump back to the pre-seek page.
        return;
      }
    }

    final highlight = tracker.highlightAt(
      positionSeconds: positionSeconds,
      playbackRate: _player.rate,
      mode: mode,
      outputLatencySeconds: 0,
    );
    _readAlongController.update(highlight, mode);
    if (allowFollow && highlight != null) {
      _maybeFollowHighlight(highlight);
    }
  }

  void _suspendFollow() {
    _followSuspendedUntil = _now().add(_kManualFollowSuspend);
  }

  void _onUserTurnInteraction() {
    _followTurnGen++;
    _pendingFollowTurn = null;
    _pendingSeekTargetSeconds = null;
    _pendingSeekDeadline = null;
    _activeSelectionTokens.clear();
    _suspendFollow();
  }

  void _onSelectionActiveChanged(Object token, bool active) {
    if (active) {
      _activeSelectionTokens.add(token);
    } else {
      _activeSelectionTokens.remove(token);
    }
  }

  int _displayedPageAnchor() {
    final raw = _pageController.hasClients
        ? _pageController.effectivePage
        : _globalIndex(_segmentIndex, _pageInChapter);
    final clamped =
        _flatIndex.isEmpty ? 0 : raw.clamp(0, _flatIndex.length - 1);
    return _spreadMode ? (clamped & ~1) : clamped;
  }

  bool _isGlobalPageVisible(int globalPage, {required int anchor}) =>
      _spreadMode
          ? (globalPage == anchor || globalPage == anchor + 1)
          : (globalPage == anchor);

  int? _pageInSegmentForWord(TextSegment seg, int wordIndex) {
    final pages = _pagesForSegment(seg);
    if (pages.isEmpty) return null;
    var lo = 0;
    var hi = pages.length - 1;
    var best = 0;
    var hasWords = false;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final start = pages[mid].firstWordIndex;
      if (start == null) return null;
      hasWords = true;
      if (start <= wordIndex) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return hasWords ? best : null;
  }

  int? _globalPageForWord(String segmentId, int wordIndex) {
    final segIdx = _segmentIndexById[segmentId];
    if (segIdx == null) return null;
    final pageInSeg = _pageInSegmentForWord(_book.segments[segIdx], wordIndex);
    if (pageInSeg == null) return null;
    return _globalIndex(segIdx, pageInSeg);
  }

  void _maybeFollowHighlight(ReadAlongHighlight highlight) {
    if (!_player.isPlaying || widget.readAlongMode == ReadAlongMode.off) {
      return;
    }
    if (_flatIndex.isEmpty) return;
    if (_pageController.isUserInteracting || _isFollowHeldByUi) return;

    final targetGlobal =
        _globalPageForWord(highlight.segmentId, highlight.wordIndex);
    if (targetGlobal == null) return;

    final currentAnchor = _displayedPageAnchor();
    if (_isGlobalPageVisible(targetGlobal, anchor: currentAnchor)) {
      // Highlight is back on the displayed page/spread: resume following.
      _followSuspendedUntil = null;
      return;
    }

    final suspendedUntil = _followSuspendedUntil;
    if (suspendedUntil != null) {
      if (_now().isBefore(suspendedUntil)) return;
      _followSuspendedUntil = null;
    }

    final targetAnchor = _spreadMode ? (targetGlobal & ~1) : targetGlobal;
    if (targetAnchor == currentAnchor) return;
    if (_pendingFollowTurn?.page == targetAnchor) return;

    if (_pageController.hasClients) {
      final previousFollowPage = _pendingFollowTurn?.page;
      final gen = ++_followTurnGen;
      _pendingFollowTurn = (page: targetAnchor, gen: gen);
      _supersededFollowCommitPage = previousFollowPage;
      late final Future<void> turn;
      try {
        turn = _pageController.animateToPage(targetAnchor);
      } finally {
        _supersededFollowCommitPage = null;
      }
      unawaited(
        turn.whenComplete(() {
          if (_pendingFollowTurn?.gen == gen) {
            _pendingFollowTurn = null;
          }
        }),
      );
    } else {
      _jumpToGlobalPage(targetAnchor, fromFollow: true);
    }
  }

  void _jumpToGlobalPage(int targetAnchor, {required bool fromFollow}) {
    if (targetAnchor < 0 || targetAnchor >= _flatIndex.length) return;
    final m = _flatIndex[targetAnchor];
    _followTurnGen++;
    _pendingFollowTurn = null;
    if (!fromFollow) {
      _suspendFollow();
    }
    setState(() {
      _segmentIndex = m.seg;
      _pageInChapter = m.page;
    });
    if (_pageController.hasClients) {
      _pageController.jumpToPage(targetAnchor);
    }
    // Follow jumps (including live scrubber drags while playing) rely on the
    // 2 s progress timer and dispose() to avoid hammering disk per tick.
    if (!fromFollow) {
      _persistProgress();
    }
  }

  void _goToSegment(int i, {bool toLastPage = false}) {
    _onUserTurnInteraction();
    final pages = _pagesForSegment(_book.segments[i]);
    final targetPage = toLastPage ? pages.length - 1 : 0;
    setState(() {
      _segmentIndex = i;
      _pageInChapter = targetPage;
    });
    if (_pageController.hasClients) {
      final globalIdx = _globalIndex(i, targetPage);
      _pageController.jumpToPage(_spreadMode ? globalIdx & ~1 : globalIdx);
    }
  }

  void _onPageChanged(int idx) {
    if (idx < 0 || idx >= _flatIndex.length) return;
    final wasSupersededFollow = _supersededFollowCommitPage == idx;
    final wasPendingFollow = _pendingFollowTurn?.page == idx;
    final wasFollowDriven = wasSupersededFollow || wasPendingFollow;
    if (wasSupersededFollow) {
      _supersededFollowCommitPage = null;
    } else if (wasPendingFollow) {
      _pendingFollowTurn = null;
    } else {
      _suspendFollow();
    }
    final m = _flatIndex[idx];
    setState(() {
      if (m.seg != _segmentIndex) _segmentIndex = m.seg;
      _pageInChapter = m.page;
    });
    // Persist immediately on manual turns — the 2-second timer alone misses
    // saves when the user flips a page and backs out of the reader inside
    // that window. Follow turns rely on the 2-second timer + dispose.
    if (!wasFollowDriven) {
      _persistProgress();
    }
  }

  /// Swap `_pageController` to match the new spread mode. Old controller
  /// dispose is deferred to the next frame so any active PageView still has
  /// a valid client during the build that triggered the swap.
  void _swapControllerForMode(bool spread) {
    final old = _pageController;
    _followTurnGen++;
    _pendingFollowTurn = null;
    final globalIdx = _globalIndex(_segmentIndex, _pageInChapter);
    _pageController = CurlPageController(
      initialPage: spread ? globalIdx & ~1 : globalIdx,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
    });
  }

  bool get _audioActionsBusy =>
      _audioOperationInProgress ||
      _aligning ||
      widget.store.isAudioBusy(_book.id);

  bool get _alignedWithFast =>
      _alignment?.modelIdentifier == TranscriptionModel.fast.modelIdentifier;

  bool get _isFastSetting =>
      widget.store.transcriptionModel == TranscriptionModel.fast;

  void _showAudioMessage(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _performAudioAction(
    String failure,
    Future<void> Function() action,
  ) async {
    if (_audioActionsBusy) {
      _showAudioMessage('An audio sync operation is already in progress.');
      return;
    }
    setState(() => _audioOperationInProgress = true);
    try {
      await action();
    } on FormatException catch (error) {
      _showAudioMessage('$failure. ${error.message}');
    } catch (error) {
      _showAudioMessage('$failure. $error');
    } finally {
      if (mounted) setState(() => _audioOperationInProgress = false);
    }
  }

  Future<void> _attachAudio() =>
      _performAudioAction('Could not attach audiobook', () async {
        // Android: SAF greys out `.m4b` under `FileType.custom` (no registered
        // MIME), so we go `FileType.audio` to get the `audio/*` view that
        // surfaces every audiobook format. Single-file only until the
        // MediaCodec re-mux lands (no ffmpeg on Android to stitch parts).
        // Desktop (Linux/Windows): file_picker drives zenity/kdialog and its
        // `audio/*` MIME filter also drops `.m4b` on most installs, so we go
        // back to explicit extensions there. Multi-select covers mp3-folder
        // audiobooks — parts get stitched into one file.
        final result = Platform.isAndroid
            ? await FilePicker.platform.pickFiles(type: FileType.audio)
            : await FilePicker.platform.pickFiles(
                type: FileType.custom,
                allowedExtensions: const [
                  'm4b',
                  'm4a',
                  'mp3',
                  'wav',
                  'aac',
                  'flac',
                  'ogg',
                  'opus',
                  'mp4',
                ],
                allowMultiple: true,
              );
        if (result == null || !mounted) return;
        final picks = result.files.where((file) => file.path != null).toList();
        final files = [for (final f in picks) File(f.path!)];
        if (files.isEmpty) return;

        final StoredBook updated;
        if (files.length > 1) {
          final ordered = await widget.store.orderedAudioParts(files);
          if (!mounted) return;
          final listing = [
            for (var i = 0; i < ordered.length; i++)
              '${i + 1}. ${ordered[i].uri.pathSegments.last}',
          ].join('\n');
          final confirmed = await showAppConfirmDialog(
            context: context,
            title: 'Stitch ${ordered.length} files into one audiobook?',
            message: listing,
            confirmLabel: 'Stitch in this order',
          );
          if (!confirmed || !mounted) return;
          updated = await widget.store.attachAudioParts(_book, ordered);
        } else {
          updated = await widget.store.attachAudio(
            _book,
            files.single,
            originalFileName: picks.single.name,
          );
        }
        if (!mounted) return;
        setState(() {
          _book = updated;
          // Drop the in-memory alignment too — `attachAudio` already deleted
          // the JSON and cleared the StoredBook's alignmentPath, but the
          // reader holds its own cached `_alignment` that gates "Play from
          // here" / "Re-align" labels. Without this, the reader keeps showing
          // "Re-align" against stale word anchors.
          _alignment = null;
        });
        _rebuildTracker(allowFollow: false);
        await _player.loadFile(
          updated.audioPath!,
          bookId: _book.id,
          title: _book.title,
          author: _book.author,
        );
      });

  double? get _readyAudioDurationSeconds {
    final duration = _player.readyDurationFor(_book.audioPath);
    if (duration == null) return null;
    return duration.inMicroseconds / Duration.microsecondsPerSecond;
  }

  Future<void> _exportSyncBackup() =>
      _performAudioAction('Could not export sync backup', () async {
        final durationSeconds = _readyAudioDurationSeconds;
        if (durationSeconds == null) {
          throw const FormatException(
            'Audiobook duration is not available yet. Try again in a moment.',
          );
        }
        final appVersion = (await PackageInfo.fromPlatform()).version;
        if (!mounted) return;
        final outcome = await shareOrSaveAppFile(
          context: context,
          dialogTitle: 'Export sync backup',
          fileName: syncBackupFileName(_book.title),
          mimeType: 'application/json',
          allowedExtensions: const ['json'],
          writeFile: (destination) => widget.store.exportSyncBackup(
            _book,
            destination,
            appVersion: appVersion,
            durationSeconds: durationSeconds,
          ),
        );
        if (outcome == AppFileExportOutcome.saved && mounted) {
          _showAudioMessage('Sync backup exported.');
        }
      });

  Future<void> _importSyncBackup() =>
      _performAudioAction('Could not import sync backup', () async {
        final file = await pickAppFile(
          dialogTitle: 'Import sync backup',
          allowedExtensions: const ['json'],
        );
        if (file == null || !mounted) return;
        final restored = await widget.store.importSyncBackup(
          _book,
          file,
          attachedDurationSeconds: _readyAudioDurationSeconds,
        );
        if (!mounted) return;
        setState(() {
          _book = restored.book;
          _alignment = restored.map;
        });
        _rebuildTracker(allowFollow: true);
        _showAudioMessage(
          restored.transcriptCacheFailed
              ? 'Sync restored. The transcript could not be cached.'
              : 'Sync backup imported.',
        );
      });

  Future<void> _runAlign({TranscriptionModel? model}) async {
    if (_audioActionsBusy) {
      _showAudioMessage('An audio sync operation is already in progress.');
      return;
    }
    final job = widget.store.startAlignment(_book, model: model);
    // First-run shows the fullscreen overlay; re-aligns surface inline
    // since the user is already in the middle of reading.
    _attachToAlignmentJob(job, showFullscreen: _alignment == null);
  }

  void _attachToAlignmentJob(AlignmentJob job, {required bool showFullscreen}) {
    _alignSub?.cancel();
    setState(() {
      _aligning = !job.isCompleted;
      _showAlignFullscreen = showFullscreen;
      _alignStage = job.lastStage;
    });
    _alignSub = job.stream.listen(
      (stage) {
        if (!mounted) return;
        setState(() => _alignStage = stage);
      },
      onError: (Object e, StackTrace st) {
        debugPrint('alignment error: $e\n$st');
        if (!mounted) return;
        setState(() {
          _aligning = false;
          _showAlignFullscreen = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Alignment failed: $e'),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () => _runAlign(model: job.model),
            ),
          ),
        );
      },
      onDone: () async {
        if (!mounted || job.failed) return;
        final fresh = widget.store.latestBook(_book);
        AlignmentMap? map;
        try {
          map = await widget.store.loadAlignment(fresh);
        } catch (error) {
          if (!mounted) return;
          setState(() {
            _aligning = false;
            _showAlignFullscreen = false;
          });
          _showAudioMessage('Could not load sync. $error');
          return;
        }
        if (!mounted) return;
        setState(() {
          _book = fresh;
          _alignment = map;
          _aligning = false;
          _showAlignFullscreen = false;
        });
        _rebuildTracker(allowFollow: true);
        // Visible completion feedback. Without this the fullscreen
        // dismisses and the reader looks identical to before so the user
        // can't tell anything happened. Distinguish 0-anchor outcomes
        // (audio/text mismatch) from real success — "Play from here"
        // silently does nothing when there are no anchors.
        final wordCount = map?.words.length ?? 0;
        final messenger = ScaffoldMessenger.of(context);
        if (wordCount == 0) {
          messenger.showSnackBar(SnackBar(
            content: const Text(
                "Alignment finished but no anchors landed. The audiobook may not match this EPUB."),
            action: SnackBarAction(
              label: 'Retry',
              onPressed: () => _runAlign(model: job.model),
            ),
          ));
        } else {
          messenger.showSnackBar(SnackBar(
            content: Text(
                'Alignment complete · $wordCount paragraph anchors synced'),
          ));
        }
      },
    );
  }

  Future<void> _seekToParagraph(TextSegment segment, int startWordIndex) async {
    if (_alignment == null) return;
    final t = AlignmentService.seekTimeForParagraph(
      _alignment!,
      segments: _book.segments,
      segmentId: segment.id,
      wordIndex: startWordIndex,
    );
    if (t == null) return;
    // Hold follow against stale pre-seek ticks until playback reports near `t`
    // (or a short timeout elapses), then clear manual suspension so follow
    // resumes cleanly from the tapped paragraph.
    _pendingSeekTargetSeconds = t;
    _pendingSeekDeadline = _now().add(const Duration(seconds: 2));
    await _player.seekSeconds(t);
    if (!mounted) return;
    await _player.play();
  }

  void _showChapters() => showReaderChapterSheet(
        context: context,
        book: _book,
        annotations: _annotations,
        currentSegmentIndex: _segmentIndex,
        onPickChapter: _goToSegment,
      );

  void _showOverflowMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.canvas,
      builder: (sheet) {
        final colors = sheet.colors;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: Icon(Icons.bookmarks_outlined, color: colors.inkSoft),
                title: Text('All annotations',
                    style: TextStyle(color: colors.ink)),
                trailing: Text('${_annotations.items.length}',
                    style: TextStyle(color: colors.inkMuted)),
                onTap: () {
                  Navigator.of(sheet).pop();
                  _showAnnotations();
                },
              ),
              ListTile(
                leading: Icon(Icons.headphones_outlined, color: colors.inkSoft),
                title: Text(
                  _book.audioPath == null
                      ? 'Attach audiobook'
                      : 'Audio controls',
                  style: TextStyle(color: colors.ink),
                ),
                onTap: () {
                  Navigator.of(sheet).pop();
                  if (_book.audioPath == null) {
                    _attachAudio();
                  } else {
                    _showAudioSheet();
                  }
                },
              ),
              if (_book.audioPath != null &&
                  (_alignment == null || !_alignedWithFast || _isFastSetting))
                ListTile(
                  leading: Icon(
                    _alignment == null
                        ? Icons.auto_awesome
                        : Icons.refresh,
                    color: colors.accent,
                  ),
                  title: Text(
                    _alignment == null
                        ? 'Align audio with text'
                        : 'Re-align audio with text',
                    style: TextStyle(color: colors.accent),
                  ),
                  onTap: _audioActionsBusy
                      ? null
                      : () {
                          Navigator.of(sheet).pop();
                          _runAlign();
                        },
                ),
              if (_book.audioPath != null &&
                  _alignment != null &&
                  (_alignedWithFast || _isFastSetting))
                ListTile(
                  leading: Icon(
                    _isFastSetting ? Icons.auto_awesome : Icons.refresh,
                    color: colors.accent,
                  ),
                  title: Text(
                    'Re-align with Standard',
                    style: TextStyle(color: colors.accent),
                  ),
                  subtitle: Text(
                    _isFastSetting
                        ? (_alignedWithFast
                            ? 'Currently aligned with Fast. Keeps Fast as your default.'
                            : 'More accurate. Keeps Fast as your default.')
                        : 'Currently aligned with Fast.',
                    style: TextStyle(color: colors.inkMuted),
                  ),
                  onTap: _audioActionsBusy
                      ? null
                      : () {
                          Navigator.of(sheet).pop();
                          _runAlign(model: TranscriptionModel.standard);
                        },
                ),
              if (_book.audioPath != null && _alignment != null)
                ListTile(
                  leading: Icon(Icons.ios_share, color: colors.inkSoft),
                  title: const Text('Export sync backup'),
                  onTap: _audioActionsBusy
                      ? null
                      : () {
                          Navigator.of(sheet).pop();
                          _exportSyncBackup();
                        },
                ),
              if (_book.audioPath != null)
                ListTile(
                  leading: Icon(
                    Icons.file_open_outlined,
                    color: colors.inkSoft,
                  ),
                  title: const Text('Import sync backup'),
                  onTap: _audioActionsBusy
                      ? null
                      : () {
                          Navigator.of(sheet).pop();
                          _importSyncBackup();
                        },
                ),
              if (_book.audioPath != null)
                ListTile(
                  leading: Icon(Icons.swap_horiz, color: colors.inkSoft),
                  title: Text(
                    'Replace audiobook…',
                    style: TextStyle(color: colors.ink),
                  ),
                  onTap: _audioActionsBusy
                      ? null
                      : () {
                          Navigator.of(sheet).pop();
                          _attachAudio();
                        },
                ),
            ],
          ),
        );
      },
    );
  }

  void _showAudioSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheet) => AudioSheet(
        player: _player,
        book: _book,
        hasAlignment: _alignment != null,
        isAligning: _aligning,
        onAlign: () {
          Navigator.of(sheet).pop();
          _runAlign();
        },
      ),
    );
  }

  void _showAnnotations() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (sheet) => _AnnotationsSheet(
        annotations: _annotations,
        book: _book,
        onJumpTo: (a) {
          Navigator.of(sheet).pop();
          final i = _book.segments.indexWhere((s) => s.id == a.segmentId);
          if (i >= 0) _goToSegment(i);
        },
      ),
    );
  }

  // Map (chapter pageIdx, paragraph idx within page) -> absolute
  // paragraph index in the segment, accounting for continuation flags
  // so annotations survive re-pagination at different page sizes.
  // Preserve legacy paragraph-index keys (including continuation pages) so
  // existing saved annotations stay addressable in the `...` menu. Read-along
  // word offsets use `PagedParagraph.startWordIndex` directly and do not
  // depend on this index.
  int _absoluteParagraphIndex(
      TextSegment segment, int pageIdxInChapter, int pIndexInPage) {
    final pages = _pagesForSegment(segment);
    var idx = 0;
    for (var i = 0; i < pageIdxInChapter; i++) {
      idx += pages[i].items.length;
      if (pages[i].endsContinuation) idx -= 1;
    }
    idx += pIndexInPage;
    if (pages[pageIdxInChapter].startsContinuation) idx -= 1;
    return idx;
  }

  int _paragraphStartWordIndex(
      TextSegment segment, int pageIdxInChapter, int pIndexInPage) =>
      _pagesForSegment(segment)[pageIdxInChapter]
          .items[pIndexInPage]
          .startWordIndex;

  Future<void> _onParagraphLongPress(int segIdx, int pageIdxInChapter,
      int pIndexInPage, String text, Offset globalPos) async {
    final segment = _book.segments[segIdx];
    final segId = segment.id;
    final absoluteIdx =
        _absoluteParagraphIndex(segment, pageIdxInChapter, pIndexInPage);

    _ParaAction? action;
    _paragraphMenuOpen = true;
    try {
      action = await _showSelectionMenu(
        context: context,
        anchor: globalPos,
        hasAlignment: _alignment != null,
        existing: _annotations.forParagraph(segId, absoluteIdx),
      );
    } finally {
      _paragraphMenuOpen = false;
    }
    if (action == null || !mounted) return;

    final colors = context.colors;
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    switch (action.type) {
      case _ParaActionType.highlight:
        await _annotations.add(Annotation(
          id: id,
          segmentId: segId,
          paragraphIndex: absoluteIdx,
          kind: AnnotationKind.highlight,
          color: action.color!,
          quote: text,
          createdAt: DateTime.now().toUtc(),
        ));
      case _ParaActionType.bookmark:
        await _annotations.add(Annotation(
          id: id,
          segmentId: segId,
          paragraphIndex: absoluteIdx,
          kind: AnnotationKind.bookmark,
          quote: text,
          createdAt: DateTime.now().toUtc(),
        ));
      case _ParaActionType.note:
        if (!mounted) return;
        String? note;
        _paragraphMenuOpen = true;
        try {
          note = await _promptForNote(initial: null);
        } finally {
          _paragraphMenuOpen = false;
        }
        if (note != null && note.isNotEmpty) {
          await _annotations.add(Annotation(
            id: id,
            segmentId: segId,
            paragraphIndex: absoluteIdx,
            kind: AnnotationKind.note,
            color: HighlightColor.amber,
            quote: text,
            note: note,
            createdAt: DateTime.now().toUtc(),
          ));
        }
      case _ParaActionType.play:
        await _seekToParagraph(
          segment,
          _paragraphStartWordIndex(segment, pageIdxInChapter, pIndexInPage),
        );
      case _ParaActionType.playNeedsAlign:
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
                'Run audio alignment first to play from a specific paragraph.'),
            action: _book.audioPath == null
                ? null
                : SnackBarAction(
                    label: 'Align now',
                    onPressed: _runAlign,
                  ),
          ),
        );
      case _ParaActionType.remove:
        if (action.annotationId != null) {
          await _annotations.remove(action.annotationId!);
        }
    }
    setState(() {}); // rerender to apply highlight color
    // Suppress unused colors warning
    colors.canvas;
  }

  // Called from the in-text selection toolbar (Highlight / Note).
  // start / end are char offsets inside paragraphText. We translate
  // the per-page paragraph index to the absolute one using the same
  // continuation-aware walk as _onParagraphLongPress.
  Future<void> _onSelectionAction(
    int segIdx,
    int pageIdxInChapter,
    int pIndexInPage,
    String paragraphText,
    int start,
    int end,
    _ParaActionType type,
  ) async {
    if (start >= end) return;
    final segment = _book.segments[segIdx];
    final segId = segment.id;
    final absoluteIdx =
        _absoluteParagraphIndex(segment, pageIdxInChapter, pIndexInPage);
    final quote = paragraphText.substring(start, end);
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);

    switch (type) {
      case _ParaActionType.highlight:
        await _annotations.add(Annotation(
          id: id,
          segmentId: segId,
          paragraphIndex: absoluteIdx,
          kind: AnnotationKind.highlight,
          color: widget.defaultHighlightColor,
          quote: quote,
          quoteStart: start,
          quoteEnd: end,
          createdAt: DateTime.now().toUtc(),
        ));
      case _ParaActionType.note:
        if (!mounted) return;
        String? note;
        _paragraphMenuOpen = true;
        try {
          note = await _promptForNote(initial: null);
        } finally {
          _paragraphMenuOpen = false;
        }
        if (note != null && note.isNotEmpty) {
          await _annotations.add(Annotation(
            id: id,
            segmentId: segId,
            paragraphIndex: absoluteIdx,
            kind: AnnotationKind.note,
            color: widget.defaultHighlightColor,
            quote: quote,
            quoteStart: start,
            quoteEnd: end,
            note: note,
            createdAt: DateTime.now().toUtc(),
          ));
        }
      case _ParaActionType.bookmark:
      case _ParaActionType.play:
      case _ParaActionType.playNeedsAlign:
      case _ParaActionType.remove:
        // Selection toolbar only offers highlight + note; the rest live
        // on the ... button for the whole paragraph.
        break;
    }
    if (!mounted) return;
    setState(() {});
  }

  Future<String?> _promptForNote({String? initial}) {
    final controller = TextEditingController(text: initial ?? '');
    return showDialog<String>(
      context: context,
      builder: (dialog) {
        final colors = dialog.colors;
        return AlertDialog(
          backgroundColor: colors.canvas,
          title: Text('Note', style: TextStyle(color: colors.ink)),
          content: TextField(
            controller: controller,
            autofocus: true,
            minLines: 3,
            maxLines: 6,
            style: TextStyle(color: colors.ink),
            decoration: InputDecoration(
              hintText: 'Type your note…',
              hintStyle: TextStyle(color: colors.inkMuted),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(),
              child: Text('Cancel',
                  style: TextStyle(color: colors.inkSoft)),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(dialog).pop(controller.text.trim()),
              child: Text('Save',
                  style: TextStyle(color: colors.accent)),
            ),
          ],
        );
      },
    );
  }

  void _flipBy(int direction) {
    if (!_pageController.hasClients || _flatIndex.isEmpty) return;
    final step = (_spreadMode ? 2 : 1) * direction;
    final target = _pageController.effectivePage + step;
    if (target < 0 || target >= _flatIndex.length) return;
    unawaited(_pageController.animateToPage(target, fromUser: true));
  }

  KeyEventResult _handleReaderKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.pageDown ||
        event.logicalKey == LogicalKeyboardKey.space) {
      _flipBy(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
        event.logicalKey == LogicalKeyboardKey.pageUp) {
      _flipBy(-1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final size = MediaQuery.sizeOf(context);
    // Two-page spread when the viewport is wide enough to fit two
    // readable columns AND not extremely tall relative to its width.
    // 600 dp is Material's compact / medium boundary; the 0.8 aspect
    // floor lets near-square viewports (Pixel 10 Pro Fold inner display
    // is ~852×883 dp open) qualify even when they're nominally portrait,
    // while still keeping phones (typical aspect ≥ 2.0:1) on single.
    // Toggling rebuilds the PageView controller so granular page math
    // swaps in lockstep.
    final wantsSpread =
        size.width >= 600 && (size.width / size.height) >= 0.8;
    if (wantsSpread != _spreadMode) {
      _spreadMode = wantsSpread;
      _swapControllerForMode(wantsSpread);
    }
    // Mobile collapses chrome on tap to give the page maximum room.
    // Desktop keeps it visible since the window already has plenty.
    final showChrome = !isMobile || _chromeShown;

    return Focus(
      autofocus: true,
      onKeyEvent: _handleReaderKey,
      child: Scaffold(
        backgroundColor: colors.canvasCool,
        body: ListenableBuilder(
          listenable: _annotations,
          builder: (_, _) => Stack(
            children: [
              SafeArea(
                child: ReaderShell(
                  rail: isMobile ? null : _buildRail(),
                  header: showChrome ? _buildHeader() : null,
                  alignBanner: _aligning && _alignStage != null
                      ? _AlignBanner(stage: _alignStage!, colors: colors)
                      : null,
                  pageView: _readerPageView(spread: wantsSpread),
                  audioBar: showChrome ? _buildAudioBar() : null,
                ),
              ),
              if (_showAlignFullscreen && _alignStage != null)
                Positioned.fill(
                  child: _AlignmentFullscreen(
                    book: _book,
                    stage: _alignStage!,
                    colors: colors,
                    onContinueInBackground: () =>
                        setState(() => _showAlignFullscreen = false),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() => ReaderHeader(
        title: _displayChapterLabel(_segmentIndex),
        onBack: () => Navigator.of(context).pop(),
        onChapters: _showChapters,
        onOverflow: _showOverflowMenu,
      );

  Widget _buildAudioBar() => ReaderAudioBar(
        player: _player,
        book: _book,
        hasAlignment: _alignment != null,
        isAligning: _aligning,
        onAttach: _attachAudio,
        onAlign: _runAlign,
        onReplaceAudio: _attachAudio,
        onShowSheet: _showAudioSheet,
      );

  Widget _buildRail() => ReaderChapterRail(
        book: _book,
        annotations: _annotations,
        currentSegmentIndex: _segmentIndex,
        tab: _railTab,
        expanded: _railExpanded,
        onTabChange: _setRailTab,
        onTabAndExpand: _setRailTabAndExpand,
        onCollapse: () => _setRailExpanded(false),
        onExpand: () => _setRailExpanded(true),
        onPickChapter: _goToSegment,
        onJumpToAnnotation: (a) {
          final i = _book.segments.indexWhere((s) => s.id == a.segmentId);
          if (i >= 0) _goToSegment(i);
        },
        onSettings: _openSettingsSheet,
        onBackToLibrary: () => Navigator.of(context).pop(),
      );


  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.canvas,
      isScrollControlled: true,
      builder: (sheet) {
        final colors = sheet.colors;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              ListTile(
                leading: Icon(Icons.bookmarks_outlined, color: colors.inkSoft),
                title: Text('All annotations',
                    style: TextStyle(color: colors.ink)),
                onTap: () {
                  Navigator.of(sheet).pop();
                  _showAnnotations();
                },
              ),
              if (_book.audioPath != null)
                ListTile(
                  leading: Icon(
                    _alignment == null ? Icons.auto_awesome : Icons.refresh,
                    color: colors.accent,
                  ),
                  title: Text(
                    _alignment == null
                        ? 'Align audio with text'
                        : 'Re-align audio with text',
                    style: TextStyle(color: colors.accent),
                  ),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    _runAlign();
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  /// Page surface used by both phone and tablet. `spread` controls
  /// two-up vs one-up layout. The controller's `page` is the global
  /// page index in both modes — in spread mode it just rounds down to
  /// the nearest even number to anchor the displayed pair.
  Widget _readerPageView({required bool spread}) {
    final colors = context.colors;
    return CurlPageView(
      key: ValueKey(spread ? 'reader-spread' : 'reader-single'),
      controller: _pageController,
      pageCount: _flatIndex.length,
      spread: spread,
      pageTurnMode: widget.pageTurnMode,
      swipeEnabled: widget.swipeToFlipEnabled,
      pageInsets: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      onPageChanged: _onPageChanged,
      onMiddleTap: () => setState(() => _chromeShown = !_chromeShown),
      onUserTurnInteraction: _onUserTurnInteraction,
      pageBuilder: (leafCtx, idx) {
        if (idx < 0 || idx >= _flatIndex.length) {
          return Container(color: colors.canvas);
        }
        return _buildFlatPage(leafCtx, idx);
      },
    );
  }

  Widget _buildFlatPage(BuildContext leafCtx, int idx) {
    final m = _flatIndex[idx];
    final seg = _book.segments[m.seg];
    final page = _pagesForSegment(seg)[m.page];
    final colors = context.colors;
    // Page card chrome — same cue as iOS: rounded corners + hairline +
    // drop shadow on a cooler canvas so the page reads as a real leaf
    // rather than pasted onto the device. Outer padding is supplied by
    // CurlPageView via `pageInsets` so the curl shader's container rect
    // matches the visible card. In spread mode we drop the rounding on
    // the spine-side corners so the two pages meet flush, like the
    // facing pages of a real book.
    final side = LeafSideScope.of(leafCtx);
    const outerRadius = Radius.circular(6);
    final borderRadius = switch (side) {
      LeafSide.single => const BorderRadius.all(outerRadius),
      LeafSide.left => const BorderRadius.only(
          topLeft: outerRadius, bottomLeft: outerRadius),
      LeafSide.right => const BorderRadius.only(
          topRight: outerRadius, bottomRight: outerRadius),
    };
    return Container(
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: borderRadius,
        border: Border.all(color: colors.hairlineStrong),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: _PageView(
        page: page,
        pageIdx: m.page,
        chapterLabel: _displayChapterLabel(m.seg),
        annotations: _annotations,
        segmentId: seg.id,
        readAlongController: _readAlongController,
        onSelectionActiveChanged: _onSelectionActiveChanged,
        onParagraphLongPress: (pIdx, text, globalPos) =>
            _onParagraphLongPress(m.seg, m.page, pIdx, text, globalPos),
        onSelectionAction: (pIdx, text, start, end, type) =>
            _onSelectionAction(m.seg, m.page, pIdx, text, start, end, type),
      ),
    );
  }
}

