import 'dart:async' show unawaited;
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'annotations/annotation_types.dart';
import 'audio/audio_coordinator.dart';
import 'audio/echoleaf_audio_handler.dart';
import 'audio/embedded_audio_chapters.dart';
import 'library/library_screen.dart';
import 'onboarding/onboarding_screen.dart';
import 'platform/desktop_window_chrome.dart';
import 'reader/alignment_notice_host.dart';
import 'reader/page_turn_mode.dart';
import 'reader/read_along_tracker.dart';
import 'reader/reader_screen.dart';
import 'reader/reader_settings.dart';
import 'reader/reader_theme.dart';
import 'state/library_store.dart';
import 'theme.dart';
import 'update/update_service.dart';
import 'whisper/alignment_choice.dart';
import 'whisper/transcription_model.dart';
import 'whisper/whisper_config.dart';

const kAppThemePref = kLegacyAppThemePref;
const kAppThemeMatchReadingMigratedPref =
    'inkandecho.didMigrateThemeToMatchReading';
const _kThemePref = kAppThemePref;
const _kLastBookPref = 'inkandecho.lastOpenedBookID';
const _kOnboardedPref = 'inkandecho.hasCompletedOnboarding';
const _kHighlightColorPref = 'inkandecho.defaultHighlightColor';
const _kSwipeToFlipPref = 'inkandecho.swipeToFlipEnabled';
const kReadAlongModePref = 'inkandecho.readAlongMode';
const kAlignmentChoicePref = 'inkandecho.alignmentChoice';
const kTranscriptionPerfPref = 'inkandecho.transcriptionPerformance';
const kTranscriptionModelPref = 'inkandecho.transcriptionModel';

/// Process-wide notifiers mirroring persisted settings so an open Settings
/// route reflects changes immediately without relying on route rebuilds.
final ValueNotifier<AppThemeChoice> activeAppThemeChoice =
    ValueNotifier<AppThemeChoice>(AppThemeChoice.reading);

final ValueNotifier<HighlightColor> activeDefaultHighlightColor =
    ValueNotifier<HighlightColor>(HighlightColor.amber);

final ValueNotifier<bool> activeSwipeToFlipEnabled = ValueNotifier<bool>(true);

/// Process-wide notifier mirroring the persisted read-along mode so an open
/// Settings route reflects changes immediately.
final ValueNotifier<ReadAlongMode> activeReadAlongMode =
    ValueNotifier<ReadAlongMode>(ReadAlongMode.sentence);

ReadAlongMode loadReadAlongMode(SharedPreferences? prefs) =>
    ReadAlongMode.parse(prefs?.getString(kReadAlongModePref));

Future<void> saveReadAlongMode(
  SharedPreferences prefs,
  ReadAlongMode mode,
) => prefs.setString(kReadAlongModePref, mode.name);

/// Loads [AlignmentChoice] from [prefs], migrating legacy separate
/// [kTranscriptionModelPref] + [kTranscriptionPerfPref] keys when
/// [kAlignmentChoicePref] is absent:
/// - `standard` + `light` -> [AlignmentChoice.light]
/// - `standard` + `balanced` or `max` -> [AlignmentChoice.normal]
/// - `fast` + `light` -> [AlignmentChoice.lightFast]
/// - `fast` + `balanced` or `max` -> [AlignmentChoice.fast]
/// - Brand-new installs default to [AlignmentChoice.normal].
AlignmentChoice loadAlignmentChoice(SharedPreferences? prefs) {
  if (prefs == null) return AlignmentChoice.normal;
  final raw = prefs.getString(kAlignmentChoicePref);
  if (raw != null) {
    return AlignmentChoice.tryParse(raw) ?? AlignmentChoice.normal;
  }
  final legacyModelRaw = prefs.getString(kTranscriptionModelPref);
  final legacyPerfRaw = prefs.getString(kTranscriptionPerfPref);
  if (legacyModelRaw == null && legacyPerfRaw == null) {
    return AlignmentChoice.normal;
  }
  return AlignmentChoice.migrateFromLegacy(
    model: TranscriptionModel.parse(legacyModelRaw),
    performance: TranscriptionPerformanceCodec.parse(
      legacyPerfRaw,
      fallback: TranscriptionPerformance.balanced,
    ),
  );
}

Future<void> saveAlignmentChoice(
  SharedPreferences prefs,
  AlignmentChoice choice,
) => prefs.setString(kAlignmentChoicePref, choice.name);

/// Loads [AlignmentChoice] and, on first boot after upgrading from legacy
/// separate keys, persists the migrated choice under [kAlignmentChoicePref]
/// while keeping the legacy keys intact. Persistence failures are swallowed so
/// startup and the effective migrated choice are preserved.
Future<AlignmentChoice> migrateAndLoadAlignmentChoice(
  SharedPreferences? prefs, {
  Future<void> Function(SharedPreferences prefs, AlignmentChoice choice)?
  persist,
}) async {
  final choice = loadAlignmentChoice(prefs);
  if (prefs != null &&
      prefs.getString(kAlignmentChoicePref) == null &&
      (prefs.getString(kTranscriptionModelPref) != null ||
          prefs.getString(kTranscriptionPerfPref) != null)) {
    try {
      await (persist ?? saveAlignmentChoice)(prefs, choice);
    } catch (e, st) {
      debugPrint('alignment choice migration save failed: $e\n$st');
    }
  }
  return choice;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledFontLicenses();
  final store = LibraryStore();
  final audio = await initPlatformAudio(
    store: store,
    readEmbeddedChapters: readEmbeddedAudioChapters,
  );
  final handler = audio.handler;
  if (handler != null) {
    // Notify any cold-start Android Auto / MediaBrowser client that subscribed
    // before AudioService.init configured Dart callbacks, then notify again
    // once the library store finishes bootstrapping from disk.
    unawaited(handler.notifyStartupReady());
    unawaited(
      store.ensureLoaded().then((_) => handler.notifyStartupReady()),
    );
  }
  if (Platform.isAndroid) {
    // Bridges the transcription service isolate's sendDataToMain calls
    // to the main isolate's task-data callbacks. Without it, progress
    // events get dropped and the UI never advances past "Preparing…".
    FlutterForegroundTask.initCommunicationPort();
  }
  runApp(
    InkAndEchoApp(store: store, audioCoordinator: audio.coordinator),
  );
}

enum AppThemeChoice { reading, light, dark, system }

/// Loads [AppThemeChoice] from [prefs], defaulting to [AppThemeChoice.reading].
///
/// A legacy persisted `system` value recorded before
/// [kAppThemeMatchReadingMigratedPref] was set is treated as
/// [AppThemeChoice.reading] once; explicit `light` and `dark` are preserved.
/// Once migrated, an explicit `system` (Match Device) persists across launches.
AppThemeChoice loadAppThemeChoice(SharedPreferences? prefs) {
  if (prefs == null) return AppThemeChoice.reading;
  final raw = prefs.getString(_kThemePref);
  if (raw == null) return AppThemeChoice.reading;
  final didMigrate = prefs.getBool(kAppThemeMatchReadingMigratedPref) ?? false;
  if (raw == AppThemeChoice.system.name && !didMigrate) {
    return AppThemeChoice.reading;
  }
  return AppThemeChoice.values.where((t) => t.name == raw).firstOrNull ??
      AppThemeChoice.reading;
}

/// Persists [choice] under [kAppThemePref] and marks the one-time legacy
/// `system` -> `reading` migration complete so a subsequent explicit
/// [AppThemeChoice.system] (Match Device) survives restarts.
///
/// Captures the reader's migrated theme under [kReaderThemePref] first when
/// absent so editing app appearance never alters the reader theme on the next
/// launch.
Future<void> saveAppThemeChoice(
  SharedPreferences prefs,
  AppThemeChoice choice,
) async {
  if (prefs.getString(kReaderThemePref) == null) {
    final migratedReaderTheme = loadReaderSettings(prefs).theme;
    await prefs.setString(kReaderThemePref, migratedReaderTheme.name);
  }
  await prefs.setString(_kThemePref, choice.name);
  await prefs.setBool(kAppThemeMatchReadingMigratedPref, true);
}

/// Loads [AppThemeChoice] and migrates a pre-existing persisted `system` value
/// once to [AppThemeChoice.reading], preserving explicit `light` or `dark`.
///
/// Persistence failures are swallowed so startup and the effective choice are
/// preserved.
Future<AppThemeChoice> migrateAndLoadAppThemeChoice(
  SharedPreferences? prefs, {
  Future<void> Function(SharedPreferences prefs, AppThemeChoice choice)?
  persist,
}) async {
  final choice = loadAppThemeChoice(prefs);
  if (prefs != null) {
    final didMigrate =
        prefs.getBool(kAppThemeMatchReadingMigratedPref) ?? false;
    if (!didMigrate) {
      final raw = prefs.getString(_kThemePref);
      try {
        if (raw == AppThemeChoice.system.name) {
          if (prefs.getString(kReaderThemePref) == null) {
            await prefs.setString(kReaderThemePref, ReaderTheme.system.name);
          }
          if (persist != null) {
            await persist(prefs, AppThemeChoice.reading);
          } else {
            await prefs.setString(_kThemePref, AppThemeChoice.reading.name);
          }
        }
        await prefs.setBool(kAppThemeMatchReadingMigratedPref, true);
      } catch (e, st) {
        debugPrint('app theme migration save failed: $e\n$st');
      }
    }
  }
  return choice;
}

class InkAndEchoApp extends StatefulWidget {
  final LibraryStore? store;
  final AudioCoordinator? audioCoordinator;
  final UpdateController? updateController;

  const InkAndEchoApp({
    super.key,
    this.store,
    this.audioCoordinator,
    this.updateController,
  });

  @override
  State<InkAndEchoApp> createState() => _InkAndEchoAppState();
}

class _InkAndEchoAppState extends State<InkAndEchoApp> {
  late final LibraryStore _store;
  late final bool _ownsStore;
  late final UpdateController _updateController;
  late final bool _ownsUpdateController;
  AppLifecycleListener? _lifecycleListener;
  AppThemeChoice _theme = AppThemeChoice.reading;
  late ReaderTheme _readerTheme;
  late CustomReaderThemeColors _readerCustomColors;
  ({
    bool bootstrapped,
    AppThemeChoice choice,
    ReaderTheme? readerTheme,
    CustomReaderThemeColors? customColors,
  })? _cachedThemeKey;
  ({ThemeData light, ThemeData dark, ThemeMode mode})? _cachedThemeBundle;
  Future<void> _themeSaveChain = Future<void>.value();
  bool _bootstrapped = false;
  bool _onboarded = true;
  PageTurnMode _pageTurnMode = PageTurnMode.defaultForPlatform();
  HighlightColor _defaultHighlightColor = HighlightColor.amber;
  bool _swipeToFlipEnabled = true;
  ReadAlongMode _readAlongMode = ReadAlongMode.sentence;
  AlignmentChoice _alignmentChoice = AlignmentChoice.normal;
  Future<void> _alignmentChoiceSaveChain = Future<void>.value();
  String? _lastBookId;

  @override
  void initState() {
    super.initState();
    registerBundledFontLicenses();
    _ownsStore = widget.store == null;
    _store = widget.store ?? LibraryStore();
    _ownsUpdateController = widget.updateController == null;
    _updateController = widget.updateController ?? UpdateController();
    _lifecycleListener = AppLifecycleListener(
      onResume: () => unawaited(_updateController.checkIfDue()),
      onHide: () => unawaited(_flushOnLifecycle()),
      onExitRequested: () async {
        await _flushOnLifecycle();
        return ui.AppExitResponse.exit;
      },
    );
    _readerTheme = activeReaderSettings.value.theme;
    _readerCustomColors = activeReaderSettings.value.customColors;
    activeReaderSettings.addListener(_onReaderSettingsChanged);
    for (final notifier in _liveSettings) {
      notifier.addListener(_onLiveSettingsChanged);
    }
    _bootstrap();
  }

  /// The settings a library backup restore can change while the app runs.
  List<Listenable> get _liveSettings => [
    activeAppThemeChoice,
    activePageTurnMode,
    activeDefaultHighlightColor,
    activeSwipeToFlipEnabled,
    activeReadAlongMode,
    activeAlignmentChoice,
  ];

  /// Follows a change made outside this state's setters (a settings restore
  /// writes the store and these notifiers; the setters above keep both in
  /// step already, so for them this changes nothing).
  void _onLiveSettingsChanged() {
    if (!mounted || !_bootstrapped) return;
    final theme = activeAppThemeChoice.value;
    final turn = activePageTurnMode.value;
    final color = activeDefaultHighlightColor.value;
    final swipe = activeSwipeToFlipEnabled.value;
    final readAlong = activeReadAlongMode.value;
    final choice = activeAlignmentChoice.value;
    if (theme == _theme &&
        turn == _pageTurnMode &&
        color == _defaultHighlightColor &&
        swipe == _swipeToFlipEnabled &&
        readAlong == _readAlongMode &&
        choice == _alignmentChoice) {
      return;
    }
    setState(() {
      _theme = theme;
      _pageTurnMode = turn;
      _defaultHighlightColor = color;
      _swipeToFlipEnabled = swipe;
      _readAlongMode = readAlong;
      _alignmentChoice = choice;
    });
  }

  void _onReaderSettingsChanged() {
    final next = activeReaderSettings.value;
    final themeChanged = next.theme != _readerTheme;
    final customChanged =
        next.theme == ReaderTheme.custom &&
        next.customColors != _readerCustomColors;
    _readerTheme = next.theme;
    _readerCustomColors = next.customColors;
    if (!themeChanged && !customChanged) return;
    if (_bootstrapped && _theme == AppThemeChoice.reading) {
      setState(() {});
    }
  }

  Future<void> _bootstrap() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {}
    // Load reader settings BEFORE app theme migration so any legacy
    // `inkandecho.theme` value is read prior to one-time `system` -> `reading`
    // migration, but defer publishing them until app theme state is ready so
    // the pre-bootstrap loading frame never flashes a mismatched theme.
    final loadedReaderSettings = loadReaderSettings(prefs);
    final choice = await migrateAndLoadAppThemeChoice(prefs);
    _lastBookId = prefs?.getString(_kLastBookPref);
    _onboarded = prefs?.getBool(_kOnboardedPref) ?? false;
    _pageTurnMode = loadPageTurnMode(prefs);
    activePageTurnMode.value = _pageTurnMode;
    final hcRaw = prefs?.getString(_kHighlightColorPref);
    _defaultHighlightColor =
        HighlightColor.values.where((c) => c.name == hcRaw).firstOrNull ??
        HighlightColor.amber;
    activeDefaultHighlightColor.value = _defaultHighlightColor;
    // Default OFF on desktop so the gesture stops intercepting drag-
    // selection; ON elsewhere where swipe is the natural navigation.
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    _swipeToFlipEnabled = prefs?.getBool(_kSwipeToFlipPref) ?? !isDesktop;
    activeSwipeToFlipEnabled.value = _swipeToFlipEnabled;
    if (mounted) {
      activeReaderSettingsTab.value = loadReaderSettingsTab(prefs);
    }
    _readAlongMode = loadReadAlongMode(prefs);
    activeReadAlongMode.value = _readAlongMode;
    _alignmentChoice = await migrateAndLoadAlignmentChoice(prefs);
    activeAlignmentChoice.value = _alignmentChoice;
    activeTranscriptionPerformance.value = _alignmentChoice.performance;
    _store.setAlignmentChoice(_alignmentChoice);
    if (!mounted) return;
    _readerTheme = loadedReaderSettings.theme;
    _readerCustomColors = loadedReaderSettings.customColors;
    activeReaderSettings.value = loadedReaderSettings;
    activeAppThemeChoice.value = choice;
    setState(() {
      _theme = choice;
      _bootstrapped = true;
    });
    unawaited(_initializeUpdateChecks(prefs));
    await _store.ensureLoaded();
  }

  Future<void> _flushOnLifecycle() async {
    try {
      final coordinator = widget.audioCoordinator;
      if (coordinator != null) {
        await coordinator.persistLoadedBookPosition(
          touchLastPlayedAt: coordinator.player.isPlaying,
          onlyIfChanged: true,
        );
        await coordinator.flushPendingPersistence();
      }
    } catch (_) {}
    try {
      await _store.flushPendingWrites();
    } catch (_) {}
  }

  Future<void> _initializeUpdateChecks(SharedPreferences? prefs) async {
    await _updateController.initialize(prefs);
    if (!mounted) return;
    await _updateController.checkIfDue();
  }

  Future<void> setTheme(AppThemeChoice choice) {
    setState(() => _theme = choice);
    activeAppThemeChoice.value = choice;
    return _themeSaveChain = _themeSaveChain
        .catchError((Object _) {})
        .then((_) async {
          if (_theme != choice) return;
          final prefs = await SharedPreferences.getInstance();
          if (_theme != choice) return;
          await saveAppThemeChoice(prefs, choice);
        });
  }

  Future<void> setPageTurnMode(PageTurnMode mode) async {
    setState(() => _pageTurnMode = mode);
    activePageTurnMode.value = mode;
    final prefs = await SharedPreferences.getInstance();
    await savePageTurnMode(prefs, mode);
  }

  Future<void> setDefaultHighlightColor(HighlightColor color) async {
    setState(() => _defaultHighlightColor = color);
    activeDefaultHighlightColor.value = color;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHighlightColorPref, color.name);
  }

  Future<void> setSwipeToFlipEnabled(bool enabled) async {
    setState(() => _swipeToFlipEnabled = enabled);
    activeSwipeToFlipEnabled.value = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kSwipeToFlipPref, enabled);
  }

  Future<void> setReadAlongMode(ReadAlongMode mode) async {
    setState(() => _readAlongMode = mode);
    activeReadAlongMode.value = mode;
    final prefs = await SharedPreferences.getInstance();
    await saveReadAlongMode(prefs, mode);
  }

  Future<void> setAlignmentChoice(AlignmentChoice choice) {
    setState(() => _alignmentChoice = choice);
    activeAlignmentChoice.value = choice;
    activeTranscriptionPerformance.value = choice.performance;
    _store.setAlignmentChoice(choice);
    // Retire the existing pool immediately and independently of preference
    // persistence so pool-reset errors never block saving the user's choice.
    unawaited(
      Future<void>.sync(_store.alignment.resetTranscriberPool).catchError((
        Object e,
        StackTrace st,
      ) {
        debugPrint('alignment pool reset failed: $e\n$st');
      }),
    );
    return _alignmentChoiceSaveChain = _alignmentChoiceSaveChain
        .catchError((Object _) {})
        .then((_) async {
          if (_alignmentChoice != choice) return;
          final prefs = await SharedPreferences.getInstance();
          if (_alignmentChoice != choice) return;
          await saveAlignmentChoice(prefs, choice);
        });
  }

  Future<void> rememberLastBook(String? id) async {
    _lastBookId = id;
    final prefs = await SharedPreferences.getInstance();
    if (id == null) {
      await prefs.remove(_kLastBookPref);
    } else {
      await prefs.setString(_kLastBookPref, id);
    }
  }

  Future<void> _completeOnboarding() async {
    setState(() => _onboarded = true);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kOnboardedPref, true);
  }

  @override
  void dispose() {
    _lifecycleListener?.dispose();
    activeReaderSettings.removeListener(_onReaderSettingsChanged);
    for (final notifier in _liveSettings) {
      notifier.removeListener(_onLiveSettingsChanged);
    }
    if (_ownsUpdateController) _updateController.dispose();
    if (_ownsStore) _store.dispose();
    super.dispose();
  }

  ({ThemeData light, ThemeData dark, ThemeMode mode}) _resolveThemeBundle() {
    final effectiveChoice = _bootstrapped ? _theme : AppThemeChoice.system;
    final useReadingPalette =
        _bootstrapped && effectiveChoice == AppThemeChoice.reading;
    final key = (
      bootstrapped: _bootstrapped,
      choice: effectiveChoice,
      readerTheme: useReadingPalette ? _readerTheme : null,
      customColors:
          useReadingPalette && _readerTheme == ReaderTheme.custom
              ? _readerCustomColors
              : null,
    );
    final cached = _cachedThemeBundle;
    if (cached != null && _cachedThemeKey == key) {
      return cached;
    }

    final ThemeData lightTheme;
    final ThemeData darkTheme;
    final ThemeMode themeMode;
    switch (effectiveChoice) {
      case AppThemeChoice.reading:
        lightTheme = buildReaderThemeData(
          resolveReaderPalette(
            _readerTheme,
            Brightness.light,
            customColors: _readerCustomColors,
          ),
        );
        darkTheme = buildReaderThemeData(
          resolveReaderPalette(
            _readerTheme,
            Brightness.dark,
            customColors: _readerCustomColors,
          ),
        );
        themeMode = ThemeMode.system;
      case AppThemeChoice.light:
        lightTheme = buildTheme(Brightness.light);
        darkTheme = buildTheme(Brightness.dark);
        themeMode = ThemeMode.light;
      case AppThemeChoice.dark:
        lightTheme = buildTheme(Brightness.light);
        darkTheme = buildTheme(Brightness.dark);
        themeMode = ThemeMode.dark;
      case AppThemeChoice.system:
        lightTheme = buildTheme(Brightness.light);
        darkTheme = buildTheme(Brightness.dark);
        themeMode = ThemeMode.system;
    }

    final bundle = (light: lightTheme, dark: darkTheme, mode: themeMode);
    _cachedThemeKey = key;
    _cachedThemeBundle = bundle;
    return bundle;
  }

  @override
  Widget build(BuildContext context) {
    final themeBundle = _resolveThemeBundle();

    return MaterialApp(
      title: 'Echoleaf',
      debugShowCheckedModeBanner: false,
      theme: themeBundle.light,
      darkTheme: themeBundle.dark,
      themeMode: themeBundle.mode,
      builder: (context, child) {
        final overlayStyle = appSystemUiOverlayStyle(
          Theme.of(context).scaffoldBackgroundColor,
        );
        final desktopChrome =
            _bootstrapped && _theme == AppThemeChoice.reading
                ? DesktopWindowChromeSpec.fromPalette(
                    resolveReaderPalette(
                      _readerTheme,
                      MediaQuery.platformBrightnessOf(context),
                      customColors: _readerCustomColors,
                    ),
                  )
                : null;
        return DesktopWindowChromeScope(
          active: _bootstrapped,
          spec: desktopChrome,
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlayStyle,
            child: AlignmentNoticeHost(
              store: _store,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
      home: !_bootstrapped
          ? const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            )
          : !_onboarded
          ? OnboardingScreen(onDone: _completeOnboarding)
          : _Boot(
              store: _store,
              audioCoordinator: widget.audioCoordinator,
              updateController: _updateController,
              lastBookId: _lastBookId,
              currentTheme: _theme,
              onThemeChanged: setTheme,
              pageTurnMode: _pageTurnMode,
              onPageTurnModeChanged: setPageTurnMode,
              defaultHighlightColor: _defaultHighlightColor,
              onDefaultHighlightColorChanged: setDefaultHighlightColor,
              swipeToFlipEnabled: _swipeToFlipEnabled,
              onSwipeToFlipChanged: setSwipeToFlipEnabled,
              readAlongMode: _readAlongMode,
              onReadAlongModeChanged: setReadAlongMode,
              alignmentChoice: _alignmentChoice,
              onAlignmentChoiceChanged: setAlignmentChoice,
              onOpenBook: rememberLastBook,
            ),
    );
  }
}

class _Boot extends StatefulWidget {
  final LibraryStore store;
  final AudioCoordinator? audioCoordinator;
  final UpdateController updateController;
  final String? lastBookId;
  final AppThemeChoice currentTheme;
  final ValueChanged<AppThemeChoice> onThemeChanged;
  final PageTurnMode pageTurnMode;
  final ValueChanged<PageTurnMode> onPageTurnModeChanged;
  final HighlightColor defaultHighlightColor;
  final ValueChanged<HighlightColor> onDefaultHighlightColorChanged;
  final bool swipeToFlipEnabled;
  final ValueChanged<bool> onSwipeToFlipChanged;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final AlignmentChoice alignmentChoice;
  final ValueChanged<AlignmentChoice> onAlignmentChoiceChanged;
  final ValueChanged<String?> onOpenBook;

  const _Boot({
    required this.store,
    this.audioCoordinator,
    required this.updateController,
    required this.lastBookId,
    required this.currentTheme,
    required this.onThemeChanged,
    required this.pageTurnMode,
    required this.onPageTurnModeChanged,
    required this.defaultHighlightColor,
    required this.onDefaultHighlightColorChanged,
    required this.swipeToFlipEnabled,
    required this.onSwipeToFlipChanged,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    required this.alignmentChoice,
    required this.onAlignmentChoiceChanged,
    required this.onOpenBook,
  });

  @override
  State<_Boot> createState() => _BootState();
}

class _BootState extends State<_Boot> {
  bool _routed = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.store,
      builder: (context, _) {
        final library = LibraryScreen(
          store: widget.store,
          audioCoordinator: widget.audioCoordinator,
          updateController: widget.updateController,
          currentTheme: widget.currentTheme,
          onThemeChanged: widget.onThemeChanged,
          pageTurnMode: widget.pageTurnMode,
          onPageTurnModeChanged: widget.onPageTurnModeChanged,
          defaultHighlightColor: widget.defaultHighlightColor,
          onDefaultHighlightColorChanged: widget.onDefaultHighlightColorChanged,
          swipeToFlipEnabled: widget.swipeToFlipEnabled,
          onSwipeToFlipChanged: widget.onSwipeToFlipChanged,
          readAlongMode: widget.readAlongMode,
          onReadAlongModeChanged: widget.onReadAlongModeChanged,
          alignmentChoice: widget.alignmentChoice,
          onAlignmentChoiceChanged: widget.onAlignmentChoiceChanged,
          onOpenBook: widget.onOpenBook,
        );
        if (!_routed && widget.store.isLoaded) {
          _routed = true;
          final last = widget.lastBookId;
          final book = last == null
              ? null
              : widget.store.books
                    .where((b) => b.id == last)
                    .cast<dynamic>()
                    .firstOrNull;
          if (book != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => ReaderScreen(
                    store: widget.store,
                    book: book,
                    audioCoordinator: widget.audioCoordinator,
                    pageTurnMode: widget.pageTurnMode,
                    defaultHighlightColor: widget.defaultHighlightColor,
                    swipeToFlipEnabled: widget.swipeToFlipEnabled,
                    readAlongMode: widget.readAlongMode,
                    onOpened: widget.onOpenBook,
                    // Reopening the last book is not an import (C7).
                    justImportedWithoutAudio: false,
                    onOpenSettings: () => library.openSettings(context),
                  ),
                ),
              );
            });
          }
        }
        return library;
      },
    );
  }
}
