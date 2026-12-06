import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/main.dart' show AppThemeChoice;
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:url_launcher/url_launcher.dart';

Widget _buildTestSettings({
  ExternalUrlLauncher? urlLauncher,
}) {
  return MaterialApp(
    theme: buildTheme(Brightness.light),
    home: SettingsScreen(
      currentTheme: AppThemeChoice.system,
      onThemeChanged: (_) {},
      pageTurnMode: PageTurnMode.curl,
      onPageTurnModeChanged: (_) {},
      defaultHighlightColor: HighlightColor.amber,
      onDefaultHighlightColorChanged: (_) {},
      swipeToFlipEnabled: true,
      onSwipeToFlipChanged: (_) {},
      readAlongMode: ReadAlongMode.sentence,
      onReadAlongModeChanged: (_) {},
      transcriptionPerformance: TranscriptionPerformance.balanced,
      onTranscriptionPerformanceChanged: (_) {},
      urlLauncher: urlLauncher ?? (_, {LaunchMode mode = LaunchMode.platformDefault}) async => true,
    ),
  );
}

void main() {
  testWidgets('Support section sits at the bottom in Apple order with exact links',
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

    final listView = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Email the developer'),
      200,
      scrollable: listView,
    );
    await tester.pumpAndSettle();

    final aboutTop = tester.getTopLeft(find.text('ABOUT')).dy;
    expect(find.text('Echoleaf'), findsOneWidget);
    final supportTop = tester.getTopLeft(find.text('SUPPORT')).dy;
    final donateTop = tester.getTopLeft(find.text('Donate')).dy;
    final reportTop = tester.getTopLeft(find.text('Report a problem')).dy;
    final emailTop = tester.getTopLeft(find.text('Email the developer')).dy;

    expect(supportTop, greaterThan(aboutTop));
    expect(donateTop, greaterThan(supportTop));
    expect(reportTop, greaterThan(donateTop));
    expect(emailTop, greaterThan(reportTop));

    await tester.tap(find.text('Donate'));
    await tester.pump();
    await tester.tap(find.text('Report a problem'));
    await tester.pump();
    await tester.tap(find.text('Email the developer'));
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

    final listView = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Email the developer'),
      200,
      scrollable: listView,
    );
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

  testWidgets('About > Licences opens LicensePage with bundled font licences',
      (tester) async {
    await tester.pumpWidget(_buildTestSettings());

    final listView = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('Licences'),
      200,
      scrollable: listView,
    );
    await tester.pumpAndSettle();

    expect(find.text('Licences'), findsOneWidget);
    await tester.tap(find.text('Licences'));
    await tester.pumpAndSettle();

    expect(find.byType(LicensePage), findsOneWidget);
    expect(find.text('Literata'), findsOneWidget);
    expect(find.text('Source Serif 4'), findsOneWidget);
    expect(find.text('Atkinson Hyperlegible Next'), findsOneWidget);
  });
}
