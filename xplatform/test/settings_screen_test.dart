import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/platform/form_factor.dart';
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
import 'support/quiet_update_controller.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

Widget _buildTestSettings({
  AppThemeChoice currentTheme = AppThemeChoice.reading,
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
  bool? mobileFormFactorOverride,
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
      mobileFormFactorOverride: mobileFormFactorOverride,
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
    activeAppThemeChoice.value = AppThemeChoice.reading;
    activeReaderSettings.value = const ReaderSettings();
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
              'Match reading theme',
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

          // Verify screen reader labels speak each folder with its summary
          // and retain actionable tap semantics.
          final expectedLabels = [
            'Appearance, Match reading theme',
            'Reading, Slide, Amber',
            'Read-along & Audio, Sentence, Normal',
            'Support',
            'About, v0.2.2',
          ];
          final tileFinder = find.byType(AppFolderTile);
          for (var i = 0; i < expectedLabels.length; i++) {
            final node = tester.getSemantics(tileFinder.at(i));
            expect(node.label, expectedLabels[i]);
            expect(
              node.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
              reason: '${expectedLabels[i]} must expose tap action to screen readers',
            );
          }

          // Activating Reading via screen-reader tap opens the Reading route.
          tester.semantics.tap(find.semantics.byLabel('Reading, Slide, Amber'));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
          expect(find.text('Page turn'), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'segments, highlight swatches, and alignment picker expose actionable semantics and grouped selection',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var pageTurn = PageTurnMode.slide;
        var highlight = HighlightColor.amber;
        var alignment = AlignmentChoice.normal;

        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(Brightness.light),
              home: StatefulBuilder(
                builder: (_, setState) => SettingsScreen(
                  currentTheme: AppThemeChoice.system,
                  onThemeChanged: (_) {},
                  pageTurnMode: pageTurn,
                  onPageTurnModeChanged: (v) => setState(() => pageTurn = v),
                  defaultHighlightColor: highlight,
                  onDefaultHighlightColorChanged: (v) =>
                      setState(() => highlight = v),
                  swipeToFlipEnabled: false,
                  onSwipeToFlipChanged: (_) {},
                  readAlongMode: ReadAlongMode.sentence,
                  onReadAlongModeChanged: (_) {},
                  alignmentChoice: alignment,
                  onAlignmentChoiceChanged: (v) =>
                      setState(() => alignment = v),
                  appVersion: '0.2.2',
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Reading: verify segmented control and highlight swatch semantics.
          await tester.tap(find.text('Reading'));
          await tester.pumpAndSettle();

          final curlFinder = find.bySemanticsLabel('Curl');
          final curlData = tester.getSemantics(curlFinder).getSemanticsData();
          expect(curlData.hasAction(SemanticsAction.tap), isTrue);
          expect(curlData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
          expect(curlData.flagsCollection.isSelected.toBoolOrNull(), isFalse);

          final slideData = tester
              .getSemantics(find.bySemanticsLabel('Slide'))
              .getSemanticsData();
          expect(slideData.flagsCollection.isSelected.toBoolOrNull(), isTrue);

          tester.semantics.tap(find.semantics.byLabel('Curl'));
          await tester.pumpAndSettle();
          expect(pageTurn, PageTurnMode.curl);

          final roseFinder = find.bySemanticsLabel('Rose');
          final roseData = tester.getSemantics(roseFinder).getSemanticsData();
          expect(roseData.hasAction(SemanticsAction.tap), isTrue);
          expect(roseData.flagsCollection.isInMutuallyExclusiveGroup, isTrue);
          expect(roseData.flagsCollection.isSelected.toBoolOrNull(), isFalse);

          tester.semantics.tap(find.semantics.byLabel('Rose'));
          await tester.pumpAndSettle();
          expect(highlight, HighlightColor.rose);

          // Read-along & Audio: Alignment picker exposes single merged label
          // with tap action and opens menu via semantic tap.
          await tester.tap(find.text('Read-along & Audio'));
          await tester.pumpAndSettle();

          final pickerFinder = find.byType(AppChoicePicker<AlignmentChoice>);
          final pickerData =
              tester.getSemantics(pickerFinder).getSemanticsData();
          expect(pickerData.label, 'Alignment, Normal');
          expect(pickerData.hasAction(SemanticsAction.tap), isTrue);

          tester.semantics.tap(find.semantics.byLabel('Alignment, Normal'));
          await tester.pumpAndSettle();
          expect(find.text('Light and fast'), findsOneWidget);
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

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        // Summaries on the six folder rows reflect pre-update & migrated values.
        final tiles = tester
            .widgetList<AppFolderTile>(find.byType(AppFolderTile))
            .toList();
        expect(tiles[0].summary, 'Dark');
        expect(tiles[1].summary, 'None · Rose');
        expect(tiles[2].summary, 'Word · Light and fast');
        expect(tiles[3].title, 'Backup & Restore');
        expect(tiles[3].summary, isNull);
        expect(tiles[4].summary, isNull);
        expect(tiles[5].summary, 'v0.2.2');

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

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        // Appearance -> Dark
        await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Dark').last);
        await tester.pumpAndSettle();
        expect(prefs.getString(kLegacyAppThemePref), 'dark');
        expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);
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

        // On desktop host tests, Swipe to turn page is unconditionally shown
        // via isDesktop capability and persists under its existing key.
        expect(isDesktop, isTrue);
        final swipeSwitch = find.byType(Switch);
        expect(swipeSwitch, findsOneWidget);
        final before = tester.widget<Switch>(swipeSwitch).value;
        await tester.tap(swipeSwitch);
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(swipeSwitch).value, !before);
        expect(prefs.getBool('inkandecho.swipeToFlipEnabled'), !before);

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
      var theme = AppThemeChoice.reading;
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
      final picker = tester.widget<AppChoicePicker<AppThemeChoice>>(
        find.byType(AppChoicePicker<AppThemeChoice>),
      );
      expect(picker.values, [
        AppThemeChoice.reading,
        AppThemeChoice.light,
        AppThemeChoice.dark,
        AppThemeChoice.system,
      ]);
      expect(
        picker.values.map(SettingsScreen.themeLabel).toList(),
        ['Match reading theme', 'Light', 'Dark', 'Match Device'],
      );
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.reading)),
        findsOneWidget,
      );
      // Brief 40 C12: the App theme footer, as on Apple.
      final aaMenuNote = find.text(
        'Page colors and fonts are in Aa in the reader.',
      );
      expect(
        find.text(
          'Fonts, text size, and reading themes are in the reader’s Aa menu.',
        ),
        findsNothing,
      );
      final readerThemesNote = find.text(
        'Try Pale Sage or Midnight Blue. Use Match Device to follow your '
        'device’s appearance, or choose Custom to make your own theme.',
      );
      expect(aaMenuNote, findsOneWidget);
      expect(readerThemesNote, findsOneWidget);
      expect(
        SettingsScreen.readerThemesNote,
        'Try ${ReaderTheme.sage.label} or ${ReaderTheme.midnight.label}. '
        'Use ${ReaderTheme.system.label} to follow your device’s appearance, '
        'or choose ${ReaderTheme.custom.label} to make your own theme.',
      );
      expect(
        tester.getTopLeft(readerThemesNote).dy,
        greaterThan(tester.getBottomLeft(aaMenuNote).dy),
      );
      expect(
        tester.getTopLeft(aaMenuNote).dy,
        greaterThan(
          tester
              .getBottomLeft(
                find.text(SettingsScreen.themeNote(AppThemeChoice.reading)),
              )
              .dy,
        ),
      );

      await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
      await tester.pumpAndSettle();
      expect(find.text('Match reading theme'), findsWidgets);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);
      expect(find.text('Match Device'), findsOneWidget);
      await tester.tap(find.text('Light').last);
      await tester.pumpAndSettle();
      expect(theme, AppThemeChoice.light);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.light)),
        findsOneWidget,
      );

      await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark').last);
      await tester.pumpAndSettle();
      expect(theme, AppThemeChoice.dark);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.dark)),
        findsOneWidget,
      );

      await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Match Device').last);
      await tester.pumpAndSettle();
      expect(theme, AppThemeChoice.system);
      expect(
        find.text(SettingsScreen.themeNote(AppThemeChoice.system)),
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

    test(
      'shouldUseWideSettingsLayout keeps landscape phones single-pane while allowing tablets and wide desktop windows',
      () {
        // Pixel 9 Pro XL portrait & landscape: shortestSide < 600 stays narrow.
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 448,
            viewportSize: const Size(448, 997),
            mobileFormFactor: true,
          ),
          isFalse,
        );
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 997,
            viewportSize: const Size(997, 448),
            mobileFormFactor: true,
          ),
          isFalse,
        );

        // Tablet (>= 600 shortestSide, >= 700 width) uses two-pane; split-screen
        // tablet (< 700 width) stays single-pane.
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 1280,
            viewportSize: const Size(1280, 800),
            mobileFormFactor: true,
          ),
          isTrue,
        );
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 500,
            viewportSize: const Size(1280, 800),
            mobileFormFactor: true,
          ),
          isFalse,
        );

        // Desktop wide window (>= 700 width) uses two-pane even with short height.
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 800,
            viewportSize: const Size(800, 500),
            mobileFormFactor: false,
          ),
          isTrue,
        );
        expect(
          shouldUseWideSettingsLayout(
            availableWidth: 680,
            viewportSize: const Size(680, 800),
            mobileFormFactor: false,
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'SettingsShell and SettingsDetailRoutePage stay single-pane on a landscape phone (>700 dp wide, <600 dp tall)',
      (tester) async {
        tester.view.physicalSize = const Size(997, 448);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final revision = ValueNotifier<int>(0);
        addTearDown(revision.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: SettingsShell(
              rootTitle: 'Settings',
              detailTitle: 'Reading',
              onExitSettings: () {},
              mobileFormFactorOverride: true,
              folderListBuilder: (context, isWide) => Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SettingsDetailRoutePage(
                          title: 'Reading',
                          revision: revision,
                          mobileFormFactorOverride: true,
                          bodyBuilder: (_) => const Text('Reading detail'),
                        ),
                      ),
                    );
                  },
                  child: Text(isWide ? 'Wide list' : 'Narrow list'),
                ),
              ),
              detailBuilder: (_, _) => const Text('Wide detail'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(VerticalDivider), findsNothing);
        expect(find.text('Narrow list'), findsOneWidget);
        expect(find.text('Wide detail'), findsNothing);

        // Pushed detail route stays open in phone landscape instead of auto-popping.
        await tester.tap(find.text('Narrow list'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Reading detail'), findsOneWidget);
      },
    );

    testWidgets(
      'Alignment model cache status refreshes when reopening Read-along & Audio after download',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var baseDownloaded = false;
        await tester.pumpWidget(
          _buildTestSettings(
            alignmentChoice: AlignmentChoice.normal,
            modelDownloadedChecker: (model) async => baseDownloaded,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();
        expect(find.textContaining('~161 MB'), findsOneWidget);

        // Simulate background download completing while Settings stays open.
        baseDownloaded = true;
        await tester.tap(find.text('Appearance'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Alignment model downloaded (base.en)'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Alignment picker right-aligns long values without mid-row truncation in wide pane',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _buildTestSettings(alignmentChoice: AlignmentChoice.lightFast),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();

        final pickerRect = tester.getRect(
          find.byType(AppChoicePicker<AlignmentChoice>),
        );
        final chevronRect = tester.getRect(find.byIcon(Icons.unfold_more));
        // Pill sits flush near the right padding (16 + 10 = 26 dp from edge).
        expect(pickerRect.right - chevronRect.right, lessThan(40));
        expect(find.text('Light and fast'), findsOneWidget);
      },
    );

    testWidgets(
      'resizing across the wide breakpoint while the Alignment menu is open keeps the page visible and applies the pick in both directions',
      (tester) async {
        // Direction 1: Narrow -> Wide while menu is open.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var choice = AlignmentChoice.normal;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: StatefulBuilder(
              builder: (_, setState) => SettingsScreen(
                currentTheme: AppThemeChoice.system,
                onThemeChanged: (_) {},
                pageTurnMode: PageTurnMode.slide,
                onPageTurnModeChanged: (_) {},
                defaultHighlightColor: HighlightColor.amber,
                onDefaultHighlightColorChanged: (_) {},
                swipeToFlipEnabled: false,
                onSwipeToFlipChanged: (_) {},
                readAlongMode: ReadAlongMode.sentence,
                onReadAlongModeChanged: (_) {},
                alignmentChoice: choice,
                onAlignmentChoiceChanged: (v) => setState(() => choice = v),
                appVersion: '0.2.2',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Read-along & Audio'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();

        // Widen to >= 700 dp while the menu is still open.
        tester.view.physicalSize = const Size(900, 700);
        await tester.pumpAndSettle();

        // Detail page behind the menu stays rendered (not blank).
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Follow the narration'), findsOneWidget);

        // Selecting an option applies it and then pops cleanly to two-pane.
        await tester.tap(find.text('Light and fast').last);
        await tester.pumpAndSettle();

        expect(choice, AlignmentChoice.lightFast);
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.byType(VerticalDivider), findsOneWidget);
        expect(find.text('Sentence · Light and fast'), findsOneWidget);

        // Direction 2: Wide -> Narrow while menu is open.
        await tester.tap(find.byType(AppChoicePicker<AlignmentChoice>));
        await tester.pumpAndSettle();

        tester.view.physicalSize = const Size(390, 844);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Fast').last);
        await tester.pumpAndSettle();

        expect(choice, AlignmentChoice.fast);
        // Collapsing from wide to narrow retains the active folder by pushing
        // its detail route once the popup menu closes.
        expect(find.byType(SettingsDetailRoutePage), findsOneWidget);
        expect(find.text('Fast'), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsDetailRoutePage), findsNothing);
        expect(find.text('Sentence · Fast'), findsOneWidget);
      },
    );

    testWidgets(
      'root list and every folder page fit a 390x844 phone-sized viewport with mobile safe-area insets at default text size',
      (tester) async {
        // Widget tests run on a desktop host (desktop header/list metrics);
        // real Android mobile chrome fit is verified on Pixel 9 Pro XL.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              padding: EdgeInsets.only(top: 54, bottom: 34),
            ),
            child: _buildTestSettings(supportsSwipeToFlip: false),
          ),
        );
        await tester.pumpAndSettle();

        final rootScroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(rootScroll.position.maxScrollExtent, 0.0);

        // Backup & Restore shows only with a library (its own test).
        for (final folder in SettingsFolder.values.where(
          (f) => f != SettingsFolder.backupRestore,
        )) {
          await tester.tap(find.text(folder.title));
          await tester.pumpAndSettle();

          final detailScroll = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          expect(
            detailScroll.position.maxScrollExtent,
            0.0,
            reason:
                '${folder.title} folder should fit 390x844 viewport with safe-area insets at default text size',
          );

          await tester.tap(find.byTooltip('Back'));
          await tester.pumpAndSettle();
        }
      },
    );

    testWidgets(
      'mobile Settings list clears side cutouts without doubling a 48 bottom inset',
      (tester) async {
        const viewportSize = Size(448, 320);
        const insets = EdgeInsets.fromLTRB(32, 24, 32, 48);
        tester.view.physicalSize = viewportSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: viewportSize,
              padding: insets,
              viewPadding: insets,
            ),
            child: _buildTestSettings(
              supportsSwipeToFlip: false,
              mobileFormFactorOverride: true,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scrollable list fills to the bottom edge (no dead strip) while
        // clearing left/right display cutouts.
        final listRect = tester.getRect(find.byType(ListView));
        expect(listRect.left, greaterThanOrEqualTo(insets.left));
        expect(
          listRect.right,
          lessThanOrEqualTo(viewportSize.width - insets.right),
        );
        expect(listRect.bottom, viewportSize.height);

        // Scroll to the end of the folder list and check that About has only a
        // single 16 + 48 = 64 bottom padding (not doubled to 112).
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        final aboutTile = find.ancestor(
          of: find.text('About'),
          matching: find.byType(AppFolderTile),
        );
        final aboutRect = tester.getRect(aboutTile);
        final trailingSpace = viewportSize.height - aboutRect.bottom;
        expect(trailingSpace, closeTo(64.0, 1.0));
      },
    );
  });
}
