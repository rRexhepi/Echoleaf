import 'package:flutter/material.dart';

import '../platform/form_factor.dart';
import '../theme.dart';
import 'onboarding_widgets.dart';

/// Max width of the primary Continue/Start CTA pill on wide windows and folds.
const double kOnboardingMaxButtonWidth = 420.0;

class OnboardingScreen extends StatefulWidget {
  final VoidCallback onDone;
  const OnboardingScreen({super.key, required this.onDone});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _advance() {
    if (_index < kOnboardingSlides.length - 1) {
      _controller.nextPage(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    } else {
      widget.onDone();
    }
  }

  Widget _buildControls(
    InkAndEchoColors colors, {
    required bool isLast,
    required bool compactHeight,
    required bool coverHeight,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(height: coverHeight ? 6 : (compactHeight ? 8 : 12)),
        _PageDots(count: kOnboardingSlides.length, index: _index),
        SizedBox(height: coverHeight ? 8 : (compactHeight ? 12 : 28)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: kOnboardingMaxButtonWidth,
              ),
              child: SizedBox(
                width: double.infinity,
                child: _PrimaryPill(
                  label: isLast ? 'Start' : 'Continue',
                  compact: coverHeight,
                  onTap: _advance,
                ),
              ),
            ),
          ),
        ),
        TextButton(
          onPressed: widget.onDone,
          style: coverHeight
              ? TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  minimumSize: const Size(64, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                )
              : null,
          child: Text('Skip', style: TextStyle(color: colors.inkMuted)),
        ),
        SizedBox(height: coverHeight ? 4 : (compactHeight ? 4 : 12)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isLast = _index == kOnboardingSlides.length - 1;
    final mediaPadding = MediaQuery.paddingOf(context);
    final metrics = WindowMetrics.of(context);

    return Scaffold(
      backgroundColor: colors.canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final localOrigin = Offset(mediaPadding.left, mediaPadding.top);
            final localSize = constraints.biggest;

            // Tabletop or flat horizontal fold: slides above the fold,
            // interactive controls below the fold.
            final horizontalFold =
                (metrics.tabletopFold ??
                        (metrics.horizontalFolds.isNotEmpty
                            ? metrics.horizontalFolds.first
                            : null))
                    ?.toLocal(localOrigin: localOrigin, localSize: localSize);
            if (horizontalFold != null &&
                horizontalFold.start >= 200.0 &&
                localSize.height - horizontalFold.end >= 160.0) {
              return Column(
                children: [
                  SizedBox(
                    height: horizontalFold.start,
                    child: PageView.builder(
                      controller: _controller,
                      itemCount: kOnboardingSlides.length,
                      onPageChanged: (i) => setState(() => _index = i),
                      itemBuilder: (_, i) => OnboardingSlideView(
                        slide: kOnboardingSlides[i],
                        colors: colors,
                      ),
                    ),
                  ),
                  SizedBox(height: horizontalFold.thickness),
                  Expanded(
                    child: Center(
                      child: SingleChildScrollView(
                        child: _buildControls(
                          colors,
                          isLast: isLast,
                          compactHeight: true,
                          coverHeight: false,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }

            // Vertical fold(s) (unfolded Fold, book posture, off-center fold,
            // or trifold): keep artwork and copy/actions strictly inside
            // fold-free panes so nothing crosses any crease.
            final localVerticalFolds = projectFoldsToLocal(
              metrics.verticalFolds,
              localOrigin: localOrigin,
              localSize: localSize,
            );
            if (localVerticalFolds.isNotEmpty) {
              final panes = computeFoldFreeSpans(
                localSize.width,
                localVerticalFolds,
              );
              final usablePanes = [
                for (final pane in panes)
                  if (pane.length >= 240.0) pane,
              ];
              final compactHeight = constraints.maxHeight < 460;
              if (usablePanes.length >= 2) {
                final artPane = usablePanes[0];
                var copyPane = usablePanes[1];
                for (var i = 2; i < usablePanes.length; i++) {
                  if (usablePanes[i].length > copyPane.length) {
                    copyPane = usablePanes[i];
                  }
                }
                if (copyPane.length >= 280.0) {
                  final betweenGap = (copyPane.start - artPane.end)
                      .clamp(0.0, double.infinity)
                      .toDouble();
                  final trailingGap = (localSize.width - copyPane.end)
                      .clamp(0.0, double.infinity)
                      .toDouble();
                  return Row(
                    children: [
                      if (artPane.start > 0) SizedBox(width: artPane.start),
                      SizedBox(
                        width: artPane.length,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: OnboardingSlideArtwork(
                              key: ValueKey<int>(_index),
                              slide: kOnboardingSlides[_index],
                              colors: colors,
                              compact: compactHeight,
                            ),
                          ),
                        ),
                      ),
                      if (betweenGap > 0) SizedBox(width: betweenGap),
                      SizedBox(
                        width: copyPane.length,
                        child: Column(
                          children: [
                            Expanded(
                              child: PageView.builder(
                                controller: _controller,
                                itemCount: kOnboardingSlides.length,
                                onPageChanged: (i) =>
                                    setState(() => _index = i),
                                itemBuilder: (_, i) => OnboardingSlideView(
                                  slide: kOnboardingSlides[i],
                                  colors: colors,
                                  showArtwork: false,
                                ),
                              ),
                            ),
                            _buildControls(
                              colors,
                              isLast: isLast,
                              compactHeight: compactHeight,
                              coverHeight: false,
                            ),
                          ],
                        ),
                      ),
                      if (trailingGap > 0) SizedBox(width: trailingGap),
                    ],
                  );
                }
              }
              if (usablePanes.isNotEmpty) {
                var widest = usablePanes.first;
                for (var i = 1; i < usablePanes.length; i++) {
                  if (usablePanes[i].length > widest.length) {
                    widest = usablePanes[i];
                  }
                }
                final coverHeight = constraints.maxHeight <= 420;
                final trailingGap = (localSize.width - widest.end)
                    .clamp(0.0, double.infinity)
                    .toDouble();
                return Row(
                  children: [
                    if (widest.start > 0) SizedBox(width: widest.start),
                    SizedBox(
                      width: widest.length,
                      child: Column(
                        children: [
                          Expanded(
                            child: PageView.builder(
                              controller: _controller,
                              itemCount: kOnboardingSlides.length,
                              onPageChanged: (i) => setState(() => _index = i),
                              itemBuilder: (_, i) => OnboardingSlideView(
                                slide: kOnboardingSlides[i],
                                colors: colors,
                              ),
                            ),
                          ),
                          _buildControls(
                            colors,
                            isLast: isLast,
                            compactHeight: compactHeight,
                            coverHeight: coverHeight,
                          ),
                        ],
                      ),
                    ),
                    if (trailingGap > 0) SizedBox(width: trailingGap),
                  ],
                );
              }
            }

            // Standard / cover / desktop single-column layout.
            final compactHeight = constraints.maxHeight < 460;
            final coverHeight = constraints.maxHeight <= 420;
            return Column(
              children: [
                Expanded(
                  child: PageView.builder(
                    controller: _controller,
                    itemCount: kOnboardingSlides.length,
                    onPageChanged: (i) => setState(() => _index = i),
                    itemBuilder: (_, i) => OnboardingSlideView(
                      slide: kOnboardingSlides[i],
                      colors: colors,
                    ),
                  ),
                ),
                _buildControls(
                  colors,
                  isLast: isLast,
                  compactHeight: compactHeight,
                  coverHeight: coverHeight,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _PageDots extends StatelessWidget {
  final int count;
  final int index;
  const _PageDots({required this.count, required this.index});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: i == index ? 18 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: i == index ? colors.accent : colors.hairlineStrong,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

class _PrimaryPill extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final bool compact;
  const _PrimaryPill({
    required this.label,
    required this.onTap,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Material(
      color: colors.accent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: compact ? 10 : 14),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: colors.onAccent,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
