import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/settings/settings_shell.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/alignment_choice.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

Widget _buildTestSettings({
  AppThemeChoice currentTheme = AppThemeChoice.system,
  ValueChanged<AppThemeChoice>? onThemeChanged,
  PageTurnMode pageTurnMode = PageTurnMode.slide,
  ValueChanged<PageTurnMode>? onPageTurnModeChanged,
  HighlightColor defaultHighlightColor = HighlightColor.amber,
  ValueChanged<HighlightColor>? onDefaultHighlightColorChanged,
  bool swipeToFlipEnabled = true,
  ValueChanged<bool>? onSwipeToFlipChanged,
  bool supportsSwipeToFlip = false,
  ReadAlongMode readAlongMode = ReadAlongMode.sentence,
  ValueChanged<ReadAlongMode>? onReadAlongModeChanged,
  AlignmentChoice alignmentChoice = AlignmentChoice.normal,
  ValueChanged<AlignmentChoice>? onAlignmentChoiceChanged,
  ExternalUrlLauncher? urlLauncher,
  String? appVersion = '0.2.2',
  AppVersionLoader? appVersionLoader,
  AlignmentModelDownloadedChecker? modelDownloadedChecker,
}) {
  return MaterialApp(
    theme: buildTheme(Brightness.light),
    home: SettingsScreen(
      currentTheme: currentTheme,
      onThemeChanged: onThemeChanged ?? (_) {},
      pageTurnMode: pageTurnMode,
      onPageTurnModeChanged: onPageTurnModeChanged ?? (_) {},
      defaultHighlightColor: defaultHighlightColor,
      onDefaultHighlightColorChanged: onDefaultHighlightColorChanged ?? (_) {},
      swipeToFlipEnabled: swipeToFlipEnabled,
      onSwipeToFlipChanged: onSwipeToFlipChanged ?? (_) {},
      supportsSwipeToFlip: supportsSwipeToFlip,
      readAlongMode: readAlongMode,
      onReadAlongModeChanged: onReadAlongModeChanged ?? (_) {},
      alignmentChoice: alignmentChoice,
      onAlignmentChoiceChanged: onAlignmentChoiceChanged ?? (_) {},
      urlLauncher:
          urlLauncher ??
          (_, {LaunchMode mode = LaunchMode.platformDefault}) async => true,
      appVersion: appVersion,
      appVersionLoader: appVersionLoader,
      modelDownloadedChecker:
          modelDownloadedChecker ?? (_) async => false,
    ),
  );
}

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'Echoleaf',
      packageName: 'com.rexhep.inkandecho',
      version: '0.2.2',
      buildNumber: '13',
      buildSignature: '',
    );
  });

  tearDown(() {
    activeAppThemeChoice.value = AppThemeChoice.system;
    activeDefaultHighlightColor.value = HighlightColor.amber;
    activeSwipeToFlipEnabled.value = true;
    activePageTurnMode.value = PageTurnMode.defaultForPlatform();
    activeReadAlongMode.value = ReadAlongMode.sentence;
    activeAlignmentChoice.value = AlignmentChoice.normal;
  });

  group('Five settings folders, summaries, and semantics', () {
    testWidgets(
      'lists the five folders in contract order with icons, summaries, and screen-reader labels',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(_buildTestSettings());
          await tester.pumpAndSettle();

          final folderTiles = tester
              .widgetList<AppFolderTile>(find.byType(AppFolderTile))
              .toList();
          expect(
            folderTiles.map((t) => t.title).toList(),
            [
              'Appearance',
              'Reading',
              'Read-along & Audio',
              'Support',
              'About',
            ],
          );
          expect(
            folderTiles.map((t) => t.summary).toList(),
            [
              'System',
              'Slide · Amber',
              'Sentence · Normal',
              null,
              'v0.2.2',
            ],
          );
          expect(
            folderTiles.map((t) => t.icon).toList(),
            [
              Icons.palette_outlined,
              Icons.menu_book_outlined,
              Icons.graphic_eq,
              Icons.favorite_border,
              Icons.info_outline,
            ],
          );

          // Verify screen reader labels speak each folder with its summary.
          final expectedLabels = [
            'Appearance, System',
            'Reading, Slide, Amber',
            'Read-along & Audio, Sentence, Normal',
            'Support',
            'About, v0.2.2',
          ];
          final tileFinder = find.byType(AppFolderTile);
          for (var i = 0; i < expectedLabels.length; i++) {
            final node = tester.getSemantics(tileFinder.at(i));
            expect(node.label, expectedLabels[i]);
          }
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'loads version asynchronously when appVersion is not pre-supplied',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _buildTestSettings(
            appVersion: null,
            appVersionLoader: () async => '0.2.2',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('v0.2.2'), findsOneWidget);
      },
    );
  });

  group('Pre-update compatibility and preference keys', () {
    testWidgets(
      'pre-existing and legacy SharedPreferences values appear in folder summaries and controls',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kLegacyAppThemePref: 'dark',
          kLegacyAnimationsPref: false,
          'inkandecho.defaultHighlightColor': 'rose',
          'inkandecho.swipeToFlipEnabled': true,
          kReadAlongModePref: 'word',
          kTranscriptionModelPref: 'fast',
          kTranscriptionPerfPref: 'light',
        });
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        // Summaries reflect the pre-update & migrated values.
        expect(find.text('Dark'), findsWidgets);
        expect(find.text('None · Rose'), findsOneWidget);
        expect(find.text('Word · Light and fast'), findsOneWidget);
        expect(find.text('v0.2.2'), findsOneWidget);

        // Open Reading and verify controls match pre-update settings.
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppSegmentedControl<PageTurnMode>>(
                find.byType(AppSegmentedControl<PageTurnMode>),
              )
              .selected,
          PageTurnMode.none,
        );
        expect(find.text('Rose'), findsOneWidget);

        // Open Read-along & Audio and verify controls match pre-update settings.
        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<AppSegmentedControl<ReadAlongMode>>(
                find.byType(AppSegmentedControl<ReadAlongMode>),
              )
              .selected,
          ReadAlongMode.word,
        );
        expect(
          tester
              .widget<AppChoicePicker<AlignmentChoice>>(
                find.byType(AppChoicePicker<AlignmentChoice>),
              )
              .selected,
          AlignmentChoice.lightFast,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'changing controls in an open Settings route writes the exact same preference keys and updates summaries live',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
        });
        final prefs = await SharedPreferences.getInstance();
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        // Wide layout keeps folder summaries visible beside the open folder.
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(InkAndEchoApp(store: store));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        // Appearance -> Dark
        await tester.tap(find.text('Dark'));
        await tester.pumpAndSettle();
        expect(prefs.getString(kLegacyAppThemePref), 'dark');
        final appearanceTile = tester.widget<AppFolderTile>(
          find.byType(AppFolderTile).at(0),
        );
        expect(appearanceTile.summary, 'Dark');

        // Reading -> Slide, Plum highlight, Swipe to turn page toggle (desktop)
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Slide'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Plum'));
        await tester.pumpAndSettle();
        expect(prefs.getString(kPageTurnModePref), 'slide');
        expect(prefs.getString('inkandecho.defaultHighlightColor'), 'plum');

        final readingTile = tester.widget<AppFolderTile>(
          find.byType(AppFolderTile).at(1),
        );
        expect(readingTile.summary, 'Slide · Plum');

        // On desktop host tests, Swipe to turn page is shown via capability.
        final swipeSwitch = find.byType(Switch);
        if (swipeSwitch.evaluate().isNotEmpty) {
          final before = tester.widget<Switch>(swipeSwitch).value;
          await tester.tap(swipeSwitch);
          await tester.pumpAndSettle();
          expect(tester.widget<Switch>(swipeSwitch).value, !before);
          expect(prefs.getBool('inkandecho.swipeToFlipEnabled'), !before);
        }

        // Read-along & Audio -> Word, Fast
        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Word'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fast').last);
        await tester.pumpAndSettle();

        expect(prefs.getString(kReadAlongModePref), 'word');
        expect(prefs.getString(kAlignmentChoicePref), 'fast');
        final readAlongTile = tester.widget<AppFolderTile>(
          find.byType(AppFolderTile).at(2),
        );
        expect(readAlongTile.summary, 'Word · Fast');

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Folder contents and capabilities', () {
    testWidgets('Appearance shows theme control, selected note, and reader Aa note',
        (tester) async {
      var theme = AppThemeChoice.system;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (_, setState) => SettingsScreen(
              currentTheme: theme,
              onThemeChanged: (v) => setState(() => theme = v),
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              appVersion: '0.2.2',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default wide viewport selects Appearance first.
      expect(find.text('App theme'), findsOneWidget);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.system)),
        findsOneWidget,
      );
      expect(
        find.text(
          'Fonts, text size, and reading themes are in the reader’s Aa menu.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Light'));
      await tester.pump();
      expect(theme, AppThemeChoice.light);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.light)),
        findsOneWidget,
      );

      await tester.tap(find.text('Dark'));
      await tester.pump();
      expect(theme, AppThemeChoice.dark);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.dark)),
        findsOneWidget,
      );
    });

    testWidgets(
      'Reading shows Swipe to turn page only when supportsSwipeToFlip is true',
      (tester) async {
        // Hidden when mobile / capability false.
        await tester.pumpWidget(
          _buildTestSettings(supportsSwipeToFlip: false),
        );
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        expect(find.text('Swipe to turn page'), findsNothing);

        // Shown and interactive when desktop / capability true.
        var swipe = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: StatefulBuilder(
              builder: (_, setState) => SettingsScreen(
                currentTheme: AppThemeChoice.system,
                onThemeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: swipe,
                onSwipeToFlipChanged: (v) => setState(() => swipe = v),
                supportsSwipeToFlip: true,
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
              ),
            ),
          ),
        );
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        expect(find.text('Swipe to turn page'), findsOneWidget);
        await tester.tap(find.byType(Switch));
        await tester.pump();
        expect(swipe, isTrue);
      },
    );

    testWidgets('Support folder shows all four links in order and handles launch errors',
        (tester) async {
      final launched = <(Uri, LaunchMode)>[];

      await tester.pumpWidget(
        _buildTestSettings(
          urlLauncher: (uri, {LaunchMode mode = LaunchMode.platformDefault}) async {
            launched.add((uri, mode));
            return true;
          },
        ),
      );
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();

      final donateTop = tester.getTopLeft(find.text('Donate')).dy;
      final reportTop = tester.getTopLeft(find.text('Report a problem')).dy;
      final emailTop = tester.getTopLeft(find.text('Email the developer')).dy;
      final privacyTop = tester.getTopLeft(find.text('Privacy Policy')).dy;

      expect(reportTop, greaterThan(donateTop));
      expect(emailTop, greaterThan(reportTop));
      expect(privacyTop, greaterThan(emailTop));

      await tester.tap(find.text('Donate'));
      await tester.pump();
      await tester.tap(find.text('Report a problem'));
      await tester.pump();
      await tester.tap(find.text('Email the developer'));
      await tester.pump();
      await tester.tap(find.text('Privacy Policy'));
      await tester.pump();

      expect(
        launched.map((e) => (e.$1.toString(), e.$2)).toList(),
        [
          (r'https://cash.app/$Rexhep', LaunchMode.externalApplication),
          (
            'https://github.com/rRexhepi/echoleaf-app/issues',
            LaunchMode.externalApplication,
          ),
          (
            'mailto:rexhep.rexhepi.5@gmail.com?subject=Echoleaf%20feedback',
            LaunchMode.externalApplication,
          ),
          (
            'https://rrexhepi.github.io/echoleaf-app/privacy.html',
            LaunchMode.externalApplication,
          ),
        ],
      );
    });

    testWidgets('shows a snackbar when launching a support link fails or throws',
        (tester) async {
      await tester.pumpWidget(
        _buildTestSettings(
          urlLauncher: (uri, {LaunchMode mode = LaunchMode.platformDefault}) async {
            if (uri.scheme == 'mailto') {
              throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
            }
            return false;
          },
        ),
      );

      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Donate'));
      await tester.pump();
      expect(find.text(r'Could not open https://cash.app/$Rexhep'), findsOneWidget);

      ScaffoldMessenger.of(tester.element(find.byType(SettingsScreen)))
          .clearSnackBars();
      await tester.pump();

      await tester.tap(find.text('Email the developer'));
      await tester.pump();
      expect(
        find.text('Could not open rexhep.rexhepi.5@gmail.com'),
        findsOneWidget,
      );
    });

    testWidgets('About folder shows Version and opens LicensePage with bundled font licences',
        (tester) async {
      await tester.pumpWidget(_buildTestSettings(appVersion: '0.2.2'));

      await tester.tap(find.text('About'));
      await tester.pumpAndSettle();

      expect(find.text('Version'), findsOneWidget);
      expect(find.text('v0.2.2'), findsWidgets);
      expect(find.text('Licences'), findsOneWidget);

      await tester.tap(find.text('Licences'));
      await tester.pumpAndSettle();

      expect(find.byType(LicensePage), findsOneWidget);
      expect(find.text('Literata'), findsOneWidget);
      expect(find.text('Source Serif 4'), findsOneWidget);
      expect(find.text('Atkinson Hyperlegible Next'), findsOneWidget);
    });
  });

  group('Wide and narrow navigation and default phone page-fit', () {
    testWidgets(
      'wide window (>= 700 dp) renders two panes with first folder selected and switches detail pane on tap',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_buildTestSettings());
        await tester.pumpAndSettle();

        expect(find.byType(VerticalDivider), findsOneWidget);
        expect(find.text('App theme'), findsOneWidget);
        final firstTile = tester.widget<AppFolderTile>(
          find.byType(AppFolderTile).first,
        );
        expect(firstTile.selected, isTrue);
        expect(firstTile.showChevron, isFalse);

        await tester.tap(find.text('About'));
        await tester.pumpAndSettle();
        expect(find.text('Licences'), findsOneWidget);
        expect(find.text('App theme'), findsNothing);
        expect(
          tester.widget<AppFolderTile>(find.byType(AppFolderTile).last).selected,
          isTrue,
        );
      },
    );

    testWidgets(
      'narrow window (< 700 dp) pushes a real folder route, updates controls live, returns via Back or system Back, and preserves selection across resize',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var poppedRoot = false;
        var mode = PageTurnMode.slide;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () async {
                      await Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => StatefulBuilder(
                            builder: (_, setState) => SettingsScreen(
                              currentTheme: AppThemeChoice.system,
                              onThemeChanged: (_) {},
                              pageTurnMode: mode,
                              onPageTurnModeChanged: (v) =>
                                  setState(() => mode = v),
                              defaultHighlightColor: HighlightColor.amber,
                              onDefaultHighlightColorChanged: (_) {},
                              swipeToFlipEnabled: false,
                              onSwipeToFlipChanged: (_) {},
                              readAlongMode: ReadAlongMode.sentence,
                              onReadAlongModeChanged: (_) {},
                              appVersion: '0.2.2',
                            ),
                          ),
                        ),
                      );
                      poppedRoot = true;
                    },
                    child: const Text('Open settings'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open settings'));
        await tester.pumpAndSettle();

        // Starts on narrow folder list with disclosure chevrons and no detail pane.
        expect(find.byType(VerticalDivider), findsNothing);
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.text('App theme'), findsNothing);
        expect(
          tester.widget<AppFolderTile>(find.byType(AppFolderTile).first).showChevron,
          isTrue,
        );

        // Tap Reading -> pushes a real route-backed SettingsDetailRoutePage.
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Page turn'), findsOneWidget);

        // Changing a setting inside the pushed route updates the detail control
        // live and reflects in the folder summary after popping back.
        await tester.tap(find.text('Curl'));
        await tester.pumpAndSettle();
        expect(mode, PageTurnMode.curl);
        expect(
          tester
              .widget<AppSegmentedControl<PageTurnMode>>(
                find.byType(AppSegmentedControl<PageTurnMode>),
              )
              .selected,
          PageTurnMode.curl,
        );

        // Header Back pops the folder route back to the folder list.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(poppedRoot, isFalse);
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.text('Curl · Amber'), findsOneWidget);

        // Open Read-along & Audio, then press system Back (native route pop).
        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Follow the narration'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(poppedRoot, isFalse);
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.byType(AppFolderTile), findsNWidgets(5));

        // Open Reading again, then resize to wide -> pushed route auto-pops and
        // two-pane opens with Reading preserved as the selected folder.
        await tester.tap(find.text('Reading'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        tester.view.physicalSize = const Size(820, 700);
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.byType(VerticalDivider), findsOneWidget);
        expect(find.text('Page turn'), findsOneWidget);
        expect(
          tester.widget<AppFolderTile>(find.byType(AppFolderTile).at(1)).selected,
          isTrue,
        );

        // Back exits Settings route cleanly.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(poppedRoot, isTrue);
      },
    );

    testWidgets(
      'root list and every folder page fit one phone screen at default text size without scrolling',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _buildTestSettings(supportsSwipeToFlip: false),
        );
        await tester.pumpAndSettle();

        final rootScroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(rootScroll.position.maxScrollExtent, 0.0);

        for (final folder in SettingsFolder.values) {
          await tester.tap(find.text(folder.title));
          await tester.pumpAndSettle();

          final detailScroll = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          expect(
            detailScroll.position.maxScrollExtent,
            0.0,
            reason: '${folder.title} folder should fit one phone screen at default text size',
          );

          await tester.tap(find.byTooltip('Back'));
          await tester.pumpAndSettle();
        }
      },
    );
  });
}
