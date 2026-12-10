import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/main.dart' show InkAndEchoApp;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/custom_theme_editor.dart';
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

    test('ReaderPalette and resolveReaderPalette match shared fixture tokens and order',
        () {
      Color parseRgbaHex(String hex) {
        expect(
          RegExp(r'^[0-9A-Fa-f]{8}$').hasMatch(hex),
          isTrue,
          reason: 'Expected 8-digit RRGGBBAA hex, got "$hex"',
        );
        final r = int.parse(hex.substring(0, 2), radix: 16);
        final g = int.parse(hex.substring(2, 4), radix: 16);
        final b = int.parse(hex.substring(4, 6), radix: 16);
        final a = int.parse(hex.substring(6, 8), radix: 16);
        return Color.fromARGB(a, r, g, b);
      }

      String formatRgbaHex(Color color) {
        String byteHex(double component) =>
            (component * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0').toUpperCase();
        return '${byteHex(color.r)}${byteHex(color.g)}${byteHex(color.b)}${byteHex(color.a)}';
      }

      final fixtureFile = File(
        '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/reader-themes.json',
      );
      expect(
        fixtureFile.existsSync(),
        isTrue,
        reason: 'Missing shared fixture at ${fixtureFile.path}',
      );

      final fixture = jsonDecode(fixtureFile.readAsStringSync())
          as Map<String, dynamic>;
      final themes = (fixture['themes'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      final palettes = (fixture['palettes'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(key, value as Map<String, dynamic>),
      );

      expect(themes.length, 13);
      expect(ReaderTheme.values.length, themes.length);
      expect(
        ReaderTheme.values.map((t) => t.name).toList(),
        themes.map((t) => t['value'] as String).toList(),
      );
      expect(
        ReaderTheme.values.map((t) => t.label).toList(),
        themes.map((t) => t['label'] as String).toList(),
      );

      void expectPaletteMatches(
        ReaderPalette actual,
        Map<String, dynamic> expected,
        String contextLabel,
      ) {
        expect(
          formatRgbaHex(actual.background),
          expected['background'],
          reason: '$contextLabel background',
        );
        expect(
          actual.background,
          parseRgbaHex(expected['background'] as String),
          reason: '$contextLabel background color',
        );
        expect(
          formatRgbaHex(actual.ink),
          expected['ink'],
          reason: '$contextLabel ink',
        );
        expect(
          formatRgbaHex(actual.muted),
          expected['muted'],
          reason: '$contextLabel muted',
        );
        expect(
          formatRgbaHex(actual.line),
          expected['line'],
          reason: '$contextLabel line',
        );
        expect(
          formatRgbaHex(actual.accent),
          expected['accent'],
          reason: '$contextLabel accent',
        );
        expect(
          formatRgbaHex(actual.onAccent),
          expected['onAccent'],
          reason: '$contextLabel onAccent',
        );
        expect(
          actual.onAccent,
          actual.background,
          reason: '$contextLabel onAccent uses page color',
        );
        expect(
          formatRgbaHex(actual.chrome),
          expected['chrome'],
          reason: '$contextLabel chrome',
        );
        expect(
          formatRgbaHex(actual.word),
          expected['wordTint'],
          reason: '$contextLabel wordTint',
        );
        expect(
          formatRgbaHex(actual.wordInk),
          expected['wordInk'],
          reason: '$contextLabel wordInk',
        );
        if (expected['wordInk'] == expected['ink']) {
          expect(
            actual.wordInk,
            actual.ink,
            reason: '$contextLabel wordInk matches body ink',
          );
        }
        expect(
          readerContrastRatio(actual.wordInk, actual.word),
          greaterThanOrEqualTo(4.5),
          reason: '$contextLabel wordInk contrast on wordTint',
        );
        expect(
          readerContrastRatio(actual.word, actual.background),
          greaterThanOrEqualTo(1.25),
          reason: '$contextLabel wordTint contrast on page',
        );
        expect(
          formatRgbaHex(actual.underline),
          expected['sentenceUnderline'],
          reason: '$contextLabel sentenceUnderline',
        );
        expect(
          actual.isDark,
          expected['isDark'],
          reason: '$contextLabel isDark',
        );
      }

      for (var i = 0; i < themes.length; i++) {
        final theme = ReaderTheme.values[i];
        final entry = themes[i];
        final lightKey = entry['lightPalette'] as String;
        final darkKey = entry['darkPalette'] as String;

        expectPaletteMatches(
          resolveReaderPalette(theme, Brightness.light),
          palettes[lightKey]!,
          '${theme.name} (light)',
        );
        expectPaletteMatches(
          resolveReaderPalette(theme, Brightness.dark),
          palettes[darkKey]!,
          '${theme.name} (dark)',
        );
      }

      // System maps consistently to Paper in light mode and Dark in dark mode.
      expect(
        resolveReaderPalette(ReaderTheme.system, Brightness.light),
        ReaderPalette.paper,
      );
      expect(
        resolveReaderPalette(ReaderTheme.system, Brightness.dark),
        ReaderPalette.dark,
      );

      // Verify shared custom theme metadata, all 9 derivation examples, and
      // invalid storage rejection cases.
      final customSpec = fixture['custom'] as Map<String, dynamic>;
      expect(customSpec['storageKey'], kReaderCustomColorsPref);
      expect(
        customSpec['defaultStorage'],
        CustomReaderThemeColors.defaultColors.toStorageString(),
      );

      final examples = (customSpec['examples'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(examples.length, 11);
      for (final example in examples) {
        final name = example['name'] as String;
        final storage = example['storage'] as String;
        final parsed = CustomReaderThemeColors.tryParseRaw(storage);
        expect(parsed, isNotNull, reason: 'example "$name" raw parse');
        expect(parsed!.toStorageString(), storage, reason: 'example "$name" round-trip');
        expect(
          parsed.contrastStatus.name,
          example['status'],
          reason: 'example "$name" status',
        );
        expect(
          parsed.canSave,
          example['canSave'],
          reason: 'example "$name" canSave',
        );
        expect(
          CustomReaderThemeColors.formatRgbHex(parsed.fixedText),
          example['fixedText'],
          reason: 'example "$name" fixedText',
        );
        expect(
          CustomReaderThemeColors.tryParse(storage) != null,
          example['canSave'],
          reason: 'example "$name" persisted parse acceptance',
        );
        final derived = parsed.derivePalette();
        expectPaletteMatches(
          derived,
          example['palette'] as Map<String, dynamic>,
          'custom example "$name"',
        );
        // Verify chrome RGB preserves accent >= 4.5 and ink/muted readability
        // against the opaque chrome surface, including gray boundaries.
        final chromeOpaque = derived.chrome.withAlpha(0xFF);
        expect(
          readerContrastRatio(derived.accent, chromeOpaque),
          greaterThanOrEqualTo(4.5),
          reason: 'custom example "$name" accent on chrome',
        );
        final inkPageRatio = readerContrastRatio(derived.ink, derived.background);
        final mutedPageRatio =
            readerContrastRatio(derived.muted, derived.background);
        expect(
          readerContrastRatio(derived.ink, chromeOpaque),
          greaterThanOrEqualTo(inkPageRatio < 4.5 ? inkPageRatio : 4.5),
          reason: 'custom example "$name" ink on chrome',
        );
        expect(
          readerContrastRatio(derived.muted, chromeOpaque),
          greaterThanOrEqualTo(mutedPageRatio < 4.5 ? mutedPageRatio : 4.5),
          reason: 'custom example "$name" muted on chrome',
        );
      }

      final invalidStorage = (customSpec['invalidStorage'] as List<dynamic>)
          .cast<String>();
      expect(invalidStorage, isNotEmpty);
      for (final raw in invalidStorage) {
        expect(
          CustomReaderThemeColors.tryParse(raw),
          isNull,
          reason: 'invalidStorage "$raw" must be rejected',
        );
      }
    });

    test('all concrete ReaderPalette tokens meet WCAG contrast requirements',
        () {
      const newThemes = {
        ReaderTheme.sage,
        ReaderTheme.mist,
        ReaderTheme.blush,
        ReaderTheme.slate,
        ReaderTheme.midnight,
        ReaderTheme.amberNight,
      };

      for (final theme in ReaderTheme.values) {
        if (theme == ReaderTheme.system || theme == ReaderTheme.custom) {
          continue;
        }
        final palette = resolveReaderPalette(theme, Brightness.light);

        // Body ink on page >= 4.5:1 (WCAG AA).
        expect(
          readerContrastRatio(palette.ink, palette.background),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.name} body ink on page',
        );

        // Actual rendered Flutter word ink (body ink) on word tint >= 4.5:1.
        expect(palette.wordInk, palette.ink, reason: '${theme.name} wordInk');
        expect(
          readerContrastRatio(palette.ink, palette.word),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.name} body ink on word tint',
        );

        // Secondary/muted text on page >= 4.5:1.
        expect(
          readerContrastRatio(palette.muted, palette.background),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.name} muted ink on page',
        );

        // Accent button foreground (page color) on accent >= 4.5:1.
        expect(
          readerContrastRatio(palette.onAccent, palette.accent),
          greaterThanOrEqualTo(4.5),
          reason: '${theme.name} onAccent on accent',
        );

        // Sentence underline on page >= 3.0:1.
        expect(
          readerContrastRatio(palette.underline, palette.background),
          greaterThanOrEqualTo(3.0),
          reason: '${theme.name} sentence underline on page',
        );

        // Word tint stands visibly apart from the page surface.
        expect(
          readerContrastRatio(palette.word, palette.background),
          greaterThanOrEqualTo(newThemes.contains(theme) ? 1.50 : 1.25),
          reason: '${theme.name} word tint on page',
        );
      }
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

    test('persists and reloads all 13 reader theme identifiers and custom colors',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      const expectedIdentifiers = [
        'paper',
        'white',
        'sepia',
        'sage',
        'mist',
        'blush',
        'slate',
        'midnight',
        'amberNight',
        'dark',
        'black',
        'system',
        'custom',
      ];
      expect(
        ReaderTheme.values.map((t) => t.name).toList(),
        expectedIdentifiers,
      );

      for (final theme in ReaderTheme.values) {
        final saved = ReaderSettings(theme: theme);
        await saveReaderSettings(prefs, saved);
        expect(prefs.getString(kReaderThemePref), theme.name);
        expect(loadReaderSettings(prefs).theme, theme);
      }

      // Custom colors persist uppercase ASCII hex, survive switching to a
      // built-in theme, and accept lowercase hex on read.
      const customWithAccent = CustomReaderThemeColors(
        page: Color(0xFFF0F6FB),
        text: Color(0xFF1D3046),
        accent: Color(0xFF31728A),
      );
      await saveReaderSettings(
        prefs,
        const ReaderSettings(
          theme: ReaderTheme.custom,
          customColors: customWithAccent,
        ),
      );
      expect(
        prefs.getString(kReaderCustomColorsPref),
        'F0F6FB:1D3046:31728A',
      );
      final loadedCustom = loadReaderSettings(prefs);
      expect(loadedCustom.customColors, customWithAccent);
      expect(loadedCustom.hasSavedCustomColors, isTrue);

      // Switching to a built-in theme retains saved custom colors.
      await saveReaderSettings(
        prefs,
        const ReaderSettings(
          theme: ReaderTheme.sage,
          customColors: customWithAccent,
        ),
      );
      expect(prefs.getString(kReaderThemePref), 'sage');
      expect(
        prefs.getString(kReaderCustomColorsPref),
        'F0F6FB:1D3046:31728A',
      );
      final afterSwitch = loadReaderSettings(prefs);
      expect(afterSwitch.theme, ReaderTheme.sage);
      expect(afterSwitch.customColors, customWithAccent);
      expect(afterSwitch.hasSavedCustomColors, isTrue);

      // Applying default Parchment colours persists hex storage without adding
      // any new preference key and survives switching to a built-in theme.
      SharedPreferences.setMockInitialValues({});
      final defaultCustomPrefs = await SharedPreferences.getInstance();
      final fresh = loadReaderSettings(defaultCustomPrefs);
      expect(fresh.hasSavedCustomColors, isFalse);
      await saveReaderSettings(
        defaultCustomPrefs,
        fresh.copyWith(
          theme: ReaderTheme.custom,
          customColors: CustomReaderThemeColors.defaultColors,
        ),
      );
      expect(defaultCustomPrefs.getString(kReaderCustomColorsPref), 'F4EFE6:1F1A14');
      expect(
        defaultCustomPrefs.getKeys(),
        everyElement(
          isIn(const {
            kReaderThemePref,
            kReaderCustomColorsPref,
            kReaderFontPref,
            kReaderSizePref,
            kReaderLineSpacingPref,
            kReaderMarginsPref,
            kReaderTwoPagesPref,
            kReaderJustifyPref,
            kReaderIndentPref,
            kReaderScrollPref,
            kReaderDropCapPref,
          }),
        ),
      );
      await saveReaderSettings(
        defaultCustomPrefs,
        loadReaderSettings(defaultCustomPrefs).copyWith(theme: ReaderTheme.sage),
      );
      expect(loadReaderSettings(defaultCustomPrefs).hasSavedCustomColors, isTrue);

      // Lowercase hex reads cleanly; invalid or < 3:1 stored strings fall back
      // to default F4EFE6:1F1A14 and remain unset even after saving other prefs.
      SharedPreferences.setMockInitialValues({
        kReaderThemePref: 'custom',
        kReaderCustomColorsPref: '18283c:dce7f5',
      });
      final lowerPrefs = await SharedPreferences.getInstance();
      final lowerLoaded = loadReaderSettings(lowerPrefs);
      expect(lowerLoaded.theme, ReaderTheme.custom);
      expect(lowerLoaded.hasSavedCustomColors, isTrue);
      expect(lowerLoaded.customColors.toStorageString(), '18283C:DCE7F5');

      for (final invalid in const ['', 'FFFFFF', 'FFFFFF:FFFFFF', '#F4EFE6:1F1A14']) {
        SharedPreferences.setMockInitialValues({
          kReaderThemePref: 'custom',
          kReaderCustomColorsPref: invalid,
        });
        final badPrefs = await SharedPreferences.getInstance();
        final badLoaded = loadReaderSettings(badPrefs);
        expect(
          badLoaded.customColors,
          CustomReaderThemeColors.defaultColors,
          reason: 'invalid customColors "$invalid"',
        );
        expect(
          badLoaded.hasSavedCustomColors,
          isFalse,
          reason: 'invalid customColors "$invalid" must be treated as unset',
        );
        await saveReaderSettings(
          badPrefs,
          badLoaded.copyWith(theme: ReaderTheme.sepia),
        );
        expect(loadReaderSettings(badPrefs).hasSavedCustomColors, isFalse);
      }

      // Unknown stored reader theme falls back to Paper even if legacy theme
      // is dark.
      for (final unknown in const ['futureTheme', 'Paper', 'amber_night', '']) {
        SharedPreferences.setMockInitialValues({
          kLegacyAppThemePref: 'dark',
          kReaderThemePref: unknown,
        });
        final unknownPrefs = await SharedPreferences.getInstance();
        expect(
          loadReaderSettings(unknownPrefs).theme,
          ReaderTheme.paper,
          reason: 'unknown="$unknown"',
        );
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
        'showReaderSettingsSheet updates activeReaderSettings and persists changes across Themes, Text, and Layout tabs',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
      });
      activeReaderSettings.value = const ReaderSettings();
      activeReaderSettingsTab.value = ReaderSettingsTab.themes;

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

      // Header shows Reading settings, 18 pt readout, A-/A+ stepper, and Close.
      expect(find.text('Reading settings'), findsOneWidget);
      expect(find.text('18 pt'), findsOneWidget);
      expect(find.byTooltip('Close'), findsOneWidget);

      // Tabs appear in exact order: Themes, Text, Layout, starting on Themes.
      final themesTab = find.byKey(
        const ValueKey<String>('reader_settings_tab_themes'),
      );
      final textTab = find.byKey(
        const ValueKey<String>('reader_settings_tab_text'),
      );
      final layoutTab = find.byKey(
        const ValueKey<String>('reader_settings_tab_layout'),
      );
      expect(
        tester.getTopLeft(textTab).dx,
        greaterThan(tester.getTopLeft(themesTab).dx),
      );
      expect(
        tester.getTopLeft(layoutTab).dx,
        greaterThan(tester.getTopLeft(textTab).dx),
      );

      // Themes tab shows all 12 named presets plus Custom row.
      for (final theme in ReaderTheme.values) {
        expect(find.text(theme.label), findsOneWidget);
      }

      // Swatch previews use bundled reading faces; chrome labels keep system UI font.
      final paperLabel = tester.widget<Text>(find.text('Parchment'));
      final swatchPreview = tester.widget<Text>(
        find
            .descendant(
              of: find.byKey(const ValueKey<String>('reader_theme_swatch_paper')),
              matching: find.text('Aa'),
            )
            .first,
      );
      expect(swatchPreview.style?.fontFamily, 'Literata');
      expect(
        swatchPreview.style?.fontFamilyFallback,
        ReaderFont.literata.fallbackFamilies,
      );
      expect(paperLabel.style?.fontFamily, isNull);
      expect(paperLabel.style?.fontFamilyFallback, isNull);

      // Change theme -> Deep Sepia.
      await tester.tap(find.text('Deep Sepia'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.theme, ReaderTheme.sepia);

      // Increase size via header A+ stepper -> 19 pt.
      await tester.tap(find.byKey(const ValueKey<String>('reader_size_increase_button')));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, 19.0);
      expect(find.text('19 pt'), findsOneWidget);

      // Switch to Text tab -> verify bundled font cards and Line spacing.
      await tester.tap(textTab);
      await tester.pumpAndSettle();
      await flushReaderSettingsTabSaves();
      expect(activeReaderSettingsTab.value, ReaderSettingsTab.text);
      expect(prefs.getString(kReaderSettingsTabPref), 'text');

      final literataText = tester.widget<Text>(find.text('Literata'));
      final sourceSerifText = tester.widget<Text>(find.text('Source Serif 4'));
      final atkinsonText = tester.widget<Text>(
        find.text('Atkinson Hyperlegible Next'),
      );
      expect(literataText.style?.fontFamily, 'Literata');
      expect(literataText.style?.fontFamilyFallback, ReaderFont.literata.fallbackFamilies);
      expect(sourceSerifText.style?.fontFamily, 'Source Serif 4');
      expect(sourceSerifText.style?.fontFamilyFallback, ReaderFont.sourceSerif.fallbackFamilies);
      expect(atkinsonText.style?.fontFamily, 'Atkinson Hyperlegible Next');
      expect(atkinsonText.style?.fontFamilyFallback, ReaderFont.atkinson.fallbackFamilies);

      // Change font -> Source Serif 4 and line spacing -> 1.7.
      await tester.tap(find.text('Source Serif 4'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.font, ReaderFont.sourceSerif);

      await tester.tap(find.text('1.7'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.lineSpacing, 1.7);

      // Switch to Layout tab -> verify Margins + 4 toggles in exact spec order.
      await tester.tap(layoutTab);
      await tester.pumpAndSettle();
      await flushReaderSettingsTabSaves();
      expect(activeReaderSettingsTab.value, ReaderSettingsTab.layout);
      expect(prefs.getString(kReaderSettingsTabPref), 'layout');

      final narrowLabel = tester.widget<Text>(find.text('Narrow'));
      expect(narrowLabel.style?.fontFamily, isNull);
      expect(narrowLabel.style?.fontFamilyFallback, isNull);

      final justifyTop = tester.getTopLeft(find.text('Justify and hyphenate')).dy;
      final indentTop = tester.getTopLeft(find.text('Indent paragraphs')).dy;
      final dropCapTop =
          tester.getTopLeft(find.text('Drop caps at chapter openings')).dy;
      final scrollTop =
          tester.getTopLeft(find.text('Scroll instead of pages')).dy;
      expect(indentTop, greaterThan(justifyTop));
      expect(dropCapTop, greaterThan(indentTop));
      expect(scrollTop, greaterThan(dropCapTop));

      await tester.tap(find.text('Wide'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.margins, ReaderMargins.wide);

      await tester.tap(find.text('Justify and hyphenate'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.justify, isTrue);

      await tester.tap(find.text('Indent paragraphs'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.indent, isFalse);

      await tester.tap(find.text('Drop caps at chapter openings'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.dropCap, isTrue);

      await tester.tap(find.text('Scroll instead of pages'));
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.scroll, isTrue);

      await flushReaderSettingsSaves();
      // Persisted state matches notifier.
      expect(loadReaderSettings(prefs), activeReaderSettings.value);
    });

    testWidgets(
        'showReaderSettingsSheet uses 19 pt on short desktop window (<600 height) as top-right popover with bounded size stepper',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
      });
      activeReaderSettings.value = const ReaderSettings();
      activeReaderSettingsTab.value = ReaderSettingsTab.themes;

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

      // Desktop uses top-right popover keeping the left book viewport clear.
      final popoverRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader_settings_popover_container')),
      );
      expect(popoverRect.right, greaterThan(850));
      expect(popoverRect.left, greaterThan(450));

      expect(find.text('19 pt'), findsOneWidget);
      final decreaseBtn = find.byKey(
        const ValueKey<String>('reader_size_decrease_button'),
      );
      final increaseBtn = find.byKey(
        const ValueKey<String>('reader_size_increase_button'),
      );
      await tester.tap(decreaseBtn);
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();
      expect(activeReaderSettings.value.size, 18.0);
      expect(find.text('18 pt'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(loadReaderSettings(prefs).size, 18.0);

      // Stepper clamps at min (14 pt) and max (32 pt).
      activeReaderSettings.value = const ReaderSettings(
        size: ReaderSettings.minFontSize,
      );
      await tester.pumpAndSettle();
      expect(find.text('14 pt'), findsOneWidget);
      await tester.tap(decreaseBtn);
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, ReaderSettings.minFontSize);

      activeReaderSettings.value = const ReaderSettings(
        size: ReaderSettings.maxFontSize,
      );
      await tester.pumpAndSettle();
      expect(find.text('32 pt'), findsOneWidget);
      await tester.tap(increaseBtn);
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.size, ReaderSettings.maxFontSize);

      // Close button dismisses cleanly.
      await tester.tap(
        find.byKey(const ValueKey<String>('reader_settings_close_button')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSettingsSheet), findsNothing);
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
        'showReaderSettingsSheet scales and remains reachable across all three tabs up to 3.0x text scale without FittedBox',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
      });
      activeReaderSettings.value = const ReaderSettings(
        font: ReaderFont.atkinson,
      );
      activeReaderSettingsTab.value = ReaderSettingsTab.themes;

      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      for (final scale in [2.0, 2.5, 3.0]) {
        activeReaderSettingsTab.value = ReaderSettingsTab.themes;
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

        expect(tester.takeException(), isNull, reason: 'Themes scale=$scale');
        expect(find.byType(FittedBox), findsNothing, reason: 'scale=$scale');

        // Selected reading face still previews inside Aa swatch.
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

        // Switch to Text tab and verify line spacing reaches and scales cleanly.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_settings_tab_text')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Text scale=$scale');
        expect(find.byType(FittedBox), findsNothing, reason: 'Text scale=$scale');

        await tester.ensureVisible(find.text('1.7'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('1.7'));
        await tester.pumpAndSettle();
        expect(activeReaderSettings.value.lineSpacing, 1.7);

        // Switch to Layout tab and verify margins + final toggle are reachable.
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_settings_tab_layout')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Layout scale=$scale');

        final narrowHeight = tester.getSize(find.text('Narrow')).height;
        expect(
          narrowHeight,
          greaterThan(22.0),
          reason: 'Margins label should render at scaled size at scale=$scale',
        );

        await tester.ensureVisible(find.text('Wide'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Wide'));
        await tester.pumpAndSettle();
        expect(activeReaderSettings.value.margins, ReaderMargins.wide);

        await tester.ensureVisible(find.text('Scroll instead of pages'));
        await tester.pumpAndSettle();
        expect(find.text('Scroll instead of pages'), findsOneWidget);
      }
      await flushReaderSettingsTabSaves();
      await flushReaderSettingsSaves();
    });

    testWidgets(
        'Aa sheet mounts, wraps cleanly with single-line words, exposes semantics, and selects 12 presets plus Custom',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      addTearDown(() {
        tester.platformDispatcher.clearPlatformBrightnessTestValue();
        tester.view.reset();
      });

      void expectEveryWordOnSingleLine(
        WidgetTester tester,
        Finder labelFinder,
        String label,
        String contextLabel,
      ) {
        final renderParagraph = tester.renderObject<RenderParagraph>(labelFinder);
        var offset = 0;
        for (final word in label.split(' ')) {
          final start = label.indexOf(word, offset);
          final end = start + word.length;
          offset = end;
          final boxes = renderParagraph.getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: end),
          );
          expect(boxes, isNotEmpty, reason: '$contextLabel "$word"');
          final firstTop = boxes.first.top;
          for (final box in boxes) {
            expect(
              (box.top - firstTop).abs(),
              lessThan(2.0),
              reason: '$contextLabel word "$word" wrapped across lines',
            );
          }
        }
      }

      final scenarios = [
        (width: 320.0, scale: 1.0, bold: false),
        (width: 360.0, scale: 1.0, bold: true),
        (width: 390.0, scale: 1.0, bold: false),
        (width: 390.0, scale: 2.0, bold: true),
        (width: 390.0, scale: 2.5, bold: false),
      ];

      final semanticsHandle = tester.ensureSemantics();
      try {
        for (final s in scenarios) {
        tester.view.physicalSize = Size(s.width, 844);
        tester.view.devicePixelRatio = 1.0;
        activeReaderSettings.value = const ReaderSettings();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(s.width, 844),
                textScaler: TextScaler.linear(s.scale),
                boldText: s.bold,
              ),
              child: Scaffold(
                body: ReaderSettingsSheet(prefs: prefs),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ctx = 'w=${s.width} scale=${s.scale} bold=${s.bold}';
        expect(tester.takeException(), isNull, reason: ctx);
        expect(find.byType(FittedBox), findsNothing, reason: ctx);

        final gridRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_theme_swatch_grid')),
        );
        final rowTops = <double>{};
        Rect? previousRect;

        for (final theme in ReaderTheme.values) {
          final buttonFinder = find.byKey(
            ValueKey<String>('reader_theme_button_${theme.name}'),
          );
          final labelFinder = find.text(theme.label);

          expect(buttonFinder, findsOneWidget, reason: '${theme.name} $ctx');
          expect(labelFinder, findsOneWidget, reason: '${theme.name} $ctx');
          final semanticsFinder = find.bySemanticsLabel('${theme.label} theme');
          expect(semanticsFinder, findsOneWidget, reason: '${theme.name} $ctx');

          final semData = tester.getSemantics(semanticsFinder).getSemanticsData();
          expect(
            semData.flagsCollection.isButton,
            isTrue,
            reason: '${theme.name} button semantics $ctx',
          );
          expect(
            semData.hasAction(SemanticsAction.tap),
            isTrue,
            reason: '${theme.name} tap action $ctx',
          );
          expect(
            semData.flagsCollection.isSelected == Tristate.isTrue,
            theme == ReaderTheme.paper,
            reason: '${theme.name} initial selected state $ctx',
          );

          final labelWidget = tester.widget<Text>(labelFinder);
          expect(labelWidget.overflow, isNull, reason: '${theme.name} no truncation');
          expect(labelWidget.maxLines, isNull, reason: '${theme.name} complete label');
          expectEveryWordOnSingleLine(
            tester,
            labelFinder,
            theme.label,
            '${theme.name} $ctx',
          );

          final rect = tester.getRect(buttonFinder);
          expect(
            rect.width,
            greaterThanOrEqualTo(48.0),
            reason: '${theme.name} touch width $ctx',
          );
          expect(
            rect.height,
            greaterThanOrEqualTo(48.0),
            reason: '${theme.name} touch height $ctx',
          );
          expect(
            rect.left,
            greaterThanOrEqualTo(gridRect.left - 0.5),
            reason: '${theme.name} inside grid left $ctx',
          );
          expect(
            rect.right,
            lessThanOrEqualTo(gridRect.right + 0.5),
            reason: '${theme.name} inside grid right $ctx',
          );

          // Picker order flows left-to-right, top-to-bottom.
          if (previousRect != null) {
            final sameRow = (rect.top - previousRect.top).abs() < 4.0;
            if (sameRow) {
              expect(
                rect.left,
                greaterThan(previousRect.right - 0.5),
                reason: '${theme.name} order on row $ctx',
              );
            } else {
              expect(
                rect.top,
                greaterThan(previousRect.top),
                reason: '${theme.name} wrapped below previous row $ctx',
              );
            }
          }
          previousRect = rect;
          rowTops.add(rect.top.roundToDouble());
        }

        expect(rowTops.length, greaterThanOrEqualTo(3), reason: ctx);
      }

      // Exercise selecting all 12 built-in preset buttons at phone width and
      // 2.5x text scale, verifying selected semantics, state, surface, and
      // persistence.
      for (final scale in const [1.0, 2.5]) {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        activeReaderSettings.value = const ReaderSettings(
          theme: ReaderTheme.system,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(390, 844),
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(
                body: ReaderSettingsSheet(prefs: prefs),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final theme in ReaderTheme.values) {
          if (theme == ReaderTheme.custom) continue;
          final buttonFinder = find.byKey(
            ValueKey<String>('reader_theme_button_${theme.name}'),
          );
          await tester.ensureVisible(buttonFinder);
          await tester.pumpAndSettle();
          await tester.tap(buttonFinder);
          await tester.pumpAndSettle();
          await flushReaderSettingsSaves();

          expect(
            activeReaderSettings.value.theme,
            theme,
            reason: 'active theme ${theme.name} scale=$scale',
          );
          expect(
            prefs.getString(kReaderThemePref),
            theme.name,
            reason: 'persisted theme ${theme.name} scale=$scale',
          );
          final semData = tester
              .getSemantics(find.bySemanticsLabel('${theme.label} theme'))
              .getSemanticsData();
          expect(
            semData.flagsCollection.isSelected == Tristate.isTrue,
            isTrue,
            reason: '${theme.name} selected semantics scale=$scale',
          );
          final surface = tester.widget<Material>(
            find.byKey(const ValueKey<String>('reader_settings_sheet_surface')),
          );
          expect(
            surface.color,
            resolveReaderPalette(theme, Brightness.light).background,
            reason: 'sheet surface ${theme.name} scale=$scale',
          );
        }
      }

      // Verify the 12 named presets stay in a 4-column x 3-row grid at normal
      // phone/popover widths, with the full-width Custom row separated below.
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.linux,
          ),
          home: const MediaQuery(
            data: MediaQueryData(
              size: Size(900, 700),
              textScaler: TextScaler.linear(0.55),
            ),
            child: Scaffold(
              body: ReaderSettingsSheet(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final desktopRowTops = <double>{};
      for (final theme in kNamedReaderThemePresets) {
        final rect = tester.getRect(
          find.byKey(ValueKey<String>('reader_theme_button_${theme.name}')),
        );
        desktopRowTops.add(rect.top.roundToDouble());
      }
      expect(
        desktopRowTops.length,
        3,
        reason: '12 named presets should sit in a 4-column x 3-row grid',
      );
      final customRowRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader_theme_custom_row')),
      );
      expect(
        customRowRect.top,
        greaterThan(desktopRowTops.reduce((a, b) => a > b ? a : b)),
      );
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets(
        'Custom row opens editor when unset, applies saved palette on tap, and opens editor via Edit while keeping Themes tab',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
      });
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.sage,
      );
      activeReaderSettingsTab.value = ReaderSettingsTab.themes;

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Color? queuedPick;
      Future<Color?> fakePicker(
        BuildContext context, {
        required String title,
        required Color initialColor,
        required ReaderPalette sheetPalette,
      }) async => queuedPick;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: Scaffold(
            body: ReaderSettingsSheet(
              prefs: prefs,
              colorPicker: fakePicker,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Before first save, Custom swatch shows palette icon in active theme
      // page/ink instead of placeholder Parchment Aa.
      final customSwatch = find.byKey(
        const ValueKey<String>('reader_theme_swatch_custom'),
      );
      expect(
        find.descendant(
          of: customSwatch,
          matching: find.byIcon(Icons.palette_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: customSwatch, matching: find.text('Aa')),
        findsNothing,
      );
      expect(
        (tester.widget<Container>(customSwatch).decoration! as BoxDecoration)
            .color,
        ReaderPalette.sage.background,
      );
      expect(
        tester
            .widget<Icon>(
              find.descendant(
                of: customSwatch,
                matching: find.byIcon(Icons.palette_outlined),
              ),
            )
            .color,
        ReaderPalette.sage.ink,
      );

      // Unset Custom row hides Edit action until a palette has been saved.
      expect(
        find.byKey(const ValueKey<String>('reader_theme_custom_edit_button')),
        findsNothing,
      );

      // Tap Custom -> opens editor; Cancel leaves Sage intact and swatch unset.
      final customButton = find.byKey(
        const ValueKey<String>('reader_theme_button_custom'),
      );
      await tester.ensureVisible(customButton);
      await tester.tap(customButton);
      await tester.pumpAndSettle();
      expect(find.byType(CustomThemeEditorSheet), findsOneWidget);

      final cancelStartFromMidnight = find.byKey(
        const ValueKey<String>('custom_theme_start_from_midnight'),
      );
      await tester.ensureVisible(cancelStartFromMidnight);
      await tester.tap(cancelStartFromMidnight);
      await tester.pumpAndSettle();
      final cancelBtn = find.byKey(const ValueKey<String>('custom_theme_cancel'));
      await tester.ensureVisible(cancelBtn);
      await tester.tap(cancelBtn);
      await tester.pumpAndSettle();
      expect(find.byType(CustomThemeEditorSheet), findsNothing);
      expect(activeReaderSettings.value.theme, ReaderTheme.sage);
      expect(activeReaderSettings.value.hasSavedCustomColors, isFalse);
      expect(
        activeReaderSettings.value.customColors,
        CustomReaderThemeColors.defaultColors,
      );
      expect(prefs.getString(kReaderCustomColorsPref), isNull);
      expect(
        find.descendant(
          of: customSwatch,
          matching: find.byIcon(Icons.palette_outlined),
        ),
        findsOneWidget,
      );

      // Tap Custom again -> Start from Midnight Blue (copies page, text, and
      // accent override) -> Apply switches to Custom, updates swatch sample,
      // and persists colors.
      await tester.ensureVisible(customButton);
      await tester.tap(customButton);
      await tester.pumpAndSettle();

      final startFromMidnight = find.byKey(
        const ValueKey<String>('custom_theme_start_from_midnight'),
      );
      await tester.ensureVisible(startFromMidnight);
      await tester.tap(startFromMidnight);
      await tester.pumpAndSettle();
      expect(find.text('#14243E'), findsWidgets);
      expect(find.text('#DEEBFA'), findsOneWidget);
      expect(find.text('Custom · #EBC177'), findsOneWidget);

      // Clear accent override back to Automatic.
      final autoBtn = find.byKey(
        const ValueKey<String>('custom_theme_accent_auto'),
      );
      await tester.ensureVisible(autoBtn);
      await tester.tap(autoBtn);
      await tester.pumpAndSettle();
      expect(find.textContaining('Automatic · #'), findsOneWidget);

      final applyBtn = find.byKey(const ValueKey<String>('custom_theme_apply'));
      await tester.ensureVisible(applyBtn);
      await tester.tap(applyBtn);
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();

      expect(activeReaderSettings.value.theme, ReaderTheme.custom);
      expect(activeReaderSettings.value.hasSavedCustomColors, isTrue);
      expect(
        activeReaderSettings.value.customColors.toStorageString(),
        '14243E:DEEBFA',
      );
      expect(prefs.getString(kReaderCustomColorsPref), '14243E:DEEBFA');
      expect(prefs.getString(kReaderThemePref), 'custom');
      expect(
        find.descendant(
          of: customSwatch,
          matching: find.byIcon(Icons.palette_outlined),
        ),
        findsNothing,
      );
      expect(
        (tester.widget<Container>(customSwatch).decoration! as BoxDecoration)
            .color,
        const Color(0xFF14243E),
      );
      expect(
        tester
            .widget<Text>(
              find.descendant(of: customSwatch, matching: find.text('Aa')),
            )
            .style
            ?.color,
        const Color(0xFFDEEBFA),
      );

      // Once saved, switching away to another preset and tapping the Custom row
      // applies the saved Custom palette directly without opening the editor.
      await tester.tap(
        find.byKey(const ValueKey<String>('reader_theme_button_sage')),
      );
      await tester.pumpAndSettle();
      expect(activeReaderSettings.value.theme, ReaderTheme.sage);

      await tester.ensureVisible(customButton);
      await tester.tap(customButton);
      await tester.pumpAndSettle();
      expect(find.byType(CustomThemeEditorSheet), findsNothing);
      expect(activeReaderSettings.value.theme, ReaderTheme.custom);

      // Tapping Edit opens the editor to refine the saved draft while keeping
      // Themes as the active tab before and after editing.
      final editBtn = find.byKey(
        const ValueKey<String>('reader_theme_custom_edit_button'),
      );
      expect(editBtn, findsOneWidget);
      queuedPick = const Color(0xFF31728A);
      await tester.ensureVisible(editBtn);
      await tester.tap(editBtn);
      await tester.pumpAndSettle();
      expect(find.byType(CustomThemeEditorSheet), findsOneWidget);
      expect(activeReaderSettingsTab.value, ReaderSettingsTab.themes);

      final pickAccent = find.byKey(
        const ValueKey<String>('custom_theme_pick_accent'),
      );
      await tester.ensureVisible(pickAccent);
      await tester.tap(pickAccent);
      await tester.pumpAndSettle();
      final secondApplyBtn = find.byKey(
        const ValueKey<String>('custom_theme_apply'),
      );
      await tester.ensureVisible(secondApplyBtn);
      await tester.tap(secondApplyBtn);
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();

      expect(activeReaderSettingsTab.value, ReaderSettingsTab.themes);
      expect(
        prefs.getString(kReaderCustomColorsPref),
        '14243E:DEEBFA:31728A',
      );
    });

    testWidgets(
        'Aa remembered tab persists across close/reopen/bootstrap, keeps one stable phone sheet height, dismisses on tap above sheet, and fits with real safe-area insets',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
        tester.view.reset();
      });

      // Unknown or absent persisted tab defaults to Themes.
      SharedPreferences.setMockInitialValues({});
      var prefs = await SharedPreferences.getInstance();
      expect(loadReaderSettingsTab(prefs), ReaderSettingsTab.themes);

      SharedPreferences.setMockInitialValues({
        kReaderSettingsTabPref: 'unknown_future_tab',
      });
      prefs = await SharedPreferences.getInstance();
      expect(loadReaderSettingsTab(prefs), ReaderSettingsTab.themes);

      // Fresh phone launch opens on Themes and fits every tab at 1.0x scale
      // without scrolling on 390x844 with real view-level safe-area insets
      // (inherited by modal routes above home).
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      activeReaderSettings.value = const ReaderSettings();
      activeReaderSettingsTab.value = loadReaderSettingsTab(prefs);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 54, bottom: 34);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showReaderSettingsSheet(
                    context,
                    prefs: prefs,
                  ),
                  child: const Text('Open Aa'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Aa'));
      await tester.pumpAndSettle();

      // Verify all three tabs fit without vertical scroll AND keep one stable
      // sheet height & pinned tab-strip Y coordinate across switches.
      Rect? firstSheetRect;
      Rect? firstTabStripRect;
      for (final tab in ReaderSettingsTab.values) {
        await tester.tap(
          find.byKey(ValueKey<String>('reader_settings_tab_${tab.name}')),
        );
        await tester.pumpAndSettle();

        final sheetRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_settings_sheet_surface')),
        );
        final tabStripRect = tester.getRect(
          find.byKey(const ValueKey<String>('reader_settings_tab_strip')),
        );
        firstSheetRect ??= sheetRect;
        firstTabStripRect ??= tabStripRect;
        expect(
          sheetRect.top,
          closeTo(firstSheetRect.top, 0.5),
          reason: '${tab.label} tab must keep stable phone sheet top',
        );
        expect(
          sheetRect.height,
          closeTo(firstSheetRect.height, 0.5),
          reason: '${tab.label} tab must keep stable phone sheet height',
        );
        expect(
          tabStripRect.top,
          closeTo(firstTabStripRect.top, 0.5),
          reason: '${tab.label} tab strip must stay pinned without jumping',
        );

        final scrollState = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('reader_settings_tab_body_scroll'),
            ),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          scrollState.position.maxScrollExtent,
          0.0,
          reason: '${tab.label} tab should fit 390x844 phone with safe insets without scrolling',
        );
      }

      // Tapping the book region above the phone sheet dismisses the modal cleanly.
      expect(firstSheetRect!.top, greaterThan(150.0));
      await tester.tapAt(const Offset(195, 100));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSettingsSheet), findsNothing);

      // Leave on Layout persisted, then boot a fresh InkAndEchoApp to verify
      // real bootstrap restoration of kReaderSettingsTabPref.
      await flushReaderSettingsTabSaves();
      expect(prefs.getString(kReaderSettingsTabPref), 'layout');

      activeReaderSettingsTab.value = ReaderSettingsTab.themes;
      final store = LibraryStore(storage: _EmptyLibraryStorage());
      addTearDown(store.dispose);
      await tester.pumpWidget(InkAndEchoApp(store: store));
      await tester.pumpAndSettle();
      expect(activeReaderSettingsTab.value, ReaderSettingsTab.layout);

      // Clean unmount of app before testing Escape dismiss.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showReaderSettingsSheet(
                    context,
                    prefs: prefs,
                  ),
                  child: const Text('Open Aa'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Aa'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('reader_layout_tab_body')),
        findsOneWidget,
      );
      expect(find.text('Drop caps at chapter openings'), findsOneWidget);

      // Switch to Text, close via Escape -> persists 'text'.
      await tester.tap(
        find.byKey(const ValueKey<String>('reader_settings_tab_text')),
      );
      await tester.pumpAndSettle();
      await flushReaderSettingsTabSaves();
      expect(prefs.getString(kReaderSettingsTabPref), 'text');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSettingsSheet), findsNothing);
    });

    testWidgets(
        'keyboard traversal exposes focusable/focused Semantics, distinct focus ring, preserves focus at size caps, and resets scroll on tab switch',
        (tester) async {
      final previous = activeReaderSettings.value;
      final previousTab = activeReaderSettingsTab.value;
      addTearDown(() {
        activeReaderSettings.value = previous;
        activeReaderSettingsTab.value = previousTab;
        tester.view.reset();
      });

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      // Start at 15 pt so one Enter press on A- hits the 14 pt cap.
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.midnight,
        size: 15.0,
      );
      activeReaderSettingsTab.value = ReaderSettingsTab.themes;

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;

      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 844),
                textScaler: TextScaler.linear(2.5),
              ),
              child: Scaffold(
                body: ReaderSettingsSheet(prefs: prefs),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tab to A- button and verify focusable + focused semantics.
        final decreaseFinder = find.byKey(
          const ValueKey<String>('reader_size_decrease_button'),
        );
        // Before focusing, A- is focusable (Tristate.isFalse, not Tristate.none).
        final initialDecreaseSem = tester
            .getSemantics(decreaseFinder)
            .getSemanticsData();
        expect(
          initialDecreaseSem.flagsCollection.isFocused,
          Tristate.isFalse,
          reason: 'A- must expose focusable semantics before focus',
        );
        var landedOnDecrease = false;
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          final semData = tester
              .getSemantics(decreaseFinder)
              .getSemanticsData();
          if (semData.flagsCollection.isFocused == Tristate.isTrue) {
            landedOnDecrease = true;
            break;
          }
        }
        expect(
          landedOnDecrease,
          isTrue,
          reason: 'Keyboard Tab traversal must reach A- with focused semantics',
        );

        // Activate A- via Enter to reach the 14 pt cap -> focus MUST remain on A-.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(activeReaderSettings.value.size, ReaderSettings.minFontSize);
        final cappedSem = tester
            .getSemantics(decreaseFinder)
            .getSemanticsData();
        expect(
          cappedSem.flagsCollection.isFocused,
          Tristate.isTrue,
          reason: 'Focus must stay on A- when hitting the 14 pt lower cap',
        );
        expect(cappedSem.flagsCollection.isEnabled, Tristate.isFalse);

        // Move focus to A+ and verify Android D-pad select and gamepad A both
        // activate the stepper via default ActivateIntent bindings.
        final increaseFinder = find.byKey(
          const ValueKey<String>('reader_size_increase_button'),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(
          tester
              .getSemantics(increaseFinder)
              .getSemanticsData()
              .flagsCollection
              .isFocused,
          Tristate.isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(activeReaderSettings.value.size, 15.0);

        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
        await tester.pumpAndSettle();
        expect(activeReaderSettings.value.size, 16.0);

        // Scroll down inside Themes at 2.5x scale, then switch to Layout ->
        // scroll offset resets to 0.0 (keyed per tab).
        final themesScroll = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('reader_settings_tab_body_scroll'),
            ),
            matching: find.byType(Scrollable),
          ),
        );
        expect(themesScroll.position.maxScrollExtent, greaterThan(0.0));
        themesScroll.position.jumpTo(120.0);
        await tester.pumpAndSettle();
        expect(themesScroll.position.pixels, greaterThan(100.0));

        await tester.tap(
          find.byKey(const ValueKey<String>('reader_settings_tab_layout')),
        );
        await tester.pumpAndSettle();

        final layoutScroll = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('reader_settings_tab_body_scroll'),
            ),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          layoutScroll.position.pixels,
          0.0,
          reason: 'Switching tabs must reset body scroll position to top',
        );

        // Walk Tab into the selected Normal margin segment and verify distinct
        // onAccent focus border + focused semantics.
        final normalSegment = find.bySemanticsLabel('Normal margins');
        expect(
          tester
              .getSemantics(normalSegment)
              .getSemanticsData()
              .flagsCollection
              .isFocused,
          Tristate.isFalse,
          reason: 'Normal margins must expose focusable semantics before focus',
        );
        var landedOnNormal = false;
        for (var i = 0; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();
          final semData = tester
              .getSemantics(normalSegment)
              .getSemanticsData();
          if (semData.flagsCollection.isFocused == Tristate.isTrue) {
            landedOnNormal = true;
            expect(semData.flagsCollection.isSelected, Tristate.isTrue);
            final container = tester.widget<Container>(
              find
                  .descendant(
                    of: normalSegment,
                    matching: find.byType(Container),
                  )
                  .first,
            );
            final border =
                (container.decoration! as BoxDecoration).border! as Border;
            expect(border.top.color, ReaderPalette.midnight.onAccent);
            break;
          }
        }
        expect(
          landedOnNormal,
          isTrue,
          reason: 'Selected margin segment must receive visible contrasting focus',
        );

        await flushReaderSettingsTabSaves();
        await flushReaderSettingsSaves();
      } finally {
        semantics.dispose();
      }
    });

    testWidgets(
        'CustomThemeEditorSheet enforces Good / Low / Hard to read tiers, Fix contrast, safe preview, and accent adjustment display',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Color? nextPick;
      Future<Color?> fakePicker(
        BuildContext context, {
        required String title,
        required Color initialColor,
        required ReaderPalette sheetPalette,
      }) async => nextPick;

      // Start on Low contrast boundary (FFFFFF:777777 -> Low, Apply enabled).
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: CustomThemeEditorSheet(
              initialColors: const CustomReaderThemeColors(
                page: Color(0xFFFFFFFF),
                text: Color(0xFF777777),
              ),
              font: ReaderFont.literata,
              fontSize: 18.0,
              colorPicker: fakePicker,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Low'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('custom_theme_fix_contrast')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('custom_theme_apply')),
            )
            .onPressed,
        isNotNull,
      );

      // Pick Hard to read text (959595 on FFFFFF): Apply disabled, draft
      // control keeps #959595, live preview uses repaired #767676 ink.
      nextPick = const Color(0xFF959595);
      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('custom_theme_pick_text')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('custom_theme_pick_text')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Hard to read'), findsOneWidget);
      expect(find.text('#959595'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('custom_theme_apply')),
            )
            .onPressed,
        isNull,
      );
      // FFFFFF:959595 repairs body ink to #767676 and derives a distinct
      // readable wordInk (#515151) over the warm wordTint (#D2C1B1), rendered
      // via pure TextSpan (no WidgetSpan double-scaling).
      final previewProse = tester.widget<Text>(
        find.byKey(const ValueKey<String>('custom_theme_preview_prose')),
      );
      final rootSpan = previewProse.textSpan! as TextSpan;
      final wordSpan = rootSpan.children!
          .whereType<TextSpan>()
          .singleWhere((s) => s.text == 'garden');
      expect(wordSpan.style?.color, const Color(0xFF515151));
      expect(wordSpan.style?.backgroundColor, const Color(0xFFD2C1B1));
      expect(wordSpan.style?.decorationColor, const Color(0xFF79522D));
      expect(rootSpan.children!.whereType<WidgetSpan>(), isEmpty);

      // Tap Fix contrast -> text repairs to #767676, status becomes Good,
      // Apply re-enables, Fix contrast button disappears.
      final fixBtn = find.byKey(
        const ValueKey<String>('custom_theme_fix_contrast'),
      );
      await tester.ensureVisible(fixBtn);
      await tester.tap(fixBtn);
      await tester.pumpAndSettle();

      expect(find.text('Good'), findsOneWidget);
      expect(find.text('#767676'), findsOneWidget);
      expect(fixBtn, findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey<String>('custom_theme_apply')),
            )
            .onPressed,
        isNotNull,
      );

      // Accent override below 4.5:1 shows both picked and adjusted effective
      // hex in the editor controls.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          home: Scaffold(
            body: CustomThemeEditorSheet(
              key: const ValueKey<String>('accent_adjusted_editor'),
              initialColors: const CustomReaderThemeColors(
                page: Color(0xFF312428),
                text: Color(0xFFEDDFE1),
                accent: Color(0xFF51343F),
              ),
              font: ReaderFont.literata,
              fontSize: 18.0,
              colorPicker: fakePicker,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Picked #51343F · Effective #9C8B92'), findsOneWidget);
    });

    testWidgets(
        'pickReaderColor invokes desktop MethodChannel on Windows/Linux, handles cancel, and falls back to Material RGB dialog',
        (tester) async {
      final calls = <MethodCall>[];
      int? mockResult = 0x18283C;
      var throwMissing = false;
      PlatformException? platformError;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(kReaderColorPickerChannel, (call) async {
        calls.add(call);
        if (throwMissing) {
          throw MissingPluginException('not registered');
        }
        if (platformError != null) {
          throw platformError;
        }
        return mockResult;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(kReaderColorPickerChannel, null);
      });

      Color? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.linux,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  picked = await pickReaderColor(
                    context,
                    title: 'Choose Page colour',
                    initialColor: const Color(0xFFF4EFE6),
                    sheetPalette: ReaderPalette.paper,
                  );
                },
                child: const Text('Pick'),
              ),
            ),
          ),
        ),
      );

      // 1. Native desktop channel returns 0x18283C.
      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();
      expect(calls.length, 1);
      expect(calls.single.method, 'pickColor');
      expect(calls.single.arguments, <String, Object>{
        'color': 0xF4EFE6,
        'isDark': ReaderPalette.paper.isDark,
        'accent': CustomReaderThemeColors.toRgb24(ReaderPalette.paper.accent),
        'onAccent': CustomReaderThemeColors.toRgb24(
          ReaderPalette.paper.onAccent,
        ),
      });
      expect(picked, const Color(0xFF18283C));

      // 2. Native desktop cancel returns null without opening fallback dialog.
      mockResult = null;
      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();
      expect(picked, isNull);
      expect(
        find.byKey(const ValueKey<String>('custom_color_picker_dialog')),
        findsNothing,
      );

      // 3. Native PlatformException (e.g. already_active) keeps current color
      // and never opens a second Material color dialog.
      picked = const Color(0xFF18283C);
      platformError = PlatformException(code: 'already_active');
      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();
      expect(picked, isNull);
      expect(
        find.byKey(const ValueKey<String>('custom_color_picker_dialog')),
        findsNothing,
      );
      platformError = null;

      // 4. MissingPluginException gracefully falls back to Material RGB/hex
      // dialog with live sample and reversible Cancel/Select.
      throwMissing = true;
      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('custom_color_picker_dialog')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('custom_color_hex_input')),
        '31728A',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('custom_color_dialog_select')),
      );
      await tester.pumpAndSettle();
      expect(picked, const Color(0xFF31728A));
    });

    testWidgets(
        'CustomThemeEditorSheet and Material RGB color dialog stay accessible and unclipped at narrow width and 2.5x bold text',
        (tester) async {
      tester.view.physicalSize = const Size(320, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            // Apply 2.5x + bold at MaterialApp.builder so root-overlay
            // showDialog routes inherit the exact same scale and bold setting.
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2.5),
                boldText: true,
              ),
              child: child!,
            ),
            home: const Scaffold(
              body: CustomThemeEditorSheet(
                initialColors: CustomReaderThemeColors(
                  page: Color(0xFFF4EFE6),
                  text: Color(0xFF1F1A14),
                  accent: Color(0xFF31728A),
                ),
                font: ReaderFont.literata,
                fontSize: 28.0,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(FittedBox), findsNothing);

        // Title stacks above Cancel/Apply at narrow/large text so it keeps
        // full width.
        final titleRect = tester.getRect(
          find.byKey(const ValueKey<String>('custom_theme_title')),
        );
        expect(titleRect.width, greaterThan(200));

        // Accent override row shows interactive Auto button with no dead
        // trailing chevron beside it at 320 px / 2.5x bold.
        final accentRow = find.byKey(
          const ValueKey<String>('custom_theme_pick_accent'),
        );
        expect(
          find.byKey(const ValueKey<String>('custom_theme_accent_auto')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: accentRow,
            matching: find.byIcon(Icons.chevron_right),
          ),
          findsNothing,
        );

        // Start from uses a wrapping layout (no horizontal scroll) so mouse
        // and keyboard users can reach all 11 built-in presets.
        expect(
          find.byKey(const ValueKey<String>('custom_theme_start_from_row')),
          findsOneWidget,
        );
        expect(
          tester.widget(
            find.byKey(const ValueKey<String>('custom_theme_start_from_row')),
          ),
          isA<Wrap>(),
        );
        for (final preset in kCustomThemeStartFromPresets) {
          final chipFinder = find.byKey(
            ValueKey<String>('custom_theme_start_from_${preset.name}'),
          );
          expect(chipFinder, findsOneWidget);
          expect(tester.getSize(chipFinder).height, greaterThanOrEqualTo(44.0));
          final sem = tester
              .getSemantics(find.bySemanticsLabel('Start from ${preset.label}'))
              .getSemanticsData();
          expect(sem.flagsCollection.isButton, isTrue);
          expect(sem.hasAction(SemanticsAction.tap), isTrue);
        }

        // Color picker rows expose button semantics and >= 48 px height.
        final pageRow = find.byKey(
          const ValueKey<String>('custom_theme_pick_page'),
        );
        expect(tester.getSize(pageRow).height, greaterThanOrEqualTo(48.0));
        final pageSem = tester
            .getSemantics(
              find.bySemanticsLabel('Choose Page colour, #F4EFE6'),
            )
            .getSemanticsData();
        expect(pageSem.flagsCollection.isButton, isTrue);
        expect(pageSem.hasAction(SemanticsAction.tap), isTrue);

        // Tap Page to open the Android Material RGB/hex dialog at 320 px / 2.5x.
        await tester.ensureVisible(pageRow);
        await tester.tap(pageRow);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final dialogFinder = find.byKey(
          const ValueKey<String>('custom_color_picker_dialog'),
        );
        expect(dialogFinder, findsOneWidget);

        // Verify the root-overlay dialog genuinely sees 2.5x text scale + bold.
        final dialogContext = tester.element(dialogFinder);
        expect(MediaQuery.textScalerOf(dialogContext).scale(10), 25.0);
        expect(MediaQuery.boldTextOf(dialogContext), isTrue);

        // RGB channel labels and numeric values stay on single lines without
        // splitting or clipping under real 2.5x bold scaling.
        for (final token in const ['Red', 'Green', 'Blue', '244', '239', '230']) {
          final finder = find.descendant(
            of: dialogFinder,
            matching: find.text(token),
          );
          expect(finder, findsOneWidget, reason: 'missing "$token"');
          final paragraph = tester.renderObject<RenderParagraph>(finder);
          final boxes = paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: token.length),
          );
          expect(boxes, isNotEmpty, reason: 'no boxes for "$token"');
          final firstTop = boxes.first.top;
          for (final box in boxes) {
            expect(
              (box.top - firstTop).abs(),
              lessThan(2.0),
              reason: 'RGB token "$token" split across lines at 2.5x bold',
            );
          }
        }

        // Quick pick swatches expose button/selected/tap semantics and >= 44 px
        // touch targets.
        final paperQuickPick = find.byKey(
          const ValueKey<String>('custom_quick_pick_F4EFE6'),
        );
        expect(
          tester.getSize(paperQuickPick).width,
          greaterThanOrEqualTo(44.0),
        );
        expect(
          tester.getSize(paperQuickPick).height,
          greaterThanOrEqualTo(44.0),
        );
        final quickSem = tester
            .getSemantics(find.bySemanticsLabel('Quick pick #F4EFE6'))
            .getSemanticsData();
        expect(quickSem.flagsCollection.isButton, isTrue);
        expect(quickSem.flagsCollection.isSelected, Tristate.isTrue);
        expect(quickSem.hasAction(SemanticsAction.tap), isTrue);

        // Cancel cleanly closes the dialog without errors.
        await tester.tap(
          find.byKey(const ValueKey<String>('custom_color_dialog_cancel')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey<String>('custom_color_picker_dialog')),
          findsNothing,
        );

        // Large-font + 2.5x scaled editor remains scrollable down to the last
        // Start from preset and back to the preview without overflow.
        final editorScrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(
              const ValueKey<String>('custom_theme_editor_surface'),
            ),
            matching: find.byType(Scrollable),
          ),
        );
        expect(editorScrollable.position.maxScrollExtent, greaterThan(0));
        final lastPreset = find.byKey(
          const ValueKey<String>('custom_theme_start_from_black'),
        );
        await tester.ensureVisible(lastPreset);
        await tester.pumpAndSettle();
        expect(editorScrollable.position.pixels, greaterThan(0));
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(
          find.byKey(const ValueKey<String>('custom_theme_live_preview')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets(
        'mounted Aa editor passes effective font/size with single scaling and updates swatch after applying default colours or malformed storage',
        (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues({kReaderThemePref: 'midnight'});
      final prefs = await SharedPreferences.getInstance();

      Future<void> pumpSheet({
        required Size viewport,
        required TargetPlatform platform,
        required double textScale,
        required String keyTag,
      }) async {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey<String>(keyTag),
            theme: buildTheme(Brightness.light).copyWith(platform: platform),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
              ),
              child: child!,
            ),
            home: Scaffold(body: ReaderSettingsSheet(prefs: prefs)),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<double> measureMountedPreview({
        required double expectedLogicalSize,
        required ReaderFont expectedFont,
        required double expectedScale,
        bool checkLivePresetUpdate = false,
      }) async {
        final customButton = find.byKey(
          const ValueKey<String>('reader_theme_button_custom'),
        );
        await tester.ensureVisible(customButton);
        await tester.tap(customButton);
        await tester.pumpAndSettle();

        final proseFinder = find.byKey(
          const ValueKey<String>('custom_theme_preview_prose'),
        );
        final proseText = tester.widget<Text>(proseFinder);
        expect(proseText.textScaler, isNull);
        final rootSpan = proseText.textSpan! as TextSpan;
        expect(rootSpan.style?.fontFamily, expectedFont.family);
        expect(rootSpan.style?.fontSize, expectedLogicalSize);
        final wordSpan = rootSpan.children!
            .whereType<TextSpan>()
            .singleWhere((s) => s.text == 'garden');
        final initialPalette =
            activeReaderSettings.value.customColors.derivePalette();
        expect(wordSpan.style?.fontSize, expectedLogicalSize);
        expect(wordSpan.style?.backgroundColor, initialPalette.word);
        expect(wordSpan.style?.decorationColor, initialPalette.underline);

        final renderParagraph = tester.renderObject<RenderParagraph>(proseFinder);
        expect(renderParagraph.textScaler, TextScaler.linear(expectedScale));
        final plain = rootSpan.toPlainText();
        final offset = plain.lastIndexOf('garden');
        final box = renderParagraph
            .getBoxesForSelection(
              TextSelection(baseOffset: offset, extentOffset: offset + 6),
            )
            .first;

        if (checkLivePresetUpdate) {
          final midnightChip = find.byKey(
            const ValueKey<String>('custom_theme_start_from_midnight'),
          );
          await tester.ensureVisible(midnightChip);
          await tester.tap(midnightChip);
          await tester.pumpAndSettle();
          final derived = CustomReaderThemeColors.fromBuiltIn(
            ReaderPalette.midnight,
          ).derivePalette();
          final updatedWord =
              (tester.widget<Text>(proseFinder).textSpan! as TextSpan)
                  .children!
                  .whereType<TextSpan>()
                  .singleWhere((s) => s.text == 'garden');
          expect(updatedWord.style?.fontFamily, expectedFont.family);
          expect(updatedWord.style?.fontSize, expectedLogicalSize);
          expect(updatedWord.style?.backgroundColor, derived.word);
          expect(updatedWord.style?.decorationColor, derived.underline);
        }

        final cancelBtn = find.byKey(
          const ValueKey<String>('custom_theme_cancel'),
        );
        await tester.ensureVisible(cancelBtn);
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();
        return box.bottom - box.top;
      }

      // 1. Non-default font + size scales once (1.0x vs 1.5x) and preserves
      // live read-along word tint and underline across preset updates.
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.midnight,
        font: ReaderFont.atkinson,
        size: 24.0,
      );
      await pumpSheet(
        viewport: const Size(390, 844),
        platform: TargetPlatform.android,
        textScale: 1.0,
        keyTag: 'scale_1x',
      );
      final height1x = await measureMountedPreview(
        expectedLogicalSize: 24.0,
        expectedFont: ReaderFont.atkinson,
        expectedScale: 1.0,
        checkLivePresetUpdate: true,
      );
      await pumpSheet(
        viewport: const Size(390, 844),
        platform: TargetPlatform.android,
        textScale: 1.5,
        keyTag: 'scale_15x',
      );
      final height15x = await measureMountedPreview(
        expectedLogicalSize: 24.0,
        expectedFont: ReaderFont.atkinson,
        expectedScale: 1.5,
      );
      expect(height15x / height1x, closeTo(1.5, 0.15));

      // Adaptive default size (size == null) passes 19 pt on desktop.
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.midnight,
        font: ReaderFont.sourceSerif,
      );
      await pumpSheet(
        viewport: const Size(900, 700),
        platform: TargetPlatform.linux,
        textScale: 1.0,
        keyTag: 'desktop_adaptive',
      );
      await measureMountedPreview(
        expectedLogicalSize: 19.0,
        expectedFont: ReaderFont.sourceSerif,
        expectedScale: 1.0,
      );

      // 2. Applying default Parchment colours transitions swatch from palette
      // icon to actual Parchment sample and survives switch + reload.
      final customSwatch = find.byKey(
        const ValueKey<String>('reader_theme_swatch_custom'),
      );
      final customButton = find.byKey(
        const ValueKey<String>('reader_theme_button_custom'),
      );
      expect(
        find.descendant(
          of: customSwatch,
          matching: find.byIcon(Icons.palette_outlined),
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(customButton);
      await tester.tap(customButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('custom_theme_apply')));
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();

      expect(prefs.getString(kReaderCustomColorsPref), 'F4EFE6:1F1A14');
      expect(
        find.descendant(of: customSwatch, matching: find.text('Aa')),
        findsOneWidget,
      );
      expect(
        (tester.widget<Container>(customSwatch).decoration! as BoxDecoration)
            .color,
        const Color(0xFFF4EFE6),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('reader_theme_button_sage')),
      );
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();

      activeReaderSettings.value = loadReaderSettings(prefs);
      await pumpSheet(
        viewport: const Size(390, 844),
        platform: TargetPlatform.android,
        textScale: 1.0,
        keyTag: 'reloaded_default_custom',
      );
      expect(
        find.descendant(of: customSwatch, matching: find.text('Aa')),
        findsOneWidget,
      );

      // Malformed hex storage renders as unset (palette icon).
      SharedPreferences.setMockInitialValues({
        kReaderThemePref: 'dark',
        kReaderCustomColorsPref: 'FFFFFF:FFFFFF',
      });
      activeReaderSettings.value = loadReaderSettings(
        await SharedPreferences.getInstance(),
      );
      await pumpSheet(
        viewport: const Size(390, 844),
        platform: TargetPlatform.android,
        textScale: 1.0,
        keyTag: 'malformed_custom',
      );
      expect(
        find.descendant(
          of: customSwatch,
          matching: find.byIcon(Icons.palette_outlined),
        ),
        findsOneWidget,
      );
    });
  });
}
