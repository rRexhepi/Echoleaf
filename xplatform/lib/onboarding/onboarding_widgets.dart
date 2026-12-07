import 'package:flutter/material.dart';

import '../theme.dart';

const kOnboardingMarkAsset = 'assets/images/echoleaf_mark.png';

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
    body: 'An ebook + audiobook reader that keeps the page and the voice in sync.',
    markAsset: kOnboardingMarkAsset,
  ),
  OnboardingSlide(
    kicker: 'How it works',
    title: 'Three steps',
    body:
        'Import an EPUB. Attach an audiobook. Run alignment once and the reader '
        'marries page to narration. Pick Normal, Fast, Light, or Light and fast '
        'in Settings.',
    icon: Icons.auto_awesome,
  ),
  OnboardingSlide(
    kicker: 'Local first',
    title: 'Your library stays on this device',
    body: 'Audio, text, and Whisper transcription all run on-device. Nothing leaves the phone unless you share it.',
    icon: Icons.shield_outlined,
  ),
  OnboardingSlide(
    kicker: "You're set",
    title: 'Begin reading',
    body: 'Tap Start to open your library and import your first book.',
    icon: Icons.east,
  ),
];

class OnboardingSlideView extends StatelessWidget {
  final OnboardingSlide slide;
  final InkAndEchoColors colors;
  const OnboardingSlideView(
      {super.key, required this.slide, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 36),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (slide.markAsset != null)
            _OnboardingMark(assetPath: slide.markAsset!, colors: colors)
          else
            Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                color: colors.canvasCool,
                shape: BoxShape.circle,
                border: Border.all(color: colors.hairline),
              ),
              child: Icon(slide.icon!, size: 44, color: colors.accent),
            ),
          const SizedBox(height: 32),
          Text(
            slide.kicker.toUpperCase(),
            style: TextStyle(
              color: colors.inkMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            slide.title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.ink,
              fontSize: 28,
              fontWeight: FontWeight.w600,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 16),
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
    );
  }
}

class _OnboardingMark extends StatelessWidget {
  final String assetPath;
  final InkAndEchoColors colors;

  const _OnboardingMark({required this.assetPath, required this.colors});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(22);
    return Container(
      width: 96,
      height: 96,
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
          width: 96,
          height: 96,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}
