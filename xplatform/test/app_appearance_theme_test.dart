import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/library/library_widgets.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/onboarding/onboarding_screen.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:ink_and_echo/widgets/app_primary_action.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/quiet_update_controller.dart';

class _InMemoryLibraryStorage extends LibraryStorage {
  final List<StoredBook> initialBooks;
  _InMemoryLibraryStorage([this.initialBooks = const []]);

  @override
  Future<List<StoredBook>> loadAll() async => List<StoredBook>.of(initialBooks);

  @override
  Future<void> save(StoredBook book) async {}

  @override
  Future<void> delete(String id) async {}
}

StoredBook _sampleBook() => StoredBook(
  id: 'book-theme-test',
  title: 'The Selfish Giant',
  author: 'Oscar Wilde',
  segments: const [
    TextSegment(
      id: 'seg-1',
      title: 'Chapter 1',
      text:
          'Every afternoon, as they were coming from school, the children used to go and play in the Giant’s garden.',
    ),
  ],
  addedAt: DateTime.utc(2026),
);

Color _parseFixtureRgba(String hex) {
  final r = int.parse(hex.substring(0, 2), radix: 16);
  final g = int.parse(hex.substring(2, 4), radix: 16);
  final b = int.parse(hex.substring(4, 6), radix: 16);
  final a = int.parse(hex.substring(6, 8), radix: 16);
  return Color.fromARGB(a, r, g, b);
}

Map<String, dynamic> _loadFixturePalette(String key) {
  final file = File(
    '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/reader-themes.json',
  );
  final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final palettes = decoded['palettes'] as Map<String, dynamic>;
  return palettes[key] as Map<String, dynamic>;
}

void main() {
  // Written for the reader's immersive start before brief 40 C1.
  setUp(() => ReaderScreen.debugOpenImmersive = true);
  tearDown(() => ReaderScreen.debugOpenImmersive = false);
  late ReaderSettings savedReaderSettings;
  late AppThemeChoice savedAppThemeChoice;

  setUp(() {
    savedReaderSettings = activeReaderSettings.value;
    savedAppThemeChoice = activeAppThemeChoice.value;
    activeReaderSettings.value = const ReaderSettings();
    activeAppThemeChoice.value = AppThemeChoice.reading;
    PackageInfo.setMockInitialValues(
      appName: 'Echoleaf',
      packageName: 'com.rexhep.inkandecho',
      version: '0.2.3',
      buildNumber: '14',
      buildSignature: '',
    );
  });

  tearDown(() {
    activeReaderSettings.value = savedReaderSettings;
    activeAppThemeChoice.value = savedAppThemeChoice;
  });

  group('App theme choice migration and persistence', () {
    test('fresh install defaults to Match reading theme', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(loadAppThemeChoice(prefs), AppThemeChoice.reading);
      final migrated = await migrateAndLoadAppThemeChoice(prefs);
      expect(migrated, AppThemeChoice.reading);
      expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);
    });

    test(
      'migrates legacy persisted system once to reading and preserves reader Match Device when reader theme was unset',
      () async {
        SharedPreferences.setMockInitialValues({
          kAppThemePref: 'system',
        });
        final prefs = await SharedPreferences.getInstance();

        // Reader settings loaded before app-theme migration still see legacy system.
        final readerBefore = loadReaderSettings(prefs);
        expect(readerBefore.theme, ReaderTheme.system);

        final firstLaunch = await migrateAndLoadAppThemeChoice(prefs);
        expect(firstLaunch, AppThemeChoice.reading);
        expect(prefs.getString(kAppThemePref), 'reading');
        expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);
        // Reader theme was captured so second launch keeps ReaderTheme.system.
        expect(prefs.getString(kReaderThemePref), 'system');
        expect(loadReaderSettings(prefs).theme, ReaderTheme.system);

        // Relaunch stays on Match reading theme.
        expect(await migrateAndLoadAppThemeChoice(prefs), AppThemeChoice.reading);

        // User explicitly chooses Match Device after migration -> persists across launches.
        await saveAppThemeChoice(prefs, AppThemeChoice.system);
        expect(prefs.getString(kAppThemePref), 'system');
        expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);
        expect(loadAppThemeChoice(prefs), AppThemeChoice.system);
        expect(await migrateAndLoadAppThemeChoice(prefs), AppThemeChoice.system);
        expect(prefs.getString(kAppThemePref), 'system');
      },
    );

    test(
      'migrates legacy system to reading without overwriting an existing reader theme',
      () async {
        SharedPreferences.setMockInitialValues({
          kAppThemePref: 'system',
          kReaderThemePref: 'midnight',
        });
        final prefs = await SharedPreferences.getInstance();

        final choice = await migrateAndLoadAppThemeChoice(prefs);
        expect(choice, AppThemeChoice.reading);
        expect(prefs.getString(kAppThemePref), 'reading');
        expect(prefs.getString(kReaderThemePref), 'midnight');
        expect(loadReaderSettings(prefs).theme, ReaderTheme.midnight);
      },
    );

    test('preserves explicit persisted Light and Dark across launches and captures legacy reader theme before switching to Match Device', () async {
      for (final entry in const [
        ('light', AppThemeChoice.light, ReaderTheme.paper),
        ('dark', AppThemeChoice.dark, ReaderTheme.dark),
      ]) {
        SharedPreferences.setMockInitialValues({
          kAppThemePref: entry.$1,
        });
        final prefs = await SharedPreferences.getInstance();

        expect(await migrateAndLoadAppThemeChoice(prefs), entry.$2);
        expect(prefs.getString(kAppThemePref), entry.$1);
        expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);

        // Second launch still preserves explicit choice.
        expect(await migrateAndLoadAppThemeChoice(prefs), entry.$2);

        // Subsequent explicit switch to Match Device persists across launches
        // and captures the legacy reader theme so the reader stays on its
        // migrated theme instead of resetting to Paper on the next boot.
        await saveAppThemeChoice(prefs, AppThemeChoice.system);
        expect(await migrateAndLoadAppThemeChoice(prefs), AppThemeChoice.system);
        expect(prefs.getString(kReaderThemePref), entry.$3.name);
        expect(loadReaderSettings(prefs).theme, entry.$3);
      }
    });

    test('swallows migration persistence errors while keeping effective choice', () async {
      SharedPreferences.setMockInitialValues({kAppThemePref: 'system'});
      final prefs = await SharedPreferences.getInstance();

      final choice = await migrateAndLoadAppThemeChoice(
        prefs,
        persist: (_, _) => Future<void>.error(StateError('disk full')),
      );
      expect(choice, AppThemeChoice.reading);
    });
  });

  group('Match reading theme follows exact reader palette across the whole app', () {
    testWidgets(
      'Midnight Blue matches shared fixture tokens across Library, dialogs, menus, toasts, Settings, Appearance, Licences, and system chrome',
      (tester) async {
        final fixtureMidnight = _loadFixturePalette('midnight');
        final expectedBg = _parseFixtureRgba(
          fixtureMidnight['background'] as String,
        );
        final expectedInk = _parseFixtureRgba(fixtureMidnight['ink'] as String);
        final expectedMuted = _parseFixtureRgba(
          fixtureMidnight['muted'] as String,
        );
        final expectedAccent = _parseFixtureRgba(
          fixtureMidnight['accent'] as String,
        );
        final expectedOnAccent = _parseFixtureRgba(
          fixtureMidnight['onAccent'] as String,
        );
        final expectedChrome = readerSurfaceChrome(ReaderPalette.midnight);

        expect(expectedBg, ReaderPalette.midnight.background);
        expect(expectedInk, ReaderPalette.midnight.ink);
        expect(expectedAccent, ReaderPalette.midnight.accent);

        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'system', // migrated once -> Match reading theme
          kReaderThemePref: 'midnight',
        });

        final store = LibraryStore(
          storage: _InMemoryLibraryStorage([_sampleBook()]),
        );
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        expect(activeAppThemeChoice.value, AppThemeChoice.reading);

        // 1. Library Scaffold, AppBar, BookTile, and Primary Action use Midnight Blue.
        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, expectedBg);
        expect(libCtx.colors.ink, expectedInk);
        expect(libCtx.colors.inkMuted, expectedMuted);
        expect(libCtx.colors.accent, expectedAccent);
        expect(libCtx.colors.onAccent, expectedOnAccent);

        final libScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(libScaffold.backgroundColor, expectedBg);

        final libAppBar = tester.widget<AppBar>(find.byType(AppBar));
        expect(libAppBar.backgroundColor, expectedBg);

        final importButtonMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(AppPrimaryAction),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(importButtonMaterial.color, expectedAccent);

        // 2. Root system chrome uses Midnight Blue page luminance (dark -> light icons)
        // and tints the navigation bar to Midnight Blue background.
        final overlayRegion = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
        expect(overlayRegion.value.statusBarIconBrightness, Brightness.light);
        expect(overlayRegion.value.statusBarBrightness, Brightness.dark);
        expect(overlayRegion.value.systemNavigationBarColor, expectedBg);
        expect(
          overlayRegion.value.systemNavigationBarIconBrightness,
          Brightness.light,
        );

        // 3. Toast / SnackBar (e.g. import error) inherits Midnight Blue chrome.
        ScaffoldMessenger.of(libCtx).showSnackBar(
          const SnackBar(content: Text('Import failed')),
        );
        await tester.pump();
        final theme = Theme.of(libCtx);
        expect(theme.snackBarTheme.backgroundColor, expectedChrome);
        expect(theme.snackBarTheme.contentTextStyle?.color, expectedInk);
        expect(theme.snackBarTheme.actionTextColor, expectedAccent);
        ScaffoldMessenger.of(libCtx).clearSnackBars();
        await tester.pump();

        // 4. Context menu and confirm dialog on Library use Midnight Blue.
        await tester.longPress(find.byType(BookTile));
        await tester.pumpAndSettle();
        expect(find.text('Remove from library'), findsOneWidget);
        await tester.tap(find.text('Remove from library'));
        // The confirmation first checks on disk which export to offer
        // (brief 40 C10).
        for (var i = 0; i < 20 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final confirmDialog = tester.widget<AlertDialog>(
          find.byType(AlertDialog),
        );
        expect(confirmDialog.backgroundColor, expectedBg);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        // 5. Settings (including Appearance and picker menu) use Midnight Blue.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        final settingsCtx = tester.element(find.byType(SettingsScreen));
        expect(settingsCtx.colors.canvas, expectedBg);
        expect(settingsCtx.colors.ink, expectedInk);
        expect(settingsCtx.colors.accent, expectedAccent);

        final appearanceTile = tester.widget<AppFolderTile>(
          find.byType(AppFolderTile).first,
        );
        expect(appearanceTile.summary, 'Match reading theme');

        final settingsScaffold = tester.widget<Scaffold>(
          find.byType(Scaffold).last,
        );
        expect(settingsScaffold.backgroundColor, expectedBg);

        // Open Appearance picker menu and verify exact option order + Midnight Blue theme.
        await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
        await tester.pumpAndSettle();
        final matchReadingTop =
            tester.getTopLeft(find.text('Match reading theme').last).dy;
        final lightTop = tester.getTopLeft(find.text('Light').last).dy;
        final darkTop = tester.getTopLeft(find.text('Dark').last).dy;
        final matchDeviceTop =
            tester.getTopLeft(find.text('Match Device').last).dy;
        expect(lightTop, greaterThan(matchReadingTop));
        expect(darkTop, greaterThan(lightTop));
        expect(matchDeviceTop, greaterThan(darkTop));

        // Dismiss popup menu.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        // Open About > Licences and verify LicensePage inherits Midnight Blue,
        // including ThemeData.cardColor used directly by Flutter's LicensePage.
        await tester.tap(find.text('About'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Licences'));
        await tester.pumpAndSettle();
        final licenceCtx = tester.element(find.byType(LicensePage));
        expect(Theme.of(licenceCtx).scaffoldBackgroundColor, expectedBg);
        expect(Theme.of(licenceCtx).cardColor, expectedChrome);
        expect(Theme.of(licenceCtx).colorScheme.surface, expectedBg);
        expect(Theme.of(licenceCtx).colorScheme.primary, expectedAccent);
        final cardMaterials = tester
            .widgetList<Material>(
              find.descendant(
                of: find.byType(LicensePage),
                matching: find.byType(Material),
              ),
            )
            .where((m) => m.color == expectedChrome);
        expect(cardMaterials, isNotEmpty);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'changing reading theme inside the Aa sheet updates Library and root theme live',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kReaderThemePref: 'paper',
        });

        final book = _sampleBook();
        final store = LibraryStore(storage: _InMemoryLibraryStorage([book]));
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // Starts in Parchment via Match reading theme.
        expect(
          tester.element(find.byType(LibraryScreen)).colors.canvas,
          ReaderPalette.paper.background,
        );

        // Open the book, reveal header chrome, open Aa sheet, pick Midnight Blue.
        await tester.tap(find.byType(BookTile));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final readerSize = tester.getSize(find.byType(ReaderScreen));
        await tester.tapAt(
          Offset(readerSize.width / 2, readerSize.height / 2),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Reading settings'));
        await tester.pumpAndSettle();
        expect(find.byType(ReaderSettingsSheet), findsOneWidget);

        final midnightBtn = find.byKey(
          const ValueKey<String>('reader_theme_button_midnight'),
        );
        await tester.ensureVisible(midnightBtn);
        await tester.tap(midnightBtn);
        await tester.pumpAndSettle();
        await flushReaderSettingsSaves();

        // Dismiss Aa sheet and return to Library -> Library and root overlay
        // updated live to Midnight Blue.
        Navigator.of(tester.element(find.byType(ReaderSettingsSheet))).pop();
        await tester.pumpAndSettle();
        Navigator.of(tester.element(find.byType(ReaderScreen))).pop();
        await tester.pumpAndSettle();

        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, ReaderPalette.midnight.background);
        expect(libCtx.colors.accent, ReaderPalette.midnight.accent);
        expect(
          Theme.of(libCtx).cardColor,
          readerSurfaceChrome(ReaderPalette.midnight),
        );
        final overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
        expect(overlay.value.statusBarIconBrightness, Brightness.light);
        expect(
          overlay.value.systemNavigationBarColor,
          ReaderPalette.midnight.background,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Custom palette (light & dark) applies across Library, Settings, Onboarding, and updates system chrome by page luminance',
      (tester) async {
        const lightCustom = CustomReaderThemeColors(
          page: Color(0xFFF0F6FB),
          text: Color(0xFF1D3046),
          accent: Color(0xFF31728A),
        );
        final lightPalette = lightCustom.derivePalette();
        expect(isDarkPageColor(lightPalette.background), isFalse);

        const darkCustom = CustomReaderThemeColors(
          page: Color(0xFF1A2B24),
          text: Color(0xFFEAF4EC),
          accent: Color(0xFFE5A952),
        );
        final darkPalette = darkCustom.derivePalette();
        expect(isDarkPageColor(darkPalette.background), isTrue);

        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        // Start on Onboarding with light Custom palette even on a Dark device.
        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': false,
          kReaderThemePref: 'custom',
          kReaderCustomColorsPref: lightCustom.toStorageString(),
        });

        final store = LibraryStore(storage: _InMemoryLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // Onboarding follows light Custom palette despite Dark device.
        final onboardingScaffold = tester.widget<Scaffold>(
          find.byType(Scaffold),
        );
        expect(onboardingScaffold.backgroundColor, lightPalette.background);
        final onboardingCtx = tester.element(find.byType(OnboardingScreen));
        expect(onboardingCtx.colors.ink, lightPalette.ink);
        expect(onboardingCtx.colors.accent, lightPalette.accent);

        var overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
        expect(overlay.value.statusBarIconBrightness, Brightness.dark);
        expect(overlay.value.systemNavigationBarColor, lightPalette.background);
        expect(
          overlay.value.systemNavigationBarIconBrightness,
          Brightness.dark,
        );

        // Complete onboarding -> Library uses light Custom palette.
        await tester.tap(find.text('Skip'));
        await tester.pumpAndSettle();

        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          lightPalette.background,
        );

        // Open Settings -> uses light Custom palette.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        expect(
          tester.element(find.byType(SettingsScreen)).colors.canvas,
          lightPalette.background,
        );
        expect(
          tester.element(find.byType(SettingsScreen)).colors.accent,
          lightPalette.accent,
        );

        // Live-switch activeReaderSettings to dark Custom palette -> Settings & chrome update immediately.
        activeReaderSettings.value = ReaderSettings(
          theme: ReaderTheme.custom,
          customColors: darkCustom,
        );
        await tester.pumpAndSettle();

        expect(
          tester.element(find.byType(SettingsScreen)).colors.canvas,
          darkPalette.background,
        );
        expect(
          tester.element(find.byType(SettingsScreen)).colors.accent,
          darkPalette.accent,
        );
        overlay = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
        );
        expect(overlay.value.statusBarIconBrightness, Brightness.light);
        expect(overlay.value.systemNavigationBarColor, darkPalette.background);
        expect(
          overlay.value.systemNavigationBarIconBrightness,
          Brightness.light,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Device brightness independence from local app override', () {
    testWidgets(
      'AppThemeChoice.light on Dark device keeps Library Light while reader Match Device resolves to Dark',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'light',
          kReaderThemePref: 'system',
        });

        final book = _sampleBook();
        final store = LibraryStore(storage: _InMemoryLibraryStorage([book]));
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // Library follows explicit Light app override.
        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, InkAndEchoColors.light.canvas);
        // True device brightness remains Dark!
        expect(MediaQuery.platformBrightnessOf(libCtx), Brightness.dark);
        // Reader Match Device resolves against true device brightness (Dark).
        expect(resolveCurrentReaderPalette(libCtx), ReaderPalette.dark);

        // Open Reader -> Reader draws in Warm Charcoal (ReaderPalette.dark).
        await tester.tap(find.byType(BookTile));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final readerCtx = tester.element(find.byType(ReaderScreen));
        expect(MediaQuery.platformBrightnessOf(readerCtx), Brightness.dark);
        final readerScaffold = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(ReaderScreen),
            matching: find.byType(Scaffold),
          ),
        );
        expect(readerScaffold.backgroundColor, ReaderPalette.dark.background);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AppThemeChoice.dark on Light device keeps Library Dark while reader Match Device resolves to Parchment',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'dark',
          kReaderThemePref: 'system',
        });

        final book = _sampleBook();
        final store = LibraryStore(storage: _InMemoryLibraryStorage([book]));
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // Library follows explicit Dark app override.
        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, InkAndEchoColors.dark.canvas);
        expect(MediaQuery.platformBrightnessOf(libCtx), Brightness.light);
        expect(resolveCurrentReaderPalette(libCtx), ReaderPalette.paper);

        // Open Reader -> Reader draws in Parchment (ReaderPalette.paper).
        await tester.tap(find.byType(BookTile));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final readerScaffold = tester.widget<Scaffold>(
          find.descendant(
            of: find.byType(ReaderScreen),
            matching: find.byType(Scaffold),
          ),
        );
        expect(readerScaffold.backgroundColor, ReaderPalette.paper.background);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'AppThemeChoice.reading with ReaderTheme.system tracks live device brightness changes',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'reading',
          kAppThemeMatchReadingMigratedPref: true,
          kReaderThemePref: 'system',
        });

        final store = LibraryStore(storage: _InMemoryLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        expect(
          tester.element(find.byType(LibraryScreen)).colors.canvas,
          ReaderPalette.paper.background,
        );

        // Switch device brightness to Dark -> whole app switches to Warm Charcoal.
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pumpAndSettle();

        expect(
          tester.element(find.byType(LibraryScreen)).colors.canvas,
          ReaderPalette.dark.background,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'explicit Match Device persists across Settings selection and subsequent relaunch',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.view.reset();
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
        });

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'system', // legacy pre-migration
          kReaderThemePref: 'midnight',
        });

        final store1 = LibraryStore(storage: _InMemoryLibraryStorage());
        addTearDown(store1.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store1, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // First launch migrated legacy system -> Match reading theme (Midnight Blue).
        expect(activeAppThemeChoice.value, AppThemeChoice.reading);
        expect(
          tester.element(find.byType(LibraryScreen)).colors.canvas,
          ReaderPalette.midnight.background,
        );

        // Open Settings > Appearance and explicitly choose Match Device.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Match Device').last);
        await tester.pumpAndSettle();

        expect(activeAppThemeChoice.value, AppThemeChoice.system);
        expect(
          tester.element(find.byType(SettingsScreen)).colors.canvas,
          InkAndEchoColors.light.canvas,
        );

        // Unmount and cold-launch again with the same SharedPreferences.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();

        final store2 = LibraryStore(storage: _InMemoryLibraryStorage());
        addTearDown(store2.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store2, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // Explicit Match Device survived relaunch and did NOT re-migrate!
        expect(activeAppThemeChoice.value, AppThemeChoice.system);
        expect(
          tester.element(find.byType(LibraryScreen)).colors.canvas,
          InkAndEchoColors.light.canvas,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'quick successive Appearance choices coalesce and persist the final choice without stale overwrites',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kReaderThemePref: 'midnight',
        });
        final prefs = await SharedPreferences.getInstance();

        final store = LibraryStore(storage: _InMemoryLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        // Trigger rapid successive choices directly through SettingsScreen's
        // wired onThemeChanged callback without awaiting each save in between.
        final settingsWidget = tester.widget<SettingsScreen>(
          find.byType(SettingsScreen),
        );
        settingsWidget.onThemeChanged(AppThemeChoice.light);
        settingsWidget.onThemeChanged(AppThemeChoice.dark);
        settingsWidget.onThemeChanged(AppThemeChoice.system);
        settingsWidget.onThemeChanged(AppThemeChoice.reading);
        settingsWidget.onThemeChanged(AppThemeChoice.system);
        await tester.pumpAndSettle();

        expect(activeAppThemeChoice.value, AppThemeChoice.system);
        expect(prefs.getString(kAppThemePref), 'system');
        expect(prefs.getBool(kAppThemeMatchReadingMigratedPref), isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
