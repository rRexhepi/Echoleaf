import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart' show AppThemeChoice;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

void main() {
  group('page turn settings migration and persistence', () {
    test('defaults to Slide on Android and Curl on desktop when unset',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.slide);
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.curl);
      expect(loadPageTurnMode(null, isAndroid: true), PageTurnMode.slide);
      expect(loadPageTurnMode(null, isAndroid: false), PageTurnMode.curl);
    });

    test('migrates legacy animationsEnabled=false to None on all platforms',
        () async {
      SharedPreferences.setMockInitialValues({kLegacyAnimationsPref: false});
      final prefs = await SharedPreferences.getInstance();

      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.none);
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.none);
    });

    test(
        'keeps Curl on desktop and uses Slide default on Android for legacy animationsEnabled=true',
        () async {
      SharedPreferences.setMockInitialValues({kLegacyAnimationsPref: true});
      final prefs = await SharedPreferences.getInstance();

      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.curl);
      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.slide);
    });

    test('explicit pageTurnMode takes precedence over legacy preference',
        () async {
      SharedPreferences.setMockInitialValues({
        kLegacyAnimationsPref: false,
        kPageTurnModePref: PageTurnMode.curl.name,
      });
      final prefs = await SharedPreferences.getInstance();

      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.curl);
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.curl);

      await savePageTurnMode(prefs, PageTurnMode.slide);
      expect(prefs.getString(kPageTurnModePref), 'slide');
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.slide);
      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.slide);

      await savePageTurnMode(prefs, PageTurnMode.none);
      expect(prefs.getString(kPageTurnModePref), 'none');
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.none);
      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.none);
    });

    test('falls back to platform default on unrecognized pageTurnMode values',
        () async {
      SharedPreferences.setMockInitialValues({
        kLegacyAnimationsPref: false,
        kPageTurnModePref: 'future-mode',
      });
      final prefs = await SharedPreferences.getInstance();

      expect(loadPageTurnMode(prefs, isAndroid: true), PageTurnMode.slide);
      expect(loadPageTurnMode(prefs, isAndroid: false), PageTurnMode.curl);
    });
  });

  group('SettingsScreen Page turn controls', () {
    testWidgets('shows Curl, Slide, None radio options and updates selection',
        (tester) async {
      var mode = PageTurnMode.slide;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (_, setState) => SettingsScreen(
              currentTheme: AppThemeChoice.system,
              onThemeChanged: (_) {},
              pageTurnMode: mode,
              onPageTurnModeChanged: (v) => setState(() => mode = v),
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              transcriptionPerformance: TranscriptionPerformance.balanced,
              onTranscriptionPerformanceChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.text('Page turn'), findsOneWidget);
      expect(find.text('Page-turn animations'), findsNothing);
      expect(find.text('Curl'), findsOneWidget);
      expect(find.text('Slide'), findsOneWidget);
      expect(find.text('None'), findsOneWidget);

      await tester.tap(find.text('Curl'));
      await tester.pump();
      expect(mode, PageTurnMode.curl);

      await tester.tap(find.text('None'));
      await tester.pump();
      expect(mode, PageTurnMode.none);

      await tester.tap(find.text('Slide'));
      await tester.pump();
      expect(mode, PageTurnMode.slide);
    });

    testWidgets(
        'open Settings route updates Page turn radio selection live via activePageTurnMode',
        (tester) async {
      final store = LibraryStore(storage: _EmptyLibraryStorage());
      addTearDown(store.dispose);
      final previousMode = activePageTurnMode.value;
      addTearDown(() => activePageTurnMode.value = previousMode);
      activePageTurnMode.value = PageTurnMode.slide;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: LibraryScreen(
            store: store,
            currentTheme: AppThemeChoice.system,
            onThemeChanged: (_) {},
            // Deliberately static prop to verify the pushed Settings route
            // rebuilds from activePageTurnMode when LibraryScreen does not.
            pageTurnMode: PageTurnMode.slide,
            onPageTurnModeChanged: (v) => activePageTurnMode.value = v,
            defaultHighlightColor: HighlightColor.amber,
            onDefaultHighlightColorChanged: (_) {},
            swipeToFlipEnabled: false,
            onSwipeToFlipChanged: (_) {},
            readAlongMode: ReadAlongMode.sentence,
            onReadAlongModeChanged: (_) {},
            transcriptionPerformance: TranscriptionPerformance.balanced,
            onTranscriptionPerformanceChanged: (_) {},
            transcriptionModel: TranscriptionModel.standard,
            onTranscriptionModelChanged: (_) {},
            onOpenBook: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();

      var group = tester.widget<RadioGroup<PageTurnMode>>(
        find.byType(RadioGroup<PageTurnMode>),
      );
      expect(group.groupValue, PageTurnMode.slide);

      await tester.tap(find.text('None'));
      await tester.pump();
      group = tester.widget<RadioGroup<PageTurnMode>>(
        find.byType(RadioGroup<PageTurnMode>),
      );
      expect(group.groupValue, PageTurnMode.none);

      await tester.tap(find.text('Curl'));
      await tester.pump();
      group = tester.widget<RadioGroup<PageTurnMode>>(
        find.byType(RadioGroup<PageTurnMode>),
      );
      expect(group.groupValue, PageTurnMode.curl);
    });
  });
}
