import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/main.dart' show InkAndEchoApp;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

void main() {
  group('ReaderSettings model and defaults', () {
    test('default constructor matches Brief 21 spec', () {
      const settings = ReaderSettings();

      expect(settings.theme, ReaderTheme.paper);
      expect(settings.font, ReaderFont.literata);
      expect(settings.size, isNull);
      expect(settings.fontSize(compact: true), 18.0);
      expect(settings.fontSize(compact: false), 19.0);
      expect(settings.lineSpacing, 1.5);
      expect(settings.margins, ReaderMargins.normal);
      expect(settings.justify, isFalse);
      expect(settings.indent, isTrue);
      expect(settings.scroll, isFalse);
      expect(settings.dropCap, isFalse);
    });

    test('fontSize resolves adaptive default or clamps explicit size', () {
      const adaptive = ReaderSettings();
      expect(adaptive.fontSize(compact: true), 18.0);
      expect(adaptive.fontSize(compact: false), 19.0);

      const explicit = ReaderSettings(size: 24.0);
      expect(explicit.fontSize(compact: true), 24.0);
      expect(explicit.fontSize(compact: false), 24.0);

      const tooSmall = ReaderSettings(size: 8.0);
      expect(tooSmall.fontSize(compact: true), 14.0);

      const tooLarge = ReaderSettings(size: 64.0);
      expect(tooLarge.fontSize(compact: false), 32.0);
    });

    test('isCompactReaderViewport is true only for mobile platforms < 600', () {
      expect(
        isCompactReaderViewport(
          platform: TargetPlatform.android,
          size: const Size(390, 844),
        ),
        isTrue,
      );
      expect(
        isCompactReaderViewport(
          platform: TargetPlatform.iOS,
          size: const Size(844, 390),
        ),
        isTrue,
      );
      expect(
        isCompactReaderViewport(
          platform: TargetPlatform.android,
          size: const Size(800, 1280),
        ),
        isFalse,
      );
      for (final desktop in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        expect(
          isCompactReaderViewport(
            platform: desktop,
            size: const Size(900, 500),
          ),
          isFalse,
          reason: '$desktop short window should not be compact',
        );
      }
    });

    test('ReaderMargins.fraction and ReaderFont.family match spec', () {
      expect(ReaderMargins.narrow.fraction, 0.06);
      expect(ReaderMargins.normal.fraction, 0.08);
      expect(ReaderMargins.wide.fraction, 0.12);

      expect(ReaderFont.literata.family, 'Literata');
      expect(ReaderFont.sourceSerif.family, 'Source Serif 4');
      expect(ReaderFont.atkinson.family, 'Atkinson Hyperlegible Next');
    });

    test('ReaderPalette and resolveReaderPalette match mockup CSS tokens', () {
      final paper = resolveReaderPalette(ReaderTheme.paper, Brightness.dark);
      expect(paper.background, const Color(0xFFF4EFE6));
      expect(paper.ink, const Color(0xFF1F1A14));
      expect(paper.muted, const Color(0xFF6B6253));
      expect(paper.accent, const Color(0xFF8B5A2B));
      expect(paper.word, const Color(0xFFEBD39C));
      expect(paper.underline, const Color(0xFFA67626));
      expect(paper.chrome, const Color.fromARGB(240, 244, 239, 230));
      expect(paper.line, const Color.fromARGB(31, 31, 26, 20));
      expect(paper.isDark, isFalse);

      final white = resolveReaderPalette(ReaderTheme.white, Brightness.dark);
      expect(white.background, const Color(0xFFFFFFFF));
      expect(white.ink, const Color(0xFF1A1A1A));
      expect(white.muted, const Color(0xFF5F5F5F));
      expect(white.accent, const Color(0xFF8B5A2B));
      expect(white.word, const Color(0xFFF1E2BF));
      expect(white.underline, const Color(0xFF9E6E20));
      expect(white.isDark, isFalse);

      final sepia = resolveReaderPalette(ReaderTheme.sepia, Brightness.dark);
      expect(sepia.background, const Color(0xFFEADCC8));
      expect(sepia.ink, const Color(0xFF2B2118));
      expect(sepia.muted, const Color(0xFF5E4F40));
      expect(sepia.accent, const Color(0xFF7A4B22));
      expect(sepia.word, const Color(0xFFDCC08F));
      expect(sepia.underline, const Color(0xFF8C5E18));
      expect(sepia.isDark, isFalse);

      final dark = resolveReaderPalette(ReaderTheme.dark, Brightness.light);
      expect(dark.background, const Color(0xFF141210));
      expect(dark.ink, const Color(0xFFE6DFD5));
      expect(dark.muted, const Color(0xFFA09689));
      expect(dark.accent, const Color(0xFFD4A15A));
      expect(dark.word, const Color(0xFF5A4622));
      expect(dark.underline, const Color(0xFFE0B05B));
      expect(dark.isDark, isTrue);

      final black = resolveReaderPalette(ReaderTheme.black, Brightness.light);
      expect(black.background, const Color(0xFF000000));
      expect(black.ink, const Color(0xFFDCD5CA));
      expect(black.muted, const Color(0xFF8E867B));
      expect(black.accent, const Color(0xFFD4A15A));
      expect(black.word, const Color(0xFF4A3A1C));
      expect(black.underline, const Color(0xFFE0B05B));
      expect(black.isDark, isTrue);

      expect(
        resolveReaderPalette(ReaderTheme.system, Brightness.light),
        ReaderPalette.paper,
      );
      expect(
        resolveReaderPalette(ReaderTheme.system, Brightness.dark),
        ReaderPalette.dark,
      );
    });
  });

  group('ReaderSettings migration and persistence', () {
    test('fresh install defaults to Paper when no keys are set', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(loadReaderSettings(prefs), const ReaderSettings());
      expect(loadReaderSettings(null), const ReaderSettings());
    });

    test('migrates explicit legacy inkandecho.theme when reader theme unset',
        () async {
      for (final (legacy, expected) in [
        ('light', ReaderTheme.paper),
        ('dark', ReaderTheme.dark),
        ('system', ReaderTheme.system),
        ('unknown-legacy', ReaderTheme.paper),
      ]) {
        SharedPreferences.setMockInitialValues({kLegacyAppThemePref: legacy});
        final prefs = await SharedPreferences.getInstance();
        final loaded = loadReaderSettings(prefs);
        expect(loaded.theme, expected, reason: 'legacy=$legacy');
        expect(loaded.font, ReaderFont.literata);
        expect(loaded.size, isNull);
        expect(loaded.lineSpacing, 1.5);
        expect(loaded.margins, ReaderMargins.normal);
        expect(loaded.indent, isTrue);
      }
    });

    test('explicit reader theme takes precedence over legacy theme', () async {
      for (final theme in ReaderTheme.values) {
        SharedPreferences.setMockInitialValues({
          kLegacyAppThemePref: 'dark',
          kReaderThemePref: theme.name,
        });
        final prefs = await SharedPreferences.getInstance();
        expect(loadReaderSettings(prefs).theme, theme);
      }
    });

    test('persists all fields and preserves legacy theme & book state keys',
        () async {
      SharedPreferences.setMockInitialValues({
        kLegacyAppThemePref: 'dark',
        'inkandecho.lastOpenedBookID': 'book-42',
        'inkandecho.hasCompletedOnboarding': true,
      });
      final prefs = await SharedPreferences.getInstance();

      const custom = ReaderSettings(
        theme: ReaderTheme.sepia,
        font: ReaderFont.atkinson,
        size: 22.0,
        lineSpacing: 1.7,
        margins: ReaderMargins.wide,
        justify: true,
        indent: false,
        scroll: true,
        dropCap: true,
      );

      await saveReaderSettings(prefs, custom);

      expect(loadReaderSettings(prefs), custom);
      expect(prefs.getString(kLegacyAppThemePref), 'dark');
      expect(prefs.getString('inkandecho.lastOpenedBookID'), 'book-42');
      expect(prefs.getBool('inkandecho.hasCompletedOnboarding'), isTrue);

      // Clearing explicit size removes kReaderSizePref and restores adaptive size.
      await saveReaderSettings(prefs, custom.copyWith(clearSize: true));
      expect(prefs.containsKey(kReaderSizePref), isFalse);
      final reloaded = loadReaderSettings(prefs);
      expect(reloaded.size, isNull);
      expect(reloaded.fontSize(compact: true), 18.0);
      expect(reloaded.fontSize(compact: false), 19.0);
    });

    test('clamps out-of-range size and snaps unknown line spacing / enums',
        () async {
      SharedPreferences.setMockInitialValues({
        kReaderThemePref: 'futureTheme',
        kReaderFontPref: 'newYork',
        kReaderSizePref: 99.0,
        kReaderLineSpacingPref: 1.65,
        kReaderMarginsPref: 'huge',
      });
      final prefs = await SharedPreferences.getInstance();
      final loaded = loadReaderSettings(prefs);

      expect(loaded.theme, ReaderTheme.paper);
      expect(loaded.font, ReaderFont.literata);
      expect(loaded.size, 32.0);
      expect(loaded.lineSpacing, 1.7);
      expect(loaded.margins, ReaderMargins.normal);
    });

    test('reads integer numeric preferences robustly via prefs.get', () async {
      SharedPreferences.setMockInitialValues({
        kReaderSizePref: 21,
        kReaderLineSpacingPref: 2,
      });
      final prefs = await SharedPreferences.getInstance();
      final loaded = loadReaderSettings(prefs);

      expect(loaded.size, 21.0);
      expect(loaded.lineSpacing, 2.0);
    });

    test('rapid updateReaderSettings calls serialize and persist the last selection',
        () async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final futures = <Future<void>>[];
      for (var size = 14.0; size <= 28.0; size += 1.0) {
        futures.add(
          updateReaderSettings(
            ReaderSettings(
              theme: size.round().isOdd ? ReaderTheme.sepia : ReaderTheme.dark,
              font: size >= 24 ? ReaderFont.atkinson : ReaderFont.sourceSerif,
              size: size,
              lineSpacing: size == 28.0 ? 2.0 : 1.2,
              margins: size == 28.0 ? ReaderMargins.wide : ReaderMargins.narrow,
              justify: size == 28.0,
              indent: size != 28.0,
              scroll: size == 28.0,
              dropCap: size == 28.0,
            ),
            prefs: prefs,
          ),
        );
      }
      await Future.wait(futures);

      const expectedFinal = ReaderSettings(
        theme: ReaderTheme.dark,
        font: ReaderFont.atkinson,
        size: 28.0,
        lineSpacing: 2.0,
        margins: ReaderMargins.wide,
        justify: true,
        indent: false,
        scroll: true,
        dropCap: true,
      );
      expect(activeReaderSettings.value, expectedFinal);
      expect(loadReaderSettings(prefs), expectedFinal);
    });
  });

  group('Bundled fonts and SIL OFL 1.1 licence registration', () {
    test('every bundled font face is a valid TrueType asset and loads via FontLoader',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      for (final font in ReaderFont.values) {
        expect(font.fontAssetPaths, isNotEmpty);
        final loader = FontLoader(font.family);
        for (final assetPath in font.fontAssetPaths) {
          final file = File(assetPath);
          expect(
            file.existsSync(),
            isTrue,
            reason: 'Missing bundled font file $assetPath',
          );
          final bytes = file.readAsBytesSync();
          expect(bytes.length, greaterThan(10000));
          // TrueType sfnt version 0x00010000 or OpenType CFF 'OTTO'.
          final isTtf =
              bytes[0] == 0x00 &&
              bytes[1] == 0x01 &&
              bytes[2] == 0x00 &&
              bytes[3] == 0x00;
          final isOtf =
              bytes[0] == 0x4F &&
              bytes[1] == 0x54 &&
              bytes[2] == 0x54 &&
              bytes[3] == 0x4F;
          expect(
            isTtf || isOtf,
            isTrue,
            reason: '$assetPath does not have a valid TTF/OTF header',
          );

          final bundledData = await rootBundle.load(assetPath);
          expect(bundledData.lengthInBytes, bytes.length);
          loader.addFont(Future.value(bundledData));
        }
        await loader.load();
      }
    });

    test('registerBundledFontLicenses registers all three OFL 1.1 entries once',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();

      registerBundledFontLicenses();
      registerBundledFontLicenses();
      expect(areBundledFontLicensesRegistered, isTrue);

      final entries = await LicenseRegistry.licenses.toList();
      for (final font in ReaderFont.values) {
        final matching = entries
            .where((e) => e.packages.contains(font.family))
            .toList();
        expect(
          matching.length,
          1,
          reason: 'Expected exactly 1 licence entry for ${font.family}',
        );
        final fullText = matching.single.paragraphs
            .map((p) => p.text)
            .join('\n');
        expect(fullText, contains('SIL Open Font License, Version 1.1'));
      }
    });
  });

  group('Main bootstrap and Aa settings sheet', () {
    testWidgets(
        'InkAndEchoApp bootstraps migrated reader settings and keeps UI font for chrome',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings();

      SharedPreferences.setMockInitialValues({
        kLegacyAppThemePref: 'dark',
        'inkandecho.hasCompletedOnboarding': true,
      });

      final store = LibraryStore(storage: _EmptyLibraryStorage());
      addTearDown(store.dispose);

      await tester.pumpWidget(InkAndEchoApp(store: store));
      await tester.pumpAndSettle();

      expect(activeReaderSettings.value.theme, ReaderTheme.dark);
      expect(activeReaderSettings.value.font, ReaderFont.literata);

      final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(materialApp.theme?.textTheme.bodyMedium?.fontFamily, isNot('Literata'));
      expect(
        materialApp.darkTheme?.textTheme.bodyMedium?.fontFamily,
        isNot('Literata'),
      );
    });

    testWidgets(
        'showReaderSettingsSheet updates activeReaderSettings and persists changes',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings();

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showReaderSettingsSheet(context),
                  child: const Text('Open Aa'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Aa'));
      await tester.pumpAndSettle();

      // Verify all themes, fonts, size, line spacing, margins, and layout toggles.
      for (final theme in ReaderTheme.values) {
        expect(find.text(theme.label), findsOneWidget);
      }
      expect(find.text('Literata'), findsOneWidget);
      expect(find.text('Source Serif'), findsOneWidget);
      expect(find.text('Atkinson'), findsOneWidget);
      expect(find.text('18 pt'), findsOneWidget);

      // Font cards and swatch/size previews use bundled reading faces; chrome
      // keeps the system UI font with no serif fallback.
      final literataText = tester.widget<Text>(find.text('Literata'));
      final sourceSerifText = tester.widget<Text>(find.text('Source Serif'));
      final atkinsonText = tester.widget<Text>(find.text('Atkinson'));
      final themeHeading = tester.widget<Text>(find.text('THEME'));
      final paperLabel = tester.widget<Text>(find.text('Paper'));
      final narrowLabel = tester.widget<Text>(find.text('Narrow'));
      final swatchPreview = tester.widget<Text>(
        find
            .descendant(
              of: find.byKey(const ValueKey<String>('reader_theme_swatch_paper')),
              matching: find.text('Aa'),
            )
            .first,
      );
      expect(literataText.style?.fontFamily, 'Literata');
      expect(literataText.style?.fontFamilyFallback, ReaderFont.literata.fallbackFamilies);
      expect(sourceSerifText.style?.fontFamily, 'Source Serif 4');
      expect(sourceSerifText.style?.fontFamilyFallback, ReaderFont.sourceSerif.fallbackFamilies);
      expect(atkinsonText.style?.fontFamily, 'Atkinson Hyperlegible Next');
      expect(atkinsonText.style?.fontFamilyFallback, ReaderFont.atkinson.fallbackFamilies);
      expect(swatchPreview.style?.fontFamily, 'Literata');
      expect(swatchPreview.style?.fontFamilyFallback, ReaderFont.literata.fallbackFamilies);
      expect(themeHeading.style?.fontFamily, isNull);
      expect(themeHeading.style?.fontFamilyFallback, isNull);
      expect(paperLabel.style?.fontFamily, isNull);
      expect(paperLabel.style?.fontFamilyFallback, isNull);
      expect(narrowLabel.style?.fontFamily, isNull);
      expect(narrowLabel.style?.fontFamilyFallback, isNull);

      // Default 1.0x mockup keeps Line spacing and Margins side-by-side.
      final spacingRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader_line_spacing_section')),
      );
      final marginsRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader_margins_section')),
      );
      expect(marginsRect.top, closeTo(spacingRect.top, 1.0));
      expect(marginsRect.left, greaterThan(spacingRect.right));

      // Change theme -> Sepia.
      await tester.tap(find.text('Sepia'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.theme, ReaderTheme.sepia);

      // Change font -> Source Serif 4.
      await tester.tap(find.text('Source Serif'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.font, ReaderFont.sourceSerif);

      // Increase size via '+' A button -> 19 pt.
      await tester.tap(find.bySemanticsLabel('Increase text size'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, 19.0);
      expect(find.text('19 pt'), findsOneWidget);

      // Change line spacing -> 1.7 and margins -> Wide.
      await tester.tap(find.text('1.7'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.lineSpacing, 1.7);

      await tester.tap(find.text('Wide'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.margins, ReaderMargins.wide);

      // Toggle layout switches.
      await tester.tap(find.text('Justify and hyphenate'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.justify, isTrue);

      await tester.tap(find.text('Indent paragraphs (book style)'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.indent, isFalse);

      await tester.tap(find.text('Scroll instead of pages'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.scroll, isTrue);

      await tester.ensureVisible(find.text('Drop cap at chapter openings'));
      await tester.tap(find.text('Drop cap at chapter openings'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.dropCap, isTrue);

      // Persisted state matches notifier.
      expect(loadReaderSettings(prefs), activeReaderSettings.value);
    });

    testWidgets(
        'showReaderSettingsSheet uses 19 pt on short desktop window (<600 height)',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings();

      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(900, 500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.windows,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showReaderSettingsSheet(context),
                child: const Text('Open Aa'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Aa'));
      await tester.pumpAndSettle();

      expect(find.text('19 pt'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Decrease text size'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, 18.0);
      expect(find.text('18 pt'), findsOneWidget);

      // Drag slider to preview and commit on change-end.
      final prefs = await SharedPreferences.getInstance();
      final slider = find.byType(Slider);
      await tester.drag(slider, const Offset(120, 0));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, greaterThan(18.0));
      expect(loadReaderSettings(prefs).size, activeReaderSettings.value.size);
    });

    testWidgets(
        'showReaderSettingsSheet resolves System theme and swatch from platform brightness, not app dark theme',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.system,
      );

      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(() {
        tester.platformDispatcher.clearPlatformBrightnessTestValue();
        tester.view.reset();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          darkTheme: buildTheme(Brightness.dark).copyWith(
            platform: TargetPlatform.android,
          ),
          themeMode: ThemeMode.dark,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showReaderSettingsSheet(context),
                child: const Text('Open Aa'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Aa'));
      await tester.pumpAndSettle();

      final lightSurface = tester.widget<Material>(
        find.byKey(const ValueKey<String>('reader_settings_sheet_surface')),
      );
      expect(lightSurface.color, ReaderPalette.paper.background);

      final lightSystemSwatch = tester.widget<Container>(
        find.byKey(const ValueKey<String>('reader_theme_swatch_system')),
      );
      final lightDecoration = lightSystemSwatch.decoration! as BoxDecoration;
      expect(lightDecoration.color, ReaderPalette.paper.background);

      // Flipping actual platform brightness to dark updates both sheet and
      // System swatch even when the app theme stays light.
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          darkTheme: buildTheme(Brightness.dark).copyWith(
            platform: TargetPlatform.android,
          ),
          themeMode: ThemeMode.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showReaderSettingsSheet(context),
                child: const Text('Open Aa'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final darkSurface = tester.widget<Material>(
        find.byKey(const ValueKey<String>('reader_settings_sheet_surface')),
      );
      expect(darkSurface.color, ReaderPalette.dark.background);

      final darkSystemSwatch = tester.widget<Container>(
        find.byKey(const ValueKey<String>('reader_theme_swatch_system')),
      );
      final darkDecoration = darkSystemSwatch.decoration! as BoxDecoration;
      expect(darkDecoration.color, ReaderPalette.dark.background);
    });

    testWidgets(
        'InkAndEchoApp fresh install defaults activeReaderSettings to Paper on onboarding route',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.black,
        font: ReaderFont.atkinson,
      );

      SharedPreferences.setMockInitialValues({});
      final store = LibraryStore(storage: _EmptyLibraryStorage());
      addTearDown(store.dispose);

      await tester.pumpWidget(InkAndEchoApp(store: store));
      await tester.pumpAndSettle();

      expect(activeReaderSettings.value, const ReaderSettings());
      expect(activeReaderSettings.value.theme, ReaderTheme.paper);
    });

    test('buildTheme keeps system UI font without legacy serif fallback', () {
      for (final brightness in Brightness.values) {
        final theme = buildTheme(brightness);
        expect(theme.appBarTheme.titleTextStyle?.fontFamily, isNull);
        expect(theme.appBarTheme.titleTextStyle?.fontFamilyFallback, isNull);
        expect(theme.textTheme.bodyMedium?.fontFamilyFallback, isNull);
        expect(theme.textTheme.bodyLarge?.fontFamilyFallback, isNull);
        expect(theme.textTheme.titleMedium?.fontFamilyFallback, isNull);
        expect(theme.textTheme.labelLarge?.fontFamilyFallback, isNull);
      }
    });

    testWidgets(
        'showReaderSettingsSheet scales and stacks segmented rows at large accessibility text sizes without FittedBox',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      activeReaderSettings.value = const ReaderSettings(
        font: ReaderFont.atkinson,
      );

      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final scale in [2.0, 2.5]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark).copyWith(
              platform: TargetPlatform.android,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(390, 844),
                textScaler: TextScaler.linear(scale),
              ),
              child: const Scaffold(
                body: ReaderSettingsSheet(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull, reason: 'scale=$scale');
        expect(find.byType(FittedBox), findsNothing, reason: 'scale=$scale');

        final spacingRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_line_spacing_section')),
        );
        final marginsRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_margins_section')),
        );
        expect(
          marginsRect.top,
          greaterThan(spacingRect.bottom - 1),
          reason: 'Line spacing and Margins should stack at scale=$scale',
        );

        // Selected reading face still previews inside Aa swatch and size buttons.
        final swatchPreview = tester.widget<Text>(
          find
              .descendant(
                of: find.byKey(
                  const ValueKey<String>('reader_theme_swatch_paper'),
                ),
                matching: find.text('Aa'),
              )
              .first,
        );
        expect(swatchPreview.style?.fontFamily, 'Atkinson Hyperlegible Next');
        expect(
          swatchPreview.style?.fontFamilyFallback,
          ReaderFont.atkinson.fallbackFamilies,
        );

        // Segment height grows past the 34 px default minimum instead of shrinking.
        final narrowHeight = tester.getSize(find.text('Narrow')).height;
        expect(
          narrowHeight,
          greaterThan(22.0),
          reason: 'Margins label should render at scaled size at scale=$scale',
        );
      }

      // Segmented controls remain interactive at 2.5x text scale.
      await tester.ensureVisible(find.text('1.7'));
      await tester.tap(find.text('1.7'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.lineSpacing, 1.7);

      await tester.ensureVisible(find.text('Wide'));
      await tester.tap(find.text('Wide'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.margins, ReaderMargins.wide);
    });
  });
}
