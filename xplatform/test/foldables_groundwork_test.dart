import 'dart:async' show unawaited;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/library/library_widgets.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/onboarding/onboarding_screen.dart';
import 'package:ink_and_echo/onboarding/onboarding_widgets.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/alignment_progress_screen.dart';
import 'package:ink_and_echo/reader/audio_sheet.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/settings/settings_shell.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:ink_and_echo/widgets/app_context_menu.dart';
import 'package:ink_and_echo/widgets/app_dialog.dart';
import 'package:ink_and_echo/widgets/app_header.dart';
import 'package:ink_and_echo/widgets/app_scaffold.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FoldDraftDialog extends StatefulWidget {
  const _FoldDraftDialog();

  @override
  State<_FoldDraftDialog> createState() => _FoldDraftDialogState();
}

class _FoldDraftDialogState extends State<_FoldDraftDialog> {
  final _controller = TextEditingController();
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Note'),
      content: TextField(
        controller: _controller,
        focusNode: _focus,
        autofocus: true,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Save draft'),
        ),
      ],
    );
  }
}

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

class _FakeAudioPlayer extends ChangeNotifier
    implements InkAndEchoAudioPlayer {
  @override
  bool get isReady => true;
  @override
  bool get isPlaying => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;
  @override
  Duration get position => const Duration(seconds: 42);
  @override
  Duration get bufferedPosition => const Duration(seconds: 42);
  @override
  Duration? get duration => const Duration(minutes: 12);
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
  }) => const Stream<Duration>.empty();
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
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

ui.DisplayFeature _horizontalTabletopFold(Size size, {double thickness = 0}) {
  final midY = size.height / 2;
  return ui.DisplayFeature(
    bounds: Rect.fromLTRB(
      0,
      midY - thickness / 2,
      size.width,
      midY + thickness / 2,
    ),
    type: thickness > 0
        ? ui.DisplayFeatureType.hinge
        : ui.DisplayFeatureType.fold,
    state: ui.DisplayFeatureState.postureHalfOpened,
  );
}

ui.DisplayFeature _verticalFoldAt(
  Size size,
  double x, {
  ui.DisplayFeatureState state = ui.DisplayFeatureState.postureFlat,
  double thickness = 0,
}) {
  return ui.DisplayFeature(
    bounds: Rect.fromLTRB(
      x - thickness / 2,
      0,
      x + thickness / 2,
      size.height,
    ),
    type: thickness > 0
        ? ui.DisplayFeatureType.hinge
        : ui.DisplayFeatureType.fold,
    state: state,
  );
}

ui.DisplayFeature _verticalFold(
  Size size, {
  ui.DisplayFeatureState state = ui.DisplayFeatureState.postureFlat,
  double thickness = 0,
}) {
  return _verticalFoldAt(size, size.width / 2, state: state, thickness: thickness);
}

Widget _foldTestApp({
  required Size size,
  List<ui.DisplayFeature> displayFeatures = const [],
  TextScaler textScaler = TextScaler.noScaling,
  required Widget home,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      displayFeatures: displayFeatures,
      textScaler: textScaler,
    ),
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      home: home,
    ),
  );
}

StoredBook _sampleBook(String id, String title, {bool opened = false}) {
  return StoredBook(
    id: id,
    title: title,
    author: 'Sample Author',
    segments: const [
      TextSegment(id: 'ch-1', text: 'Chapter One. It was a bright cold day.'),
      TextSegment(id: 'ch-2', text: 'Chapter Two. The clocks were striking.'),
    ],
    audioPath: '/tmp/$id.m4b',
    addedAt: DateTime.utc(2026, 12, 7),
    currentGlobalWordIndex: opened ? 6 : null,
    totalWordCount: opened ? 14 : null,
    lastOpenedAt: opened ? DateTime.utc(2026, 12, 7, 12) : null,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Echoleaf',
      packageName: 'com.rexhep.inkandecho',
      version: '0.2.4',
      buildNumber: '15',
      buildSignature: '',
    );
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
    activeReaderSettingsTab.value = ReaderSettingsTab.themes;
  });

  group('Centralized modal routes under horizontal half-open (tabletop) fold', () {
    const tabletopSize = Size(900, 840);
    final tabletopFold = _horizontalTabletopFold(tabletopSize);

    testWidgets(
      'AudioSheet, chapter sheet, confirm dialog, custom theme editor, and Aa popover all open below a horizontal half-open fold with capped widths',
      (tester) async {
        tester.view.physicalSize = tabletopSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final book = _sampleBook('b1', 'Tabletop Book', opened: true);
        final player = _FakeAudioPlayer();
        addTearDown(player.dispose);
        final annotations = AnnotationStore(
          storage: _EmptyLibraryStorage(),
          book: book,
        );
        final prefs = await SharedPreferences.getInstance();

        late BuildContext hostContext;
        await tester.pumpWidget(
          _foldTestApp(
            size: tabletopSize,
            displayFeatures: [tabletopFold],
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return Center(
                    child: AppContextMenu<String>(
                      items: const [
                        AppContextMenuItem(
                          value: 'remove',
                          icon: Icons.delete_outline,
                          label: 'Remove from library',
                        ),
                      ],
                      onSelected: (_) {},
                      child: const SizedBox(
                        width: 120,
                        height: 48,
                        child: Center(child: Text('Context Target')),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. AudioSheet via showAppModalBottomSheet -> below fold, capped width.
        unawaited(
          showAppModalBottomSheet<void>(
            context: hostContext,
            backgroundColor: Colors.transparent,
            isScrollControlled: true,
            useSafeArea: true,
            builder: (_) => AudioSheet(
              player: player,
              book: book,
              hasAlignment: true,
              isAligning: false,
              onAlign: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        final audioRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_audio_sheet_surface')),
        );
        expect(audioRect.top, greaterThanOrEqualTo(tabletopFold.bounds.bottom));
        expect(audioRect.width, lessThanOrEqualTo(kAppModalSheetMaxWidth + 0.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 2. Chapter sheet -> below fold, capped width.
        unawaited(
          showReaderChapterSheet(
            context: hostContext,
            book: book,
            annotations: annotations,
            currentSegmentIndex: 0,
            onPickChapter: (_) {},
          ),
        );
        await tester.pumpAndSettle();
        final chaptersRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_chapters_sheet_surface')),
        );
        expect(
          chaptersRect.top,
          greaterThanOrEqualTo(tabletopFold.bounds.bottom),
        );
        expect(chaptersRect.width, lessThanOrEqualTo(600.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 3. Aa settings popover (non-compact 900x840) -> below fold, <= 396 wide.
        unawaited(showReaderSettingsSheet(hostContext, prefs: prefs));
        await tester.pumpAndSettle();
        final aaRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_settings_popover_container')),
        );
        expect(aaRect.top, greaterThanOrEqualTo(tabletopFold.bounds.bottom));
        expect(aaRect.width, lessThanOrEqualTo(396.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 4. Custom theme editor -> below fold, <= 480 wide.
        unawaited(
          showCustomThemeEditor(
            hostContext,
            initialColors: CustomReaderThemeColors.defaultColors,
            font: ReaderFont.literata,
            fontSize: 19,
          ),
        );
        await tester.pumpAndSettle();
        final editorRect = tester.getRect(
          find.byKey(const ValueKey<String>('custom_theme_editor_surface')),
        );
        expect(
          editorRect.top,
          greaterThanOrEqualTo(tabletopFold.bounds.bottom),
        );
        expect(editorRect.width, lessThanOrEqualTo(480.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 5. Material RGB color dialog -> below fold, <= 420 wide.
        unawaited(
          showMaterialRgbColorDialog(
            hostContext,
            title: 'Page colour',
            initialColor: const Color(0xFFF6F1E6),
            sheetPalette: const ReaderSettings().resolvePalette(Brightness.light),
          ),
        );
        await tester.pumpAndSettle();
        final colorRect = tester.getRect(
          find.byKey(const ValueKey<String>('custom_color_picker_dialog')),
        );
        expect(colorRect.top, greaterThanOrEqualTo(tabletopFold.bounds.bottom));
        expect(colorRect.width, lessThanOrEqualTo(420.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 6. Confirm dialog (showAppConfirmDialog) -> below fold, returns true/false.
        final confirmFuture = showAppConfirmDialog(
          context: hostContext,
          title: 'Remove book?',
          message: 'Removes this book from the device.',
          confirmLabel: 'Remove',
          destructive: true,
        );
        await tester.pumpAndSettle();
        final confirmTitleRect = tester.getRect(find.text('Remove book?'));
        expect(
          confirmTitleRect.top,
          greaterThanOrEqualTo(tabletopFold.bounds.bottom),
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(await confirmFuture, isFalse);

        // 7. AppContextMenu long-press sheet -> below fold, capped width.
        await tester.longPress(find.text('Context Target'));
        await tester.pumpAndSettle();
        final menuTileRect = tester.getRect(find.text('Remove from library'));
        expect(
          menuTileRect.top,
          greaterThanOrEqualTo(tabletopFold.bounds.bottom),
        );
        expect(
          menuTileRect.width,
          lessThanOrEqualTo(kAppActionSheetMaxWidth + 0.5),
        );
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Remove from library'), findsNothing);
      },
    );
  });

  group('Centralized modal routes across vertical folds (840x900)', () {
    const foldPortrait = Size(840, 900);

    for (final state in [
      ui.DisplayFeatureState.postureFlat,
      ui.DisplayFeatureState.postureHalfOpened,
    ]) {
      testWidgets(
        'sheets, dialogs, and Aa popover stay clear of a vertical fold (${state.name})',
        (tester) async {
          tester.view.physicalSize = foldPortrait;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          final vFold = _verticalFold(foldPortrait, state: state);
          final prefs = await SharedPreferences.getInstance();
          final book = _sampleBook('b2', 'Fold Book', opened: true);
          final player = _FakeAudioPlayer();
          addTearDown(player.dispose);

          late BuildContext hostContext;
          await tester.pumpWidget(
            _foldTestApp(
              size: foldPortrait,
              displayFeatures: [vFold],
              home: Scaffold(
                body: Builder(
                  builder: (ctx) {
                    hostContext = ctx;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          void expectClearsVerticalFold(Rect rect, String label) {
            final clears =
                rect.right <= vFold.bounds.left + 0.5 ||
                rect.left >= vFold.bounds.right - 0.5;
            expect(
              clears,
              isTrue,
              reason: '$label ($rect) must not cross vertical fold ${vFold.bounds}',
            );
          }

          // AudioSheet defaults to trailing (right) pane.
          unawaited(
            showAppModalBottomSheet<void>(
              context: hostContext,
              backgroundColor: Colors.transparent,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (_) => AudioSheet(
                player: player,
                book: book,
                hasAlignment: false,
                isAligning: false,
                onAlign: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          expectClearsVerticalFold(
            tester.getRect(
              find.byKey(const ValueKey<String>('reader_audio_sheet_surface')),
            ),
            'AudioSheet',
          );
          Navigator.of(hostContext).pop();
          await tester.pumpAndSettle();

          // Anchored left-pane modal stays strictly in left pane.
          unawaited(
            showAppDialog<void>(
              context: hostContext,
              anchorPoint: const Offset(160, 300),
              builder: (_) => const AlertDialog(
                key: ValueKey<String>('left_pane_dialog'),
                title: Text('Left pane'),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final leftDialogRect = tester.getRect(
            find.byKey(const ValueKey<String>('left_pane_dialog')),
          );
          expect(leftDialogRect.right, lessThanOrEqualTo(vFold.bounds.left + 0.5));
          Navigator.of(hostContext).pop();
          await tester.pumpAndSettle();

          // Aa popover stays strictly clear of the vertical fold.
          unawaited(showReaderSettingsSheet(hostContext, prefs: prefs));
          await tester.pumpAndSettle();
          expectClearsVerticalFold(
            tester.getRect(
              find.byKey(
                const ValueKey<String>('reader_settings_popover_container'),
              ),
            ),
            'Aa popover',
          );
          Navigator.of(hostContext).pop();
          await tester.pumpAndSettle();
        },
      );
    }
  });

  group('Onboarding on Flip cover (360x380) and Fold (840x900, 900x840)', () {
    testWidgets(
      'Flip cover screen (360x380) scrolls without overflow and completes all slides',
      (tester) async {
        const coverSize = Size(360, 380);
        tester.view.physicalSize = coverSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var doneCount = 0;
        await tester.pumpWidget(
          _foldTestApp(
            size: coverSize,
            home: OnboardingScreen(onDone: () => doneCount++),
          ),
        );
        await tester.pumpAndSettle();

        for (var i = 0; i < kOnboardingSlides.length; i++) {
          expect(tester.takeException(), isNull, reason: 'slide $i overflow');
          expect(find.byType(SingleChildScrollView), findsOneWidget);
          final ctaLabel = i == kOnboardingSlides.length - 1
              ? 'Start'
              : 'Continue';
          final ctaRect = tester.getRect(find.text(ctaLabel));
          expect(ctaRect.bottom, lessThanOrEqualTo(coverSize.height));
          await tester.tap(find.text(ctaLabel));
          await tester.pumpAndSettle();
        }
        expect(doneCount, 1);
      },
    );

    testWidgets(
      'unfolded Fold (840x900) caps CTA width and splits onboarding across vertical fold',
      (tester) async {
        const foldPortrait = Size(840, 900);
        final vFold = _verticalFold(foldPortrait);
        tester.view.physicalSize = foldPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // With vertical fold: artwork left, text + button right, zero crease crossing.
        await tester.pumpWidget(
          _foldTestApp(
            size: foldPortrait,
            displayFeatures: [vFold],
            home: OnboardingScreen(onDone: () {}),
          ),
        );
        await tester.pumpAndSettle();

        final artRect = tester.getRect(find.byType(OnboardingSlideArtwork));
        final titleRect = tester.getRect(find.text('Echoleaf'));
        final ctaRect = tester.getRect(find.text('Continue'));
        expect(artRect.right, lessThanOrEqualTo(vFold.bounds.left));
        expect(titleRect.left, greaterThanOrEqualTo(vFold.bounds.right));
        expect(ctaRect.left, greaterThanOrEqualTo(vFold.bounds.right));

        // Without fold at 840x900: button width capped (never 784 dp full width).
        await tester.pumpWidget(
          _foldTestApp(
            size: foldPortrait,
            home: OnboardingScreen(onDone: () {}),
          ),
        );
        await tester.pumpAndSettle();
        final pillMaterial = find.ancestor(
          of: find.text('Continue'),
          matching: find.byType(Material),
        ).first;
        expect(
          tester.getSize(pillMaterial).width,
          lessThanOrEqualTo(kOnboardingMaxButtonWidth + 0.5),
        );
      },
    );

    testWidgets(
      'tabletop Fold (900x840) places onboarding slide above fold and controls below fold',
      (tester) async {
        const tabletopSize = Size(900, 840);
        final hFold = _horizontalTabletopFold(tabletopSize);
        tester.view.physicalSize = tabletopSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _foldTestApp(
            size: tabletopSize,
            displayFeatures: [hFold],
            home: OnboardingScreen(onDone: () {}),
          ),
        );
        await tester.pumpAndSettle();

        final titleRect = tester.getRect(find.text('Echoleaf'));
        final ctaRect = tester.getRect(find.text('Continue'));
        final skipRect = tester.getRect(find.text('Skip'));
        expect(titleRect.bottom, lessThanOrEqualTo(hFold.bounds.top));
        expect(ctaRect.top, greaterThanOrEqualTo(hFold.bounds.bottom));
        expect(skipRect.top, greaterThanOrEqualTo(hFold.bounds.bottom));
      },
    );
  });

  group('Settings state retention and fold-safe panes', () {
    Widget buildFoldableSettings({
      required Size size,
      List<ui.DisplayFeature> displayFeatures = const [],
      bool mobileFormFactor = true,
    }) {
      return _foldTestApp(
        size: size,
        displayFeatures: displayFeatures,
        home: SettingsScreen(
          currentTheme: AppThemeChoice.reading,
          onThemeChanged: (_) {},
          pageTurnMode: PageTurnMode.slide,
          onPageTurnModeChanged: (_) {},
          defaultHighlightColor: HighlightColor.amber,
          onDefaultHighlightColorChanged: (_) {},
          swipeToFlipEnabled: false,
          onSwipeToFlipChanged: (_) {},
          readAlongMode: ReadAlongMode.sentence,
          onReadAlongModeChanged: (_) {},
          appVersion: '0.2.4',
          modelDownloadedChecker: (_) async => false,
          mobileFormFactorOverride: mobileFormFactor,
        ),
      );
    }

    testWidgets(
      'pins Settings divider to vertical fold on 840x900 and retains open folder when folding to 360x380 cover',
      (tester) async {
        const foldPortrait = Size(840, 900);
        const coverSize = Size(360, 380);
        final vFold = _verticalFold(foldPortrait);

        final sizeNotifier = ValueNotifier<Size>(foldPortrait);
        final featuresNotifier = ValueNotifier<List<ui.DisplayFeature>>([vFold]);
        addTearDown(sizeNotifier.dispose);
        addTearDown(featuresNotifier.dispose);

        tester.view.physicalSize = foldPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          ValueListenableBuilder<Size>(
            valueListenable: sizeNotifier,
            builder: (_, size, _) => ValueListenableBuilder<List<ui.DisplayFeature>>(
              valueListenable: featuresNotifier,
              builder: (_, features, _) => buildFoldableSettings(
                size: size,
                displayFeatures: features,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Sidebar is pinned to x = 420; folders sit left, details sit right.
        final dividerRect = tester.getRect(find.byType(VerticalDivider));
        expect(dividerRect.center.dx, closeTo(vFold.bounds.left, 2.0));

        for (final tile in tester.widgetList<AppFolderTile>(
          find.byType(AppFolderTile),
        )) {
          final tileRect = tester.getRect(find.byWidget(tile));
          expect(tileRect.right, lessThanOrEqualTo(vFold.bounds.left + 1.0));
        }

        // Open Reading folder on unfolded Fold.
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        final pageTurnRect = tester.getRect(find.text('Page turn'));
        expect(pageTurnRect.left, greaterThanOrEqualTo(vFold.bounds.right));

        // Fold to Flip cover (360x380) -> open Reading folder is retained!
        tester.view.physicalSize = coverSize;
        sizeNotifier.value = coverSize;
        featuresNotifier.value = const [];
        await tester.pumpAndSettle();

        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Page turn'), findsOneWidget);

        // Unfold back to 840x900 -> detail route auto-pops, Reading still active!
        tester.view.physicalSize = foldPortrait;
        sizeNotifier.value = foldPortrait;
        featuresNotifier.value = [vFold];
        await tester.pumpAndSettle();

        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.byType(VerticalDivider), findsOneWidget);
        expect(find.text('Page turn'), findsOneWidget);

        // Fold again -> pushes Reading again; Back returns to root folder list.
        tester.view.physicalSize = coverSize;
        sizeNotifier.value = coverSize;
        featuresNotifier.value = const [];
        await tester.pumpAndSettle();

        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.byType(AppFolderTile), findsNWidgets(5));
      },
    );

    testWidgets(
      'tabletop Settings (900x840) places folders above fold and detail controls below fold',
      (tester) async {
        const tabletopSize = Size(900, 840);
        final hFold = _horizontalTabletopFold(tabletopSize);
        tester.view.physicalSize = tabletopSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          buildFoldableSettings(
            size: tabletopSize,
            displayFeatures: [hFold],
          ),
        );
        await tester.pumpAndSettle();

        final folderRect = tester.getRect(find.byType(AppFolderTile).first);
        final pickerRect = tester.getRect(
          find.byType(AppChoicePicker<AppThemeChoice>),
        );
        expect(folderRect.bottom, lessThanOrEqualTo(hFold.bounds.top + 1.0));
        expect(pickerRect.top, greaterThanOrEqualTo(hFold.bounds.bottom - 1.0));
      },
    );
  });

  testWidgets('an open note keeps its draft through fold and unfold', (
    tester,
  ) async {
    const inner = Size(840, 900);
    const cover = Size(360, 380);
    final innerMedia = MediaQueryData(
      size: inner,
      displayFeatures: [_verticalFold(inner)],
    );
    final media = ValueNotifier(innerMedia);
    addTearDown(media.dispose);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = inner;

    late Future<String?> result;
    await tester.pumpWidget(
      ValueListenableBuilder<MediaQueryData>(
        valueListenable: media,
        builder: (_, data, child) => _foldTestApp(
          size: data.size,
          displayFeatures: data.displayFeatures,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  result = showAppDialog<String>(
                    context: context,
                    builder: (_) => const _FoldDraftDialog(),
                  );
                },
                child: const Text('Add note'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Add note'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    const draft = 'A note that has not been saved';
    const selection = TextSelection(baseOffset: 2, extentOffset: 7);
    await tester.enterText(field, draft);
    final editor = tester.widget<TextField>(field);
    editor.controller!.selection = selection;
    await tester.pump();
    expect(editor.focusNode!.hasFocus, isTrue);

    for (final posture in [const MediaQueryData(size: cover), innerMedia]) {
      tester.view.physicalSize = posture.size;
      media.value = posture;
      await tester.pumpAndSettle();

      final current = tester.widget<TextField>(field);
      expect(current.controller, same(editor.controller));
      expect(current.focusNode, same(editor.focusNode));
      expect(current.controller!.text, draft);
      expect(current.controller!.selection, selection);
      expect(current.focusNode!.hasFocus, isTrue);
    }

    await tester.tap(find.text('Save draft'));
    await tester.pumpAndSettle();
    expect(await result, draft);
  });

  group('Library and AlignmentProgressScreen crease safety', () {
    Future<LibraryStore> createPopulatedStore(Directory temp) async {
      final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      final books = [
        _sampleBook('b1', 'First Novel', opened: true),
        _sampleBook('b2', 'Second Novel'),
        _sampleBook('b3', 'Third Novel'),
        _sampleBook('b4', 'Fourth Novel'),
        _sampleBook('b5', 'Fifth Novel'),
        _sampleBook('b6', 'Sixth Novel'),
      ];
      for (final b in books) {
        await storage.save(b);
      }
      final store = LibraryStore(storage: storage);
      await store.load();
      return store;
    }

    Widget buildLibrary(LibraryStore store) => LibraryScreen(
      store: store,
      currentTheme: AppThemeChoice.reading,
      onThemeChanged: (_) {},
      pageTurnMode: PageTurnMode.slide,
      onPageTurnModeChanged: (_) {},
      defaultHighlightColor: HighlightColor.amber,
      onDefaultHighlightColorChanged: (_) {},
      swipeToFlipEnabled: false,
      onSwipeToFlipChanged: (_) {},
      readAlongMode: ReadAlongMode.sentence,
      onReadAlongModeChanged: (_) {},
      onOpenBook: (_) {},
    );

    for (final size in [const Size(840, 900), const Size(900, 840)]) {
      testWidgets(
        'Library tiles and Continue card avoid vertical fold on ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          final temp = await tester.runAsync(
            () => Directory.systemTemp.createTemp('echoleaf_fold_lib_'),
          );
          addTearDown(() => temp!.delete(recursive: true));
          final store = await tester.runAsync(
            () => createPopulatedStore(temp!),
          );
          addTearDown(store!.dispose);

          final vFold = _verticalFold(size);
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(
            _foldTestApp(
              size: size,
              displayFeatures: [vFold],
              home: buildLibrary(store),
            ),
          );
          await tester.pumpAndSettle();

          final continueRect = tester.getRect(
            find.byKey(const ValueKey<String>('library_continue_card')),
          );
          expect(continueRect.right, lessThanOrEqualTo(vFold.bounds.left));

          final tiles = find.byType(BookTile);
          expect(tiles.evaluate().length, greaterThanOrEqualTo(4));
          for (var i = 0; i < tiles.evaluate().length; i++) {
            final rect = tester.getRect(tiles.at(i));
            final clearsFold =
                rect.right <= vFold.bounds.left ||
                rect.left >= vFold.bounds.right;
            expect(
              clearsFold,
              isTrue,
              reason: 'BookTile #$i ($rect) must clear vertical fold ${vFold.bounds}',
            );
          }
        },
      );
    }

    testWidgets(
      'Library in tabletop (900x840) keeps Continue card above fold and book grid below fold',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_tabletop_lib_'),
        );
        addTearDown(() => temp!.delete(recursive: true));
        final store = await tester.runAsync(() => createPopulatedStore(temp!));
        addTearDown(store!.dispose);

        const tabletopSize = Size(900, 840);
        final hFold = _horizontalTabletopFold(tabletopSize);
        tester.view.physicalSize = tabletopSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _foldTestApp(
            size: tabletopSize,
            displayFeatures: [hFold],
            home: buildLibrary(store),
          ),
        );
        await tester.pumpAndSettle();

        final continueRect = tester.getRect(
          find.byKey(const ValueKey<String>('library_continue_card')),
        );
        expect(continueRect.bottom, lessThanOrEqualTo(hFold.bounds.top + 0.5));

        final tiles = find.byType(BookTile);
        expect(tiles.evaluate().length, greaterThanOrEqualTo(2));
        for (var i = 0; i < tiles.evaluate().length; i++) {
          final rect = tester.getRect(tiles.at(i));
          expect(
            rect.top,
            greaterThanOrEqualTo(hFold.bounds.bottom - 0.5),
            reason: 'BookTile #$i ($rect) must sit below horizontal fold',
          );
        }
      },
    );

    testWidgets(
      'AlignmentProgressScreen clears vertical fold (840x900) and puts actions below horizontal fold (900x840)',
      (tester) async {
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);
        final book = _sampleBook('align1', 'Alignment Classic');
        final job = AlignmentJob(book.id, bookTitle: book.title);
        addTearDown(job.dispose);

        // 1. Vertical fold on 840x900.
        const foldPortrait = Size(840, 900);
        final vFold = _verticalFold(foldPortrait);
        tester.view.physicalSize = foldPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _foldTestApp(
            size: foldPortrait,
            displayFeatures: [vFold],
            home: AlignmentProgressScreen(store: store, book: book, job: job),
          ),
        );
        await tester.pump();

        final progressRect = tester.getRect(find.byType(LinearProgressIndicator));
        final bgBtnRect = tester.getRect(
          find.byKey(const ValueKey<String>('alignment_continue_in_background')),
        );
        expect(progressRect.left, greaterThanOrEqualTo(vFold.bounds.right));
        expect(bgBtnRect.left, greaterThanOrEqualTo(vFold.bounds.right));

        // 2. Tabletop horizontal fold on 900x840.
        const tabletopSize = Size(900, 840);
        final hFold = _horizontalTabletopFold(tabletopSize);
        tester.view.physicalSize = tabletopSize;
        await tester.pumpWidget(
          _foldTestApp(
            size: tabletopSize,
            displayFeatures: [hFold],
            home: AlignmentProgressScreen(store: store, book: book, job: job),
          ),
        );
        await tester.pump();

        final tabletopProgressRect = tester.getRect(
          find.byType(LinearProgressIndicator),
        );
        final tabletopBgBtnRect = tester.getRect(
          find.byKey(const ValueKey<String>('alignment_continue_in_background')),
        );
        final tabletopCancelRect = tester.getRect(
          find.byKey(const ValueKey<String>('alignment_cancel_button')),
        );
        expect(
          tabletopProgressRect.bottom,
          lessThanOrEqualTo(hFold.bounds.top),
        );
        expect(
          tabletopBgBtnRect.top,
          greaterThanOrEqualTo(hFold.bounds.bottom),
        );
        expect(
          tabletopCancelRect.top,
          greaterThanOrEqualTo(hFold.bounds.bottom),
        );
      },
    );

    testWidgets(
      'Library and AlignmentProgressScreen fit 360x380 cover screen without overflow',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_cover_lib_'),
        );
        addTearDown(() => temp!.delete(recursive: true));
        final store = await tester.runAsync(() => createPopulatedStore(temp!));
        addTearDown(store!.dispose);

        const coverSize = Size(360, 380);
        tester.view.physicalSize = coverSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _foldTestApp(size: coverSize, home: buildLibrary(store)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(BookTile), findsWidgets);

        final book = _sampleBook('align_cover', 'Cover Classic');
        final job = AlignmentJob(book.id, bookTitle: book.title);
        addTearDown(job.dispose);
        await tester.pumpWidget(
          _foldTestApp(
            size: coverSize,
            home: AlignmentProgressScreen(store: store, book: book, job: job),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey<String>('alignment_continue_in_background')),
          findsOneWidget,
        );
      },
    );
  });

  group('Trifold and off-center vertical fold geometry', () {
    void expectClearsAllVerticalFolds(
      Rect rect,
      List<ui.DisplayFeature> folds,
      String label,
    ) {
      for (final fold in folds) {
        final clears =
            rect.right <= fold.bounds.left + 0.5 ||
            rect.left >= fold.bounds.right - 0.5;
        expect(
          clears,
          isTrue,
          reason: '$label ($rect) must not cross vertical fold ${fold.bounds}',
        );
      }
    }

    testWidgets(
      'Settings keeps sidebar and detail strictly within single panes on a 1080x900 trifold and an off-center 840x900 fold',
      (tester) async {
        // 1. Trifold: 1080x900 with folds at x=360 and x=720.
        const trifoldSize = Size(1080, 900);
        final trifoldFolds = [
          _verticalFoldAt(trifoldSize, 360),
          _verticalFoldAt(trifoldSize, 720),
        ];
        tester.view.physicalSize = trifoldSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        Widget buildSettings(Size size, List<ui.DisplayFeature> features) =>
            _foldTestApp(
              size: size,
              displayFeatures: features,
              home: SettingsScreen(
                currentTheme: AppThemeChoice.reading,
                onThemeChanged: (_) {},
                pageTurnMode: PageTurnMode.slide,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: false,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                appVersion: '0.2.4',
                modelDownloadedChecker: (_) async => false,
                mobileFormFactorOverride: true,
              ),
            );

        await tester.pumpWidget(buildSettings(trifoldSize, trifoldFolds));
        await tester.pumpAndSettle();

        for (final tile in tester.widgetList<AppFolderTile>(
          find.byType(AppFolderTile),
        )) {
          final rect = tester.getRect(find.byWidget(tile));
          expect(rect.right, lessThanOrEqualTo(360.5));
        }

        final pickerRect = tester.getRect(
          find.byType(AppChoicePicker<AppThemeChoice>),
        );
        expect(pickerRect.left, greaterThanOrEqualTo(359.5));
        expect(pickerRect.right, lessThanOrEqualTo(720.5));
        expectClearsAllVerticalFolds(pickerRect, trifoldFolds, 'Settings picker');

        // 2. Off-center fold: 840x900 with narrow leading strip [0, 120].
        const offCenterSize = Size(840, 900);
        final offCenterFolds = [_verticalFoldAt(offCenterSize, 120)];
        tester.view.physicalSize = offCenterSize;

        await tester.pumpWidget(buildSettings(offCenterSize, offCenterFolds));
        await tester.pumpAndSettle();

        for (final tile in tester.widgetList<AppFolderTile>(
          find.byType(AppFolderTile),
        )) {
          final rect = tester.getRect(find.byWidget(tile));
          expect(rect.left, greaterThanOrEqualTo(119.5));
        }
        final offCenterPicker = tester.getRect(
          find.byType(AppChoicePicker<AppThemeChoice>),
        );
        expect(offCenterPicker.left, greaterThanOrEqualTo(119.5));
      },
    );

    testWidgets(
      'Library stays crease-safe on a 1080x900 trifold and an off-center 840x900 fold with a <160 dp strip',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_trifold_lib_'),
        );
        addTearDown(() => temp!.delete(recursive: true));
        final storage = LibraryStorage(root: Directory('${temp!.path}/Books'));
        for (var i = 1; i <= 6; i++) {
          await tester.runAsync(
            () => storage.save(
              _sampleBook('tb$i', 'Trifold Novel $i', opened: i == 1),
            ),
          );
        }
        final store = LibraryStore(storage: storage);
        await tester.runAsync(store.load);
        addTearDown(store.dispose);

        Widget buildLib(Size size, List<ui.DisplayFeature> features) =>
            _foldTestApp(
              size: size,
              displayFeatures: features,
              home: LibraryScreen(
                store: store,
                currentTheme: AppThemeChoice.reading,
                onThemeChanged: (_) {},
                pageTurnMode: PageTurnMode.slide,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: false,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                onOpenBook: (_) {},
              ),
            );

        // 1. Trifold 1080x900 (folds at x=360 and x=720).
        const trifoldSize = Size(1080, 900);
        final trifoldFolds = [
          _verticalFoldAt(trifoldSize, 360),
          _verticalFoldAt(trifoldSize, 720),
        ];
        tester.view.physicalSize = trifoldSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(buildLib(trifoldSize, trifoldFolds));
        await tester.pumpAndSettle();

        expectClearsAllVerticalFolds(
          tester.getRect(
            find.byKey(const ValueKey<String>('library_continue_card')),
          ),
          trifoldFolds,
          'Trifold ContinueBookCard',
        );
        final trifoldTiles = find.byType(BookTile);
        expect(trifoldTiles.evaluate().length, 6);
        for (var i = 0; i < trifoldTiles.evaluate().length; i++) {
          expectClearsAllVerticalFolds(
            tester.getRect(trifoldTiles.at(i)),
            trifoldFolds,
            'Trifold BookTile #$i',
          );
        }

        // 2. Off-center fold at x=120 (< 160 dp strip) on 840x900.
        const offCenterSize = Size(840, 900);
        final offCenterFolds = [_verticalFoldAt(offCenterSize, 120)];
        tester.view.physicalSize = offCenterSize;

        await tester.pumpWidget(buildLib(offCenterSize, offCenterFolds));
        await tester.pumpAndSettle();

        final continueRect = tester.getRect(
          find.byKey(const ValueKey<String>('library_continue_card')),
        );
        expect(continueRect.left, greaterThanOrEqualTo(120.0));
        final offCenterTiles = find.byType(BookTile);
        expect(offCenterTiles.evaluate().length, greaterThanOrEqualTo(4));
        for (var i = 0; i < offCenterTiles.evaluate().length; i++) {
          final rect = tester.getRect(offCenterTiles.at(i));
          expect(
            rect.left,
            greaterThanOrEqualTo(120.0),
            reason: 'Off-center BookTile #$i ($rect) must clear x=120 fold',
          );
        }
      },
    );

    testWidgets(
      'AppHeader constrains long titles to a fold-free pane on trifold and off-center folds',
      (tester) async {
        const longTitle =
            'A Very Long Echoleaf Header Title That Would Otherwise Cross The Fold';

        // 1. Trifold 1080x900: title constrained inside leading pane [0, 360].
        const trifoldSize = Size(1080, 900);
        final trifoldFolds = [
          _verticalFoldAt(trifoldSize, 360),
          _verticalFoldAt(trifoldSize, 720),
        ];
        tester.view.physicalSize = trifoldSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _foldTestApp(
            size: trifoldSize,
            displayFeatures: trifoldFolds,
            home: AppScaffold(
              header: AppHeader(
                title: longTitle,
                leading: AppHeaderAction(
                  icon: Icons.chevron_left,
                  onTap: () {},
                  tooltip: 'Back',
                ),
              ),
              body: const SizedBox.expand(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final trifoldTitleRect = tester.getRect(find.text(longTitle));
        expect(trifoldTitleRect.right, lessThanOrEqualTo(360.0));

        // 2. Off-center fold at x=120 on 840x900: leading pane too cramped
        // after leading icon, so title shifts strictly into [120, 840].
        const offCenterSize = Size(840, 900);
        final offCenterFolds = [_verticalFoldAt(offCenterSize, 120)];
        tester.view.physicalSize = offCenterSize;

        await tester.pumpWidget(
          _foldTestApp(
            size: offCenterSize,
            displayFeatures: offCenterFolds,
            home: AppScaffold(
              header: AppHeader(
                title: longTitle,
                leading: AppHeaderAction(
                  icon: Icons.chevron_left,
                  onTap: () {},
                  tooltip: 'Back',
                ),
              ),
              body: const SizedBox.expand(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final offCenterTitleRect = tester.getRect(find.text(longTitle));
        expect(offCenterTitleRect.left, greaterThanOrEqualTo(120.0));
      },
    );

    testWidgets(
      'flat-fold modal fallback uses a wider alternate pane when preferred pane is too narrow',
      (tester) async {
        // 1. Fold at x=700 on 840x900: default trailing-right anchor points into
        // narrow [700, 840] (140 dp < 300 dp), so modals use wider [0, 700].
        const size = Size(840, 900);
        final rightEdgeFold = _verticalFoldAt(size, 700);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        late BuildContext hostContext;
        await tester.pumpWidget(
          _foldTestApp(
            size: size,
            displayFeatures: [rightEdgeFold],
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        unawaited(
          showAppDialog<void>(
            context: hostContext,
            builder: (_) => const AlertDialog(
              key: ValueKey<String>('fallback_left_dialog'),
              title: Text('Wide left fallback'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final dialogRect = tester.getRect(
          find.byKey(const ValueKey<String>('fallback_left_dialog')),
        );
        expect(dialogRect.right, lessThanOrEqualTo(700.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        unawaited(
          showAppModalBottomSheet<void>(
            context: hostContext,
            builder: (_) => const SizedBox(
              key: ValueKey<String>('fallback_left_sheet'),
              height: 180,
              child: Center(child: Text('Sheet in wide pane')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final sheetRect = tester.getRect(
          find.byKey(const ValueKey<String>('fallback_left_sheet')),
        );
        expect(sheetRect.right, lessThanOrEqualTo(700.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();

        // 2. Fold at x=140 with explicit left anchorPoint (60, 300): narrow
        // [0, 140] falls back to wider [140, 840].
        final leftEdgeFold = _verticalFoldAt(size, 140);
        await tester.pumpWidget(
          _foldTestApp(
            size: size,
            displayFeatures: [leftEdgeFold],
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        unawaited(
          showAppDialog<void>(
            context: hostContext,
            anchorPoint: const Offset(60, 300),
            builder: (_) => const AlertDialog(
              key: ValueKey<String>('fallback_right_dialog'),
              title: Text('Wide right fallback'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final rightDialogRect = tester.getRect(
          find.byKey(const ValueKey<String>('fallback_right_dialog')),
        );
        expect(rightDialogRect.left, greaterThanOrEqualTo(139.5));
        Navigator.of(hostContext).pop();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Onboarding and AlignmentProgressScreen stay crease-safe on 1080x900 trifold and 840x900 off-center fold',
      (tester) async {
        const trifoldSize = Size(1080, 900);
        final trifoldFolds = [
          _verticalFoldAt(trifoldSize, 360),
          _verticalFoldAt(trifoldSize, 720),
        ];
        tester.view.physicalSize = trifoldSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        // Onboarding on trifold: artwork in [0, 360], text + CTA in [360, 720].
        await tester.pumpWidget(
          _foldTestApp(
            size: trifoldSize,
            displayFeatures: trifoldFolds,
            home: OnboardingScreen(onDone: () {}),
          ),
        );
        await tester.pumpAndSettle();
        expectClearsAllVerticalFolds(
          tester.getRect(find.byType(OnboardingSlideArtwork)),
          trifoldFolds,
          'Trifold Onboarding artwork',
        );
        expectClearsAllVerticalFolds(
          tester.getRect(find.text('Echoleaf')),
          trifoldFolds,
          'Trifold Onboarding title',
        );
        expectClearsAllVerticalFolds(
          tester.getRect(find.text('Continue')),
          trifoldFolds,
          'Trifold Onboarding CTA',
        );

        // AlignmentProgressScreen on trifold and off-center fold (x=200).
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);
        final book = _sampleBook('align_tri', 'Trifold Classic');
        final job = AlignmentJob(book.id, bookTitle: book.title);
        addTearDown(job.dispose);

        await tester.pumpWidget(
          _foldTestApp(
            size: trifoldSize,
            displayFeatures: trifoldFolds,
            home: AlignmentProgressScreen(store: store, book: book, job: job),
          ),
        );
        await tester.pump();
        expectClearsAllVerticalFolds(
          tester.getRect(find.byType(LinearProgressIndicator)),
          trifoldFolds,
          'Trifold Alignment progress',
        );
        expectClearsAllVerticalFolds(
          tester.getRect(
            find.byKey(
              const ValueKey<String>('alignment_continue_in_background'),
            ),
          ),
          trifoldFolds,
          'Trifold Alignment action',
        );

        const offCenterSize = Size(840, 900);
        final offCenterFolds = [_verticalFoldAt(offCenterSize, 200)];
        tester.view.physicalSize = offCenterSize;

        await tester.pumpWidget(
          _foldTestApp(
            size: offCenterSize,
            displayFeatures: offCenterFolds,
            home: AlignmentProgressScreen(store: store, book: book, job: job),
          ),
        );
        await tester.pump();
        expect(
          tester.getRect(find.byType(LinearProgressIndicator)).left,
          greaterThanOrEqualTo(200.0),
        );
        expect(
          tester
              .getRect(
                find.byKey(
                  const ValueKey<String>('alignment_continue_in_background'),
                ),
              )
              .left,
          greaterThanOrEqualTo(200.0),
        );
      },
    );
  });
}
