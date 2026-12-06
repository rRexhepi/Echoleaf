part of 'reader_screen.dart';

/// Generic slot-composing shell used by the reader. Presence of a slot
/// determines whether it is rendered, so platform and immersive-chrome
/// decisions live in the caller (the state's build) rather than here.
///
/// Layout invariants:
/// - Always mounts a single outer [Row] with a keyed [Expanded] body slot and
///   a single keyed [Expanded] page slot inside the body [Column] (with a
///   persistent [Stack] around [pageView] for [floatingAudio]). Mounting or
///   unmounting [rail], [header], [alignBanner], [audioBar], or
///   [floatingAudio] therefore never remounts [pageView] or resets its state.
/// - Constrains [audioBar] against tight viewport heights so short landscape
///   or small desktop windows cannot trigger vertical RenderFlex overflow.
/// Exposes the actual post-SafeArea body height inside [ReaderShell] so
/// [ReaderHeader] and [ReaderAudioBar] can switch to compact chrome on short
/// landscape, split-screen, or resized desktop panes regardless of outer
/// [MediaQuery] window dimensions.
class _ReaderShellMetrics extends InheritedWidget {
  final double viewportHeight;

  const _ReaderShellMetrics({
    required this.viewportHeight,
    required super.child,
  });

  static double? heightOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_ReaderShellMetrics>()
          ?.viewportHeight;

  @override
  bool updateShouldNotify(_ReaderShellMetrics oldWidget) =>
      viewportHeight != oldWidget.viewportHeight;
}

class ReaderShell extends StatelessWidget {
  static const _kBodySlotKey = ValueKey<String>('reader-shell-body');
  static const _kPageSlotKey = ValueKey<String>('reader-shell-page');
  static const _kPageViewSlotKey = ValueKey<String>('reader-shell-page-view');

  final Widget? rail;
  final Widget? header;
  final Widget? alignBanner;
  final Widget pageView;
  final Widget? audioBar;
  final Widget? floatingAudio;
  final Color? dividerColor;

  const ReaderShell({
    super.key,
    required this.pageView,
    this.rail,
    this.header,
    this.alignBanner,
    this.audioBar,
    this.floatingAudio,
    this.dividerColor,
  });

  @override
  Widget build(BuildContext context) {
    final lineColor = dividerColor ?? context.colors.hairline;
    return Row(
      children: [
        if (rail != null) ...[
          rail!,
          Container(width: 1, color: lineColor),
        ],
        Expanded(
          key: _kBodySlotKey,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxHeight = constraints.maxHeight;
              final effectiveHeight = maxHeight.isFinite
                  ? maxHeight
                  : MediaQuery.sizeOf(context).height;
              final headerBudget = header != null
                  ? (effectiveHeight < 460 ? _kHeaderHeight : 50.0)
                  : 0.0;
              final bannerBudget = alignBanner != null ? 48.0 : 0.0;
              final minPageBudget = effectiveHeight >= 220 ? 112.0 : 48.0;
              final maxAudioHeight = maxHeight.isFinite
                  ? math.max(
                      0.0,
                      maxHeight - headerBudget - bannerBudget - minPageBudget,
                    )
                  : double.infinity;
              final constrainedAudio =
                  (audioBar != null && maxAudioHeight > 0)
                  ? ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: maxAudioHeight),
                      child: audioBar!,
                    )
                  : null;
              return _ReaderShellMetrics(
                viewportHeight: effectiveHeight,
                child: Column(
                  children: [
                    ?header,
                    ?alignBanner,
                    Expanded(
                      key: _kPageSlotKey,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          KeyedSubtree(
                            key: _kPageViewSlotKey,
                            child: pageView,
                          ),
                          ?floatingAudio,
                        ],
                      ),
                    ),
                    ?constrainedAudio,
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
