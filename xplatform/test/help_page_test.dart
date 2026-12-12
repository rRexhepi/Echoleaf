import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/help/help_page.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/onboarding/onboarding_screen.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

String get _asset => File(kHowToUseEcholeafAsset).readAsStringSync();

HelpBlock _p(String t) => HelpBlock(HelpBlockKind.paragraph, t);
HelpBlock _b(String t) => HelpBlock(HelpBlockKind.bullet, t);
HelpBlock _h(String t) => HelpBlock(HelpBlockKind.heading, t);
HelpBlock _s(String t) => HelpBlock(HelpBlockKind.subheading, t);

Widget _settings() => MaterialApp(
  theme: buildTheme(Brightness.light),
  home: SettingsScreen(
    currentTheme: AppThemeChoice.reading,
    onThemeChanged: (_) {},
    defaultHighlightColor: HighlightColor.amber,
    onDefaultHighlightColorChanged: (_) {},
    swipeToFlipEnabled: false,
    onSwipeToFlipChanged: (_) {},
    readAlongMode: ReadAlongMode.sentence,
    onReadAlongModeChanged: (_) {},
    appVersion: '0.2.5',
    modelDownloadedChecker: (_) async => false,
  ),
);

void main() {
  group('help text filter (brief 40 C11)', () {
    test('Android shows touch and flutter lines, no keyboard section', () {
      final blocks = filterHelpText(_asset, HelpPlatform.android);
      expect(blocks.first, const HelpBlock(HelpBlockKind.title, 'How to Use Echoleaf'));
      expect(
        blocks,
        containsAll([
          _p('Tap the middle of the page to hide them, and tap it again to bring them back.'),
          _p('In page mode, swipe to turn the page.'),
          _p('Press and hold a paragraph to open its menu.'),
          _b('Play from Here, when the book has an audiobook: starts it at this paragraph once the audio is synced.'),
          _p('To add it later, press and hold the book in your library and choose Add Audiobook….'),
          _p('The sleep timer pauses the audiobook after a set number of minutes. Sleep in the audio bar offers 5, 15, 30, 45 or 60 minutes. Sleep in Audio controls, in the ⋯ menu, offers 15, 30, 45 or 60.'),
          _p('In Android Auto, the sleep button steps through 15, 30 and 60 minutes, then turns the timer off.'),
          _p('If you allow its notification, it keeps going when you leave Echoleaf and shows its progress there. Without the notification, keep Echoleaf open while it runs.'),
          _p('If you stay paused for 30 minutes, a timer set in minutes turns off.'),
        ]),
      );
      final texts = blocks.map((b) => b.text).toList();
      expect(texts, isNot(contains('Keyboard shortcuts')));
      expect(texts, isNot(contains('Click the middle of the page to hide them, and click it again to bring them back.')));
      expect(texts, isNot(contains('Press Ctrl+B to bookmark the page, or to remove its bookmark.')));
      expect(texts, isNot(contains('With VoiceOver or Switch Control on, the controls show by themselves.')));
      expect(texts.where((t) => t.contains('end of the chapter') || t.contains('Sleep Timer…')), isEmpty);
      expect(texts, isNot(contains('Keep Echoleaf open while it runs.')));
      expect(texts.where((t) => t.contains('iPadOS 26') || t.contains('If you quit')), isEmpty);
      expect(texts.where((t) => t.contains('<!--') || t.contains('[')), isEmpty);
    });

    test('Windows and Linux show the desktop keyboard section only', () {
      for (final platform in [HelpPlatform.windows, HelpPlatform.linux]) {
        final blocks = filterHelpText(_asset, platform);
        expect(
          blocks,
          containsAllInOrder([
            _h('Keyboard shortcuts'),
            _s('Windows and Linux'),
            _b('Right Arrow or Page Down: next page.'),
            _b('Space: play or pause. In a book without an audiobook, Space turns the page.'),
            _b('Ctrl+B: bookmark this page.'),
            _b('Ctrl+Shift+B: show bookmarks and notes.'),
          ]),
          reason: platform.name,
        );
        expect(
          blocks,
          containsAll([
            _p('Click the middle of the page to hide them, and click it again to bring them back.'),
            _p('In page mode, you can also swipe to turn the page after turning on Swipe to turn page in Settings.'),
            _p('To add it later, click ⋯ on the book in your library, or right-click it, and choose Add Audiobook….'),
            _p('The sleep timer pauses the audiobook after a set number of minutes. Sleep in the audio bar offers 5, 15, 30, 45 or 60 minutes. Sleep in Audio controls, in the ⋯ menu, offers 15, 30, 45 or 60.'),
            _p('Keep Echoleaf open while it runs.'),
          ]),
        );
        final texts = blocks.map((b) => b.text).toList();
        expect(texts, isNot(contains('Mac')));
        expect(texts, isNot(contains('iPhone or iPad with a keyboard')));
        expect(texts, isNot(contains('⌘D: bookmark this page.')));
        expect(texts, isNot(contains('Space: play or pause. In a book without an audiobook, Space turns the page in page mode.')));
        expect(texts, isNot(contains('Press and hold a paragraph to open its menu.')));
        expect(
          texts.where((t) => t.contains('Android Auto') || t.contains('Sleep Timer…') || t.contains('notification') || t.contains('iPadOS 26')),
          isEmpty,
        );
        expect(texts.where((t) => t.contains('<!--') || t.contains('[')), isEmpty);
      }
    });

    test('a heading whose lines all drop out is not shown', () {
      const source = '# T\n\nIntro\n\n## Mac only\n\n[macOS] one\n[apple] two\n\n'
          '## [touch] Phones\n\n### Sub\n\nunder sub\n\n## Both\n\n- [desktop] item <!-- C5 -->\n';
      expect(filterHelpText(source, HelpPlatform.linux), [
        const HelpBlock(HelpBlockKind.title, 'T'),
        _p('Intro'),
        _h('Both'),
        _b('item'),
      ]);
      expect(filterHelpText(source, HelpPlatform.android), [
        const HelpBlock(HelpBlockKind.title, 'T'),
        _p('Intro'),
        _h('Phones'),
        _s('Sub'),
        _p('under sub'),
      ]);
    });
  });

  group('Settings › Support (brief 40 C11)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    testWidgets('How to Use Echoleaf opens the help page', (tester) async {
      await tester.pumpWidget(_settings());
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      final help = find.text('How to Use Echoleaf');
      final welcome = find.text('Show Welcome Again');
      expect(help, findsOneWidget);
      expect(welcome, findsOneWidget);
      expect(
        tester.getTopLeft(welcome).dy,
        greaterThan(tester.getTopLeft(help).dy),
      );
      expect(
        tester.getTopLeft(find.text('Donate')).dy,
        greaterThan(tester.getTopLeft(welcome).dy),
      );

      await tester.tap(help);
      await tester.pumpAndSettle();
      expect(find.byType(HowToUseEcholeafScreen), findsOneWidget);
      expect(find.text('Show and hide the controls'), findsOneWidget);
      expect(
        find.text('Click the middle of the page to hide them, and click it again to bring them back.'),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(HowToUseEcholeafScreen), findsNothing);
    });

    testWidgets('Show Welcome Again replays onboarding without first-run setup', (
      tester,
    ) async {
      await tester.pumpWidget(_settings());
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show Welcome Again'));
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingScreen), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Close'), findsOneWidget);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(find.text('Show Welcome Again'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);

      // Esc leaves it too.
      await tester.tap(find.text('Show Welcome Again'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(OnboardingScreen), findsNothing);
    });

    testWidgets('the replay ends with Done on its last page', (tester) async {
      var done = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: OnboardingScreen(replay: true, onDone: () => done++),
        ),
      );
      while (find.text('Continue').evaluate().isNotEmpty) {
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Start'), findsNothing);
      await tester.tap(find.text('Done'));
      expect(done, 1);
    });
  });
}
