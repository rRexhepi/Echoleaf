import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

void main() {
  test('persists Off, Word, and Sentence under SharedPreferences key', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    expect(loadReadAlongMode(prefs), ReadAlongMode.sentence);
    for (final mode in ReadAlongMode.values) {
      await saveReadAlongMode(prefs, mode);
      expect(prefs.getString(kReadAlongModePref), mode.name);
      expect(loadReadAlongMode(prefs), mode);
    }
  });

  testWidgets('SettingsScreen renders Read-along options and invokes callback', (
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
            pageTurnMode: PageTurnMode.curl,
            onPageTurnModeChanged: (_) {},
            defaultHighlightColor: HighlightColor.amber,
            onDefaultHighlightColorChanged: (_) {},
            swipeToFlipEnabled: false,
            onSwipeToFlipChanged: (_) {},
            readAlongMode: selected,
            onReadAlongModeChanged: (v) => setState(() => selected = v),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Read-along & Audio'));
    await tester.pumpAndSettle();

    expect(find.text('Follow the narration'), findsOneWidget);
    expect(
      find.text(SettingsScreen.readAlongNote(ReadAlongMode.sentence)),
      findsOneWidget,
    );
    expect(find.text('Word'), findsOneWidget);
    expect(find.text('Sentence'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);

    expect(
      tester
          .widget<AppSegmentedControl<ReadAlongMode>>(
            find.byType(AppSegmentedControl<ReadAlongMode>),
          )
          .selected,
      ReadAlongMode.sentence,
    );

    await tester.tap(find.text('Word'));
    await tester.pump();
    expect(selected, ReadAlongMode.word);
    expect(
      find.text(SettingsScreen.readAlongNote(ReadAlongMode.word)),
      findsOneWidget,
    );

    await tester.tap(find.text('Off'));
    await tester.pump();
    expect(selected, ReadAlongMode.off);
    expect(
      find.text(SettingsScreen.readAlongNote(ReadAlongMode.off)),
      findsOneWidget,
    );
  });

  testWidgets('open Settings route updates live and persists read-along choice', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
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
          pageTurnMode: PageTurnMode.curl,
          onPageTurnModeChanged: (_) {},
          defaultHighlightColor: HighlightColor.amber,
          onDefaultHighlightColorChanged: (_) {},
          swipeToFlipEnabled: false,
          onSwipeToFlipChanged: (_) {},
          readAlongMode: ReadAlongMode.sentence,
          onReadAlongModeChanged: (v) {
            activeReadAlongMode.value = v;
            saveReadAlongMode(prefs, v);
          },
          onOpenBook: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Read-along & Audio'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Word'));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<AppSegmentedControl<ReadAlongMode>>(
            find.byType(AppSegmentedControl<ReadAlongMode>),
          )
          .selected,
      ReadAlongMode.word,
    );
    expect(find.text('Word · Normal'), findsOneWidget);
    expect(loadReadAlongMode(prefs), ReadAlongMode.word);
  });
}
