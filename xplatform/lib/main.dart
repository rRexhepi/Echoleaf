import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'annotations/annotation_types.dart';
import 'library/library_screen.dart';
import 'onboarding/onboarding_screen.dart';
import 'reader/page_turn_mode.dart';
import 'reader/read_along_tracker.dart';
import 'reader/reader_screen.dart';
import 'state/library_store.dart';
import 'theme.dart';
import 'whisper/transcription_model.dart';
import 'whisper/whisper_config.dart';

const _kThemePref = 'inkandecho.theme';
const _kLastBookPref = 'inkandecho.lastOpenedBookID';
const _kOnboardedPref = 'inkandecho.hasCompletedOnboarding';
const _kHighlightColorPref = 'inkandecho.defaultHighlightColor';
const _kSwipeToFlipPref = 'inkandecho.swipeToFlipEnabled';
const kReadAlongModePref = 'inkandecho.readAlongMode';
const kTranscriptionPerfPref = 'inkandecho.transcriptionPerformance';
const kTranscriptionModelPref = 'inkandecho.transcriptionModel';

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

TranscriptionPerformance loadTranscriptionPerformance(
  SharedPreferences? prefs,
) => TranscriptionPerformanceCodec.parse(
  prefs?.getString(kTranscriptionPerfPref),
);

Future<void> saveTranscriptionPerformance(
  SharedPreferences prefs,
  TranscriptionPerformance level,
) => prefs.setString(kTranscriptionPerfPref, level.name);

TranscriptionModel loadTranscriptionModel(SharedPreferences? prefs) =>
    TranscriptionModel.parse(prefs?.getString(kTranscriptionModelPref));

Future<void> saveTranscriptionModel(
  SharedPreferences prefs,
  TranscriptionModel model,
) => prefs.setString(kTranscriptionModelPref, model.name);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid || Platform.isIOS) {
    try {
      await JustAudioBackground.init(
        androidNotificationChannelId: 'com.rexhep.inkandecho.audio',
        androidNotificationChannelName: 'Audiobook playback',
        androidNotificationOngoing: true,
      );
    } catch (_) {}
  } else {
    // Windows / Linux / macOS — route just_audio through libmpv.
    JustAudioMediaKit.ensureInitialized();
  }
  if (Platform.isAndroid) {
    // Bridges the transcription service isolate's sendDataToMain calls
    // to the main isolate's task-data callbacks. Without it, progress
    // events get dropped and the UI never advances past "Preparing…".
    FlutterForegroundTask.initCommunicationPort();
  }
  runApp(const InkAndEchoApp());
}

enum AppThemeChoice { system, light, dark }

class InkAndEchoApp extends StatefulWidget {
  const InkAndEchoApp({super.key});

  @override
  State<InkAndEchoApp> createState() => _InkAndEchoAppState();
}

class _InkAndEchoAppState extends State<InkAndEchoApp> {
  final _store = LibraryStore();
  AppThemeChoice _theme = AppThemeChoice.system;
  bool _bootstrapped = false;
  bool _onboarded = true;
  PageTurnMode _pageTurnMode = PageTurnMode.defaultForPlatform();
  HighlightColor _defaultHighlightColor = HighlightColor.amber;
  bool _swipeToFlipEnabled = true;
  ReadAlongMode _readAlongMode = ReadAlongMode.sentence;
  TranscriptionPerformance _transcriptionPerformance =
      WhisperConfig.defaultForHost;
  TranscriptionModel _transcriptionModel = TranscriptionModel.standard;
  String? _lastBookId;

  @override
  void initState() {
    super.initState();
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
    _lastBookId = prefs?.getString(_kLastBookPref);
    _onboarded = prefs?.getBool(_kOnboardedPref) ?? false;
    _pageTurnMode = loadPageTurnMode(prefs);
    activePageTurnMode.value = _pageTurnMode;
    final hcRaw = prefs?.getString(_kHighlightColorPref);
    _defaultHighlightColor =
        HighlightColor.values.where((c) => c.name == hcRaw).firstOrNull ??
        HighlightColor.amber;
    // Default OFF on desktop so the gesture stops intercepting drag-
    // selection; ON elsewhere where swipe is the natural navigation.
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    _swipeToFlipEnabled = prefs?.getBool(_kSwipeToFlipPref) ?? !isDesktop;
    _readAlongMode = loadReadAlongMode(prefs);
    activeReadAlongMode.value = _readAlongMode;
    _transcriptionPerformance = loadTranscriptionPerformance(prefs);
    activeTranscriptionPerformance.value = _transcriptionPerformance;
    _transcriptionModel = loadTranscriptionModel(prefs);
    _store.setTranscriptionModel(_transcriptionModel);
    setState(() {
      _theme = choice;
      _bootstrapped = true;
    });
    await _store.load();
  }

  Future<void> setTheme(AppThemeChoice choice) async {
    setState(() => _theme = choice);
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHighlightColorPref, color.name);
  }

  Future<void> setSwipeToFlipEnabled(bool enabled) async {
    setState(() => _swipeToFlipEnabled = enabled);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kSwipeToFlipPref, enabled);
  }

  Future<void> setReadAlongMode(ReadAlongMode mode) async {
    setState(() => _readAlongMode = mode);
    activeReadAlongMode.value = mode;
    final prefs = await SharedPreferences.getInstance();
    await saveReadAlongMode(prefs, mode);
  }

  Future<void> setTranscriptionPerformance(
    TranscriptionPerformance level,
  ) async {
    setState(() => _transcriptionPerformance = level);
    activeTranscriptionPerformance.value = level;
    // Dispose the existing worker pool so the next transcribe respawns
    // with the new thread/worker counts. No-op if the user hasn't run
    // alignment yet this session.
    await _store.alignment.resetTranscriberPool();
    final prefs = await SharedPreferences.getInstance();
    await saveTranscriptionPerformance(prefs, level);
  }

  Future<void> setTranscriptionModel(TranscriptionModel model) async {
    setState(() => _transcriptionModel = model);
    _store.setTranscriptionModel(model);
    final prefs = await SharedPreferences.getInstance();
    await saveTranscriptionModel(prefs, model);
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
    _store.dispose();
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
      home: !_bootstrapped
          ? Scaffold(
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              body: const Center(child: CircularProgressIndicator()),
            )
          : !_onboarded
          ? OnboardingScreen(onDone: _completeOnboarding)
          : _Boot(
              store: _store,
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
              transcriptionPerformance: _transcriptionPerformance,
              onTranscriptionPerformanceChanged: setTranscriptionPerformance,
              transcriptionModel: _transcriptionModel,
              onTranscriptionModelChanged: setTranscriptionModel,
              onOpenBook: rememberLastBook,
            ),
    );
  }
}

class _Boot extends StatefulWidget {
  final LibraryStore store;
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
  final TranscriptionPerformance transcriptionPerformance;
  final ValueChanged<TranscriptionPerformance>
  onTranscriptionPerformanceChanged;
  final TranscriptionModel transcriptionModel;
  final ValueChanged<TranscriptionModel> onTranscriptionModelChanged;
  final ValueChanged<String?> onOpenBook;

  const _Boot({
    required this.store,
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
    required this.transcriptionPerformance,
    required this.onTranscriptionPerformanceChanged,
    required this.transcriptionModel,
    required this.onTranscriptionModelChanged,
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
          transcriptionPerformance: widget.transcriptionPerformance,
          onTranscriptionPerformanceChanged:
              widget.onTranscriptionPerformanceChanged,
          transcriptionModel: widget.transcriptionModel,
          onTranscriptionModelChanged: widget.onTranscriptionModelChanged,
          onOpenBook: widget.onOpenBook,
        );
      },
    );
  }
}
