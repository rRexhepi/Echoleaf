import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, visibleForTesting;
import 'package:flutter/gestures.dart'
    show
        EagerGestureRecognizer,
        PointerScrollEvent,
        kPrimaryMouseButton,
        kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderObjectWithLayoutCallbackMixin, RenderProxyBox;
import 'package:flutter/semantics.dart' show CustomSemanticsAction, OrdinalSortKey;
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../alignment/aligner.dart' show isWordSeparatorCodeUnit, tokenizeWords;
import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart';
import '../annotations/annotation_exchange.dart';
import '../annotations/annotation_store.dart';
import '../annotations/annotation_types.dart';
import '../audio/audio_coordinator.dart';
import '../audio/audio_player.dart';
import '../audio/audiobook_chapters.dart';
import '../formats/supported_formats.dart';
import '../import/epub_reader_presentation.dart';
import '../library/audiobook_offer.dart';
import '../main.dart' show activeReadAlongMode, saveReadAlongMode;
import '../persistence/library_storage.dart';
import '../persistence/reading_progress.dart';
import '../platform/form_factor.dart';
import '../state/library_store.dart';
import '../theme.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_file_io.dart';
import 'alignment_notice_host.dart';
import 'alignment_progress_screen.dart';
import 'audio_sheet.dart';
import 'bedside_face.dart';
import 'curl_page_view.dart';
import 'model_download_prompt.dart';
import 'page_turn_mode.dart';
import 'paginator.dart';
import 'paragraph_typography.dart';
import 'read_along_tracker.dart';
import 'reader_layout.dart';
import 'reader_page_bookmarks.dart';
import 'reader_settings.dart';
import 'reader_settings_sheet.dart';
import 'reader_theme.dart';

part 'reader_widgets.dart';
part 'reader_scroll.dart';
part 'reader_header.dart';
part 'reader_page_bookmark_controls.dart';
part 'reader_audio_bar.dart';
part 'reader_chapter_nav.dart';
part 'reader_shell.dart';
part 'reader_progress.dart';

const _kHeaderHeight = 44.0;

/// Set once the reader has shown "Tap the middle of the page to show or hide
/// the controls." on this device (brief 40 C1). Apple's key.
const kReaderControlsHintShownPref = 'inkandecho.readerControlsHintShown';
const _kBodyFontSize = 17.0;
const _kBodyLineHeight = 25.0 / 17.0;
// Legacy fixed word-budget constants kept for migrating old `book.json`
// progress (`currentPageInChapter` without `currentWordIndex`) and for
// deterministic `wordsPerPageOverride` widget tests.
const _kWordsPerPageDesktop = 170;
const _kWordsPerPageMobile = 110;
int get _kWordsPerPage => isMobile ? _kWordsPerPageMobile : _kWordsPerPageDesktop;

// Opt-in cold chapter pagination timing via:
//   --dart-define=ECHOLEAF_PROFILE_PAGINATION=true
// Defaults off so production/normal debug builds stay silent.
const bool _kProfilePagination = bool.fromEnvironment(
  'ECHOLEAF_PROFILE_PAGINATION',
  defaultValue: false,
);

class ReaderScreen extends StatefulWidget {
  final LibraryStore store;
  final StoredBook book;
  final AudioCoordinator? audioCoordinator;
  final PageTurnMode pageTurnMode;
  final HighlightColor defaultHighlightColor;
  final bool swipeToFlipEnabled;
  final ReadAlongMode readAlongMode;
  final ValueChanged<String?>? onOpened;

  /// Brief 40 C7: the book was just imported without its audiobook, so the
  /// reader asks once whether to add it.
  final bool justImportedWithoutAudio;

  /// Brief 40 C7: the library card's Add Audiobook… opened this reader to
  /// pick the audio file.
  final bool openAudioPickerOnStart;

  /// Brief 40 C11: opens the app's Settings from the reader.
  final VoidCallback? onOpenSettings;
  @visibleForTesting
  final InkAndEchoAudioPlayer? player;
  @visibleForTesting
  final AlignmentMap? initialAlignment;
  @visibleForTesting
  final AnnotationStore? annotationStore;
  @visibleForTesting
  final DateTime Function()? clock;
  @visibleForTesting
  final int? wordsPerPageOverride;
  @visibleForTesting
  final ValueChanged<String>? onSegmentPaginated;
  @visibleForTesting
  final Future<AppFileExportOutcome> Function({
    required BuildContext context,
    required String dialogTitle,
    required String fileName,
    required String mimeType,
    required List<String> allowedExtensions,
    required Future<void> Function(File destination) writeFile,
  })?
  exportFileOverride;
  @visibleForTesting
  final Future<File?> Function({
    required String dialogTitle,
    required List<String> allowedExtensions,
  })?
  pickFileOverride;
  @visibleForTesting
  final String? appVersionOverride;

  /// Opens the reader the way it opened before brief 40 C1: controls
  /// hidden, no automatic hide and no hint. Only for tests written for
  /// that start.
  @visibleForTesting
  final bool openImmersive;

  const ReaderScreen({
    super.key,
    required this.store,
    required this.book,
    this.audioCoordinator,
    this.pageTurnMode = PageTurnMode.curl,
    this.defaultHighlightColor = HighlightColor.amber,
    this.swipeToFlipEnabled = true,
    this.readAlongMode = ReadAlongMode.sentence,
    this.onOpened,
    this.justImportedWithoutAudio = false,
    this.openAudioPickerOnStart = false,
    this.onOpenSettings,
    this.player,
    this.initialAlignment,
    this.annotationStore,
    this.clock,
    this.wordsPerPageOverride,
    this.onSegmentPaginated,
    this.exportFileOverride,
    this.pickFileOverride,
    this.appVersionOverride,
    this.openImmersive = false,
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
  // Segment-local `tokenizeWords` anchor preserved across spread/scale/resize
  // round-trips without drift; only updated on explicit navigation.
  int _anchorWordIndex = 0;
  List<int> _wordOffsets = const [0];
  int _totalWordCount = 0;
  int _progressEpoch = 0;
  int _audioProgressEpoch = 0;
  ScaffoldMessengerState? _scaffoldMessenger;
  bool _reportedProgressSaveFailure = false;
  bool _desktopAudioHydrating = false;
  late final DateTime _openedAt;
  final PaginationCache _paginationCache = PaginationCache();
  final Map<String, List<SegmentParagraph>> _parsedParagraphsBySegment = {};
  final Map<String, ChapterOpeningData> _chapterOpeningsBySegment = {};
  Map<String, ReaderSectionPresentation> _readerPresentation = const {};
  final GlobalKey _pageAreaKey = GlobalKey();
  Offset? _lastBodyPointerDown;
  final Map<String, String> _notesSignatureBySegment = {};
  final Map<String, String> _cachedNotesSigBySegment = {};
  int _cachedNotesRevision = -1;
  int _lastAnnotationsRevision = -1;
  _ReaderLayoutInputs? _lastLayoutInputs;
  _ReaderPageMetrics? _activeMetrics;
  // Bounded-window measured pages per segment under `_activeMetrics` (null =
  // unmeasured placeholder occupying `_placeholderPageCounts[i]` slots).
  List<List<ReaderPage>?> _activeSegmentPages = [];
  List<int> _placeholderPageCounts = [];
  List<int> _appliedSegmentCounts = [];
  bool _offsetsDirty = true;
  // Cumulative page offset per segment so chapter jumps and global↔(seg,page)
  // lookups stay O(1) / O(log N) without eagerly paginating the whole novel.
  final List<int> _segPageOffsets = [];
  int _totalPages = 0;
  final Map<String, int> _segmentIndexById = {};
  bool _deferredFollowAfterLayout = false;

  bool get _useMeasuredPagination => widget.wordsPerPageOverride == null;

  late final InkAndEchoAudioPlayer _player;
  late final bool _ownsPlayer;
  String? _lastObservedLoadedBookId;
  String _lastObservedLoadedTitle = '';
  bool _lastObservedActivePlaying = false;
  late final AnnotationStore _annotations;

  AudioCoordinator? get _coordinator => widget.audioCoordinator;

  /// Whether this reader's book owns the active audio timeline. Always true on
  /// desktop (per-reader player); on mobile, gated on [AudioCoordinator].
  bool get _isActiveAudioBook =>
      _coordinator == null || _coordinator!.isLoaded(_book.id);

  /// Matches Apple `ReaderView.showSwitchToAudioBar`: this book has audio,
  /// another book is currently loaded in the shared coordinator, so offer a
  /// one-tap bar to switch playback to THIS book without hijacking playback.
  bool get _showSwitchToAudioBar =>
      _book.audioPath != null &&
      _coordinator != null &&
      _coordinator!.hasAudio &&
      !_coordinator!.isLoaded(_book.id);
  AlignmentMap? _alignment;
  ReadAlongTracker? _tracker;
  final _readAlongController = _ReadAlongHighlightController();
  final ValueNotifier<({String segmentId, int wordIndex})?>
      _activeAudioLocation = ValueNotifier(null);
  StreamSubscription<Duration>? _readAlongPosSub;
  DateTime? _followSuspendedUntil;
  ({int page, int gen})? _pendingFollowTurn;
  int? _supersededFollowCommitPage;
  int _followTurnGen = 0;
  double? _pendingSeekTargetSeconds;
  DateTime? _pendingSeekDeadline;
  final Set<Object> _activeSelectionTokens = {};
  bool _paragraphMenuOpen = false;
  bool _bedsideOpen = false;
  ValueNotifier<BedsideBookState>? _bedsideState;
  ({int segmentIndex, int wordIndex})? _pendingBedsideAnchor;

  bool get _isFollowHeldByUi =>
      _activeSelectionTokens.isNotEmpty || _paragraphMenuOpen || _bedsideOpen;
  bool _aligning = false;
  bool _audioOperationInProgress = false;
  bool _askingModelDownload = false;
  AlignStage? _alignStage;
  AlignmentJob? _alignJob;
  // LibraryStore owns the job; we hold the local subscription + store listener.
  StreamSubscription<AlignStage>? _alignSub;
  int _lastObservedAlignmentRevision = -1;
  Timer? _progressTimer;
  late final AppLifecycleListener _lifecycleListener;
  // The controls show when a book opens and hide by themselves once: on the
  // first page turn of any kind, or after a quarter screen of scrolling
  // (brief 40 C1, Apple's `ReaderChromeAutoHide`).
  late bool _chromeShown = !widget.openImmersive;
  late bool _chromeAutoHidden = widget.openImmersive;

  // Brief 40 C9: while a sync restore decides the place, nothing turns the
  // page to the narrated word (`restore-place.md` 4.4).
  bool _restoreFollowHold = false;

  final _overlayInsets = ReaderOverlayInsets();
  bool _controlsHintShowing = false;
  String get _chromeTapHint => _chromeShown ? 'hide controls' : 'show controls';
  ReadAlongMode? _readAlongModeOverride;

  ReadAlongMode get _effectiveReadAlongMode =>
      _readAlongModeOverride ?? widget.readAlongMode;

  void _toggleReaderChrome() {
    setState(() {
      _chromeShown = !_chromeShown;
      _controlsHintShowing = false;
    });
  }

  /// The device's first book open shows the middle-tap hint, once.
  Future<void> _maybeShowControlsHint() async {
    if (widget.openImmersive) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(kReaderControlsHintShownPref) == true) return;
      await prefs.setBool(kReaderControlsHintShownPref, true);
    } catch (_) {
      return;
    }
    if (mounted) setState(() => _controlsHintShowing = true);
  }

  /// A page turn of any kind, or a quarter screen of scrolling. The first
  /// one hides the controls, unless TalkBack keeps them showing.
  void _readerDidMove() {
    if (!mounted) return;
    if (_controlsHintShowing) setState(() => _controlsHintShowing = false);
    if (_chromeAutoHidden || MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    _chromeAutoHidden = true;
    if (_chromeShown) setState(() => _chromeShown = false);
  }

  void _setReadAlongMode(ReadAlongMode mode) {
    if (_effectiveReadAlongMode == mode) return;
    setState(() => _readAlongModeOverride = mode);
    activeReadAlongMode.value = mode;
    unawaited(_persistReadAlongMode(mode));
    _syncReadAlongStream();
    _syncReadAlong(allowFollow: false);
    if (_isActiveAudioBook &&
        _player.isPlaying &&
        _effectiveReadAlongMode != ReadAlongMode.off) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncReadAlong(allowFollow: true);
      });
    }
  }

  Future<void> _persistReadAlongMode(ReadAlongMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await saveReadAlongMode(prefs, mode);
    } catch (_) {}
  }

  // Desktop rail state — same model as iOS `iosSidebarVisible` / `sidebarTab`.
  bool _railExpanded = false;
  ReaderSidebarTab _railTab = ReaderSidebarTab.chapters;
  final FocusNode _aaButtonFocusNode = FocusNode(debugLabel: 'reader_aa_button');

  void _setRailExpanded(bool v) => setState(() => _railExpanded = v);
  void _setRailTab(ReaderSidebarTab t) => setState(() => _railTab = t);
  void _setRailTabAndExpand(ReaderSidebarTab t) => setState(() {
        _railTab = t;
        _railExpanded = true;
      });

  // Two-page spread (iPad-landscape parity, `.mid` spineLocation on iOS).
  // `_spreadParity` is `0` for standard `(0,1),(2,3)...` spreads and `1` when
  // unfolding from a compact non-fold cover onto a vertically folding spread
  // places an even cover-screen page on the right leaf `(p-1, p)`.
  bool _spreadMode = false;
  int _spreadParity = 0;
  bool _wasCompactNonFoldCover = false;
  DateTime? _pendingCoverUnfoldUntil;

  // Lightweight cached average glyph advance width used by `build` when
  // resolving fold-shell layout synchronously before `LayoutBuilder` runs.
  Object? _cachedAvgCharWidthKey;
  double _cachedAvgCharWidth = 8.93;

  int _alignSpreadPage(int globalPage) =>
      _spreadMode ? alignSpreadAnchor(globalPage, _spreadParity) : globalPage;

  // Scroll reading mode (`activeReaderSettings.value.scroll`). All scroll
  // bookkeeping lives in `_ReaderScrollState` inside `reader_scroll.dart`.
  bool _scrollMode = false;
  bool _needsPageSyncFromScroll = false;
  late final _ReaderScrollState _scrollState;

  void _setScrollState(VoidCallback fn) => setState(fn);

  @override
  void initState() {
    super.initState();
    _scrollMode = activeReaderSettings.value.scroll;
    _scrollState = _ReaderScrollState();
    activeReaderSettings.addListener(_onReaderSettingsChanged);
    final coordinator = _coordinator;
    _ownsPlayer = coordinator == null && widget.player == null;
    _player = coordinator?.player ?? widget.player ?? InkAndEchoAudioPlayer();
    _player.addListener(_onPlayerChanged);
    if (coordinator != null) {
      _lastObservedLoadedBookId = coordinator.loadedBookId;
      _lastObservedLoadedTitle = coordinator.loadedTitle;
      _lastObservedActivePlaying = coordinator.player.isPlaying;
      coordinator.addListener(_onCoordinatorChanged);
    }
    _book = widget.store.latestBook(widget.book);
    _progressEpoch = widget.store.progressEpochFor(_book.id);
    _audioProgressEpoch = widget.store.audioProgressEpochFor(_book.id);
    _refreshWordMetrics();
    _desktopAudioHydrating = _coordinator == null && _book.audioPath != null;
    _annotations =
        widget.annotationStore ??
        AnnotationStore(storage: widget.store.storage, book: _book);
    if (!_annotations.isLoaded) _annotations.load();
    _segmentIndex = _book.currentSegmentIndex.clamp(
      0,
      _book.segments.isEmpty ? 0 : _book.segments.length - 1,
    );
    _resetSegmentState();

    if (_useMeasuredPagination) {
      // Resolve the saved word anchor immediately (converting legacy page
      // numbers with the old 110/170 word budget when `currentWordIndex` is
      // absent), then defer actual TextPainter pagination to the page-area
      // `LayoutBuilder` where real constraints and TextScaler are known.
      _pageInChapter = _book.currentPageInChapter;
      _anchorWordIndex = _resolveInitialWordAnchor();
      _flushSegmentOffsets();
      _pageController = CurlPageController(initialPage: 0);
    } else {
      _rebuildLegacyAllSegments();
      final saved = _book.segments.isEmpty
          ? 0
          : _book.currentPageInChapter
              .clamp(0, _pagesForSegmentAt(_segmentIndex).length - 1);
      _pageInChapter = saved;
      _anchorWordIndex = _book.segments.isEmpty
          ? 0
          : (_pagesForSegmentAt(_segmentIndex)[saved].firstWordIndex ?? 0);
      _pageController = CurlPageController(
        initialPage:
            _book.segments.isEmpty ? 0 : _globalIndex(_segmentIndex, saved),
      );
    }
    _openedAt = _now().toUtc();
    unawaited(
      widget.store.markBookOpened(
        _book,
        wordIndex: _anchorWordIndex,
        globalWordIndex: _anchorGlobalWordIndex(),
        totalWordCount: _totalWordCount,
        openedAt: _openedAt,
        expectedProgressEpoch: _progressEpoch,
        persist: false,
      ),
    );
    if (widget.initialAlignment != null) {
      _alignment = widget.initialAlignment;
      _rebuildTracker(allowFollow: false);
      if (_isActiveAudioBook && _player.isPlaying) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncReadAlong(allowFollow: true);
        });
      }
    }
    widget.onOpened?.call(_book.id);
    if (_coordinator == null) {
      _player.initSession();
    }
    _loadInitialAudioState();
    unawaited(_loadReaderPresentation());
    _lastObservedAlignmentRevision = widget.store.alignmentRevision;
    widget.store.addListener(_onStoreChanged);
    final existing = widget.store.alignmentJobFor(_book.id);
    if (existing != null && !existing.isCompleted) {
      _attachToAlignmentJob(existing);
    }
    _progressTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _persistProgress());
    unawaited(_maybeShowControlsHint());
    if (widget.openAudioPickerOnStart && _book.audioPath == null) {
      // The library card's Add Audiobook… (brief 40 C7).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _book.audioPath == null) unawaited(_attachAudio());
      });
    } else if (widget.justImportedWithoutAudio && _book.audioPath == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_offerAudiobookAfterImport()),
      );
    }
    // Flutter synthesizes `hidden` before `paused` on mobile and desktop, so
    // `onHide` covers backgrounding with a single write while `onExitRequested`
    // awaits `LibraryStore`'s serialized write queue before desktop exit.
    _lifecycleListener = AppLifecycleListener(
      onHide: () => unawaited(_persistProgress()),
      onExitRequested: () async {
        try {
          await _persistProgress();
        } catch (_) {}
        return ui.AppExitResponse.exit;
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scaffoldMessenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void didUpdateWidget(covariant ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.readAlongMode != oldWidget.readAlongMode) {
      _readAlongModeOverride = null;
      _syncReadAlongStream();
      _syncReadAlong(allowFollow: false);
      if (_isActiveAudioBook &&
          _player.isPlaying &&
          _effectiveReadAlongMode != ReadAlongMode.off) {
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
          _refreshWordMetrics();
          _readerPresentation = const {};
          _paginationCache.invalidateAll();
          _parsedParagraphsBySegment.clear();
          _chapterOpeningsBySegment.clear();
          _notesSignatureBySegment.clear();
          _cachedNotesSigBySegment.clear();
          _cachedNotesRevision = -1;
          _scrollState.invalidateSegments();
          _resetSegmentState();
          _segmentIndex = _book.segments.isEmpty
              ? 0
              : _segmentIndex.clamp(0, _book.segments.length - 1);
          if (_book.segments.isEmpty) {
            _pageInChapter = 0;
            _anchorWordIndex = 0;
            _flushSegmentOffsets();
          } else if (!_useMeasuredPagination) {
            _rebuildLegacyAllSegments();
            _pageInChapter = _pageInChapter.clamp(
              0,
              _pagesForSegmentAt(_segmentIndex).length - 1,
            );
            _anchorWordIndex =
                _pagesForSegmentAt(_segmentIndex)[_pageInChapter]
                        .firstWordIndex ??
                    0;
          } else if (_scrollMode) {
            _needsPageSyncFromScroll = true;
            _flushSegmentOffsets();
            _scrollState.prepareForAnchor(
              segmentIndex: _segmentIndex,
              wordIndex: _anchorWordIndex,
              alignFraction: 0.0,
            );
          } else if (_activeMetrics != null) {
            final pages = _ensureSegmentMeasured(_segmentIndex);
            _pageInChapter = pageIndexForWord(pages, _anchorWordIndex)
                .clamp(0, pages.length - 1);
            _ensureWindowAround(
              _segmentIndex,
              _pageInChapter,
              preserveSpreadParity: false,
            );
          } else {
            _flushSegmentOffsets();
          }
          if (_totalPages > 0) {
            final page = _globalIndex(_segmentIndex, _pageInChapter);
            _pageController.resetToPageSilently(_alignSpreadPage(page));
          }
        }
      });
      if (textChanged) {
        unawaited(_loadReaderPresentation());
        if (_totalPages > 0 && _alignment != null) {
          _rebuildTracker(allowFollow: true);
        }
      }
    }
    final opened = _book;
    final audioPath = opened.audioPath;
    if (audioPath != null) {
      final coordinator = _coordinator;
      if (coordinator != null) {
        unawaited(coordinator.presentBook(opened));
      } else {
        _desktopAudioHydrating = true;
        unawaited(
          _player
              .loadFile(
                audioPath,
                bookId: opened.id,
                title: opened.title,
                author: opened.author,
              )
              .then((_) async {
                if (!mounted || _book.id != opened.id) return;
                final latest = widget.store.latestBook(opened);
                final seconds = await _resolveInitialDesktopAudioSeconds(
                  latest,
                );
                if (mounted && _book.id == opened.id && seconds != null) {
                  await _player.seekSeconds(seconds);
                }
              })
              .whenComplete(() {
                if (mounted && _book.id == opened.id) {
                  _desktopAudioHydrating = false;
                }
              }),
        );
      }
    } else {
      _desktopAudioHydrating = false;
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

  void _refreshWordMetrics() {
    _wordOffsets = bookWordOffsets(_book.segments);
    _totalWordCount = _wordOffsets.last;
  }

  /// The reader's anchor as a book-wide word index. The library card, the
  /// Continue card and the progress footer all show the percent of this one
  /// word, so it is also what progress saves.
  int _anchorGlobalWordIndex() => globalWordIndexFor(
    _book.segments,
    segmentIndex: _segmentIndex,
    wordIndex: _anchorWordIndex,
    wordOffsets: _wordOffsets,
  );

  Future<void> _persistProgress() async {
    if (!mounted) return;
    if (widget.store.progressEpochFor(_book.id) != _progressEpoch) return;
    final messenger = _scaffoldMessenger;
    final hasAudio = _book.audioPath != null;
    final canSaveAudio =
        hasAudio &&
        (_coordinator != null
            ? (_isActiveAudioBook &&
                  !_coordinator!.isSwitching &&
                  !_coordinator!.isRestoringPositionFor(_book.id) &&
                  _player.isReady &&
                  _player.currentPath == _book.audioPath)
            : (!_desktopAudioHydrating && _player.isReady));
    double? audioSeconds;
    if (canSaveAudio) {
      final posSeconds = _player.position.inMilliseconds / 1000.0;
      final latestAudio = widget.store.latestBook(_book).currentAudioSeconds;
      if (posSeconds >= 0.001 || _player.isPlaying || latestAudio != null) {
        audioSeconds = posSeconds;
      }
    }
    final pendingBedside = _effectiveReadAlongMode != ReadAlongMode.off
        ? _pendingBedsideAnchor
        : null;
    final int saveSegmentIndex;
    final int savePageInChapter;
    final int saveWordIndex;
    final int saveGlobalWordIndex;
    if (pendingBedside != null &&
        pendingBedside.segmentIndex >= 0 &&
        pendingBedside.segmentIndex < _book.segments.length) {
      saveSegmentIndex = pendingBedside.segmentIndex;
      saveWordIndex = pendingBedside.wordIndex;
      final cachedPages = saveSegmentIndex < _activeSegmentPages.length
          ? _activeSegmentPages[saveSegmentIndex]
          : null;
      savePageInChapter = (cachedPages != null && cachedPages.isNotEmpty)
          ? pageIndexForWord(cachedPages, saveWordIndex)
              .clamp(0, cachedPages.length - 1)
          : 0;
      saveGlobalWordIndex = globalWordIndexFor(
        _book.segments,
        segmentIndex: saveSegmentIndex,
        wordIndex: saveWordIndex,
        wordOffsets: _wordOffsets,
      );
    } else {
      saveSegmentIndex = _segmentIndex;
      savePageInChapter = _pageInChapter;
      saveWordIndex = _anchorWordIndex;
      saveGlobalWordIndex = _anchorGlobalWordIndex();
    }
    try {
      await widget.store.updateProgress(
        _book,
        segmentIndex: saveSegmentIndex,
        pageInChapter: savePageInChapter,
        wordIndex: saveWordIndex,
        globalWordIndex: saveGlobalWordIndex,
        totalWordCount: _totalWordCount,
        audioSeconds: audioSeconds,
        lastOpenedAt: _openedAt,
        now: _now(),
        expectedProgressEpoch: _progressEpoch,
      );
      _reportedProgressSaveFailure = false;
    } catch (error, stackTrace) {
      debugPrint('Progress save failed: $error\n$stackTrace');
      if (!_reportedProgressSaveFailure) {
        _reportedProgressSaveFailure = true;
        if (messenger != null && messenger.mounted) {
          messenger
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('Could not save reading progress. $error')),
            );
        }
      }
    }
  }

  void _applyRestoredProgress(StoredBook restored) {
    _pendingBedsideAnchor = null;
    _book = restored;
    _progressEpoch = widget.store.progressEpochFor(restored.id);
    _audioProgressEpoch = widget.store.audioProgressEpochFor(restored.id);
    _refreshWordMetrics();
    if (_book.segments.isEmpty) return;
    final targetSeg = restored.currentSegmentIndex.clamp(
      0,
      _book.segments.length - 1,
    );
    final targetWord = restored.currentWordIndex ?? 0;
    _followTurnGen++;
    _pendingFollowTurn = null;
    if (_scrollMode) {
      _scrollState.prepareForAnchor(
        segmentIndex: targetSeg,
        wordIndex: targetWord,
        alignFraction: 0.0,
      );
      setState(() {
        _segmentIndex = targetSeg;
        _pageInChapter = 0;
        _anchorWordIndex = targetWord;
      });
      _scrollState.notifyProgressChanged(
        segmentIndex: _segmentIndex,
        wordIndex: _anchorWordIndex,
      );
      return;
    }
    if (_useMeasuredPagination && _activeMetrics == null) {
      setState(() {
        _segmentIndex = targetSeg;
        _pageInChapter = 0;
        _anchorWordIndex = targetWord;
      });
      return;
    }
    final pages = _ensureSegmentMeasured(targetSeg);
    final targetPage = pageIndexForWord(pages, targetWord).clamp(
      0,
      pages.length - 1,
    );
    _ensureWindowAround(targetSeg, targetPage, preserveSpreadParity: false);
    final globalIdx = _globalIndex(targetSeg, targetPage);
    final targetAnchor = _alignSpreadPage(globalIdx);
    setState(() {
      _segmentIndex = targetSeg;
      _pageInChapter = targetPage;
      _anchorWordIndex = targetWord;
      _pageController.resetToPageSilently(targetAnchor);
    });
    _scrollState.notifyProgressChanged(
      segmentIndex: _segmentIndex,
      wordIndex: _anchorWordIndex,
    );
  }

  Future<double?> _resolveInitialDesktopAudioSeconds(
    StoredBook book, {
    AlignmentMap? map,
  }) async {
    final saved = book.currentAudioSeconds;
    if (saved != null) return saved;
    AlignmentMap? resolvedMap = map ?? _alignment;
    if (resolvedMap == null && book.alignmentPath != null) {
      try {
        resolvedMap = await widget.store.loadAlignment(book);
      } catch (_) {}
    }
    if (resolvedMap == null) return null;
    final t = AlignmentService.initialAudioSecondsForWord(book, resolvedMap);
    if (t == null) return null;
    final d = _player.duration;
    if (d != null && d > Duration.zero) {
      final maxSeconds = d.inMicroseconds / Duration.microsecondsPerSecond;
      return t > maxSeconds ? maxSeconds : t;
    }
    return t;
  }

  Future<void> _seekDesktopToInitialWordIfNeeded(
    StoredBook book,
    AlignmentMap map,
  ) async {
    if (_coordinator != null ||
        _desktopAudioHydrating ||
        book.audioPath == null ||
        book.currentAudioSeconds != null ||
        !_player.isReady ||
        _player.isPlaying ||
        _player.position != Duration.zero) {
      return;
    }
    final seconds = await _resolveInitialDesktopAudioSeconds(book, map: map);
    if (!mounted ||
        _book.id != book.id ||
        seconds == null ||
        seconds <= 0 ||
        _player.isPlaying ||
        _player.position != Duration.zero ||
        widget.store.latestBook(book).currentAudioSeconds != null) {
      return;
    }
    _desktopAudioHydrating = true;
    try {
      await _player.seekSeconds(seconds);
    } finally {
      if (mounted && _book.id == book.id) {
        _desktopAudioHydrating = false;
      }
    }
  }

  Future<void> _syncRestoredAudioPosition(StoredBook restored) async {
    if (restored.audioPath == null) {
      return;
    }
    final coordinator = _coordinator;
    if (coordinator != null) {
      if (restored.currentAudioSeconds != null &&
          coordinator.isLoaded(restored.id)) {
        await coordinator.syncRestoredPosition(restored);
      }
      return;
    }
    if (!_player.isReady) return;
    final target = (await _resolveInitialDesktopAudioSeconds(restored)) ?? 0.0;
    if (!mounted || _book.id != restored.id) return;
    _desktopAudioHydrating = true;
    try {
      if (_player.isPlaying) {
        await _player.pause();
      }
      if (!mounted || _book.id != restored.id) return;
      if (restored.currentAudioSeconds != null ||
          target > 0 ||
          _player.position != Duration.zero) {
        await _player.seekSeconds(target);
      }
    } finally {
      if (mounted && _book.id == restored.id) {
        _desktopAudioHydrating = false;
      }
    }
  }

  ({int page, int pages}) _resolvePaginatedPageProgress() {
    if (_book.segments.isEmpty) return (page: 1, pages: 1);
    final segIdx = _segmentIndex.clamp(0, _book.segments.length - 1);
    return (
      page: _pageInChapter + 1,
      pages: _activeSegmentPages[segIdx]?.length ?? 1,
    );
  }

  Widget _buildReaderProgress({List<FoldFeature> verticalFolds = const []}) {
    if (_book.segments.isEmpty) return const SizedBox.shrink();
    final settings = activeReaderSettings.value;
    final palette = settings.resolvePalette(
      MediaQuery.platformBrightnessOf(context),
    );
    return ValueListenableBuilder<int>(
      valueListenable: _scrollState.progressRevision,
      builder: (_, _, _) => _ReaderProgressFooter(
        segments: _book.segments,
        alignment: _alignment,
        segmentIndex: _segmentIndex,
        wordIndex: _anchorWordIndex,
        chapterPage: _pageInChapter + 1,
        chapterPages: _activeSegmentPages[_segmentIndex]?.length ?? 1,
        resolvePageProgress: _scrollMode
            ? _resolveScrollPageProgress
            : _resolvePaginatedPageProgress,
        palette: palette,
        margin: settings.margins.fraction,
        player: _isActiveAudioBook ? _player : null,
        verticalFolds: verticalFolds,
      ),
    );
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    final coordinator = _coordinator;
    if (coordinator == null) return;
    final wasOwner = _lastObservedLoadedBookId == _book.id;
    final loadedId = coordinator.loadedBookId;
    final loadedTitle = coordinator.loadedTitle;
    final playing = coordinator.player.isPlaying;
    final ownershipChanged = loadedId != _lastObservedLoadedBookId;
    final switchBarChanged =
        loadedId != _book.id &&
        (loadedTitle != _lastObservedLoadedTitle ||
            playing != _lastObservedActivePlaying);
    _lastObservedLoadedBookId = loadedId;
    _lastObservedLoadedTitle = loadedTitle;
    _lastObservedActivePlaying = playing;
    if (ownershipChanged && wasOwner && !_isActiveAudioBook) {
      unawaited(_persistProgress());
    }
    if (ownershipChanged || switchBarChanged) {
      setState(() {});
    }
    if (ownershipChanged) {
      _onPlayerChanged();
    }
  }

  Future<void> _activateThisBookAudio() async {
    final coordinator = _coordinator;
    if (coordinator == null) return;
    final ok = await coordinator.switchToBook(_book, autoPlay: true);
    if (!ok && mounted) {
      _showAudioMessage('Could not play this audiobook.');
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    activeReaderSettings.removeListener(_onReaderSettingsChanged);
    _readAlongPosSub?.cancel();
    _coordinator?.removeListener(_onCoordinatorChanged);
    _player.removeListener(_onPlayerChanged);
    _readAlongController.markDisposed();
    _bedsideState?.dispose();
    _bedsideState = null;
    _activeAudioLocation.dispose();
    _progressTimer?.cancel();
    _lifecycleListener.dispose();
    unawaited(_persistProgress());
    _alignSub?.cancel();
    _alignJob = null;
    _pageController.dispose();
    _scrollState.dispose();
    _aaButtonFocusNode.dispose();
    _overlayInsets.dispose();
    if (_ownsPlayer) _player.dispose();
    _annotations.dispose();
    super.dispose();
  }

  Future<void> _loadReaderPresentation() async {
    final openedId = _book.id;
    final openedSegments = _book.segments;
    if (openedSegments.isEmpty) return;
    final Directory dir;
    try {
      dir = await widget.store.storage.bookDir(openedId);
    } catch (_) {
      return;
    }
    final epubFile = File('${dir.path}/book.epub');
    if (!epubFile.existsSync()) return;
    final loaded = await extractEpubReaderPresentation(
      epubFile,
      storedSegments: openedSegments,
    );
    if (!mounted ||
        _book.id != openedId ||
        !identical(_book.segments, openedSegments) ||
        loaded.isEmpty) {
      return;
    }

    // Avoid post-open repagination when the scanned EPUB produces no effective
    // classification change (e.g. generic `bodymatter`/`chapter` declarations
    // identical to the current kind) and no front-matter paragraph hints.
    final hasEffectiveChanges = readerPresentationHasEffectiveChanges(
      segments: _book.segments,
      bookTitle: _book.title,
      current: _readerPresentation,
      candidate: loaded,
      parsedParagraphsAt: (i) {
        final seg = _book.segments[i];
        final cached = _parsedParagraphsBySegment[seg.id];
        if (cached != null) return cached;
        if (i <= 4 && seg.text.length <= 2400) {
          final cand = loaded[seg.id];
          if (cand != null &&
              (cand.hasDeclaredKind || cand.paragraphs.isNotEmpty)) {
            return splitSegmentParagraphsWithOffsets(seg.text);
          }
        }
        return null;
      },
    );
    if (!hasEffectiveChanges) return;

    setState(() {
      _readerPresentation = loaded;
      _chapterOpeningsBySegment.clear();
      _paginationCache.invalidateAll();
      _notesSignatureBySegment.clear();
      _scrollState.invalidateSegments();
      if (_useMeasuredPagination) {
        _resetSegmentState();
        if (_scrollMode) {
          _needsPageSyncFromScroll = true;
          _flushSegmentOffsets();
          _scrollState.prepareForAnchor(
            segmentIndex: _segmentIndex,
            wordIndex: _anchorWordIndex,
            alignFraction: 0.0,
          );
        } else if (_activeMetrics != null) {
          final pages = _ensureSegmentMeasured(_segmentIndex);
          _pageInChapter = pageIndexForWord(pages, _anchorWordIndex)
              .clamp(0, pages.length - 1);
          _ensureWindowAround(
            _segmentIndex,
            _pageInChapter,
            preserveSpreadParity: false,
          );
          if (_totalPages > 0) {
            final page = _globalIndex(_segmentIndex, _pageInChapter);
            _pageController.resetToPageSilently(_alignSpreadPage(page));
          }
        } else {
          _flushSegmentOffsets();
        }
      }
    });
  }

  ChapterOpeningData _chapterOpeningForSegment(int segIdx) {
    final seg = _book.segments[segIdx];
    return _chapterOpeningsBySegment.putIfAbsent(
      seg.id,
      () => resolveChapterOpening(
        segments: _book.segments,
        segmentIndex: segIdx,
        paragraphs: _paragraphsForSegment(seg),
        bookTitle: _book.title,
        bookAuthor: _book.author,
        readerPresentation: _readerPresentation,
      ),
    );
  }

  // Sanitized chapter-bar label (never exposes filenames or literal "Cover").
  String _displayChapterLabel(int idx) =>
      _chapterOpeningForSegment(idx).headerLabel;

  int get _wordsPerPage => widget.wordsPerPageOverride ?? _kWordsPerPage;

  DateTime _now() => (widget.clock ?? DateTime.now)();

  int _resolveInitialWordAnchor() {
    if (_book.segments.isEmpty) return 0;
    final savedWord = _book.currentWordIndex;
    if (savedWord != null && savedWord >= 0) return savedWord;
    if (_book.currentPageInChapter > 0) {
      return legacyPageToFirstWordIndex(
        _book.segments[_segmentIndex].text,
        pageInChapter: _book.currentPageInChapter,
        legacyWordsPerPage: _kWordsPerPage,
      );
    }
    return 0;
  }

  void _resetSegmentState() {
    final n = _book.segments.length;
    _activeSegmentPages = List<List<ReaderPage>?>.filled(n, null);
    _placeholderPageCounts = List<int>.filled(n, 1);
    _appliedSegmentCounts = List<int>.filled(n, 0);
    _offsetsDirty = true;
  }

  List<SegmentParagraph> _paragraphsForSegment(TextSegment seg) =>
      _parsedParagraphsBySegment.putIfAbsent(
        seg.id,
        () => splitSegmentParagraphsWithOffsets(seg.text),
      );

  String _notesSignatureForSegment(String segmentId) {
    final rev = _annotations.revision;
    if (_cachedNotesRevision != rev) {
      _cachedNotesSigBySegment.clear();
      _cachedNotesRevision = rev;
    }
    return _cachedNotesSigBySegment.putIfAbsent(segmentId, () {
      final segMarks = _annotations.forSegment(segmentId);
      if (segMarks.isEmpty) return '';
      StringBuffer? buf;
      for (final a in segMarks) {
        if (a.kind != AnnotationKind.note ||
            a.note == null ||
            a.note!.isEmpty) {
          continue;
        }
        buf ??= StringBuffer();
        buf
          ..write(a.id)
          ..write(':')
          ..write(a.paragraphIndex)
          ..write(':')
          ..write(a.quoteStart ?? -1)
          ..write('..')
          ..write(a.quoteEnd ?? -1)
          ..write(':')
          ..write(a.quote.length)
          ..write(':')
          ..write(a.note)
          ..write('\u0000');
      }
      return buf?.toString() ?? '';
    });
  }

  void _setActiveSegmentPages(int segIdx, List<ReaderPage> pages) {
    _activeSegmentPages[segIdx] = pages;
    if (segIdx >= _appliedSegmentCounts.length ||
        pages.length != _appliedSegmentCounts[segIdx]) {
      _offsetsDirty = true;
    }
  }

  List<ReaderPage> _ensureSegmentMeasured(int segIdx) {
    final seg = _book.segments[segIdx];
    final existing = _activeSegmentPages[segIdx];
    if (!_useMeasuredPagination) {
      if (existing != null) return existing;
      final pages = Paginator(wordsPerPage: _wordsPerPage)
          .paginateWithOffsets(_paragraphsForSegment(seg));
      final out = pages.isEmpty ? const [ReaderPage.emptySection()] : pages;
      _setActiveSegmentPages(segIdx, out);
      return out;
    }

    final metrics = _activeMetrics;
    if (metrics == null) {
      return existing ?? const [ReaderPage.emptySection()];
    }

    final notesSig = _notesSignatureForSegment(seg.id);
    if (existing != null && _notesSignatureBySegment[seg.id] == notesSig) {
      return existing;
    }

    final cacheKey = notesSig.isEmpty ? seg.id : '${seg.id}\u0001$notesSig';
    final cached = _paginationCache.get(metrics, cacheKey);
    if (cached != null) {
      _setActiveSegmentPages(segIdx, cached);
      _notesSignatureBySegment[seg.id] = notesSig;
      return cached;
    }

    widget.onSegmentPaginated?.call(seg.id);
    final sw = _kProfilePagination ? (Stopwatch()..start()) : null;
    developer.Timeline.startSync(
      'Echoleaf.paginateSegment',
      arguments: {
        'seg': seg.id,
        'width': metrics.contentWidth,
        'height': metrics.availableHeight,
      },
    );
    late final List<ReaderPage> out;
    try {
      final paragraphs = _paragraphsForSegment(seg);
      final opening = _chapterOpeningForSegment(segIdx);
      if (opening.isCover) {
        final items = [
          for (var pIdx = 0; pIdx < paragraphs.length; pIdx++)
            PagedParagraph(
              text: paragraphs[pIdx].text,
              paragraphIndex: pIdx,
              startWordIndex: paragraphs[pIdx].startWordIndex,
              wordCount: tokenizeWords(paragraphs[pIdx].text).length,
            ),
        ];
        out = [
          items.isEmpty
              ? const ReaderPage.emptySection()
              : ReaderPage(items: List<PagedParagraph>.unmodifiable(items)),
        ];
      } else {
        final geometry = metrics.geometryForChapter(opening);
        final startIdx = opening.firstBodyParagraphIndex < paragraphs.length
            ? opening.firstBodyParagraphIndex
            : 0;
        final pages = paginateByMeasuredHeightWithOffsets(
          paragraphs: paragraphs,
          geometry: geometry,
          lineUnit: metrics.lineUnit,
          startParagraphIndex: startIdx,
          measureChunk: (text, pIdx, chunkCharOffset, width) =>
              metrics.measureParagraphChunkHeight(
            text,
            pIdx,
            chunkCharOffset,
            width,
            opening,
          ),
          extraHeight: notesSig.isEmpty
              ? null
              : (text, pIdx, chunkCharOffset, width) =>
                  metrics.measureNoteExtraHeight(
                    _annotations,
                    seg.id,
                    pIdx,
                    chunkCharOffset,
                    text.length,
                    paragraphs,
                    width,
                  ),
        );
        out = pages.isEmpty ? const [ReaderPage.emptySection()] : pages;
      }
    } finally {
      developer.Timeline.finishSync();
    }
    if (sw != null) {
      sw.stop();
      final words = out.fold<int>(
        0,
        (acc, p) => acc + p.items.fold<int>(0, (s, item) => s + item.wordCount),
      );
      debugPrint(
        'Echoleaf.pagination cold-miss seg=${seg.id} '
        'words=$words pages=${out.length} '
        'width=${metrics.contentWidth.toStringAsFixed(1)} '
        'height=${metrics.availableHeight.toStringAsFixed(1)} '
        'elapsedMs=${(sw.elapsedMicroseconds / 1000.0).toStringAsFixed(2)}',
      );
    }

    _paginationCache.put(metrics, cacheKey, out);
    _setActiveSegmentPages(segIdx, out);
    _notesSignatureBySegment[seg.id] = notesSig;
    return out;
  }

  List<ReaderPage> _pagesForSegmentAt(int segIdx) =>
      _ensureSegmentMeasured(segIdx);

  void _rebuildLegacyAllSegments() {
    for (var i = 0; i < _book.segments.length; i++) {
      _ensureSegmentMeasured(i);
    }
    _flushSegmentOffsets();
  }

  /// Rebuilds `_segPageOffsets` and `_totalPages` whenever any segment's page
  /// count (or placeholder count) changed since the last flush. Returns `true`
  /// iff any offset or `_totalPages` changed.
  bool _flushSegmentOffsets() {
    final n = _book.segments.length;
    if (!_offsetsDirty && _segPageOffsets.length == n) {
      return false;
    }
    var changed = _segPageOffsets.length != n;
    _segPageOffsets.clear();
    _segmentIndexById.clear();
    if (_appliedSegmentCounts.length != n) {
      _appliedSegmentCounts = List<int>.filled(n, 0);
      changed = true;
    }
    if (_placeholderPageCounts.length != n) {
      _placeholderPageCounts = List<int>.filled(n, 1);
      changed = true;
    }
    var offset = 0;
    for (var i = 0; i < n; i++) {
      _segPageOffsets.add(offset);
      _segmentIndexById[_book.segments[i].id] = i;
      final count = _activeSegmentPages[i]?.length ?? _placeholderPageCounts[i];
      if (_appliedSegmentCounts[i] != count) {
        _appliedSegmentCounts[i] = count;
        changed = true;
      }
      offset += count;
    }
    _totalPages = offset;
    _offsetsDirty = false;
    return changed;
  }

  /// Ensures [segIdx] and enough neighboring chapters behind (≥2 pages) and
  /// ahead (≥3 pages) are measured so single/spread turns and Curl snapshots
  /// always see real pages without eagerly paginating the whole novel.
  ///
  /// When [preserveSpreadParity] is `true` in spread mode, any odd page-count
  /// shift before [parityAnchorSeg] (defaulting to [segIdx]) is absorbed by
  /// flipping the placeholder count (`1 <-> 2`) of the nearest earlier
  /// unmeasured segment so the currently displayed spread pair never snaps or
  /// skips a page mid-session.
  ///
  /// Returns `true` if any segment page count (and thus `_segPageOffsets` or
  /// `_totalPages`) changed.
  bool _ensureWindowAround(
    int segIdx,
    int pageInSeg, {
    bool preserveSpreadParity = false,
    int? parityAnchorSeg,
  }) {
    if (_book.segments.isEmpty) return false;
    if (_useMeasuredPagination && _activeMetrics == null) return false;

    final anchorSeg = parityAnchorSeg ?? segIdx;
    final int? oldAnchorOffset =
        (preserveSpreadParity &&
                _spreadMode &&
                anchorSeg >= 0 &&
                anchorSeg < _segPageOffsets.length)
            ? _segPageOffsets[anchorSeg]
            : null;

    final segPages = _ensureSegmentMeasured(segIdx);
    final clampedPage = pageInSeg.clamp(0, segPages.length - 1);

    var pagesBehind = clampedPage;
    var prevSeg = segIdx - 1;
    while (pagesBehind < 2 && prevSeg >= 0) {
      pagesBehind += _ensureSegmentMeasured(prevSeg).length;
      prevSeg--;
    }
    // In spread mode when opening/jumping to segment 1, also measure segment 0
    // upfront so there is no unmeasured segment 0 left to flip parity later.
    if (_spreadMode &&
        !preserveSpreadParity &&
        segIdx == 1 &&
        _activeSegmentPages[0] == null) {
      _ensureSegmentMeasured(0);
    }

    var pagesAhead = (segPages.length - 1) - clampedPage;
    var nextSeg = segIdx + 1;
    while (pagesAhead < 3 && nextSeg < _book.segments.length) {
      pagesAhead += _ensureSegmentMeasured(nextSeg).length;
      nextSeg++;
    }

    var offsetsChanged = _flushSegmentOffsets();

    if (oldAnchorOffset != null && offsetsChanged) {
      final newAnchorOffset = _segPageOffsets[anchorSeg];
      if ((newAnchorOffset - oldAnchorOffset).isOdd) {
        for (var u = anchorSeg - 1; u >= 0; u--) {
          if (_activeSegmentPages[u] == null) {
            _placeholderPageCounts[u] = _placeholderPageCounts[u] == 1 ? 2 : 1;
            _offsetsDirty = true;
            _flushSegmentOffsets();
            break;
          }
        }
      }
    }

    return offsetsChanged;
  }

  ({int seg, int page}) _locationForGlobalPage(int globalIdx) {
    _flushSegmentOffsets();
    var lo = 0;
    var hi = _segPageOffsets.length - 1;
    var seg = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_segPageOffsets[mid] <= globalIdx) {
        seg = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return (seg: seg, page: globalIdx - _segPageOffsets[seg]);
  }

  int _globalIndex(int seg, int page) {
    _flushSegmentOffsets();
    return _segPageOffsets[seg] + page;
  }

  void _rebuildTracker({required bool allowFollow}) {
    // A sync restore holds follow until its place is decided (C9 4.4).
    allowFollow = allowFollow && !_restoreFollowHold;
    final map = _alignment;
    _tracker =
        map == null ? null : ReadAlongTracker(map, segments: _book.segments);
    _syncReadAlongStream();
    _syncReadAlong(allowFollow: allowFollow);
    _syncBedsideState();
  }

  bool get _shouldStreamReadAlong =>
      _isActiveAudioBook &&
      _player.isPlaying &&
      _tracker != null &&
      _effectiveReadAlongMode != ReadAlongMode.off &&
      !_bedsideOpen;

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
    if (_bedsideOpen) {
      _syncReadAlongStream();
      return;
    }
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
    final mode = _effectiveReadAlongMode;
    if (!_isActiveAudioBook || tracker == null || mode == ReadAlongMode.off) {
      _readAlongController.update(null, ReadAlongMode.off);
      if (_activeAudioLocation.value != null) {
        _activeAudioLocation.value = null;
      }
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
    final nextAudioLoc = highlight == null
        ? null
        : (segmentId: highlight.segmentId, wordIndex: highlight.wordIndex);
    if (_activeAudioLocation.value != nextAudioLoc) {
      _activeAudioLocation.value = nextAudioLoc;
    }
    if (allowFollow && highlight != null) {
      _maybeFollowHighlight(highlight);
    }
  }

  void _suspendFollow() {
    _pendingCoverUnfoldUntil = null;
    _followSuspendedUntil = _now().add(_kManualFollowSuspend);
  }

  void _onUserTurnInteraction() {
    _followTurnGen++;
    _pendingFollowTurn = null;
    _scrollState.cancelFollow();
    _pendingSeekTargetSeconds = null;
    _pendingSeekDeadline = null;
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
        : (_totalPages == 0 ? 0 : _globalIndex(_segmentIndex, _pageInChapter));
    final clamped = _totalPages == 0 ? 0 : raw.clamp(0, _totalPages - 1);
    return _alignSpreadPage(clamped);
  }

  bool _isGlobalPageVisible(int globalPage, {required int anchor}) =>
      _spreadMode
          ? (globalPage == anchor || globalPage == anchor + 1)
          : (globalPage == anchor);

  void _maybeFollowHighlight(ReadAlongHighlight highlight) {
    if (_restoreFollowHold) return;
    if (_scrollMode) {
      _maybeFollowHighlightInScroll(highlight);
      return;
    }
    if (!_isActiveAudioBook ||
        !_player.isPlaying ||
        _effectiveReadAlongMode == ReadAlongMode.off) {
      return;
    }
    if (_useMeasuredPagination && _activeMetrics == null) {
      _deferredFollowAfterLayout = true;
      return;
    }
    if (_totalPages == 0) return;
    if (_pageController.isUserInteracting || _isFollowHeldByUi) return;

    final targetSegIdx = _segmentIndexById[highlight.segmentId];
    if (targetSegIdx == null) return;

    final oldAnchor = _displayedPageAnchor();
    final oldLoc = _locationForGlobalPage(oldAnchor);

    final targetPages = _ensureSegmentMeasured(targetSegIdx);
    final targetPageInSeg =
        pageIndexForWordOrNull(targetPages, highlight.wordIndex);
    if (targetPageInSeg == null) {
      _flushSegmentOffsets();
      return;
    }
    final offsetsChanged = _ensureWindowAround(
      targetSegIdx,
      targetPageInSeg,
      preserveSpreadParity: true,
      parityAnchorSeg: oldLoc.seg,
    );

    final currentGlobal = _globalIndex(oldLoc.seg, oldLoc.page);
    final currentAnchor = _alignSpreadPage(currentGlobal);
    final targetGlobal = _globalIndex(targetSegIdx, targetPageInSeg);

    if (offsetsChanged) {
      if (currentAnchor != oldAnchor) {
        _pageController.resetToPageSilently(currentAnchor);
      }
      // Rebuild CurlPageView so `widget.pageCount` reflects the newly measured
      // segment(s) before `animateToPage` checks `target < widget.pageCount`.
      setState(() {});
    }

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

    final targetAnchor = _alignSpreadPage(targetGlobal);
    if (targetAnchor == currentAnchor) return;
    if (_pendingFollowTurn?.page == targetAnchor) return;

    if (!_pageController.hasClients) {
      _jumpToGlobalPage(targetAnchor, fromFollow: true);
      return;
    }

    final previousFollowPage = offsetsChanged ? null : _pendingFollowTurn?.page;
    final gen = ++_followTurnGen;
    _pendingFollowTurn = (page: targetAnchor, gen: gen);

    void dispatchFollowTurn() {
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
    }

    if (offsetsChanged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _followTurnGen != gen) return;
        if (_pageController.isUserInteracting || _isFollowHeldByUi) {
          if (_pendingFollowTurn?.gen == gen) _pendingFollowTurn = null;
          return;
        }
        dispatchFollowTurn();
      });
    } else {
      dispatchFollowTurn();
    }
  }

  void _jumpToGlobalPage(int targetAnchor, {required bool fromFollow}) {
    if (targetAnchor < 0 || targetAnchor >= _totalPages) return;
    final m = _locationForGlobalPage(targetAnchor);
    final pages = _ensureSegmentMeasured(m.seg);
    final pageInSeg = m.page.clamp(0, pages.length - 1);
    _ensureWindowAround(m.seg, pageInSeg, preserveSpreadParity: false);
    final resolvedGlobal = _globalIndex(m.seg, pageInSeg);
    final resolvedAnchor = _alignSpreadPage(resolvedGlobal);
    _followTurnGen++;
    _pendingFollowTurn = null;
    if (!fromFollow) {
      _suspendFollow();
    }
    setState(() {
      _segmentIndex = m.seg;
      _pageInChapter = pageInSeg;
      _anchorWordIndex = pages[pageInSeg].firstWordIndex ?? 0;
      _pageController.resetToPageSilently(resolvedAnchor);
    });
    // Follow jumps (including live scrubber drags while playing) rely on the
    // 2 s progress timer and dispose() to avoid hammering disk per tick.
    if (!fromFollow) {
      _persistProgress();
    }
  }

  void _goToSegment(int i, {bool toLastPage = false}) {
    if (_scrollMode) {
      _goToSegmentInScroll(i, toLastPage: toLastPage);
      return;
    }
    if (i < 0 || i >= _book.segments.length) return;
    _onUserTurnInteraction();
    if (_useMeasuredPagination && _activeMetrics == null) {
      setState(() {
        _segmentIndex = i;
        _pageInChapter = 0;
        _anchorWordIndex = 0;
      });
      unawaited(_persistProgress());
      return;
    }
    final pages = _ensureSegmentMeasured(i);
    final targetPage = toLastPage ? pages.length - 1 : 0;
    _ensureWindowAround(i, targetPage, preserveSpreadParity: false);
    final globalIdx = _globalIndex(i, targetPage);
    final targetAnchor = _alignSpreadPage(globalIdx);
    setState(() {
      _segmentIndex = i;
      _pageInChapter = targetPage;
      _anchorWordIndex = pages[targetPage].firstWordIndex ?? 0;
      _pageController.resetToPageSilently(targetAnchor);
    });
    unawaited(_persistProgress());
  }

  void _goToSegmentWord(int segIdx, int wordIndex) {
    if (segIdx < 0 || segIdx >= _book.segments.length) return;
    final clampedWord = math.max(0, wordIndex);
    _onUserTurnInteraction();
    if (_scrollMode) {
      _scrollState.prepareForAnchor(
        segmentIndex: segIdx,
        wordIndex: clampedWord,
        alignFraction: 0.15,
      );
      setState(() {
        _segmentIndex = segIdx;
        _pageInChapter = 0;
        _anchorWordIndex = clampedWord;
      });
      _scrollState.notifyProgressChanged(
        segmentIndex: _segmentIndex,
        wordIndex: _anchorWordIndex,
      );
      unawaited(_persistProgress());
      return;
    }
    if (_useMeasuredPagination && _activeMetrics == null) {
      setState(() {
        _segmentIndex = segIdx;
        _pageInChapter = 0;
        _anchorWordIndex = clampedWord;
      });
      unawaited(_persistProgress());
      return;
    }
    final pages = _ensureSegmentMeasured(segIdx);
    final targetPage = pageIndexForWord(pages, clampedWord)
        .clamp(0, pages.length - 1);
    _ensureWindowAround(segIdx, targetPage, preserveSpreadParity: false);
    final globalIdx = _globalIndex(segIdx, targetPage);
    final targetAnchor = _alignSpreadPage(globalIdx);
    setState(() {
      _segmentIndex = segIdx;
      _pageInChapter = targetPage;
      _anchorWordIndex = clampedWord;
      _pageController.resetToPageSilently(targetAnchor);
    });
    _scrollState.notifyProgressChanged(
      segmentIndex: _segmentIndex,
      wordIndex: _anchorWordIndex,
    );
    unawaited(_persistProgress());
  }

  void _jumpToAnnotation(Annotation a) {
    final segIdx = _book.segments.indexWhere((s) => s.id == a.segmentId);
    if (segIdx < 0) return;
    final paragraphs = _paragraphsForSegment(_book.segments[segIdx]);
    var targetWord = 0;
    if (a.paragraphIndex >= 0 && a.paragraphIndex < paragraphs.length) {
      targetWord = paragraphs[a.paragraphIndex].startWordIndex;
      if (a.quoteStart != null && a.quoteStart! > 0) {
        final pText = paragraphs[a.paragraphIndex].text;
        targetWord += _scrollWordIndexAtCharOffset(
          pText,
          a.quoteStart!.clamp(0, pText.length),
        );
      }
    }
    _goToSegmentWord(segIdx, targetWord);
  }

  void _onPageChanged(int idx) {
    if (idx < 0 || idx >= _totalPages) return;
    _readerDidMove();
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
    final m = _locationForGlobalPage(idx);
    final pages = _ensureSegmentMeasured(m.seg);
    final pageInSeg = m.page.clamp(0, pages.length - 1);
    final offsetsChanged = _ensureWindowAround(
      m.seg,
      pageInSeg,
      preserveSpreadParity: true,
    );
    final newGlobal = _globalIndex(m.seg, pageInSeg);
    if (_spreadMode && idx == 0 && _spreadParity != 0) {
      _spreadParity = 0;
    }
    final newAnchor = _alignSpreadPage(newGlobal);
    setState(() {
      if (m.seg != _segmentIndex) _segmentIndex = m.seg;
      _pageInChapter = pageInSeg;
      _anchorWordIndex = pages[pageInSeg].firstWordIndex ?? 0;
      if (offsetsChanged && newAnchor != idx && !wasSupersededFollow) {
        _pageController.resetToPageSilently(newAnchor);
      }
    });
    // Persist immediately on manual turns — the 2-second timer alone misses
    // saves when the user flips a page and backs out of the reader inside
    // that window. Follow turns rely on the 2-second timer + dispose.
    if (!wasFollowDriven) {
      _persistProgress();
    }
  }

  /// Swap `_pageController` to match the new spread mode at [initialPage].
  /// Old controller dispose is deferred to the next frame so any active
  /// PageView still has a valid client during the build that triggered the swap.
  void _swapControllerToPage(int initialPage) {
    final old = _pageController;
    _followTurnGen++;
    _pendingFollowTurn = null;
    _pageController = CurlPageController(initialPage: initialPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
    });
  }

  void _syncAnchorToSpokenWord({required bool collapsingSpread}) {
    final tracker = _tracker;
    // While a sync restore decides, a reflow keeps the reading anchor.
    if (_restoreFollowHold) return;
    if (!_isActiveAudioBook ||
        tracker == null ||
        _effectiveReadAlongMode == ReadAlongMode.off) {
      return;
    }
    final isPlaying = _player.isPlaying;
    if (!isPlaying && (!collapsingSpread || !_pageController.hasClients)) return;
    if (_pageController.isUserInteracting || _isFollowHeldByUi) return;
    final suspendedUntil = _followSuspendedUntil;
    if (suspendedUntil != null && _now().isBefore(suspendedUntil)) return;
    final posSeconds =
        _player.position.inMicroseconds / Duration.microsecondsPerSecond;
    final hl = tracker.highlightAt(
      positionSeconds: posSeconds,
      playbackRate: _player.rate,
      mode: ReadAlongMode.word,
      outputLatencySeconds: 0,
    );
    if (hl == null) return;
    _flushSegmentOffsets();
    final segIdx = _segmentIndexById[hl.segmentId];
    if (segIdx == null) return;
    if (!isPlaying) {
      // Resolve against the outgoing spread before layout replaces its pages.
      final oldPages = _activeSegmentPages[segIdx];
      if (oldPages == null) return;
      final page = pageIndexForWordOrNull(oldPages, hl.wordIndex);
      if (page == null ||
          _globalIndex(segIdx, page) != _displayedPageAnchor() + 1) {
        return;
      }
    }
    _segmentIndex = segIdx;
    _anchorWordIndex = hl.wordIndex;
  }

  bool _updateCoverUnfold(
    _ReaderLayoutInputs inputs, {
    required _ReaderLayoutInputs? previousInputs,
    required bool hasWindowFolds,
    required bool wantsSpread,
    required bool scroll,
  }) {
    final wasOnCover = _wasCompactNonFoldCover;
    final isOnCover =
        !scroll &&
        inputs.compact &&
        windowWidthClassFor(inputs.screenWidth.toDouble()) ==
            WindowWidthClass.compact &&
        !hasWindowFolds &&
        !wantsSpread;
    _wasCompactNonFoldCover = isOnCover;
    final pendingUntil = _pendingCoverUnfoldUntil;
    if (previousInputs == null ||
        !inputs.isMobilePlatform ||
        scroll ||
        isOnCover ||
        previousInputs.textScaler != inputs.textScaler ||
        previousInputs.boldText != inputs.boldText) {
      _pendingCoverUnfoldUntil = null;
      return false;
    }
    if (hasWindowFolds) {
      _pendingCoverUnfoldUntil = null;
      final pendingUnfold =
          pendingUntil != null && _now().isBefore(pendingUntil);
      return wantsSpread &&
          inputs.verticalFolds.isNotEmpty &&
          (wasOnCover || pendingUnfold);
    }
    if (wasOnCover && inputs.screenWidth > previousInputs.screenWidth) {
      // Android can widen the window before reporting the hinge. The normal
      // reflow keeps the word anchor; hold only the right-leaf placement.
      _pendingCoverUnfoldUntil = _now().add(const Duration(milliseconds: 250));
    }
    return false;
  }

  void _syncLayoutMetrics(
    BuildContext pageCtx,
    BoxConstraints constraints, {
    double bottomReservedInset = 0.0,
    required Size screenSize,
    required bool isMobilePlatform,
    required bool compact,
    required ReaderSettings settings,
    bool isTabletop = false,
    List<FoldFeature> verticalFolds = const [],
    bool hasWindowFolds = false,
  }) {
    final resyncFromScroll = !settings.scroll && _needsPageSyncFromScroll;
    if (resyncFromScroll) {
      _needsPageSyncFromScroll = false;
    }
    final inputs = _ReaderLayoutInputs.fromContext(
      context: pageCtx,
      viewportWidth: constraints.maxWidth,
      viewportHeight: constraints.maxHeight,
      bottomReservedInset: bottomReservedInset,
      screenSize: screenSize,
      isMobilePlatform: isMobilePlatform,
      compact: compact,
      settings: settings,
      isTabletop: isTabletop,
      verticalFolds: verticalFolds,
    );
    final annotationsRev = _annotations.revision;
    final previousInputs = _lastLayoutInputs;
    final inputsChanged = previousInputs != inputs;
    final annotationsChanged = _lastAnnotationsRevision != annotationsRev;
    final prevMetrics = _activeMetrics;
    final wasUninitialized = prevMetrics == null;
    final wasSpread = _spreadMode;
    final _ReaderPageMetrics metrics;
    final bool metricsChanged;
    if (inputsChanged || prevMetrics == null) {
      metrics = _ReaderPageMetrics.fromInputs(context: pageCtx, inputs: inputs);
      metricsChanged = prevMetrics != metrics;
    } else {
      metrics = prevMetrics;
      metricsChanged = false;
    }

    final wantsSpread = metrics.spread;
    final unfoldFromCompactCover = _updateCoverUnfold(
      inputs,
      previousInputs: previousInputs,
      hasWindowFolds: hasWindowFolds,
      wantsSpread: wantsSpread,
      scroll: settings.scroll,
    );
    if (!inputsChanged && !annotationsChanged && !resyncFromScroll) return;

    _lastLayoutInputs = inputs;
    _lastAnnotationsRevision = annotationsRev;

    final spreadChanged = wantsSpread != wasSpread;
    final collapsingSpread = wasSpread && !wantsSpread && !settings.scroll;
    final foldChanged =
        prevMetrics != null &&
        !listEquals(prevMetrics.verticalFolds, verticalFolds);

    if (!_useMeasuredPagination) {
      if (!settings.scroll &&
          !wasUninitialized &&
          (spreadChanged || foldChanged)) {
        _syncAnchorToSpokenWord(collapsingSpread: collapsingSpread);
      }
      _activeMetrics = metrics;
      if (settings.scroll) {
        _needsPageSyncFromScroll = true;
        return;
      }
      if ((resyncFromScroll || spreadChanged || foldChanged) &&
          _book.segments.isNotEmpty) {
        final segPages = _pagesForSegmentAt(_segmentIndex);
        _pageInChapter = pageIndexForWord(segPages, _anchorWordIndex)
            .clamp(0, segPages.length - 1);
        _flushSegmentOffsets();
      }
      if (spreadChanged ||
          unfoldFromCompactCover ||
          (resyncFromScroll && _totalPages > 0)) {
        _spreadMode = wantsSpread;
        final globalIdx = _totalPages == 0
            ? 0
            : _globalIndex(_segmentIndex, _pageInChapter);
        if (spreadChanged || unfoldFromCompactCover) {
          _spreadParity =
              unfoldFromCompactCover && globalIdx > 0 && globalIdx.isEven
              ? 1
              : 0;
        }
        final targetAnchor = _alignSpreadPage(globalIdx);
        if (spreadChanged) {
          _swapControllerToPage(targetAnchor);
        } else {
          _followTurnGen++;
          _pendingFollowTurn = null;
          _pageController.resetToPageSilently(targetAnchor);
        }
      }
      return;
    }

    var notesChanged = false;
    if (!metricsChanged && annotationsChanged && _book.segments.isNotEmpty) {
      for (var i = 0; i < _activeSegmentPages.length; i++) {
        if (_activeSegmentPages[i] == null) continue;
        final segId = _book.segments[i].id;
        if (_notesSignatureBySegment[segId] !=
            _notesSignatureForSegment(segId)) {
          notesChanged = true;
          break;
        }
      }
    }

    if (!spreadChanged &&
        !metricsChanged &&
        !notesChanged &&
        !resyncFromScroll) {
      return;
    }

    if (!wasUninitialized && (spreadChanged || foldChanged)) {
      _syncAnchorToSpokenWord(collapsingSpread: collapsingSpread);
    }

    _spreadMode = wantsSpread;
    _activeMetrics = metrics;

    if (metricsChanged) {
      _resetSegmentState();
      _notesSignatureBySegment.clear();
    } else if (notesChanged) {
      for (var i = 0; i < _activeSegmentPages.length; i++) {
        if (_activeSegmentPages[i] == null) continue;
        final segId = _book.segments[i].id;
        if (_notesSignatureBySegment[segId] !=
            _notesSignatureForSegment(segId)) {
          _activeSegmentPages[i] = null;
          _offsetsDirty = true;
        }
      }
    }

    // In scroll mode, avoid eager chapter pagination; keep `_activeMetrics`
    // and `_segmentIndexById` up to date and defer page measurement until
    // returning to paginated mode.
    if (settings.scroll) {
      _needsPageSyncFromScroll = true;
      _flushSegmentOffsets();
      if (metricsChanged) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _scrollState.progressRevision.value++;
        });
      }
      return;
    }

    if (_book.segments.isEmpty) {
      _flushSegmentOffsets();
      return;
    }

    final prevPageInChapter = _pageInChapter;
    final prevChapterPages = _activeSegmentPages[_segmentIndex]?.length;
    // Re-resolve the page holding `_anchorWordIndex` WITHOUT overwriting
    // `_anchorWordIndex`, so repeated spread / scale / chrome / settings
    // round-trips stay pinned to the same word with zero drift.
    final segPages = _ensureSegmentMeasured(_segmentIndex);
    _pageInChapter = pageIndexForWord(segPages, _anchorWordIndex)
        .clamp(0, segPages.length - 1);
    _ensureWindowAround(
      _segmentIndex,
      _pageInChapter,
      preserveSpreadParity: false,
    );

    final targetGlobal = _globalIndex(_segmentIndex, _pageInChapter);
    if (unfoldFromCompactCover && targetGlobal > 0) {
      // Part D: unfolding from a compact non-fold cover onto a vertically
      // folding spread places the cover page on the RIGHT leaf with the
      // previous page on the LEFT.
      _spreadParity = targetGlobal.isEven ? 1 : 0;
    } else if (!wantsSpread ||
        wasUninitialized ||
        spreadChanged ||
        targetGlobal == 0) {
      _spreadParity = 0;
    }
    final targetAnchor = _alignSpreadPage(targetGlobal);

    if (spreadChanged) {
      _swapControllerToPage(targetAnchor);
    } else {
      _followTurnGen++;
      _pendingFollowTurn = null;
      _pageController.resetToPageSilently(targetAnchor);
    }

    final pageCountChanged =
        prevPageInChapter != _pageInChapter ||
        prevChapterPages != segPages.length;
    final shouldFollowDeferred = wasUninitialized && _deferredFollowAfterLayout;
    if (shouldFollowDeferred) {
      _deferredFollowAfterLayout = false;
    }
    if (pageCountChanged || shouldFollowDeferred) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (pageCountChanged) {
          _scrollState.progressRevision.value++;
        }
        if (shouldFollowDeferred) {
          _syncReadAlong(allowFollow: true);
        }
      });
    }
  }

  bool get _audioActionsBusy =>
      _audioOperationInProgress ||
      _askingModelDownload ||
      _aligning ||
      widget.store.isAudioBusy(_book.id);

  AlignmentChoice get _savedAlignmentChoice => widget.store.alignmentChoice;

  bool get _alignedWithFast =>
      TranscriptionModel.isFastModelIdentifier(_alignment?.modelIdentifier);

  bool get _savedChoiceUsesFast =>
      _savedAlignmentChoice.model == TranscriptionModel.fast;

  String _realignWithNormalSubtitle() {
    if (_savedChoiceUsesFast) {
      final saved = _savedAlignmentChoice.title;
      return _alignedWithFast
          ? 'Currently aligned with the fast model. Keeps $saved as your default.'
          : 'More accurate. Keeps $saved as your default.';
    }
    if (_savedAlignmentChoice != AlignmentChoice.normal) {
      return 'Currently aligned with the fast model. '
          'Keeps ${_savedAlignmentChoice.title} as your default.';
    }
    return 'Currently aligned with the fast model.';
  }

  List<Widget> _buildAlignmentActionTiles({
    required BuildContext sheet,
    required Color accent,
    required Color muted,
  }) {
    if (_book.audioPath == null) return const [];
    final showExplicitNormal =
        _alignment != null && (_alignedWithFast || _savedChoiceUsesFast);
    final showGenericAlign =
        _alignment == null ||
        !_alignedWithFast ||
        _savedAlignmentChoice != AlignmentChoice.normal;
    return [
      if (showGenericAlign)
        ListTile(
          leading: Icon(
            _alignment == null ? Icons.auto_awesome : Icons.refresh,
            color: accent,
          ),
          title: Text(
            _alignment == null
                ? 'Align audio with text'
                : 'Re-align audio with text',
            style: TextStyle(color: accent),
          ),
          onTap: _audioActionsBusy
              ? null
              : () {
                  Navigator.of(sheet).pop();
                  _runAlign();
                },
        ),
      if (showExplicitNormal)
        ListTile(
          leading: Icon(
            _savedChoiceUsesFast ? Icons.auto_awesome : Icons.refresh,
            color: accent,
          ),
          title: Text(
            'Re-align with Normal',
            style: TextStyle(color: accent),
          ),
          subtitle: Text(
            _realignWithNormalSubtitle(),
            style: TextStyle(color: muted),
          ),
          onTap: _audioActionsBusy
              ? null
              : () {
                  Navigator.of(sheet).pop();
                  _runAlign(choice: AlignmentChoice.normal);
                },
        ),
    ];
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final activeJob = widget.store.alignmentJobFor(_book.id);
    if (activeJob != null &&
        !activeJob.isCompleted &&
        !identical(activeJob, _alignJob)) {
      _attachToAlignmentJob(activeJob);
    }
    if (!_audioOperationInProgress) {
      final epoch = widget.store.progressEpochFor(_book.id);
      if (epoch != _progressEpoch) {
        final audioEpochChanged =
            widget.store.audioProgressEpochFor(_book.id) != _audioProgressEpoch;
        final fresh = widget.store.latestBook(_book);
        _applyRestoredProgress(fresh);
        if (audioEpochChanged) {
          unawaited(_syncRestoredAudioPosition(fresh));
        }
      }
    }
    final rev = widget.store.alignmentRevision;
    if (rev != _lastObservedAlignmentRevision) {
      _lastObservedAlignmentRevision = rev;
      unawaited(_reloadAlignmentAfterStoreChange());
    }
    _syncBedsideState();
  }

  Future<void> _reloadAlignmentAfterStoreChange() async {
    final fresh = widget.store.latestBook(_book);
    if (fresh.alignmentPath == null) {
      if (!mounted) return;
      if (_alignment != null || !identical(_book, fresh)) {
        setState(() {
          _book = fresh;
          _alignment = null;
        });
        _rebuildTracker(allowFollow: false);
      }
      return;
    }
    try {
      final map = await widget.store.loadAlignment(fresh);
      if (!mounted) return;
      setState(() {
        _book = fresh;
        _alignment = map;
      });
      if (map != null) {
        if (_coordinator != null) {
          await _coordinator!.syncInitialWordPositionIfNeeded(fresh, map: map);
        } else {
          await _seekDesktopToInitialWordIfNeeded(fresh, map);
        }
        if (!mounted) return;
      }
      _rebuildTracker(allowFollow: true);
    } catch (_) {}
  }

  void _showAudioMessage(
    String message, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    if (!mounted) return;
    final palette = resolveCurrentReaderPalette(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildReaderSnackBar(
          palette: palette,
          message: message,
          actionLabel: actionLabel,
          onAction: onAction,
        ),
      );
  }

  /// Duration failures in a row, per sync backup action (C13).
  final Map<String, int> _durationFailures = {};

  Future<void> _performAudioAction(
    String failure,
    Future<void> Function() action, {
    VoidCallback? retry,
  }) async {
    if (_audioActionsBusy) {
      _showAudioMessage('An audio sync operation is already in progress.');
      return;
    }
    setState(() => _audioOperationInProgress = true);
    try {
      await action();
      if (retry != null) _durationFailures.remove(failure);
    } on AudioDurationUnavailableException catch (error) {
      // The first failure says to try again; a second says where to look.
      final failures = _durationFailures.update(
        failure,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      _showAudioMessage(
        failures < 2
            ? error.message
            : 'Audiobook duration is still not available. Check the audio '
                  'file and the audio output.',
        actionLabel: retry == null ? null : 'Retry',
        onAction: retry,
      );
    } on AudioAttachException catch (error) {
      _showAudioMessage(error.message);
    } on FormatException catch (error) {
      _showAudioMessage('$failure. ${error.message}');
    } catch (error) {
      _showAudioMessage('$failure. $error');
    } finally {
      if (mounted) setState(() => _audioOperationInProgress = false);
    }
  }

  /// Asks once per book, over the opened reader, for the audiobook of an
  /// ebook imported without one (brief 40 C7). Later never asks again; the
  /// key goes with the book.
  Future<void> _offerAudiobookAfterImport() async {
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      return;
    }
    final key = audiobookOfferedPrefKey(_book.id);
    if (!mounted || _book.audioPath != null || prefs.getBool(key) == true) {
      return;
    }
    await prefs.setBool(key, true);
    if (!mounted) return;
    final chooseFile = await showAppConfirmDialog(
      context: context,
      title: 'Add the audiobook for this book?',
      message: '',
      cancelLabel: 'Later',
      confirmLabel: 'Choose File',
      palette: resolveCurrentReaderPalette(context),
    );
    if (chooseFile && mounted && _book.audioPath == null) {
      await _attachAudio();
    }
  }

  Future<void> _attachAudio() =>
      _performAudioAction('Could not attach audiobook', () async {
        // Android uses FileType.any because SAF greys out extensions without a
        // registered MIME type (.m4b, .m4p, .opus on some providers). Single-
        // file on Android; desktop supports multi-select stitching using the
        // canonical SupportedFormats.audioExtensions list.
        final result = await FilePicker.platform.pickFiles(
          type: SupportedFormats.audioPickerFileType(),
          allowedExtensions: SupportedFormats.audioPickerExtensions(),
          allowMultiple: !Platform.isAndroid,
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
            palette: resolveCurrentReaderPalette(context),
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
        // A library backup waiting for this audio may have linked a sync
        // during the attach: load it now rather than keep it dropped.
        if (updated.alignmentPath != null) {
          unawaited(_reloadAlignmentAfterStoreChange());
        }
        final coordinator = _coordinator;
        if (coordinator != null) {
          if (coordinator.isLoaded(_book.id) ||
              !coordinator.preservesCurrentBook) {
            await coordinator.switchToBook(
              updated,
              autoPlay: false,
              forceReload: true,
            );
          }
        } else {
          _desktopAudioHydrating = true;
          try {
            await _player.loadFile(
              updated.audioPath!,
              bookId: _book.id,
              title: _book.title,
              author: _book.author,
            );
            if (mounted && _book.id == updated.id) {
              final latest = widget.store.latestBook(updated);
              final seconds = await _resolveInitialDesktopAudioSeconds(latest);
              if (mounted && _book.id == updated.id && seconds != null) {
                await _player.seekSeconds(seconds);
              }
            }
          } finally {
            if (mounted && _book.id == updated.id) {
              _desktopAudioHydrating = false;
            }
          }
        }
      });

  double? get _readyAudioDurationSeconds {
    if (!_isActiveAudioBook) return null;
    final duration = _player.readyDurationFor(_book.audioPath);
    if (duration == null) return null;
    return duration.inMicroseconds / Duration.microsecondsPerSecond;
  }

  Future<String> _resolveAppVersion() async {
    final override = widget.appVersionOverride;
    if (override != null) return override;
    try {
      return (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      return '0.0.0';
    }
  }

  Future<void> _exportSyncBackup() async {
    await _persistProgress();
    if (!mounted) return;
    await _performAudioAction('Could not export sync backup', () async {
      final durationSeconds = _readyAudioDurationSeconds;
      if (durationSeconds == null) {
        throw const AudioDurationUnavailableException();
      }
      final appVersion = await _resolveAppVersion();
      if (!mounted) return;
      final exporter = widget.exportFileOverride ?? shareOrSaveAppFile;
      final outcome = await exporter(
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
          annotationStore: _annotations,
        ),
      );
      if (outcome == AppFileExportOutcome.saved && mounted) {
        _showAudioMessage('Sync backup exported.');
      }
    }, retry: () => unawaited(_exportSyncBackup()));
  }

  /// Imports a sync backup the user picks, or [file] again on Retry, and
  /// decides its reading place by brief 40 C9 (`restore-place.md`): take it
  /// when this device shows the book's start, ask Go There or Stay Here when
  /// it is on another page, otherwise keep this place.
  Future<void> _importSyncBackup([File? file]) async {
    var picked = file;
    var holdTaken = false;
    ({SyncBackupPlace place, int revision})? question;
    try {
      await _performAudioAction('Could not import sync backup', () async {
        final picker = widget.pickFileOverride ?? pickAppFile;
        final file = picked ??= await picker(
          dialogTitle: 'Import sync backup',
          allowedExtensions: const ['json'],
        );
        if (file == null || !mounted) return;
        // Preflight: hold follow, let the page settle, save this place, and
        // note whether it is the start (section 2, step 1).
        _restoreFollowHold = true;
        holdTaken = true;
        await _settleBeforeRestore();
        if (!mounted) return;
        await _persistProgress();
        if (!mounted) return;
        final snapshot = BackupPlaceSnapshot.of(
          widget.store.latestBook(_book),
          isStart: _readerShowsBookStart(),
        );
        try {
          final restored = await widget.store.importSyncBackup(
            _book,
            file,
            attachedDurationSeconds: _readyAudioDurationSeconds,
            annotationStore: _annotations,
            decidePlace: _decideBackupPlace,
            startSnapshot: snapshot,
            expectedProgressEpoch: _progressEpoch,
          );
          if (!mounted) return;
          setState(() {
            _book = restored.book;
            _alignment = restored.map;
          });
          if (restored.placeCommit == BackupPlaceCommit.committed) {
            _applyRestoredProgress(restored.book);
            if (restored.restoredAudioSeconds != null) {
              await _syncRestoredAudioPosition(restored.book);
              if (!mounted) return;
            }
          }
          _rebuildTracker(allowFollow: false);
          _showAudioMessage(restored.notice);
          if (restored.decision == BackupPlaceDecision.ask) {
            question = (
              place: restored.place!,
              revision: restored.syncRevision,
            );
          }
        } on SyncBackupPartialImportException catch (partial) {
          if (!mounted) return;
          _showAudioMessage(
            formatSyncBackupRestoreNotice(
              transcriptCacheFailed: false,
              alignmentError: partial.alignmentError,
              annotationSummary: partial.annotationSummary,
              annotationError: partial.annotationError,
            ),
          );
        }
      }, retry: () => unawaited(_importSyncBackup(picked)));
      final ask = question;
      if (ask != null && mounted) {
        await _askBackupPlaceQuestion(ask.place, ask.revision);
      }
    } finally {
      // Released after the decision, the question and any navigation; never
      // turns a page by itself (section 4.4).
      if (holdTaken && mounted) {
        _restoreFollowHold = false;
        _suspendFollow();
      }
    }
  }

  /// Whether a reader shows this book on screen: not unmounted, and not
  /// under another route.
  bool get _readerOnScreen =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  /// Lets a page turn in flight land and pending pagination settle before a
  /// restore measures the page (section 2, steps 1.2 and 4).
  Future<void> _settleBeforeRestore() async {
    for (var frame = 0; frame < 120 && mounted; frame++) {
      final turning =
          !_scrollMode &&
          _pageController.hasClients &&
          (_pageController.isTurning || _pageController.isUserInteracting);
      final pending =
          _pendingFollowTurn != null ||
          (_useMeasuredPagination && _activeMetrics == null);
      if (!turning && !pending) return;
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  /// Section 4.1: the reader shows the book's first page, spread or screen,
  /// and the audio is at its start (absent or exactly 0, saved and loaded).
  bool _readerShowsBookStart() {
    final text = _scrollMode
        ? _scrollShowsBookStart()
        : _totalPages == 0 ||
              _alignSpreadPage(_globalIndex(_segmentIndex, _pageInChapter)) ==
                  0;
    if (!text) return false;
    final saved = widget.store.latestBook(_book).currentAudioSeconds;
    if (saved != null && saved != 0) return false;
    final loaded =
        _book.audioPath != null &&
        _isActiveAudioBook &&
        _player.isReady &&
        _player.currentPath == _book.audioPath;
    return !loaded || _player.position == Duration.zero;
  }

  /// Decides the backup's place from the reader as it is now (section 4),
  /// or null when the reader no longer shows the book (section 4.3).
  Future<BackupPlaceDecision?> _decideBackupPlace(SyncBackupPlace place) async {
    if (!_readerOnScreen) return null;
    // The published map can reload the page: settle again first.
    await _settleBeforeRestore();
    if (!_readerOnScreen) return null;
    if (_readerShowsBookStart()) return BackupPlaceDecision.take;
    return _backupPlaceShowing(place)
        ? BackupPlaceDecision.keep
        : BackupPlaceDecision.ask;
  }

  /// Section 4.2: whether the backup's word is on the page, spread or
  /// screen showing here, in the current layout.
  bool _backupPlaceShowing(SyncBackupPlace place) {
    if (_scrollMode) return _scrollShowsBackupWord(place);
    if (_totalPages == 0) return true;
    // Capture the leaves before measuring: measuring can move global pages.
    final anchor = _displayedPageAnchor();
    final leaves = <({int seg, int page})>{
      for (final global in [anchor, if (_spreadMode) anchor + 1])
        if (global >= 0 &&
            global < _totalPages &&
            _isGlobalPageVisible(global, anchor: anchor))
          _locationForGlobalPage(global),
    };
    final shown = _locationForGlobalPage(anchor);
    final pages = _ensureSegmentMeasured(place.segmentIndex);
    final target = (
      seg: place.segmentIndex,
      page: pageIndexForWord(pages, place.wordInSegment),
    );
    // Keep the same page on screen if measuring moved global indexes.
    final nowAnchor = _alignSpreadPage(_globalIndex(shown.seg, shown.page));
    if (nowAnchor != anchor) {
      setState(() => _pageController.resetToPageSilently(nowAnchor));
    }
    return leaves.contains(target);
  }

  /// The question for a backup on another page. Escape, Back or a tap
  /// outside answer Stay Here; a removed book or a changed sync dismisses
  /// it as Stay Here (sections 6.1 and 7).
  Future<void> _askBackupPlaceQuestion(SyncBackupPlace place, int revision) async {
    if (!_readerOnScreen) return;
    final palette = resolveCurrentReaderPalette(context);
    final colors = readerColorsFromPalette(palette);
    final question = backupAskQuestion(
      place,
      percentOfWord(_anchorGlobalWordIndex(), place.totalWords),
    );
    BuildContext? dialogContext;
    var dismissed = false;
    void dismissIfStale() {
      final stale =
          widget.store.bookById(place.bookId) == null ||
          widget.store.syncRevisionFor(place.bookId) != revision;
      final open = dialogContext;
      if (!stale || dismissed || open == null || !open.mounted) return;
      dismissed = true;
      Navigator.of(open).pop(false);
    }

    widget.store.addListener(dismissIfStale);
    final bool? goThere;
    try {
      goThere = await showAppDialog<bool>(
        context: context,
        maxWidth: kAppActionSheetMaxWidth,
        builder: (dialog) {
          dialogContext = dialog;
          return Theme(
            data: buildReaderThemeData(
              palette,
              platform: Theme.of(context).platform,
            ),
            child: AlertDialog(
              key: const ValueKey<String>('reader_backup_place_question'),
              backgroundColor: colors.canvas,
              surfaceTintColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: colors.hairline),
              ),
              content: Text(
                question,
                style: TextStyle(color: colors.ink, fontSize: 16),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialog).pop(false),
                  child: Text(
                    'Stay Here',
                    style: TextStyle(color: colors.inkSoft),
                  ),
                ),
                TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(dialog).pop(true),
                  child: Text(
                    'Go There',
                    style: TextStyle(color: colors.accent),
                  ),
                ),
              ],
            ),
          );
        },
      );
    } finally {
      widget.store.removeListener(dismissIfStale);
    }
    if (goThere != true || !mounted) return;
    await _goToBackupPlace(place, revision);
  }

  /// Go There: commits the backup's place as it was in the backup, then
  /// moves the reader and a loaded player (section 6).
  Future<void> _goToBackupPlace(SyncBackupPlace place, int revision) async {
    if (!mounted || _book.id != place.bookId) return;
    setState(() => _audioOperationInProgress = true);
    try {
      final result = await widget.store.applyBackupPlace(
        _book,
        place,
        syncRevision: revision,
        expectedProgressEpoch: _progressEpoch,
        stillValid: (_) => mounted && _book.id == place.bookId,
      );
      if (!mounted) return;
      switch (result.commit) {
        case BackupPlaceCommit.committed:
          _applyRestoredProgress(result.book!);
          if (place.audioSeconds != null) {
            await _syncRestoredAudioPosition(result.book!);
          }
        case BackupPlaceCommit.failed:
          _showAudioMessage(syncPlaceFailureLine(result.error ?? ''));
        case BackupPlaceCommit.stale:
        case BackupPlaceCommit.notRun:
          break;
      }
    } on FormatException catch (busy) {
      if (mounted) _showAudioMessage(busy.message);
    } finally {
      if (mounted) setState(() => _audioOperationInProgress = false);
    }
  }

  Future<String?> _exportAnnotations() async {
    try {
      await _annotations.flushPendingWrites();
      if (_annotations.items.isEmpty || !mounted) return null;
      final appVersion = await _resolveAppVersion();
      if (!mounted) return null;
      final exporter = widget.exportFileOverride ?? shareOrSaveAppFile;
      final outcome = await exporter(
        context: context,
        dialogTitle: 'Export annotations',
        fileName: annotationsFileName(_book.title),
        mimeType: 'application/json',
        allowedExtensions: const ['json'],
        writeFile: (destination) async {
          await _annotations.flushPendingWrites();
          final payload = SharedAnnotationFile.forBook(
            platform: Platform.operatingSystem,
            version: appVersion,
            title: _book.title,
            author: _book.author,
            segments: _book.segments,
            annotations: _annotations.items,
            exportedAt: _now(),
          );
          await payload.writeToFile(destination);
        },
      );
      if (outcome == AppFileExportOutcome.saved) {
        return 'Annotations exported.';
      }
      return null;
    } on FormatException catch (error) {
      return 'Could not export annotations. ${error.message}';
    } catch (error) {
      return 'Could not export annotations. $error';
    }
  }

  Future<String?> _importAnnotations() async {
    try {
      final picker = widget.pickFileOverride ?? pickAppFile;
      final file = await picker(
        dialogTitle: 'Import annotations',
        allowedExtensions: const ['json'],
      );
      if (file == null || !mounted) return null;
      final contents = await SharedAnnotationFile.readFile(file);
      if (!mounted) return null;
      final summary = await _annotations.mergeImported(
        contents.annotations,
        sameBook: contents.isSameBook(_book.segments),
      );
      return summary.message;
    } on FormatException catch (error) {
      return error.message;
    } catch (error) {
      return 'Could not import annotations. $error';
    }
  }

  Future<void> _runAlign({
    AlignmentChoice? choice,
    TranscriptionModel? model,
    TranscriptionPerformance? performance,
  }) async {
    if (_audioActionsBusy) {
      _showAudioMessage('An audio sync operation is already in progress.');
      return;
    }
    // Say the speech model's size before its first download (C8). The Align
    // entries stay disabled while the check and its question run, so there
    // is one question at a time.
    setState(() => _askingModelDownload = true);
    final bool proceed;
    try {
      proceed = await confirmSpeechModelDownload(
        context: context,
        store: widget.store,
        book: _book,
        choice: choice,
        model: model,
      );
    } finally {
      if (mounted) setState(() => _askingModelDownload = false);
    }
    if (!proceed || !mounted) return;
    if (_audioActionsBusy) {
      _showAudioMessage('An audio sync operation is already in progress.');
      return;
    }
    final palette = resolveCurrentReaderPalette(context);
    final job = widget.store.startAlignment(
      _book,
      choice: choice,
      model: model,
      performance: performance,
      notificationAccentColor: palette.accent.toARGB32(),
    );
    _attachToAlignmentJob(job);
    if (!mounted || job.isCompleted) return;
    unawaited(
      openAlignmentProgressScreen(
        context: context,
        store: widget.store,
        book: _book,
        job: job,
      ),
    );
  }

  void _openAlignmentProgress() {
    final job = _alignJob ?? widget.store.alignmentJobFor(_book.id);
    if (job == null || job.isCompleted || !mounted) return;
    unawaited(
      openAlignmentProgressScreen(
        context: context,
        store: widget.store,
        book: _book,
        job: job,
      ),
    );
  }

  void _cancelAlignment() {
    unawaited(widget.store.cancelAlignment(_book.id));
  }

  void _attachToAlignmentJob(AlignmentJob job) {
    _alignSub?.cancel();
    _alignJob = job;
    setState(() {
      _aligning = !job.isCompleted;
      _alignStage = job.lastStage;
    });
    _alignSub = job.stream.listen(
      (stage) {
        if (!mounted || !identical(_alignJob, job)) return;
        setState(() => _alignStage = stage);
      },
      onError: (Object e, StackTrace st) {
        debugPrint('alignment error: $e\n$st');
        if (!mounted || !identical(_alignJob, job)) return;
        setState(() {
          _aligning = false;
          _alignJob = null;
        });
      },
      onDone: () async {
        if (!mounted || !identical(_alignJob, job)) return;
        if (job.failed || job.isCancelled) {
          setState(() {
            _aligning = false;
            _alignJob = null;
          });
          return;
        }
        final fresh = widget.store.latestBook(_book);
        AlignmentMap? map;
        try {
          map = await widget.store.loadAlignment(fresh);
        } catch (error) {
          if (!mounted) return;
          setState(() {
            _aligning = false;
            _alignJob = null;
          });
          _showAudioMessage('Could not load sync. $error');
          return;
        }
        if (!mounted) return;
        setState(() {
          _book = fresh;
          _alignment = map;
          _aligning = false;
          _alignJob = null;
        });
        if (map != null) {
          if (_coordinator != null) {
            await _coordinator!.syncInitialWordPositionIfNeeded(
              fresh,
              map: map,
            );
          } else {
            await _seekDesktopToInitialWordIfNeeded(fresh, map);
          }
          if (!mounted) return;
        }
        _rebuildTracker(allowFollow: true);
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
    final coordinator = _coordinator;
    if (coordinator != null) {
      final ok = await coordinator.switchToBook(
        _book,
        startSeconds: t,
        autoPlay: true,
      );
      if (!ok && mounted) {
        _showAudioMessage('Could not play this audiobook.');
      }
      return;
    }
    await _player.seekSeconds(t);
    if (!mounted) return;
    await _player.play();
  }

  void _showChapters([BuildContext? ctx, ReaderPalette? palette]) =>
      showReaderChapterSheet(
        context: ctx ?? context,
        book: _book,
        annotations: _annotations,
        currentSegmentIndex: _segmentIndex,
        onPickChapter: _goToSegment,
        palette: palette ?? resolveCurrentReaderPalette(context),
      );

  bool _usesSideRail(BuildContext ctx, WindowMetrics metrics) {
    final hasHalfOpenHorizontal =
        metrics.horizontalFolds.any((f) => f.isHalfOpened);
    if (hasHalfOpenHorizontal) return false;
    if (!isMobile && !metrics.hasVerticalFold) {
      return metrics.size.width >= 520.0;
    }
    return metrics.supportsSideBySide;
  }

  /// Opens Contents: the side rail on Chapters, or the chapter sheet. The
  /// header's Contents button [toggles] an open rail closed; the audio bar's
  /// Chapters chip always opens it (C13).
  void _openContents(
    BuildContext themedCtx, [
    ReaderPalette? palette,
    bool toggles = true,
  ]) {
    final metrics = WindowMetrics.of(themedCtx);
    if (_usesSideRail(themedCtx, metrics)) {
      if (toggles &&
          _railExpanded &&
          _railTab == ReaderSidebarTab.chapters) {
        _setRailExpanded(false);
      } else {
        _setRailTabAndExpand(ReaderSidebarTab.chapters);
      }
      return;
    }
    _showChapters(themedCtx, palette);
  }

  void _showOverflowMenu([BuildContext? ctx, ReaderPalette? palette]) {
    final modalCtx = ctx ?? context;
    final activePalette = palette ?? resolveCurrentReaderPalette(context);
    final readerTheme = buildReaderThemeData(
      activePalette,
      platform: Theme.of(context).platform,
    );
    showAppModalBottomSheet<void>(
      context: modalCtx,
      backgroundColor: activePalette.background,
      maxWidth: kAppActionSheetMaxWidth,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: activePalette.line),
      ),
      builder: (sheet) {
        final ink = activePalette.ink;
        final inkSoft = readerInkSoft(activePalette);
        final muted = activePalette.muted;
        final accent = activePalette.accent;
        return Theme(
          data: readerTheme,
          child: SafeArea(
            key: const ValueKey<String>('reader_overflow_menu_sheet'),
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: Icon(Icons.bookmarks_outlined, color: inkSoft),
                  title: Text('All annotations', style: TextStyle(color: ink)),
                  trailing: Text(
                    '${_annotations.items.length}',
                    style: TextStyle(color: muted),
                  ),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    _showAnnotations(modalCtx, activePalette);
                  },
                ),
                ListTile(
                  leading: Icon(Icons.headphones_outlined, color: inkSoft),
                  title: Text(
                    _book.audioPath == null
                        ? 'Attach audiobook'
                        : _showSwitchToAudioBar
                        ? 'Play this audiobook'
                        : 'Audio controls',
                    style: TextStyle(color: ink),
                  ),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    if (_book.audioPath == null) {
                      _attachAudio();
                    } else if (_showSwitchToAudioBar) {
                      unawaited(_activateThisBookAudio());
                    } else {
                      _showAudioSheet(modalCtx, activePalette);
                    }
                  },
                ),
                ..._buildAlignmentActionTiles(
                  sheet: sheet,
                  accent: accent,
                  muted: muted,
                ),
                if (_book.audioPath != null && _alignment != null)
                  ListTile(
                    leading: Icon(Icons.ios_share, color: inkSoft),
                    title: Text(
                      'Export sync backup',
                      style: TextStyle(color: ink),
                    ),
                    onTap: _audioActionsBusy
                        ? null
                        : () {
                            Navigator.of(sheet).pop();
                            _exportSyncBackup();
                          },
                  ),
                if (_book.audioPath != null)
                  ListTile(
                    leading: Icon(Icons.file_open_outlined, color: inkSoft),
                    title: Text(
                      'Import sync backup',
                      style: TextStyle(color: ink),
                    ),
                    onTap: _audioActionsBusy
                        ? null
                        : () {
                            Navigator.of(sheet).pop();
                            _importSyncBackup();
                          },
                  ),
                if (_book.audioPath != null)
                  ListTile(
                    leading: Icon(Icons.swap_horiz, color: inkSoft),
                    title: Text(
                      'Replace audiobook…',
                      style: TextStyle(color: ink),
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
          ),
        );
      },
    );
  }

  Future<void> _seekAudioFromUser(double seconds) async {
    final coordinator = _coordinator;
    if (coordinator != null && _isActiveAudioBook) {
      await coordinator.seekSeconds(seconds);
      return;
    }
    await _player.seekSeconds(seconds);
    if (!mounted) return;
    if (seconds < 0.001 &&
        widget.store.latestBook(_book).currentAudioSeconds == null) {
      await widget.store.updateAudioProgress(
        _book.id,
        audioSeconds: 0.0,
        now: _now(),
        expectedProgressEpoch: _progressEpoch,
        expectedAudioProgressEpoch: _audioProgressEpoch,
        recordZero: true,
      );
    }
  }

  Future<void> _skipAudioFromUser(Duration delta) async {
    final coordinator = _coordinator;
    if (coordinator != null && _isActiveAudioBook) {
      await coordinator.skip(delta);
      return;
    }
    await _player.skip(delta);
    if (!mounted) return;
    final posSeconds = _player.position.inMilliseconds / 1000.0;
    if (posSeconds < 0.001 &&
        widget.store.latestBook(_book).currentAudioSeconds == null) {
      await widget.store.updateAudioProgress(
        _book.id,
        audioSeconds: 0.0,
        now: _now(),
        expectedProgressEpoch: _progressEpoch,
        expectedAudioProgressEpoch: _audioProgressEpoch,
        recordZero: true,
      );
    }
  }

  void _showAudioSheet([BuildContext? ctx, ReaderPalette? palette]) {
    final modalCtx = ctx ?? context;
    final activePalette = palette ?? resolveCurrentReaderPalette(context);
    showAppModalBottomSheet<void>(
      context: modalCtx,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      useSafeArea: true,
      maxWidth: kAppModalSheetMaxWidth,
      builder: (sheet) => AudioSheet(
        player: _player,
        book: _book,
        hasAlignment: _alignment != null,
        isAligning: _aligning,
        palette: activePalette,
        onSeek: _seekAudioFromUser,
        onSkip: _skipAudioFromUser,
        onAlign: () {
          Navigator.of(sheet).pop();
          _runAlign();
        },
        onBedside:
            _book.audioPath == null
                ? null
                : () {
                  Navigator.of(sheet).pop();
                  unawaited(_openBedsideFace(modalCtx));
                },
      ),
    );
  }

  void _showAnnotations([BuildContext? ctx, ReaderPalette? palette]) {
    final modalCtx = ctx ?? context;
    final activePalette = palette ?? resolveCurrentReaderPalette(context);
    final readerTheme = buildReaderThemeData(
      activePalette,
      platform: Theme.of(context).platform,
    );
    showAppModalBottomSheet<void>(
      context: modalCtx,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      maxWidth: 600.0,
      builder: (sheet) => Theme(
        data: readerTheme,
        child: _AnnotationsSheet(
          annotations: _annotations,
          book: _book,
          palette: activePalette,
          onJumpTo: (a) {
            Navigator.of(sheet).pop();
            _jumpToAnnotation(a);
          },
          onExport: _exportAnnotations,
          onImport: _importAnnotations,
        ),
      ),
    );
  }

  Future<void> _onParagraphLongPress(
    int segIdx,
    PagedParagraph item,
    Offset globalPos,
  ) async {
    final segment = _book.segments[segIdx];
    final segId = segment.id;
    final paragraphs = _paragraphsForSegment(segment);
    final sourceParagraphIndex = item.paragraphIndex;
    final palette = activeReaderSettings.value.resolvePalette(
      MediaQuery.platformBrightnessOf(context),
    );

    _ParaAction? action;
    _paragraphMenuOpen = true;
    try {
      action = await _showSelectionMenu(
        context: context,
        anchor: globalPos,
        hasAudio: _book.audioPath != null,
        hasAlignment: _alignment != null,
        defaultHighlightColor: widget.defaultHighlightColor,
        palette: palette,
        existing: _annotationsForChunkMenu(
          _annotations,
          segId,
          sourceParagraphIndex,
          item.chunkCharOffset,
          item.text.length,
          paragraphs,
        ),
      );
    } finally {
      _paragraphMenuOpen = false;
    }
    if (action == null || !mounted) return;
    await _applyParagraphAction(segIdx, item, action);
  }

  /// Executes a whole-paragraph [_ParaAction] directly on [item] so both
  /// paginated `_PageView` and scroll mode share one path for menus, desktop
  /// right-click/hover triggers, keyboard shortcuts, and screen-reader actions.
  Future<void> _applyParagraphAction(
    int segIdx,
    PagedParagraph item,
    _ParaAction action,
  ) async {
    final segment = _book.segments[segIdx];
    final segId = segment.id;
    final paragraphs = _paragraphsForSegment(segment);
    final sourceParagraphIndex = item.paragraphIndex;
    final sourceParagraphText =
        (sourceParagraphIndex >= 0 && sourceParagraphIndex < paragraphs.length)
            ? paragraphs[sourceParagraphIndex].text
            : item.text;

    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    // The paragraph's annotations as its menu resolved them, legacy
    // paragraph-index recovery included.
    List<Annotation> onParagraph() => _annotationsForChunkMenu(
          _annotations,
          segId,
          sourceParagraphIndex,
          item.chunkCharOffset,
          item.text.length,
          paragraphs,
        );
    switch (action.type) {
      case _ParaActionType.highlight:
        // Picking a color in the Highlight submenu of a highlighted paragraph
        // changes its color, as Apple's menu does.
        final whole = onParagraph().where(
          (a) => a.kind == AnnotationKind.highlight && !a.isRange,
        );
        if (whole.isNotEmpty) {
          await _annotations.updateColor(
            whole.first.id,
            action.color ?? widget.defaultHighlightColor,
          );
          break;
        }
        await _annotations.add(Annotation(
          id: id,
          segmentId: segId,
          paragraphIndex: sourceParagraphIndex,
          kind: AnnotationKind.highlight,
          color: action.color ?? widget.defaultHighlightColor,
          quote: sourceParagraphText,
          createdAt: DateTime.now().toUtc(),
        ));
      case _ParaActionType.bookmark:
        await _addParagraphBookmark(
          segId,
          sourceParagraphIndex,
          sourceParagraphText,
        );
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
            paragraphIndex: sourceParagraphIndex,
            kind: AnnotationKind.note,
            color: widget.defaultHighlightColor,
            quote: sourceParagraphText,
            note: note,
            createdAt: DateTime.now().toUtc(),
          ));
        }
      case _ParaActionType.copy:
        await Clipboard.setData(ClipboardData(text: sourceParagraphText));
        return;
      case _ParaActionType.play:
        await _seekToParagraph(segment, item.startWordIndex);
        return;
      case _ParaActionType.remove:
        if (action.annotationId != null) {
          await _annotations.remove(action.annotationId!);
        }
      case _ParaActionType.removeBookmarks:
        // Every bookmark on the paragraph, duplicates included (C3).
        final ids = {
          for (final a in onParagraph())
            if (a.kind == AnnotationKind.bookmark) a.id,
        };
        await _annotations.removeWhere((a) => ids.contains(a.id));
      case _ParaActionType.viewNote:
        final noteId = action.annotationId;
        final existing = _annotations.items
            .where((a) => a.id == noteId && a.kind == AnnotationKind.note);
        if (noteId == null || existing.isEmpty || !mounted) return;
        String? edited;
        _paragraphMenuOpen = true;
        try {
          edited = await _promptForNote(initial: existing.first.note);
        } finally {
          _paragraphMenuOpen = false;
        }
        if (edited == null ||
            edited.isEmpty ||
            edited == existing.first.note) {
          return;
        }
        await _annotations.updateNote(noteId, edited);
    }
    if (!mounted) return;
    setState(() {});
  }

  // Called from the in-text selection menu (Highlight / Add note / Copy).
  // `start` / `end` are clean source chunk-local UTF-16 char offsets inside
  // `item.text` (already mapped back from display offsets). Convert to
  // source-paragraph coordinates so selections survive re-pagination across
  // geometry, spread, chrome, typography, and text-scale changes.
  Future<void> _onSelectionAction(
    int segIdx,
    PagedParagraph item,
    int start,
    int end,
    _ParaActionType type, {
    HighlightColor? color,
  }) async {
    final safeStart = start.clamp(0, item.text.length);
    final safeEnd = end.clamp(safeStart, item.text.length);
    if (safeStart >= safeEnd) return;
    final segment = _book.segments[segIdx];
    final segId = segment.id;
    final sourceParagraphIndex = item.paragraphIndex;
    final paraStart = item.chunkCharOffset + safeStart;
    final paraEnd = item.chunkCharOffset + safeEnd;
    final quote = item.text.substring(safeStart, safeEnd);
    final highlightColor = color ?? widget.defaultHighlightColor;
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);

    switch (type) {
      case _ParaActionType.highlight:
        await _annotations.add(Annotation(
          id: id,
          segmentId: segId,
          paragraphIndex: sourceParagraphIndex,
          kind: AnnotationKind.highlight,
          color: highlightColor,
          quote: quote,
          quoteStart: paraStart,
          quoteEnd: paraEnd,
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
            paragraphIndex: sourceParagraphIndex,
            kind: AnnotationKind.note,
            color: highlightColor,
            quote: quote,
            quoteStart: paraStart,
            quoteEnd: paraEnd,
            note: note,
            createdAt: DateTime.now().toUtc(),
          ));
        }
      case _ParaActionType.copy:
        await Clipboard.setData(ClipboardData(text: quote));
        return;
      case _ParaActionType.bookmark:
      case _ParaActionType.play:
      case _ParaActionType.remove:
      case _ParaActionType.removeBookmarks:
      case _ParaActionType.viewNote:
        break;
    }
    if (!mounted) return;
    setState(() {});
  }

  Future<String?> _promptForNote({String? initial}) {
    final palette = resolveCurrentReaderPalette(context);
    final readerTheme = buildReaderThemeData(
      palette,
      platform: Theme.of(context).platform,
    );
    return showAppDialog<String>(
      context: context,
      maxWidth: kAppModalDialogMaxWidth,
      preferBottomOnHorizontalFold: false,
      allowKeyboardPaneFallback: true,
      builder: (_) => Theme(
        data: readerTheme,
        child: _NotePromptDialog(initial: initial, palette: palette),
      ),
    );
  }

  void _flipBy(int direction) {
    if (_scrollMode) {
      _flipByInScroll(direction);
      return;
    }
    if (!_pageController.hasClients || _totalPages == 0) return;
    final base = _pageController.effectivePage;
    final step = (_spreadMode ? 2 : 1) * direction;
    var target = base + step;
    if (_spreadMode && direction < 0 && base > 0 && target < 0) {
      target = 0;
    }
    if (target < 0 || target >= _totalPages || target == base) return;
    unawaited(_pageController.animateToPage(target, fromUser: true));
  }

  KeyEventResult _handleReaderKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final desktopShortcut = _handleDesktopShortcut(event);
    if (desktopShortcut != null) return desktopShortcut;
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

  /// Windows and Linux reader shortcuts (C5): Ctrl+B bookmarks the page as
  /// the top-bar button does, Ctrl+Shift+B shows bookmarks and notes, Space
  /// plays or pauses a book with an audiobook, Ctrl+= and Ctrl+− change the
  /// text size. Null leaves the key to the page-turn keys.
  KeyEventResult? _handleDesktopShortcut(KeyEvent event) {
    if (!isDesktop) return null;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed || keyboard.isMetaPressed) return null;
    final key = event.logicalKey;
    final repeat = event is KeyRepeatEvent;
    if (keyboard.isControlPressed) {
      if (key == LogicalKeyboardKey.keyB) {
        if (!repeat) {
          if (keyboard.isShiftPressed) {
            _showBookmarksAndNotes();
          } else {
            unawaited(_togglePageBookmark());
          }
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.add ||
          key == LogicalKeyboardKey.numpadAdd) {
        _stepTextSize(1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        _stepTextSize(-1);
        return KeyEventResult.handled;
      }
      return null;
    }
    if (key == LogicalKeyboardKey.space &&
        !keyboard.isShiftPressed &&
        _book.audioPath != null) {
      // As Apple's canToggleReaderPlayback: Space plays and pauses only this
      // book's loaded, ready audiobook, and never switches books. Otherwise
      // it turns the page.
      if (_isActiveAudioBook && _player.isReady) {
        if (!repeat) unawaited(_player.togglePlay());
        return KeyEventResult.handled;
      }
    }
    return null;
  }

  /// Opens the side rail on Bookmarks, or the annotations sheet where the
  /// reader has no rail.
  void _showBookmarksAndNotes() {
    if (_usesSideRail(context, WindowMetrics.of(context))) {
      setState(() {
        _chromeShown = true;
        _railTab = ReaderSidebarTab.bookmarks;
        _railExpanded = true;
      });
      return;
    }
    _showAnnotations();
  }

  /// One point larger or smaller, as the Aa stepper does.
  void _stepTextSize(int direction) {
    final settings = activeReaderSettings.value;
    final current = settings.fontSize(compact: isCompactReaderContext(context));
    final next = (current + direction)
        .clamp(ReaderSettings.minFontSize, ReaderSettings.maxFontSize)
        .toDouble();
    if (next == current) return;
    unawaited(updateReaderSettings(settings.copyWith(size: next)));
  }

  ThemeData _buildReaderTheme(ReaderPalette palette) => buildReaderThemeData(
    palette,
    platform: Theme.of(context).platform,
  );

  double _estimateAvgCharWidth(
    BuildContext ctx, {
    required ReaderSettings settings,
    required bool compact,
  }) {
    final fontSize = settings.fontSize(compact: compact);
    final textDirection = Directionality.of(ctx);
    final textScaler = MediaQuery.textScalerOf(ctx);
    final locale = Localizations.maybeLocaleOf(ctx);
    final textHeightBehavior = DefaultTextHeightBehavior.maybeOf(ctx);
    final boldText = MediaQuery.boldTextOf(ctx);
    final defaultStyle = DefaultTextStyle.of(ctx).style;
    final key = (
      settings.font,
      fontSize,
      settings.lineSpacing,
      textDirection,
      textScaler,
      locale,
      textHeightBehavior,
      boldText,
      defaultStyle,
    );
    if (_cachedAvgCharWidthKey == key) return _cachedAvgCharWidth;
    final bodyStyle = readerBodyTextStyle(
      fontFamily: settings.font.family,
      fontSize: fontSize,
      lineSpacing: settings.lineSpacing,
    );
    final effectiveStyle = _resolveEffectiveTextStyle(
      ctx,
      bodyStyle,
      stripColor: true,
    );
    final measured = measureAverageCharWidth(
      style: effectiveStyle,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    );
    _cachedAvgCharWidthKey = key;
    _cachedAvgCharWidth = measured;
    return measured;
  }

  Widget _buildTabletopBottomPane(
    BuildContext themedCtx,
    ReaderPalette palette,
  ) {
    final audioPanel = _buildAudioBar(themedCtx, palette);
    if (_book.audioPath != null) {
      return Container(
        key: const ValueKey<String>('reader-tabletop-audio-deck'),
        width: double.infinity,
        decoration: BoxDecoration(
          color: readerSurfaceChrome(palette),
          border: Border(top: BorderSide(color: palette.line, width: 0.5)),
        ),
        child: Center(
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: audioPanel,
          ),
        ),
      );
    }
    return Container(
      key: const ValueKey<String>('reader-tabletop-audio-deck'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        border: Border(top: BorderSide(color: palette.line, width: 0.5)),
      ),
      child: Center(
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                audioPanel,
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _flipBy(-1),
                      icon: Icon(
                        Icons.chevron_left,
                        size: 18,
                        color: palette.ink,
                      ),
                      label: Text(
                        'Previous',
                        style: TextStyle(color: palette.ink),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: palette.line),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(showReaderSettingsSheet(context)),
                      icon: Icon(
                        Icons.text_fields,
                        size: 18,
                        color: palette.accent,
                      ),
                      label: Text(
                        'Reading settings',
                        style: TextStyle(color: palette.ink),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: palette.line),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _showChapters(themedCtx, palette),
                      icon: Icon(Icons.menu, size: 18, color: palette.accent),
                      label: Text(
                        'Chapters',
                        style: TextStyle(color: palette.ink),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: palette.line),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _flipBy(1),
                      icon: Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: palette.ink,
                      ),
                      label: Text(
                        'Next',
                        style: TextStyle(color: palette.ink),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: palette.line),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFoldCompanionAudioPane(
    BuildContext themedCtx,
    ReaderPalette palette, {
    required double paneWidth,
  }) {
    final chapterLabel = _book.segments.isEmpty
        ? ''
        : _displayChapterLabel(_segmentIndex);
    return Container(
      key: const ValueKey<String>('reader-fold-companion-player'),
      width: paneWidth,
      color: readerSurfaceChrome(palette),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 12, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (chapterLabel.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          chapterLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                      ],
                    ],
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey<String>('reader-companion-open-notes'),
                  onPressed: () => _setRailTabAndExpand(ReaderSidebarTab.chapters),
                  icon: Icon(Icons.menu_book_outlined, size: 16, color: palette.accent),
                  label: Text(
                    'Contents',
                    style: TextStyle(color: palette.accent, fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: palette.line),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: _buildAudioBar(themedCtx, palette),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFoldBottomLeftCompanion(
    BuildContext themedCtx,
    ReaderPalette palette,
  ) {
    final chapterLabel = _book.segments.isEmpty
        ? ''
        : _displayChapterLabel(_segmentIndex);
    return Container(
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        border: Border(top: BorderSide(color: palette.line, width: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _book.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (chapterLabel.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    chapterLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: () => _setRailTabAndExpand(ReaderSidebarTab.notes),
            icon: Icon(
              Icons.text_snippet_outlined,
              size: 15,
              color: palette.accent,
            ),
            label: Text(
              'Notes',
              style: TextStyle(color: palette.accent, fontSize: 12),
            ),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: palette.line),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFoldCompanionPane(
    BuildContext themedCtx,
    ReaderPalette palette, {
    required double paneWidth,
    required bool allowCollapseToAlternate,
    required bool forceAudioWhenAvailable,
  }) {
    if (paneWidth < 180.0) {
      return _buildRail(
        themedCtx,
        palette,
        expandedOverride: false,
      );
    }
    if (!forceAudioWhenAvailable && _railExpanded) {
      return _buildRail(
        themedCtx,
        palette,
        expandedOverride: true,
        expandedWidth: paneWidth,
        showCollapseButton: allowCollapseToAlternate,
      );
    }
    if (_book.audioPath != null && (!_railExpanded || forceAudioWhenAvailable)) {
      return _buildFoldCompanionAudioPane(
        themedCtx,
        palette,
        paneWidth: paneWidth,
      );
    }
    return _buildRail(
      themedCtx,
      palette,
      expandedOverride: true,
      expandedWidth: paneWidth,
      showCollapseButton: allowCollapseToAlternate,
    );
  }

  @override
  Widget build(BuildContext context) {
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    return AlignmentNoticeHost.ensure(
      context: context,
      store: widget.store,
      child: ValueListenableBuilder<ReaderSettings>(
        valueListenable: activeReaderSettings,
        builder: (context, readerSettings, _) {
          final palette = readerSettings.resolvePalette(platformBrightness);
          final readerTheme = _buildReaderTheme(palette);
          final overlayStyle = readerSystemUiOverlayStyle(palette);

          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlayStyle,
            child: Theme(
              data: readerTheme,
              child: Builder(
                builder: (themedCtx) {
                  final windowMetrics = WindowMetrics.of(themedCtx);
                  final safePadding = MediaQuery.paddingOf(themedCtx);
                  final shellOrigin = Offset(safePadding.left, safePadding.top);
                  final shellSize = Size(
                    math.max(
                      0.0,
                      windowMetrics.size.width - safePadding.horizontal,
                    ),
                    math.max(
                      0.0,
                      windowMetrics.size.height - safePadding.vertical,
                    ),
                  );
                  final shellFolds = projectFoldsToLocal(
                    windowMetrics.folds,
                    localOrigin: shellOrigin,
                    localSize: shellSize,
                  );
                  final shellVerticalFolds = [
                    for (final f in shellFolds)
                      if (f.isVertical) f,
                  ];
                  final shellHorizontalFolds = [
                    for (final f in shellFolds)
                      if (f.isHorizontal) f,
                  ];

                  // Dedicated tabletop activates ONLY on half-opened horizontal
                  // posture; pinch-shrunk viewports fall back to normal reader
                  // chrome. Mirrors ReaderShell `_tabletopFits` guard.
                  FoldFeature? activeTabletopFold;
                  for (final f in shellHorizontalFolds) {
                    if (f.isHalfOpened && _tabletopFits(f, shellSize.height)) {
                      activeTabletopFold = f;
                      break;
                    }
                  }
                  FoldFeature? occludingHorizontalHinge;
                  if (activeTabletopFold == null) {
                    for (final f in shellHorizontalFolds) {
                      if (f.isHinge && f.thickness > 0) {
                        occludingHorizontalHinge = f;
                        break;
                      }
                    }
                  }

                  final isMobilePlatform = isMobileTargetPlatform(
                    Theme.of(themedCtx).platform,
                  );
                  final compact = isCompactReaderContext(themedCtx);
                  final showChrome = _chromeShown;

                  Widget? railSlot;
                  Widget? trailingSlot;
                  double? leadingPaneWidth;
                  var leadingFoldGapWidth = 0.0;
                  double? trailingPaneWidth;
                  var trailingFoldGapWidth = 0.0;
                  var bodyVerticalFolds = const <FoldFeature>[];
                  var companionHostsAudio = false;

                  if (activeTabletopFold != null) {
                    // Part C: tabletop — page above the horizontal fold, full
                    // audio deck below it.
                    bodyVerticalFolds = projectFoldsToLocal(
                      shellVerticalFolds,
                      localOrigin: Offset.zero,
                      localSize: Size(
                        shellSize.width,
                        activeTabletopFold.bounds.top,
                      ),
                    );
                  } else if (shellVerticalFolds.isNotEmpty) {
                    final avgCharW = _estimateAvgCharWidth(
                      themedCtx,
                      settings: readerSettings,
                      compact: compact,
                    );
                    final estPageH = math.max(
                      0.0,
                      shellSize.height - _kReaderProgressHeight,
                    );

                    if (shellVerticalFolds.length >= 2) {
                      // Multi-fold (e.g. trifold): Pane 0 holds companion/rail;
                      // remaining panes spread if allowed, else Pane 1 holds
                      // the page and the last pane holds a trailing companion.
                      final firstFold = shellVerticalFolds.first;
                      final p0W = firstFold.bounds.left;
                      final gap0 = firstFold.thickness;
                      final remStart = firstFold.bounds.right;
                      final remW = math.max(0.0, shellSize.width - remStart);
                      final remFolds = projectFoldsToLocal(
                        shellVerticalFolds.sublist(1),
                        localOrigin: Offset(remStart, 0),
                        localSize: Size(remW, shellSize.height),
                      );
                      final remCanSpread =
                          !readerSettings.scroll &&
                          shouldUseSpread(
                            viewportWidth: remW,
                            viewportHeight: estPageH,
                            screenSize: windowMetrics.size,
                            isMobilePlatform: isMobilePlatform,
                            marginFraction: readerSettings.margins.fraction,
                            avgCharWidth: avgCharW,
                            twoPagesMode: readerSettings.twoPages,
                            verticalFolds: remFolds,
                          );
                      if (p0W >= 64.0) {
                        leadingPaneWidth = p0W;
                        leadingFoldGapWidth = gap0;
                        if (remCanSpread) {
                          railSlot = _buildFoldCompanionPane(
                            themedCtx,
                            palette,
                            paneWidth: p0W,
                            allowCollapseToAlternate: false,
                            forceAudioWhenAvailable: false,
                          );
                          if (p0W >= 180.0 &&
                              !_railExpanded &&
                              _book.audioPath != null) {
                            companionHostsAudio = true;
                          }
                        } else {
                          // When the remaining panes won't spread, Pane 0 owns
                          // the Chapters/Bookmarks/Notes rail so Pane 2 can
                          // host the audio player without duplicating panes.
                          railSlot = _buildRail(
                            themedCtx,
                            palette,
                            expandedOverride: p0W >= 180.0,
                            expandedWidth: p0W >= 180.0 ? p0W : null,
                            showCollapseButton: false,
                          );
                        }
                      } else {
                        leadingFoldGapWidth = firstFold.bounds.right;
                      }
                      if (remCanSpread) {
                        bodyVerticalFolds = remFolds;
                      } else {
                        final lastFold = shellVerticalFolds.last;
                        final lastW = math.max(
                          0.0,
                          shellSize.width - lastFold.bounds.right,
                        );
                        final lastGap = lastFold.thickness;
                        if (lastW >= 64.0) {
                          trailingPaneWidth = lastW;
                          trailingFoldGapWidth = lastGap;
                          trailingSlot = _buildFoldCompanionPane(
                            themedCtx,
                            palette,
                            paneWidth: lastW,
                            allowCollapseToAlternate: false,
                            forceAudioWhenAvailable: true,
                          );
                          if (lastW >= 180.0 && _book.audioPath != null) {
                            companionHostsAudio = true;
                          }
                        } else {
                          trailingFoldGapWidth =
                              shellSize.width - lastFold.bounds.left;
                        }
                        final midWidth = math.max(
                          0.0,
                          lastFold.bounds.left - firstFold.bounds.right,
                        );
                        bodyVerticalFolds = projectFoldsToLocal(
                          shellVerticalFolds.sublist(
                            1,
                            shellVerticalFolds.length - 1,
                          ),
                          localOrigin: Offset(firstFold.bounds.right, 0),
                          localSize: Size(midWidth, shellSize.height),
                        );
                      }
                    } else {
                      // Single vertical fold (e.g. Fold unfolded / book posture).
                      final fold = shellVerticalFolds.single;
                      final leftW = fold.bounds.left;
                      final rightW = math.max(
                        0.0,
                        shellSize.width - fold.bounds.right,
                      );
                      final gap = fold.thickness;
                      final spreadAllowed =
                          !readerSettings.scroll &&
                          shouldUseSpread(
                            viewportWidth: shellSize.width,
                            viewportHeight: estPageH,
                            screenSize: windowMetrics.size,
                            isMobilePlatform: isMobilePlatform,
                            marginFraction: readerSettings.margins.fraction,
                            avgCharWidth: avgCharW,
                            twoPagesMode: readerSettings.twoPages,
                            verticalFolds: shellVerticalFolds,
                          );
                      final wantsFullSpread = !_railExpanded && spreadAllowed;
                      if (wantsFullSpread) {
                        bodyVerticalFolds = shellVerticalFolds;
                      } else {
                        final canCollapseToAlternate =
                            spreadAllowed || _book.audioPath != null;
                        final putCompanionOnRight =
                            rightW < leftW && rightW >= 180.0 && leftW >= 220.0;
                        if (!putCompanionOnRight &&
                            leftW >= 180.0 &&
                            rightW >= 220.0) {
                          leadingPaneWidth = leftW;
                          leadingFoldGapWidth = gap;
                          railSlot = _buildFoldCompanionPane(
                            themedCtx,
                            palette,
                            paneWidth: leftW,
                            allowCollapseToAlternate: canCollapseToAlternate,
                            forceAudioWhenAvailable: false,
                          );
                          if (!_railExpanded && _book.audioPath != null) {
                            companionHostsAudio = true;
                          }
                        } else if (rightW >= 180.0 && leftW >= 220.0) {
                          trailingPaneWidth = rightW;
                          trailingFoldGapWidth = gap;
                          trailingSlot = _buildFoldCompanionPane(
                            themedCtx,
                            palette,
                            paneWidth: rightW,
                            allowCollapseToAlternate: canCollapseToAlternate,
                            forceAudioWhenAvailable: false,
                          );
                          if (!_railExpanded && _book.audioPath != null) {
                            companionHostsAudio = true;
                          }
                        } else if (leftW <= rightW && leftW >= 64.0) {
                          leadingPaneWidth = leftW;
                          leadingFoldGapWidth = gap;
                          railSlot = _buildRail(
                            themedCtx,
                            palette,
                            expandedOverride: false,
                          );
                        } else if (rightW < leftW && rightW >= 64.0) {
                          trailingPaneWidth = rightW;
                          trailingFoldGapWidth = gap;
                          trailingSlot = _buildRail(
                            themedCtx,
                            palette,
                            expandedOverride: false,
                          );
                        } else if (leftW <= rightW) {
                          leadingFoldGapWidth = fold.bounds.right;
                        } else {
                          trailingFoldGapWidth =
                              shellSize.width - fold.bounds.left;
                        }
                      }
                    }
                  } else {
                    // No vertical fold: preserve desktop rail and add medium/
                    // expanded mobile side rail (Part E).
                    if (!isMobile &&
                        showChrome &&
                        windowMetrics.size.width >= 520) {
                      railSlot = _buildRail(themedCtx, palette);
                    } else if (isMobile &&
                        windowMetrics.supportsSideBySide &&
                        _railExpanded) {
                      railSlot = _buildRail(
                        themedCtx,
                        palette,
                        expandedOverride: true,
                        expandedWidth: 280.0,
                      );
                    }
                  }

                  final isActiveTabletop = activeTabletopFold != null;
                  // The floating control's strip stays reserved whether or
                  // not the controls show, so toggling them never
                  // re-paginates (C1).
                  final reservesFloatingAudio =
                      !isActiveTabletop &&
                      !companionHostsAudio &&
                      _book.audioPath != null;
                  final hasFloatingAudioSlot =
                      reservesFloatingAudio && !showChrome;

                  // A scope, so text that gives up focus (a closed selection
                  // menu) hands it back here and the reader keys keep working.
                  return FocusScope(
                    autofocus: true,
                    onKeyEvent: _handleReaderKey,
                    child: Scaffold(
                      backgroundColor: palette.background,
                      resizeToAvoidBottomInset: false,
                      body: ListenableBuilder(
                        listenable: _annotations,
                        builder: (_, _) => SafeArea(
                          child: ReaderShell(
                            dividerColor: palette.line,
                            rail: railSlot,
                            trailingPane: trailingSlot,
                            leadingPaneWidth: leadingPaneWidth,
                            leadingFoldGapWidth: leadingFoldGapWidth,
                            trailingPaneWidth: trailingPaneWidth,
                            trailingFoldGapWidth: trailingFoldGapWidth,
                            bodyVerticalFolds: bodyVerticalFolds,
                            tabletopFold: activeTabletopFold,
                            tabletopBottomPane: isActiveTabletop
                                ? _buildTabletopBottomPane(themedCtx, palette)
                                : null,
                            occludingHorizontalHinge: occludingHorizontalHinge,
                            bottomBarLeftCompanion:
                                (!isActiveTabletop &&
                                        showChrome &&
                                        bodyVerticalFolds.isNotEmpty)
                                    ? _buildFoldBottomLeftCompanion(
                                        themedCtx,
                                        palette,
                                      )
                                    : null,
                            header: showChrome
                                ? _buildHeader(
                                    themedCtx,
                                    palette,
                                    verticalFolds: bodyVerticalFolds,
                                  )
                                : null,
                            headerScrollRevision:
                                showChrome && readerSettings.scroll
                                ? _scrollState.offsetChanges
                                : null,
                            alignBanner: _aligning && _alignStage != null
                                ? _AlignBanner(
                                    stage: _alignStage!,
                                    palette: palette,
                                    isCancelling:
                                        _alignJob?.isCancelling ?? false,
                                    onOpenFullscreen: _openAlignmentProgress,
                                    onCancel: _cancelAlignment,
                                  )
                                : null,
                            pageView: _readerPageView(
                              isTabletop: isActiveTabletop,
                              verticalFolds: bodyVerticalFolds,
                              hasWindowFolds: windowMetrics.hasFolds,
                            ),
                            progressFooter: _buildReaderProgress(
                              verticalFolds: bodyVerticalFolds,
                            ),
                            floatingAudio: hasFloatingAudioSlot
                                ? (_showSwitchToAudioBar
                                      ? _buildFloatingSwitchAudio(palette)
                                      : _buildFloatingAudio(palette))
                                : null,
                            overlayInsets: _overlayInsets,
                            controlsHint: _controlsHintShowing
                                ? _ReaderControlsHint(palette: palette)
                                : null,
                            controlsHintLeaf: _spreadMode
                                ? _activeMetrics?.curlSpreadGeometry
                                      ?.rectForSide(LeafSide.left, 0)
                                : null,
                            floatingAudioReservation: reservesFloatingAudio
                                ? _ReaderFloatingAudioReservation(
                                    includeSwitchBar: _coordinator != null,
                                  )
                                : null,
                            audioBar:
                                (!isActiveTabletop &&
                                        !companionHostsAudio &&
                                        showChrome)
                                    ? _buildAudioBar(themedCtx, palette)
                                    : null,
                            audioBarKind:
                                (!isActiveTabletop && !companionHostsAudio)
                                ? _audioBarKind
                                : null,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(
    BuildContext themedCtx,
    ReaderPalette palette, {
    List<FoldFeature> verticalFolds = const [],
  }) {
    final title = _book.title.trim().isNotEmpty
        ? _book.title.trim()
        : _displayChapterLabel(_segmentIndex);
    // Scroll layout can run between reader builds without changing the button.
    ReaderHeader? previousHeader;
    return LayoutBuilder(
      builder: (_, _) {
        final bookmarkState = _bookmarkHeaderState();
        final header = previousHeader;
        if (header != null &&
            header.pageBookmarked == bookmarkState.filled &&
            (header.onPageBookmark != null) == bookmarkState.enabled) {
          return header;
        }
        return previousHeader = ReaderHeader(
          title: title,
          palette: palette,
          verticalFolds: verticalFolds,
          onBack: () => Navigator.of(themedCtx).pop(),
          // Pass outer `context` so ReaderTheme.system inside the Aa sheet
          // resolves against the true app/platform brightness rather than our
          // local reader Theme override.
          readerSettingsFocusNode: _aaButtonFocusNode,
          onReaderSettings: () => unawaited(
            showReaderSettingsSheet(context).whenComplete(() {
              if (mounted && _chromeShown) {
                _aaButtonFocusNode.requestFocus();
              }
            }),
          ),
          onChapters: () => _openContents(themedCtx, palette),
          onOverflow: () => _showOverflowMenu(themedCtx, palette),
          pageBookmarked: bookmarkState.filled,
          onPageBookmark: bookmarkState.enabled
              ? () => unawaited(_togglePageBookmark())
              : null,
        );
      },
    );
  }

  /// What the audio bar shows, whether the controls show or not.
  ({bool audio, bool switchBar, bool aligned}) get _audioBarKind => (
    audio: _book.audioPath != null,
    switchBar: _showSwitchToAudioBar,
    aligned: _alignment != null,
  );

  Widget _buildAudioBar(BuildContext themedCtx, ReaderPalette palette) =>
      ReaderAudioBar(
        player: _player,
        book: _book,
        palette: palette,
        chapterLabel: _book.segments.isEmpty
            ? ''
            : _displayChapterLabel(_segmentIndex),
        readAlongMode: _effectiveReadAlongMode,
        onReadAlongModeChanged: _setReadAlongMode,
        hasAlignment: _alignment != null,
        isAligning: _aligning,
        showSwitchToAudioBar: _showSwitchToAudioBar,
        activeBookTitle: _coordinator?.loadedTitle,
        activeBookPlaying: _coordinator?.player.isPlaying ?? false,
        onSwitchToThisBook: () => unawaited(_activateThisBookAudio()),
        onAttach: _attachAudio,
        onSeek: _seekAudioFromUser,
        onSkip: _skipAudioFromUser,
        onAlign: _runAlign,
        onChapters: () => _openContents(themedCtx, palette, false),
        onBedside: () => unawaited(_openBedsideFace(themedCtx)),
      );

  void _syncBedsideState() {
    final notifier = _bedsideState;
    if (notifier == null) return;
    final latestBook = widget.store.latestBook(_book);
    if (!identical(notifier.value.book, latestBook) ||
        !identical(notifier.value.alignment, _alignment) ||
        !identical(notifier.value.tracker, _tracker)) {
      notifier.value = BedsideBookState(
        book: latestBook,
        alignment: _alignment,
        tracker: _tracker,
      );
    }
  }

  void _recordBedsideHighlight(ReadAlongHighlight highlight) {
    if (!mounted || !_bedsideOpen || _book.segments.isEmpty) return;
    if (_effectiveReadAlongMode == ReadAlongMode.off) return;
    final targetSeg = _segmentIndexById[highlight.segmentId];
    if (targetSeg == null || targetSeg < 0 || targetSeg >= _book.segments.length) {
      return;
    }
    _pendingBedsideAnchor = (
      segmentIndex: targetSeg,
      wordIndex: highlight.wordIndex,
    );
  }

  void _applyBedsideAnchor(({int segmentIndex, int wordIndex}) anchor) {
    if (!mounted || _book.segments.isEmpty) return;
    final targetSeg = anchor.segmentIndex;
    if (targetSeg < 0 || targetSeg >= _book.segments.length) return;
    final targetWord = anchor.wordIndex;
    if (targetSeg == _segmentIndex && targetWord == _anchorWordIndex) return;
    _followTurnGen++;
    _pendingFollowTurn = null;
    if (_scrollMode) {
      _scrollState.prepareForAnchor(
        segmentIndex: targetSeg,
        wordIndex: targetWord,
        alignFraction: 0.0,
      );
      setState(() {
        _segmentIndex = targetSeg;
        _pageInChapter = 0;
        _anchorWordIndex = targetWord;
      });
      _scrollState.notifyProgressChanged(
        segmentIndex: _segmentIndex,
        wordIndex: _anchorWordIndex,
      );
      return;
    }
    if (_useMeasuredPagination && _activeMetrics == null) {
      setState(() {
        _segmentIndex = targetSeg;
        _pageInChapter = 0;
        _anchorWordIndex = targetWord;
      });
      return;
    }
    final pages = _ensureSegmentMeasured(targetSeg);
    final targetPage = pageIndexForWord(pages, targetWord).clamp(
      0,
      pages.length - 1,
    );
    _ensureWindowAround(targetSeg, targetPage, preserveSpreadParity: false);
    final globalIdx = _globalIndex(targetSeg, targetPage);
    final targetAnchor = _alignSpreadPage(globalIdx);
    setState(() {
      _segmentIndex = targetSeg;
      _pageInChapter = targetPage;
      _anchorWordIndex = targetWord;
      _pageController.resetToPageSilently(targetAnchor);
    });
    _scrollState.notifyProgressChanged(
      segmentIndex: _segmentIndex,
      wordIndex: _anchorWordIndex,
    );
  }

  Future<void> _openBedsideFace(BuildContext navCtx) async {
    if (_bedsideOpen || _book.audioPath == null || !mounted) return;
    final navigatorCtx = navCtx.mounted ? navCtx : context;
    _bedsideOpen = true;
    _pendingBedsideAnchor = null;
    _syncReadAlongStream();
    var audioAdvanced = false;
    final stateNotifier = ValueNotifier<BedsideBookState>(
      BedsideBookState(
        book: widget.store.latestBook(_book),
        alignment: _alignment,
        tracker: _tracker,
      ),
    );
    _bedsideState = stateNotifier;
    try {
      await Navigator.of(navigatorCtx).push<void>(
        MaterialPageRoute<void>(
          settings: const RouteSettings(name: '/reader/bedside'),
          builder: (_) => BedsideListeningFace(
            book: _book,
            player: _player,
            coordinator: _coordinator,
            alignment: _alignment,
            tracker: _tracker,
            bookStateListenable: stateNotifier,
            chapterLoader:
                _coordinator == null
                    ? AudiobookChapterLoader(storage: widget.store.storage)
                    : null,
            onSpokenHighlightChanged: (highlight) {
              audioAdvanced = true;
              _recordBedsideHighlight(highlight);
            },
            onPlaybackPaused: () => unawaited(_persistProgress()),
          ),
        ),
      );
    } finally {
      _bedsideOpen = false;
      final pendingAnchor = _pendingBedsideAnchor;
      _pendingBedsideAnchor = null;
      if (identical(_bedsideState, stateNotifier)) {
        _bedsideState = null;
        stateNotifier.dispose();
      }
      if (mounted) {
        if (pendingAnchor != null &&
            _effectiveReadAlongMode != ReadAlongMode.off) {
          _applyBedsideAnchor(pendingAnchor);
          unawaited(_persistProgress());
        } else if (audioAdvanced) {
          unawaited(_persistProgress());
        }
        _syncReadAlongStream();
        if (_isActiveAudioBook &&
            _effectiveReadAlongMode != ReadAlongMode.off) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncReadAlong(allowFollow: _player.isPlaying);
          });
        }
      }
    }
  }

  Widget _buildFloatingAudio(ReaderPalette palette) =>
      ReaderFloatingAudioControl(
        player: _player,
        palette: palette,
        isActiveAudioBook: _isActiveAudioBook,
        onExpand: () {
          if (!_chromeShown) _toggleReaderChrome();
        },
      );

  Widget _buildFloatingSwitchAudio(ReaderPalette palette) =>
      _FloatingSwitchToAudiobookBar(
        activeBookTitle: _coordinator?.loadedTitle ?? '',
        activeBookPlaying: _coordinator?.player.isPlaying ?? false,
        onTap: () => unawaited(_activateThisBookAudio()),
        palette: palette,
      );

  Widget _buildRail(
    BuildContext themedCtx,
    ReaderPalette palette, {
    bool? expandedOverride,
    double? expandedWidth,
    bool showCollapseButton = true,
  }) =>
      ReaderChapterRail(
        book: _book,
        annotations: _annotations,
        currentSegmentIndex: _segmentIndex,
        tab: _railTab,
        expanded: expandedOverride ?? _railExpanded,
        expandedWidth: expandedWidth,
        showCollapseButton: showCollapseButton,
        activeAudioLocation: _activeAudioLocation,
        paragraphsForSegment: _paragraphsForSegment,
        palette: palette,
        onTabChange: _setRailTab,
        onTabAndExpand: _setRailTabAndExpand,
        onCollapse: () => _setRailExpanded(false),
        onExpand: () => _setRailExpanded(true),
        onPickChapter: _goToSegment,
        onJumpToAnnotation: _jumpToAnnotation,
        onSettings: () => _openSettingsSheet(themedCtx, palette),
        onExportAnnotations: _exportAnnotations,
        onImportAnnotations: _importAnnotations,
      );

  void _openSettingsSheet([BuildContext? ctx, ReaderPalette? palette]) {
    final modalCtx = ctx ?? context;
    final activePalette = palette ?? resolveCurrentReaderPalette(context);
    final readerTheme = buildReaderThemeData(
      activePalette,
      platform: Theme.of(context).platform,
    );
    showAppModalBottomSheet<void>(
      context: modalCtx,
      backgroundColor: activePalette.background,
      maxWidth: kAppActionSheetMaxWidth,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: activePalette.line),
      ),
      isScrollControlled: true,
      builder: (sheet) {
        final ink = activePalette.ink;
        final inkSoft = readerInkSoft(activePalette);
        final muted = activePalette.muted;
        final accent = activePalette.accent;
        return Theme(
          data: readerTheme,
          child: SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: Icon(Icons.text_fields, color: accent),
                  title: Text(
                    'Reading settings (Aa)',
                    style: TextStyle(color: ink),
                  ),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    unawaited(showReaderSettingsSheet(context));
                  },
                ),
                ListTile(
                  leading: Icon(Icons.bookmarks_outlined, color: inkSoft),
                  title: Text('All annotations', style: TextStyle(color: ink)),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    _showAnnotations(modalCtx, activePalette);
                  },
                ),
                ..._buildAlignmentActionTiles(
                  sheet: sheet,
                  accent: accent,
                  muted: muted,
                ),
                if (widget.onOpenSettings case final openSettings?)
                  ListTile(
                    leading: Icon(Icons.settings_outlined, color: inkSoft),
                    title: Text('Settings', style: TextStyle(color: ink)),
                    onTap: () {
                      Navigator.of(sheet).pop();
                      openSettings();
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _handleBodyTap() {
    if (_isFollowHeldByUi) return;
    final pos = _lastBodyPointerDown;
    final box = _pageAreaKey.currentContext?.findRenderObject() as RenderBox?;
    if (pos != null && box != null && box.hasSize && box.size.width > 0) {
      final local = box.globalToLocal(pos);
      final edge = box.size.width * 0.25;
      if (local.dx < edge) {
        _flipBy(-1);
        return;
      }
      if (local.dx > box.size.width - edge) {
        _flipBy(1);
        return;
      }
    }
    _toggleReaderChrome();
  }

  /// Page surface used by phone, tablet, and desktop. Computes post-rail
  /// measured geometry and spread eligibility inside `LayoutBuilder` using the
  /// constraints and reserved bottom strip inset delivered by [ReaderShell]
  /// BEFORE constructing `CurlPageView`, so Curl, snapshots, scroll mode, and
  /// the bottom progress footer always share one consistent geometry and word
  /// anchor.
  Widget _readerPageView({
    bool isTabletop = false,
    List<FoldFeature> verticalFolds = const [],
    bool hasWindowFolds = false,
  }) {
    final settings = activeReaderSettings.value;
    final palette = settings.resolvePalette(
      MediaQuery.platformBrightnessOf(context),
    );
    return _ReaderPageLayout(
      builder: (pageCtx, constraints) {
        if (constraints.maxWidth <= 0 || constraints.maxHeight <= 0) {
          return const SizedBox.shrink();
        }
        final bottomReservedInset = constraints.bottomReservedInset;
        final screenSize = MediaQuery.sizeOf(pageCtx);
        final isMobilePlatform =
            isMobileTargetPlatform(Theme.of(pageCtx).platform);
        final compact = isCompactReaderContext(pageCtx);
        _syncLayoutMetrics(
          pageCtx,
          constraints,
          bottomReservedInset: bottomReservedInset,
          screenSize: screenSize,
          isMobilePlatform: isMobilePlatform,
          compact: compact,
          settings: settings,
          isTabletop: isTabletop,
          verticalFolds: verticalFolds,
          hasWindowFolds: hasWindowFolds,
        );
        final activeSpread = _spreadMode;
        final Widget readingBody = settings.scroll && _activeMetrics != null
            ? _buildReaderScrollSurface(pageCtx, palette, _activeMetrics!)
            : Listener(
                key: _pageAreaKey,
                behavior: HitTestBehavior.translucent,
                onPointerDown: (e) => _lastBodyPointerDown = e.position,
                child: CurlPageView(
                  key: const ValueKey<String>('reader-pager'),
                  controller: _pageController,
                  pageCount: _totalPages,
                  spread: activeSpread,
                  spreadGeometry: _activeMetrics?.curlSpreadGeometry,
                  spreadParity: _spreadParity,
                  pageTurnMode: widget.pageTurnMode,
                  swipeEnabled: widget.swipeToFlipEnabled,
                  pageInsets: EdgeInsets.zero,
                  onPageChanged: _onPageChanged,
                  onMiddleTap: _toggleReaderChrome,
                  onUserTurnInteraction: _onUserTurnInteraction,
                  pageBuilder: (leafCtx, idx) {
                    if (idx < 0 || idx >= _totalPages) {
                      return ColoredBox(color: palette.background);
                    }
                    return _buildFlatPage(leafCtx, idx);
                  },
                ),
              );
        final ribbonMetrics = _activeMetrics;
        final ribbonGeometry = ribbonMetrics?.curlSpreadGeometry;
        // Only a spread with a gutter, an open Fold's vertical fold or hinge,
        // as the C17 insets test (C15): a horizontal fold has no spine.
        final showsRibbon =
            activeSpread &&
            !settings.scroll &&
            verticalFolds.isNotEmpty &&
            ribbonGeometry != null &&
            Theme.of(pageCtx).platform == TargetPlatform.android;
        Widget body = ColoredBox(color: palette.background, child: readingBody);
        if (showsRibbon) {
          final viewportHeight = _ReaderShellMetrics.heightOf(pageCtx);
          final bookmark = _bookmarkHeaderState();
          final spine = _spineContentEdges(
            ribbonMetrics!,
            ribbonGeometry,
            Directionality.of(pageCtx),
          );
          body = Stack(
            fit: StackFit.expand,
            children: [
              body,
              _SpineBookmarkRibbon(
                geometry: ribbonGeometry,
                leftContentEnd: spine.leftContentEnd,
                rightContentStart: spine.rightContentStart,
                height: constraints.maxHeight,
                top: _chromeShown && viewportHeight != null
                    ? _readerHeaderHeight(viewportHeight)
                    : 0.0,
                bookmarked: bookmark.filled,
                page: _visibleBookmarkLocators(),
                palette: palette,
              ),
            ],
          );
        }
        return Semantics(
          label: 'Reading area',
          onTapHint: _chromeTapHint,
          child: body,
        );
      },
    );
  }

  /// Where each leaf's content meets the spine side, so the spine ribbon
  /// keeps clear of it: the text edge, or the paragraph margin mark where
  /// the mark sits between the text and the spine. Rows place the mark at
  /// their start, so it faces the spine on the right leaf in a left-to-right
  /// layout and on the left leaf in a right-to-left one.
  ({double leftContentEnd, double rightContentStart}) _spineContentEdges(
    _ReaderPageMetrics metrics,
    CurlSpreadGeometry geometry,
    TextDirection direction,
  ) {
    final left = metrics.horizontalPaddingForSide(LeafSide.left);
    final right = metrics.horizontalPaddingForSide(LeafSide.right);
    final leftTextEnd = geometry.leftEnd - left.right;
    final rightTextStart = geometry.rightStart + right.left;
    if (direction == TextDirection.rtl) {
      return (
        leftContentEnd: math.max(
          leftTextEnd,
          geometry.leftEnd - _paragraphMarkStartInset(left.left),
        ),
        rightContentStart: rightTextStart,
      );
    }
    return (
      leftContentEnd: leftTextEnd,
      rightContentStart: math.min(
        rightTextStart,
        geometry.rightStart + _paragraphMarkStartInset(right.left),
      ),
    );
  }

  Widget _buildFlatPage(BuildContext leafCtx, int idx) {
    final m = _locationForGlobalPage(idx);
    final seg = _book.segments[m.seg];
    // Read-only lookup: `_ensureWindowAround` guarantees all visible, reveal,
    // and snapshot leaves are already measured before CurlPageView builds.
    final pages =
        _activeSegmentPages[m.seg] ?? const [ReaderPage.emptySection()];
    final pageIdx = m.page.clamp(0, pages.length - 1);
    final page = pages[pageIdx];
    final settings = activeReaderSettings.value;
    final palette = settings.resolvePalette(
      MediaQuery.platformBrightnessOf(leafCtx),
    );
    final metrics = _activeMetrics;
    if (metrics == null) {
      return ColoredBox(color: palette.background);
    }
    final side = LeafSideScope.of(leafCtx);
    final opening = _chapterOpeningForSegment(m.seg);

    // Quiet full-bleed paper surface (no bordered/shadowed card). Spreads get
    // a soft inset spine gutter along the inner edge of each facing leaf.
    return ColoredBox(
      color: palette.background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (side != LeafSide.single)
            _SpreadSpineGutter(side: side, palette: palette),
          _PageView(
            page: page,
            pageIdx: pageIdx,
            book: _book,
            opening: opening,
            metrics: metrics,
            palette: palette,
            annotations: _annotations,
            segmentId: seg.id,
            segmentParagraphs: _paragraphsForSegment(seg),
            readAlongController: _readAlongController,
            onSelectionActiveChanged: _onSelectionActiveChanged,
            hasAudio: _book.audioPath != null,
            hasAlignment: _alignment != null,
            defaultHighlightColor: widget.defaultHighlightColor,
            onParagraphLongPress: (item, globalPos) =>
                _onParagraphLongPress(m.seg, item, globalPos),
            onParagraphAction: (item, action) =>
                _applyParagraphAction(m.seg, item, action),
            onBodyTap: _handleBodyTap,
            onBodyTapHint: _chromeTapHint,
            onSelectionAction: (item, start, end, type, color) =>
                _onSelectionAction(m.seg, item, start, end, type, color: color),
          ),
        ],
      ),
    );
  }
}

