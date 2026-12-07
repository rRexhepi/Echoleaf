import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'annotations/annotation_types.dart';
import 'audio/audio_coordinator.dart';
import 'audio/echoleaf_audio_handler.dart';
import 'audio/embedded_audio_chapters.dart';
import 'library/library_screen.dart';
import 'onboarding/onboarding_screen.dart';
import 'reader/alignment_notice_host.dart';
import 'reader/page_turn_mode.dart';
import 'reader/read_along_tracker.dart';
import 'reader/reader_screen.dart';
import 'reader/reader_settings.dart';
import 'state/library_store.dart';
import 'theme.dart';
import 'whisper/alignment_choice.dart';
import 'whisper/transcription_model.dart';
import 'whisper/whisper_config.dart';

const _kThemePref = kLegacyAppThemePref;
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
    ValueNotifier<AppThemeChoice>(AppThemeChoice.system);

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

enum AppThemeChoice { system, light, dark }

class InkAndEchoApp extends StatefulWidget {
  final LibraryStore? store;
  final AudioCoordinator? audioCoordinator;

  const InkAndEchoApp({super.key, this.store, this.audioCoordinator});

  @override
  State<InkAndEchoApp> createState() => _InkAndEchoAppState();
}

class _InkAndEchoAppState extends State<InkAndEchoApp> {
  late final LibraryStore _store;
  late final bool _ownsStore;
  AppThemeChoice _theme = AppThemeChoice.system;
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
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {}
    final raw = prefs?.getString(_kThemePref);
    final choice =
        AppThemeChoice.values.where((t) => t.name == raw).firstOrNull ??
        AppThemeChoice.system;
    activeAppThemeChoice.value = choice;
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
    _readAlongMode = loadReadAlongMode(prefs);
    activeReadAlongMode.value = _readAlongMode;
    activeReaderSettings.value = loadReaderSettings(prefs);
    _alignmentChoice = await migrateAndLoadAlignmentChoice(prefs);
    activeAlignmentChoice.value = _alignmentChoice;
    activeTranscriptionPerformance.value = _alignmentChoice.performance;
    _store.setAlignmentChoice(_alignmentChoice);
    if (!mounted) return;
    setState(() {
      _theme = choice;
      _bootstrapped = true;
    });
    await _store.ensureLoaded();
  }

  Future<void> setTheme(AppThemeChoice choice) async {
    setState(() => _theme = choice);
    activeAppThemeChoice.value = choice;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kThemePref, choice.name);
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
    if (_ownsStore) _store.dispose();
    super.dispose();
  }

  ThemeMode get _themeMode {
    switch (_theme) {
      case AppThemeChoice.light:
        return ThemeMode.light;
      case AppThemeChoice.dark:
        return ThemeMode.dark;
      case AppThemeChoice.system:
        return ThemeMode.system;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Echoleaf',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: _themeMode,
      builder: (context, child) => AlignmentNoticeHost(
        store: _store,
        child: child ?? const SizedBox.shrink(),
      ),
      home: !_bootstrapped
          ? Scaffold(
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              body: const Center(child: CircularProgressIndicator()),
            )
          : !_onboarded
          ? OnboardingScreen(onDone: _completeOnboarding)
          : _Boot(
              store: _store,
              audioCoordinator: widget.audioCoordinator,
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
                  ),
                ),
              );
            });
          }
        }
        return LibraryScreen(
          store: widget.store,
          audioCoordinator: widget.audioCoordinator,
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
      },
    );
  }
}
