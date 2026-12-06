part of 'reader_screen.dart';

/// Generic slot-composing shell used by the reader. Presence of a slot
/// determines whether it is rendered, so platform and immersive-chrome
/// decisions live in the caller (the state's build) rather than here.
///
/// Layout invariants:
/// - Always mounts a single outer [Row] with a keyed [Expanded] body slot and
///   a single keyed [Expanded] page slot inside the body [Column] (with a
///   persistent [CustomMultiChildLayout] around [pageView] for
///   [progressFooter], [floatingAudio], and [floatingAudioReservation]).
///   Mounting or unmounting [rail], [header], [alignBanner], [audioBar],
///   [progressFooter], [floatingAudio], or [floatingAudioReservation]
///   therefore never remounts [pageView] or resets its state.
/// - Measures [progressFooter] and [floatingAudioReservation] before laying out
///   [pageView], delivering [ReaderPageSlotConstraints] with the real scaled
///   bottom strip inset synchronously in the same layout pass.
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

/// Constraints delivered by [ReaderShell]'s page slot to its [pageView] child.
///
/// Carries the real measured [bottomReservedInset] of the floating audio strip
/// (floating playback control and/or switch-to-audio bar plus vertical gaps)
/// synchronously in the same layout pass, so `LayoutBuilder` inside [pageView]
/// re-paginates immediately whenever the scaled strip height changes.
class ReaderPageSlotConstraints extends BoxConstraints {
  final double bottomReservedInset;

  const ReaderPageSlotConstraints({
    super.minWidth,
    super.maxWidth,
    super.minHeight,
    super.maxHeight,
    this.bottomReservedInset = 0.0,
  });

  const ReaderPageSlotConstraints.tightFor({
    super.width,
    super.height,
    this.bottomReservedInset = 0.0,
  }) : super.tightFor();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ReaderPageSlotConstraints &&
          other.minWidth == minWidth &&
          other.maxWidth == maxWidth &&
          other.minHeight == minHeight &&
          other.maxHeight == maxHeight &&
          other.bottomReservedInset == bottomReservedInset);

  @override
  int get hashCode => Object.hash(
    minWidth,
    maxWidth,
    minHeight,
    maxHeight,
    bottomReservedInset,
  );
}

enum _ReaderPageSlotId {
  pageView,
  progressFooter,
  floatingAudio,
  floatingAudioReservation,
}

class _ReaderPageSlotDelegate extends MultiChildLayoutDelegate {
  _ReaderPageSlotDelegate();

  @override
  void performLayout(Size size) {
    final maxWidth = size.width;
    final maxHeight = size.height;

    var footerHeight = 0.0;
    if (hasChild(_ReaderPageSlotId.progressFooter)) {
      final footerSize = layoutChild(
        _ReaderPageSlotId.progressFooter,
        BoxConstraints(
          minWidth: maxWidth,
          maxWidth: maxWidth,
          minHeight: 0.0,
          maxHeight: maxHeight,
        ),
      );
      footerHeight = footerSize.height.clamp(0.0, maxHeight);
    }

    final pageAreaHeight = math.max(0.0, maxHeight - footerHeight);
    final maxStripHeight = pageAreaHeight >= _kFloatingAudioMinViewportHeight
        ? math.min(
            pageAreaHeight,
            math.max(_kFloatingAudioMinViewportHeight, pageAreaHeight - 48.0),
          )
        : 0.0;
    final stripConstraints = BoxConstraints(
      minWidth: 0.0,
      maxWidth: maxWidth,
      minHeight: 0.0,
      maxHeight: maxStripHeight,
    );

    var stripHeight = 0.0;
    final hasReservation = hasChild(_ReaderPageSlotId.floatingAudioReservation);
    if (hasReservation) {
      final reservedSize = layoutChild(
        _ReaderPageSlotId.floatingAudioReservation,
        stripConstraints,
      );
      stripHeight = reservedSize.height.clamp(0.0, maxStripHeight);
      positionChild(_ReaderPageSlotId.floatingAudioReservation, Offset.zero);
    }

    if (hasChild(_ReaderPageSlotId.floatingAudio)) {
      final floatingConstraints = hasReservation
          ? BoxConstraints(
              minWidth: 0.0,
              maxWidth: maxWidth,
              minHeight: 0.0,
              maxHeight: stripHeight,
            )
          : stripConstraints;
      final floatingSize = layoutChild(
        _ReaderPageSlotId.floatingAudio,
        floatingConstraints,
      );
      if (!hasReservation) {
        stripHeight = floatingSize.height.clamp(0.0, maxStripHeight);
      }
      final dx = ((maxWidth - floatingSize.width) / 2.0).clamp(0.0, maxWidth);
      final dy = math.max(0.0, pageAreaHeight - floatingSize.height);
      positionChild(_ReaderPageSlotId.floatingAudio, Offset(dx, dy));
    }

    if (hasChild(_ReaderPageSlotId.progressFooter)) {
      positionChild(_ReaderPageSlotId.progressFooter, Offset(0.0, pageAreaHeight));
    }

    if (hasChild(_ReaderPageSlotId.pageView)) {
      layoutChild(
        _ReaderPageSlotId.pageView,
        ReaderPageSlotConstraints.tightFor(
          width: maxWidth,
          height: pageAreaHeight,
          bottomReservedInset: stripHeight,
        ),
      );
      positionChild(_ReaderPageSlotId.pageView, Offset.zero);
    }
  }

  @override
  bool shouldRelayout(covariant _ReaderPageSlotDelegate oldDelegate) => false;
}

class ReaderShell extends StatelessWidget {
  static const _kBodySlotKey = ValueKey<String>('reader-shell-body');
  static const _kPageSlotKey = ValueKey<String>('reader-shell-page');
  static const _kPageViewSlotKey = ValueKey<String>('reader-shell-page-view');
  static const _kProgressFooterSlotKey = ValueKey<String>(
    'reader-shell-progress-footer',
  );
  static const _kFloatingAudioSlotKey = ValueKey<String>(
    'reader-shell-floating-audio',
  );
  static const _kFloatingReservationSlotKey = ValueKey<String>(
    'reader-shell-floating-reservation',
  );

  final Widget? rail;
  final Widget? header;
  final Widget? alignBanner;
  final Widget pageView;
  final Widget? progressFooter;
  final Widget? audioBar;
  final Widget? floatingAudio;
  final Widget? floatingAudioReservation;
  final Color? dividerColor;

  const ReaderShell({
    super.key,
    required this.pageView,
    this.rail,
    this.header,
    this.alignBanner,
    this.progressFooter,
    this.audioBar,
    this.floatingAudio,
    this.floatingAudioReservation,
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
                      child: CustomMultiChildLayout(
                        delegate: _ReaderPageSlotDelegate(),
                        children: [
                          LayoutId(
                            key: _kPageViewSlotKey,
                            id: _ReaderPageSlotId.pageView,
                            child: pageView,
                          ),
                          if (progressFooter != null)
                            LayoutId(
                              key: _kProgressFooterSlotKey,
                              id: _ReaderPageSlotId.progressFooter,
                              child: progressFooter!,
                            ),
                          if (floatingAudioReservation != null)
                            LayoutId(
                              key: _kFloatingReservationSlotKey,
                              id: _ReaderPageSlotId.floatingAudioReservation,
                              child: ExcludeSemantics(
                                child: IgnorePointer(
                                  child: floatingAudioReservation!,
                                ),
                              ),
                            ),
                          if (floatingAudio != null)
                            LayoutId(
                              key: _kFloatingAudioSlotKey,
                              id: _ReaderPageSlotId.floatingAudio,
                              child: floatingAudio!,
                            ),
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
