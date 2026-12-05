import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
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
  group('read-along settings persistence', () {
    test('defaults to Sentence when unset or unknown', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      expect(loadReadAlongMode(prefs), ReadAlongMode.sentence);

      await prefs.setString(kReadAlongModePref, 'unknown-mode');
      expect(loadReadAlongMode(prefs), ReadAlongMode.sentence);
    });

    test('round-trips Off, Word, and Sentence through SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      for (final mode in ReadAlongMode.values) {
        await saveReadAlongMode(prefs, mode);
        expect(prefs.getString(kReadAlongModePref), mode.name);
        expect(loadReadAlongMode(prefs), mode);
      }
    });
  });

  group('SettingsScreen read-along controls', () {
    testWidgets('renders iOS wording, defaults to Sentence, and updates on tap', (
      tester,
    ) async {
      var selected = ReadAlongMode.sentence;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (_, setState) => SettingsScreen(
              currentTheme: AppThemeChoice.system,
              onThemeChanged: (_) {},
              animationsEnabled: true,
              onAnimationsChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: selected,
              onReadAlongModeChanged: (v) => setState(() => selected = v),
              transcriptionPerformance: TranscriptionPerformance.balanced,
              onTranscriptionPerformanceChanged: (_) {},
            ),
          ),
        ),
      );

      final scrollable = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Follow the narration'),
        150,
        scrollable: scrollable,
      );

      expect(find.text('READ-ALONG'), findsOneWidget);
      expect(find.text('Follow the narration'), findsOneWidget);
      expect(
        find.text(
          'Word tints each spoken word. Sentence underlines the sentence '
          'being read. Needs an aligned audiobook.',
        ),
        findsOneWidget,
      );

      await tester.scrollUntilVisible(
        find.text('Sentence'),
        150,
        scrollable: scrollable,
      );

      expect(find.text('Off'), findsOneWidget);
      expect(find.text('Word (approximate)'), findsOneWidget);
      expect(find.text('Sentence'), findsOneWidget);

      final initialGroup = tester.widget<RadioGroup<ReadAlongMode>>(
        find.byType(RadioGroup<ReadAlongMode>),
      );
      expect(initialGroup.groupValue, ReadAlongMode.sentence);

      await tester.tap(find.text('Word (approximate)'));
      await tester.pump();
      expect(selected, ReadAlongMode.word);

      await tester.tap(find.text('Off'));
      await tester.pump();
      expect(selected, ReadAlongMode.off);
    });

    testWidgets('open Settings route updates live via activeReadAlongMode', (
      tester,
    ) async {
      final store = LibraryStore(storage: _EmptyLibraryStorage());
      addTearDown(store.dispose);
      activeReadAlongMode.value = ReadAlongMode.sentence;
      addTearDown(() => activeReadAlongMode.value = ReadAlongMode.sentence);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: LibraryScreen(
            store: store,
            currentTheme: AppThemeChoice.system,
            onThemeChanged: (_) {},
            animationsEnabled: true,
            onAnimationsChanged: (_) {},
            defaultHighlightColor: HighlightColor.amber,
            onDefaultHighlightColorChanged: (_) {},
            swipeToFlipEnabled: false,
            onSwipeToFlipChanged: (_) {},
            readAlongMode: ReadAlongMode.sentence,
            onReadAlongModeChanged: (v) => activeReadAlongMode.value = v,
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

      final scrollable = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('Word (approximate)'),
        200,
        scrollable: scrollable,
      );
      await tester.tap(find.text('Word (approximate)'));
      await tester.pump();

      final group = tester.widget<RadioGroup<ReadAlongMode>>(
        find.byType(RadioGroup<ReadAlongMode>),
      );
      expect(group.groupValue, ReadAlongMode.word);
    });
  });
}
