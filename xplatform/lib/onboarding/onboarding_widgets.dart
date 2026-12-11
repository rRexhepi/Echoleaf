import 'package:flutter/material.dart';

import '../theme.dart';

const kOnboardingMarkAsset = 'assets/images/echoleaf_mark.png';

/// Max readable column width for onboarding slides on wide screens / foldables.
const double kOnboardingMaxContentWidth = 480.0;

class OnboardingSlide {
  final String kicker;
  final String title;
  final String body;
  final IconData? icon;
  final String? markAsset;
  const OnboardingSlide({
    required this.kicker,
    required this.title,
    required this.body,
    this.icon,
    this.markAsset,
  }) : assert(
         (icon != null) != (markAsset != null),
         'Provide exactly one of icon or markAsset',
       );
}

const List<OnboardingSlide> kOnboardingSlides = [
  OnboardingSlide(
    kicker: 'Welcome',
    title: 'Echoleaf',
    body:
        'An ebook + audiobook reader that keeps the page and the voice in sync.',
    markAsset: kOnboardingMarkAsset,
  ),
  OnboardingSlide(
    kicker: 'How it works',
    title: 'Three steps',
    body:
        'Import an ebook. Open it and attach the matching audiobook. '
        'Run alignment to sync the text with narration. Pick Normal, Fast, '
        'Light, or Light and fast in Settings.',
    icon: Icons.auto_awesome,
  ),
  OnboardingSlide(
    kicker: 'Local first',
    title: 'Your library stays on this device',
    body:
        'Echoleaf processes your books and transcribes audiobooks on this device. '
        'Nothing leaves this device unless you share it.',
    icon: Icons.shield_outlined,
  ),
  OnboardingSlide(
    kicker: "You're set",
    title: 'Begin reading',
    body: 'Choose Start to open your library and import your first book.',
    icon: Icons.east,
  ),
];

/// Hero artwork (brand mark or circular icon) for an [OnboardingSlide].
class OnboardingSlideArtwork extends StatelessWidget {
  final OnboardingSlide slide;
  final InkAndEchoColors colors;
  final bool compact;

  const OnboardingSlideArtwork({
    super.key,
    required this.slide,
    required this.colors,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final iconSize = compact ? 56.0 : 92.0;
    final markSize = compact ? 60.0 : 96.0;
    if (slide.markAsset != null) {
      return _OnboardingMark(
        assetPath: slide.markAsset!,
        colors: colors,
        size: markSize,
      );
    }
    return Container(
      width: iconSize,
      height: iconSize,
      decoration: BoxDecoration(
        color: colors.canvasCool,
        shape: BoxShape.circle,
        border: Border.all(color: colors.hairline),
      ),
      child: Icon(
        slide.icon!,
        size: compact ? 28 : 44,
        color: colors.accent,
      ),
    );
  }
}

class OnboardingSlideView extends StatelessWidget {
  final OnboardingSlide slide;
  final InkAndEchoColors colors;

  /// When false, omits the hero artwork (used in two-pane vertical-fold mode
  /// where the artwork lives in the leading pane).
  final bool showArtwork;

  const OnboardingSlideView({
    super.key,
    required this.slide,
    required this.colors,
    this.showArtwork = true,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 340;
        final verticalPad = compact ? 8.0 : 16.0;
        final horizontalPad = constraints.maxWidth < 340 ? 20.0 : 36.0;
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: horizontalPad,
            vertical: verticalPad,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - verticalPad * 2).clamp(
                0.0,
                double.infinity,
              ),
              minWidth: double.infinity,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: kOnboardingMaxContentWidth,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (showArtwork) ...[
                      OnboardingSlideArtwork(
                        slide: slide,
                        colors: colors,
                        compact: compact,
                      ),
                      SizedBox(height: compact ? 14 : 32),
                    ],
                    Text(
                      slide.kicker.toUpperCase(),
                      style: TextStyle(
                        color: colors.inkMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.5,
                      ),
                    ),
                    SizedBox(height: compact ? 6 : 10),
                    Text(
                      slide.title,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.ink,
                        fontSize: compact ? 24 : 28,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                    SizedBox(height: compact ? 8 : 16),
                    Text(
                      slide.body,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: colors.inkMuted,
                        fontSize: 15,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _OnboardingMark extends StatelessWidget {
  final String assetPath;
  final InkAndEchoColors colors;
  final double size;

  const _OnboardingMark({
    required this.assetPath,
    required this.colors,
    this.size = 96,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * (22 / 96));
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: colors.hairlineStrong, width: 1),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.asset(
          assetPath,
          width: size,
          height: size,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}
