import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ink_and_echo/onboarding/onboarding_screen.dart';
import 'package:ink_and_echo/onboarding/onboarding_widgets.dart';
import 'package:ink_and_echo/theme.dart';

void main() {
  testWidgets('welcome slide renders the rounded Echoleaf mark', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: OnboardingScreen(onDone: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('WELCOME'), findsOneWidget);
    expect(find.text('Echoleaf'), findsOneWidget);
    expect(find.byIcon(Icons.menu_book_outlined), findsNothing);

    final imageFinder = find.byType(Image);
    expect(imageFinder, findsOneWidget);

    final image = tester.widget<Image>(imageFinder);
    expect(image.image, const AssetImage(kOnboardingMarkAsset));
    expect(image.width, 96);
    expect(image.height, 96);
    expect(image.fit, BoxFit.cover);
    expect(image.excludeFromSemantics, isTrue);

    final clip = tester.widget<ClipRRect>(
      find.ancestor(of: imageFinder, matching: find.byType(ClipRRect)),
    );
    expect(clip.borderRadius, BorderRadius.circular(22));

    final container = tester.widget<Container>(
      find.ancestor(of: imageFinder, matching: find.byType(Container)).first,
    );
    expect(tester.getSize(find.byWidget(container)), const Size(96, 96));

    final bg = container.decoration! as BoxDecoration;
    expect(bg.borderRadius, BorderRadius.circular(22));
    expect(bg.boxShadow, hasLength(1));
    expect(bg.boxShadow!.single.blurRadius, 12);
    expect(bg.boxShadow!.single.offset, const Offset(0, 6));

    final fg = container.foregroundDecoration! as BoxDecoration;
    expect(fg.borderRadius, BorderRadius.circular(22));
    expect(
      fg.border,
      Border.all(color: InkAndEchoColors.light.hairlineStrong, width: 1),
    );
  });

  testWidgets('mark border adapts to dark theme', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: OnboardingScreen(onDone: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final container = tester.widget<Container>(
      find
          .ancestor(of: find.byType(Image), matching: find.byType(Container))
          .first,
    );
    final fg = container.foregroundDecoration! as BoxDecoration;
    expect(
      fg.border,
      Border.all(color: InkAndEchoColors.dark.hairlineStrong, width: 1),
    );
  });

  testWidgets('later onboarding slides preserve their circular icons', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: OnboardingScreen(onDone: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final expectedIcons = [
      Icons.auto_awesome,
      Icons.shield_outlined,
      Icons.east,
    ];

    for (final icon in expectedIcons) {
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsNothing);
      final iconFinder = find.byIcon(icon);
      expect(iconFinder, findsOneWidget);

      final circle = tester.widget<Container>(
        find.ancestor(of: iconFinder, matching: find.byType(Container)).first,
      );
      final decoration = circle.decoration! as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
    }
  });

  testWidgets('onboarding references the four alignment choices', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: OnboardingScreen(onDone: () {}),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Normal, Fast, Light, or Light and fast'),
      findsOneWidget,
    );
  });

  testWidgets('bundled mark exposes 1x, 2x, and 3x resolution-aware variants', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final variants = manifest.getAssetVariants(kOnboardingMarkAsset);
      expect(variants, isNotNull);

      final byRatio = {
        for (final v in variants!) (v.targetDevicePixelRatio ?? 1.0): v.key,
      };
      expect(byRatio.keys, containsAll([1.0, 2.0, 3.0]));

      final expectedPx = {1.0: 96, 2.0: 192, 3.0: 288};
      for (final entry in expectedPx.entries) {
        final data = await rootBundle.load(byRatio[entry.key]!);
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        final frame = await codec.getNextFrame();
        expect(frame.image.width, entry.value);
        expect(frame.image.height, entry.value);
        frame.image.dispose();
        codec.dispose();
      }
    });
  });

  testWidgets(
    'onboarding fits landscape phone viewport with display cutouts across all slides',
    (tester) async {
      const landscapeSize = Size(997, 448);
      const cutoutInsets = EdgeInsets.fromLTRB(32, 24, 32, 24);
      final oldSize = tester.view.physicalSize;
      final oldDpr = tester.view.devicePixelRatio;
      tester.view.physicalSize = landscapeSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.physicalSize = oldSize;
        tester.view.devicePixelRatio = oldDpr;
      });

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: landscapeSize,
            padding: cutoutInsets,
            viewPadding: cutoutInsets,
          ),
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: OnboardingScreen(onDone: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (var i = 0; i < kOnboardingSlides.length; i++) {
        final slide = kOnboardingSlides[i];
        expect(tester.takeException(), isNull, reason: 'slide $i overflow');

        final titleRect = tester.getRect(find.text(slide.title));
        final bodyRect = tester.getRect(find.text(slide.body));
        final pageViewRect = tester.getRect(find.byType(PageView));
        final ctaLabel = i == kOnboardingSlides.length - 1 ? 'Start' : 'Continue';
        final ctaRect = tester.getRect(find.text(ctaLabel));
        final skipRect = tester.getRect(find.text('Skip'));

        expect(titleRect.top, greaterThanOrEqualTo(cutoutInsets.top));
        expect(bodyRect.bottom, lessThanOrEqualTo(pageViewRect.bottom));
        expect(ctaRect.left, greaterThanOrEqualTo(cutoutInsets.left));
        expect(
          ctaRect.right,
          lessThanOrEqualTo(landscapeSize.width - cutoutInsets.right),
        );
        expect(
          skipRect.bottom,
          lessThanOrEqualTo(landscapeSize.height - cutoutInsets.bottom),
        );

        if (i < kOnboardingSlides.length - 1) {
          await tester.tap(find.text('Continue'));
          await tester.pumpAndSettle();
        }
      }
    },
  );
}
