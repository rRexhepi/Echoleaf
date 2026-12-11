import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/platform/desktop_window_chrome.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/quiet_update_controller.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];

  @override
  Future<void> save(StoredBook book) async {}

  @override
  Future<void> delete(String id) async {}
}

void main() {
  late ReaderSettings savedReaderSettings;
  late AppThemeChoice savedAppThemeChoice;
  late List<MethodCall> chromeCalls;

  setUp(() {
    savedReaderSettings = activeReaderSettings.value;
    savedAppThemeChoice = activeAppThemeChoice.value;
    activeReaderSettings.value = const ReaderSettings();
    activeAppThemeChoice.value = AppThemeChoice.reading;
    debugDesktopWindowChromeSupportedOverride = true;
    chromeCalls = <MethodCall>[];

    PackageInfo.setMockInitialValues(
      appName: 'Echoleaf',
      packageName: 'com.rexhep.inkandecho',
      version: '0.2.3',
      buildNumber: '14',
      buildSignature: '',
    );

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kDesktopWindowChromeChannel, (call) async {
          chromeCalls.add(call);
          return true;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kDesktopWindowChromeChannel, null);
    debugDesktopWindowChromeSupportedOverride = null;
    activeReaderSettings.value = savedReaderSettings;
    activeAppThemeChoice.value = savedAppThemeChoice;
  });

  group('DesktopWindowChromeSpec', () {
    test('extracts opaque RGB24 colors and WCAG luminance flag', () {
      final midnight = DesktopWindowChromeSpec.fromPalette(
        ReaderPalette.midnight,
      );
      expect(
        midnight.backgroundRgb24,
        CustomReaderThemeColors.toRgb24(ReaderPalette.midnight.background),
      );
      expect(
        midnight.foregroundRgb24,
        CustomReaderThemeColors.toRgb24(ReaderPalette.midnight.ink),
      );
      expect(
        midnight.borderRgb24,
        CustomReaderThemeColors.toRgb24(
          Color.alphaBlend(
            ReaderPalette.midnight.line,
            ReaderPalette.midnight.background,
          ),
        ),
      );
      expect(midnight.isDark, isTrue);

      final sage = DesktopWindowChromeSpec.fromPalette(ReaderPalette.sage);
      expect(
        sage.backgroundRgb24,
        CustomReaderThemeColors.toRgb24(ReaderPalette.sage.background),
      );
      expect(
        sage.foregroundRgb24,
        CustomReaderThemeColors.toRgb24(ReaderPalette.sage.ink),
      );
      expect(sage.isDark, isFalse);

      final customDark = DesktopWindowChromeSpec.fromPalette(
        const CustomReaderThemeColors(
          page: Color(0xFF1A2228),
          text: Color(0xFFE8EEF2),
        ).derivePalette(),
      );
      expect(customDark.backgroundRgb24, 0x1A2228);
      expect(customDark.isDark, isTrue);
    });

    test('no-ops on non-desktop hosts and swallows MissingPluginException', () async {
      debugDesktopWindowChromeSupportedOverride = false;
      await applyDesktopWindowChrome(
        DesktopWindowChromeSpec.fromPalette(ReaderPalette.midnight),
      );
      await applyDesktopWindowChrome(null);
      expect(chromeCalls, isEmpty);

      debugDesktopWindowChromeSupportedOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kDesktopWindowChromeChannel, null);
      await expectLater(
        applyDesktopWindowChrome(
          DesktopWindowChromeSpec.fromPalette(ReaderPalette.midnight),
        ),
        completes,
      );
      await expectLater(applyDesktopWindowChrome(null), completes);
    });
  });

  group('Root appearance bootstrap and theme caching', () {
    testWidgets(
      'pre-bootstrap loading frame follows device brightness and withholds desktop chrome until preferences load',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'reading',
          kReaderThemePref: 'paper',
        });

        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));

        // Frame 1 (before async SharedPreferences bootstrap completes):
        // follows dark device theme rather than flashing light Parchment, and
        // has not emitted desktop chrome yet.
        final loadingCtx = tester.element(find.byType(CircularProgressIndicator));
        expect(
          Theme.of(loadingCtx).scaffoldBackgroundColor,
          InkAndEchoColors.dark.canvas,
        );
        expect(chromeCalls, isEmpty);

        // Once bootstrapped, Match reading theme (Parchment) takes effect and
        // pushes Parchment to the desktop title bar.
        await tester.pumpAndSettle();
        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, ReaderPalette.paper.background);
        expect(chromeCalls, hasLength(1));
        expect(chromeCalls.single.method, 'setChrome');
        expect(
          chromeCalls.single.arguments,
          DesktopWindowChromeSpec.fromPalette(
            ReaderPalette.paper,
          ).toMethodArgs(),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'Light appearance with Black reading theme never flashes Black or sends setChrome on launch',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'light',
          kReaderThemePref: 'black',
          kAppThemeMatchReadingMigratedPref: true,
        });

        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        final loadingCtx = tester.element(find.byType(CircularProgressIndicator));
        expect(
          Theme.of(loadingCtx).scaffoldBackgroundColor,
          InkAndEchoColors.light.canvas,
        );
        expect(chromeCalls, isEmpty);

        await tester.pumpAndSettle();
        final libCtx = tester.element(find.byType(LibraryScreen));
        expect(libCtx.colors.canvas, InkAndEchoColors.light.canvas);
        expect(chromeCalls.map((c) => c.method), ['resetChrome']);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'non-palette reader setting changes do not recompute MaterialApp theme or re-invoke desktop chrome',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
          kAppThemePref: 'reading',
          kReaderThemePref: 'midnight',
        });

        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        final initialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
        final initialLightTheme = initialApp.theme;
        final initialDarkTheme = initialApp.darkTheme;
        expect(chromeCalls, hasLength(1));
        chromeCalls.clear();

        // Simulate slider drag and layout toggles while in Match reading theme.
        for (final next in [
          activeReaderSettings.value.copyWith(size: 20),
          activeReaderSettings.value.copyWith(size: 24),
          activeReaderSettings.value.copyWith(font: ReaderFont.atkinson),
          activeReaderSettings.value.copyWith(lineSpacing: 2.0),
          activeReaderSettings.value.copyWith(margins: ReaderMargins.wide),
          activeReaderSettings.value.copyWith(justify: true),
          activeReaderSettings.value.copyWith(indent: false),
          activeReaderSettings.value.copyWith(scroll: true),
          activeReaderSettings.value.copyWith(dropCap: true),
        ]) {
          activeReaderSettings.value = next;
          await tester.pump();
        }

        final afterApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(identical(afterApp.theme, initialLightTheme), isTrue);
        expect(identical(afterApp.darkTheme, initialDarkTheme), isTrue);
        expect(chromeCalls, isEmpty);

        // Changing the actual reading theme updates both MaterialApp theme and
        // desktop chrome.
        activeReaderSettings.value = activeReaderSettings.value.copyWith(
          theme: ReaderTheme.sage,
        );
        await tester.pump();

        final sageApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
        expect(identical(sageApp.theme, initialLightTheme), isFalse);
        expect(chromeCalls, hasLength(1));
        expect(chromeCalls.single.method, 'setChrome');
        expect(
          chromeCalls.single.arguments,
          DesktopWindowChromeSpec.fromPalette(
            ReaderPalette.sage,
          ).toMethodArgs(),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Desktop window chrome transitions and high contrast', () {
    testWidgets(
      'syncs reading themes, updates on OS brightness in ReaderTheme.system, and resets outside Match reading theme',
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
          kReaderThemePref: 'system',
        });

        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);

        await tester.pumpWidget(InkAndEchoApp(store: store, updateController: quietUpdateController()));
        await tester.pumpAndSettle();

        // ReaderTheme.system on light OS -> Parchment.
        expect(chromeCalls, hasLength(1));
        expect(chromeCalls.last.method, 'setChrome');
        expect(
          chromeCalls.last.arguments,
          DesktopWindowChromeSpec.fromPalette(
            ReaderPalette.paper,
          ).toMethodArgs(),
        );

        // OS switches to dark -> Warm Charcoal.
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pumpAndSettle();
        expect(chromeCalls, hasLength(2));
        expect(chromeCalls.last.method, 'setChrome');
        expect(
          chromeCalls.last.arguments,
          DesktopWindowChromeSpec.fromPalette(
            ReaderPalette.dark,
          ).toMethodArgs(),
        );

        // Switch App Appearance to Dark -> reset desktop title bar to system.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
        await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Dark').last);
        await tester.pumpAndSettle();

        expect(chromeCalls.last.method, 'resetChrome');

        // Reading theme changes while outside Match reading theme do not emit
        // desktop chrome calls.
        final countBefore = chromeCalls.length;
        activeReaderSettings.value = activeReaderSettings.value.copyWith(
          theme: ReaderTheme.amberNight,
        );
        await tester.pump();
        expect(chromeCalls.length, countBefore);

        // Switching back to Match reading theme applies Amber Night.
        await tester.tap(find.byType(AppChoicePicker<AppThemeChoice>));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Match reading theme').last);
        await tester.pumpAndSettle();

        expect(chromeCalls.last.method, 'setChrome');
        expect(
          chromeCalls.last.arguments,
          DesktopWindowChromeSpec.fromPalette(
            ReaderPalette.amberNight,
          ).toMethodArgs(),
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'respects system high contrast by resetting chrome and reapplying when disabled',
      (tester) async {
        final spec = DesktopWindowChromeSpec.fromPalette(
          ReaderPalette.midnight,
        );
        var highContrast = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return MediaQuery(
                data: MediaQueryData(highContrast: highContrast),
                child: DesktopWindowChromeScope(
                  active: true,
                  spec: spec,
                  child: const SizedBox.shrink(),
                ),
              );
            },
          ),
        );

        expect(chromeCalls.map((c) => c.method), ['setChrome']);
        expect(chromeCalls.last.arguments, spec.toMethodArgs());

        setHostState(() => highContrast = true);
        await tester.pump();
        expect(chromeCalls.map((c) => c.method), ['setChrome', 'resetChrome']);

        setHostState(() => highContrast = false);
        await tester.pump();
        expect(chromeCalls.map((c) => c.method), [
          'setChrome',
          'resetChrome',
          'setChrome',
        ]);
        expect(chromeCalls.last.arguments, spec.toMethodArgs());
      },
    );
  });
}
