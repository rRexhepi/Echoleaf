part of 'reader_screen.dart';

/// Full bottom audio panel shown when reader chrome is visible (or whenever
/// another audiobook owns the shared player so the user can switch with one
/// tap).
///
/// Unified across mobile and desktop per Brief 21: scrubber, elapsed/chapter/
/// total times, ±15 s skip + play/pause transport, and speed / sleep /
/// read-along (or align) / chapters chips. Adapts smoothly to short landscape
/// and narrow windows without RenderFlex overflow.
class ReaderAudioBar extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final StoredBook book;
  final ReaderPalette palette;
  final String chapterLabel;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final bool hasAlignment;
  final bool isAligning;
  final bool showSwitchToAudioBar;
  final String? activeBookTitle;
  final bool activeBookPlaying;
  final VoidCallback? onSwitchToThisBook;
  final VoidCallback onAttach;
  final VoidCallback onAlign;
  final VoidCallback onChapters;
  final VoidCallback? onBedside;
  final Future<void> Function(double seconds)? onSeek;
  final Future<void> Function(Duration delta)? onSkip;

  const ReaderAudioBar({
    super.key,
    required this.player,
    required this.book,
    required this.palette,
    required this.chapterLabel,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    required this.hasAlignment,
    required this.isAligning,
    this.showSwitchToAudioBar = false,
    this.activeBookTitle,
    this.activeBookPlaying = false,
    this.onSwitchToThisBook,
    required this.onAttach,
    required this.onAlign,
    required this.onChapters,
    this.onBedside,
    this.onSeek,
    this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    if (showSwitchToAudioBar && book.audioPath != null) {
      return _SwitchToAudiobookBar(
        activeBookTitle: activeBookTitle ?? '',
        activeBookPlaying: activeBookPlaying,
        onTap: onSwitchToThisBook,
        palette: palette,
      );
    }
    if (book.audioPath == null) {
      return _AttachAudiobookBar(onTap: onAttach, palette: palette);
    }
    return _FullAudioPanel(
      player: player,
      palette: palette,
      chapterLabel: chapterLabel,
      readAlongMode: readAlongMode,
      onReadAlongModeChanged: onReadAlongModeChanged,
      hasAlignment: hasAlignment,
      isAligning: isAligning,
      onAlign: onAlign,
      onChapters: onChapters,
      onBedside: onBedside,
      onSeek: onSeek,
      onSkip: onSkip,
    );
  }
}

const _kFloatingAudioTopGap = 8.0;
const _kFloatingAudioBottomGap = 6.0;
const _kFloatingAudioHorizontalMargin = 12.0;
const _kFloatingAudioMinViewportHeight = 64.0;
const _kFloatingAudioMinViewportWidth = 120.0;
const _kFloatingSwitchVerticalPadding = 7.0;
const _kFloatingSwitchTitleSubtitleGap = 1.0;
const _kFloatingSwitchBorderWidth = 0.5;
const _kSwitchBarTitleStyle = TextStyle(
  fontSize: 14,
  height: 1.25,
  fontWeight: FontWeight.w600,
);
const _kSwitchBarSubtitleStyle = TextStyle(fontSize: 12, height: 1.25);
const _kSwitchBarTitleStrut = StrutStyle(
  fontSize: 14,
  height: 1.25,
  forceStrutHeight: true,
);
const _kSwitchBarSubtitleStrut = StrutStyle(
  fontSize: 12,
  height: 1.25,
  forceStrutHeight: true,
);

double _floatingAudioScale(BuildContext context) {
  final scaled = MediaQuery.textScalerOf(context).scale(16.0);
  if (!scaled.isFinite || scaled <= 0) return 1.0;
  return (scaled / 16.0).clamp(1.0, 1.75);
}

class _FloatingAudioPillMetrics {
  final double scale;
  final double pillHeight;
  final double pillWidth;
  final double innerWidth;
  final double playDiameter;
  final double playIconSize;
  final double skipButtonSize;
  final double skipIconSize;
  final double scrubberWidth;
  final double scrubberHeight;
  final double expandButtonSize;
  final double expandIconSize;

  const _FloatingAudioPillMetrics({
    required this.scale,
    required this.pillHeight,
    required this.pillWidth,
    required this.innerWidth,
    required this.playDiameter,
    required this.playIconSize,
    required this.skipButtonSize,
    required this.skipIconSize,
    required this.scrubberWidth,
    required this.scrubberHeight,
    required this.expandButtonSize,
    required this.expandIconSize,
  });

  double get totalHeight =>
      pillHeight + _kFloatingAudioTopGap + _kFloatingAudioBottomGap;

  static _FloatingAudioPillMetrics? resolve(
    BuildContext context, {
    required double maxWidth,
    required double maxHeight,
  }) {
    if (maxHeight < _kFloatingAudioMinViewportHeight ||
        maxWidth < _kFloatingAudioMinViewportWidth) {
      return null;
    }
    final scale = _floatingAudioScale(context);
    final availablePillHeight = math.max(
      36.0,
      maxHeight - _kFloatingAudioTopGap - _kFloatingAudioBottomGap,
    );
    final pillHeight = math.min(
      (50.0 * scale).roundToDouble(),
      availablePillHeight,
    );
    final pillWidth = math.min(
      (248.0 * scale).roundToDouble(),
      math.max(0.0, maxWidth - 2.0 * _kFloatingAudioHorizontalMargin),
    );
    return _FloatingAudioPillMetrics(
      scale: scale,
      pillHeight: pillHeight,
      pillWidth: pillWidth,
      innerWidth: (232.0 * scale).roundToDouble(),
      playDiameter: (34.0 * scale).roundToDouble(),
      playIconSize: (20.0 * scale).roundToDouble(),
      skipButtonSize: (32.0 * scale).roundToDouble(),
      skipIconSize: (20.0 * scale).roundToDouble(),
      scrubberWidth: (54.0 * scale).roundToDouble(),
      scrubberHeight: (3.0 * scale).clamp(3.0, 5.0),
      expandButtonSize: (30.0 * scale).roundToDouble(),
      expandIconSize: (22.0 * scale).roundToDouble(),
    );
  }
}

double _measureSingleLineTextHeight(
  BuildContext context,
  TextStyle style,
  StrutStyle strutStyle,
) {
  var effective = DefaultTextStyle.of(context).style.merge(style);
  if (MediaQuery.boldTextOf(context)) {
    effective = effective.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  final tp = TextPainter(
    text: TextSpan(text: 'Ag', style: effective),
    strutStyle: strutStyle,
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
    textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
  )..layout(maxWidth: double.infinity);
  final height = tp.height;
  tp.dispose();
  return height;
}

/// Measures the stable reserved bottom strip height for attached-audio books
/// at the active system text scale and viewport dimensions without painting or
/// exposing semantics/test widgets.
class _ReaderFloatingAudioReservation extends StatelessWidget {
  final bool includeSwitchBar;

  const _ReaderFloatingAudioReservation({required this.includeSwitchBar});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final pill = _FloatingAudioPillMetrics.resolve(
          context,
          maxWidth: constraints.maxWidth,
          maxHeight: constraints.maxHeight,
        );
        if (pill == null) return const SizedBox.shrink();

        var reservedHeight = pill.totalHeight;
        if (includeSwitchBar) {
          final titleH = _measureSingleLineTextHeight(
            context,
            _kSwitchBarTitleStyle,
            _kSwitchBarTitleStrut,
          );
          final subtitleH = _measureSingleLineTextHeight(
            context,
            _kSwitchBarSubtitleStyle,
            _kSwitchBarSubtitleStrut,
          );
          final iconSize = (24.0 * pill.scale).roundToDouble();
          final contentH = math.max(
            iconSize,
            titleH + _kFloatingSwitchTitleSubtitleGap + subtitleH,
          );
          final cardH = math.max(
            pill.pillHeight,
            (contentH +
                    2.0 * _kFloatingSwitchVerticalPadding +
                    2.0 * _kFloatingSwitchBorderWidth)
                .ceilToDouble(),
          );
          final switchTotalH = math.min(
            constraints.maxHeight,
            cardH + _kFloatingAudioTopGap + _kFloatingAudioBottomGap,
          );
          reservedHeight = math.max(reservedHeight, switchTotalH);
        }
        return SizedBox(width: 0, height: reservedHeight);
      },
    );
  }
}

/// Floating playback pill shown in [ReaderShell]'s bottom reserved strip while
/// reader chrome is hidden and this book's audiobook is actively playing (or
/// paused directly from this pill until resumed or full bars are shown).
///
/// Listens to [player] internally so playback position ticks never rebuild
/// [ReaderScreen] or [ReaderShell].
class ReaderFloatingAudioControl extends StatefulWidget {
  final InkAndEchoAudioPlayer player;
  final ReaderPalette palette;
  final bool isActiveAudioBook;
  final VoidCallback onExpand;

  const ReaderFloatingAudioControl({
    super.key,
    required this.player,
    required this.palette,
    required this.isActiveAudioBook,
    required this.onExpand,
  });

  @override
  State<ReaderFloatingAudioControl> createState() =>
      _ReaderFloatingAudioControlState();
}

class _ReaderFloatingAudioControlState
    extends State<ReaderFloatingAudioControl> {
  bool _pausedFromPill = false;
  bool _observedPausedAfterPillTap = false;

  @override
  void initState() {
    super.initState();
    widget.player.addListener(_onPlayerChanged);
  }

  @override
  void didUpdateWidget(covariant ReaderFloatingAudioControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onPlayerChanged);
      widget.player.addListener(_onPlayerChanged);
      _pausedFromPill = false;
      _observedPausedAfterPillTap = false;
    }
    if (!widget.isActiveAudioBook && _pausedFromPill) {
      _pausedFromPill = false;
      _observedPausedAfterPillTap = false;
    }
  }

  @override
  void dispose() {
    widget.player.removeListener(_onPlayerChanged);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (!mounted) return;
    if (!widget.isActiveAudioBook) {
      if (_pausedFromPill) {
        setState(() {
          _pausedFromPill = false;
          _observedPausedAfterPillTap = false;
        });
      }
      return;
    }
    if (_pausedFromPill) {
      if (!widget.player.isPlaying) {
        _observedPausedAfterPillTap = true;
      } else if (_observedPausedAfterPillTap) {
        // Playback resumed externally (e.g. lock screen / headphones): stop
        // pinning the pill on a future non-pill pause.
        _pausedFromPill = false;
        _observedPausedAfterPillTap = false;
      }
    }
    setState(() {});
  }

  void _onTogglePlayFromPill() {
    final player = widget.player;
    if (!player.isReady) return;
    if (player.isPlaying) {
      setState(() {
        _pausedFromPill = true;
        _observedPausedAfterPillTap = false;
      });
    } else if (_pausedFromPill) {
      setState(() {
        _pausedFromPill = false;
        _observedPausedAfterPillTap = false;
      });
    }
    unawaited(player.togglePlay());
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    final palette = widget.palette;
    if (!widget.isActiveAudioBook || (!player.isPlaying && !_pausedFromPill)) {
      return const SizedBox.shrink();
    }
    final durMs = player.duration?.inMilliseconds ?? 0;
    final progress = durMs > 0
        ? (player.position.inMilliseconds / durMs).clamp(0.0, 1.0)
        : 0.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _FloatingAudioPillMetrics.resolve(
          context,
          maxWidth: constraints.maxWidth,
          maxHeight: constraints.maxHeight,
        );
        if (metrics == null) {
          return const SizedBox.shrink();
        }
        final iconInk = palette.ink.withValues(alpha: 0.85);

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            _kFloatingAudioHorizontalMargin,
            _kFloatingAudioTopGap,
            _kFloatingAudioHorizontalMargin,
            _kFloatingAudioBottomGap,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // Absorb taps on the pill without advertising a tap action.
            excludeFromSemantics: true,
            onTap: () {},
            child: Container(
              key: const ValueKey<String>('reader-floating-audio-pill'),
              height: metrics.pillHeight,
              width: metrics.pillWidth,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: readerSurfaceChrome(palette),
                borderRadius: BorderRadius.circular(metrics.pillHeight / 2.0),
                border: Border.all(color: palette.line, width: 0.5),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: palette.isDark ? 0.42 : 0.16,
                    ),
                    blurRadius: 20,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: SizedBox(
                  width: metrics.innerWidth,
                  height: metrics.pillHeight,
                  // Keep the row together and preserve its visual order
                  // when the FittedBox scales the controls.
                  child: Semantics(
                    container: true,
                    explicitChildNodes: true,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _FloatingSkipBtn(
                          icon: CupertinoIcons.gobackward_15,
                          tooltip: 'Back 15 seconds',
                          sortKey: const OrdinalSortKey(0),
                          color: iconInk,
                          buttonSize: metrics.skipButtonSize,
                          iconSize: metrics.skipIconSize,
                          onTap: player.isReady
                              ? () => player.skip(-kAudiobookSkipInterval)
                              : null,
                        ),
                        _CirclePlayBtn(
                          player: player,
                          palette: palette,
                          diameter: metrics.playDiameter,
                          iconSize: metrics.playIconSize,
                          onPressed: _onTogglePlayFromPill,
                          sortKey: const OrdinalSortKey(1),
                        ),
                        _FloatingSkipBtn(
                          icon: CupertinoIcons.goforward_15,
                          tooltip: 'Forward 15 seconds',
                          sortKey: const OrdinalSortKey(2),
                          color: iconInk,
                          buttonSize: metrics.skipButtonSize,
                          iconSize: metrics.skipIconSize,
                          onTap: player.isReady
                              ? () => player.skip(kAudiobookSkipInterval)
                              : null,
                        ),
                        Semantics(
                          container: true,
                          sortKey: const OrdinalSortKey(3),
                          label: 'Audio progress',
                          value: '${(progress * 100).round()}%',
                          child: SizedBox(
                            width: metrics.scrubberWidth,
                            height: metrics.scrubberHeight,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(
                                metrics.scrubberHeight / 2.0,
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  ColoredBox(color: palette.line),
                                  FractionallySizedBox(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: progress,
                                    child: ColoredBox(color: palette.accent),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          sortKey: const OrdinalSortKey(4),
                          label: 'Show audio controls',
                          onTap: widget.onExpand,
                          excludeSemantics: true,
                          child: Tooltip(
                            message: 'Show audio controls',
                            child: Material(
                              color: Colors.transparent,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: widget.onExpand,
                                child: SizedBox(
                                  width: metrics.expandButtonSize,
                                  height: metrics.expandButtonSize,
                                  child: Icon(
                                    Icons.keyboard_arrow_up_rounded,
                                    size: metrics.expandIconSize,
                                    color: palette.muted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FloatingSkipBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final OrdinalSortKey sortKey;
  final Color color;
  final double buttonSize;
  final double iconSize;
  final VoidCallback? onTap;

  const _FloatingSkipBtn({
    required this.icon,
    required this.tooltip,
    required this.sortKey,
    required this.color,
    this.buttonSize = 32,
    this.iconSize = 20,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      sortKey: sortKey,
      enabled: onTap != null,
      label: tooltip,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: buttonSize,
              height: buttonSize,
              child: Icon(icon, size: iconSize, color: color),
            ),
          ),
        ),
      ),
    );
  }
}

/// Floating book-switch bar rendered inside [ReaderShell]'s reserved floating
/// audio strip while reader chrome is hidden and another audiobook owns the
/// shared player. Shares the same reserved strip as [ReaderFloatingAudioControl]
/// so switching playback onto this book never reflows the page.
class _FloatingSwitchToAudiobookBar extends StatelessWidget {
  final String activeBookTitle;
  final bool activeBookPlaying;
  final VoidCallback? onTap;
  final ReaderPalette palette;

  const _FloatingSwitchToAudiobookBar({
    required this.activeBookTitle,
    required this.activeBookPlaying,
    required this.onTap,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = activeBookTitle.isNotEmpty
        ? '“$activeBookTitle” is ${activeBookPlaying ? 'playing' : 'paused'}'
        : (activeBookPlaying
              ? 'Another audiobook is playing'
              : 'Another audiobook is paused');
    return LayoutBuilder(
      builder: (context, constraints) {
        final pill = _FloatingAudioPillMetrics.resolve(
          context,
          maxWidth: constraints.maxWidth,
          maxHeight: constraints.maxHeight,
        );
        if (pill == null) return const SizedBox.shrink();

        final maxCardWidth = math.min(
          420.0,
          math.max(0.0, constraints.maxWidth - 2.0 * _kFloatingAudioHorizontalMargin),
        );
        final maxCardHeight = math.max(
          pill.pillHeight,
          constraints.maxHeight -
              _kFloatingAudioTopGap -
              _kFloatingAudioBottomGap,
        );
        final radius = BorderRadius.circular(pill.pillHeight / 2.0);
        final iconSize = (24.0 * pill.scale).roundToDouble();

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            _kFloatingAudioHorizontalMargin,
            _kFloatingAudioTopGap,
            _kFloatingAudioHorizontalMargin,
            _kFloatingAudioBottomGap,
          ),
          child: Semantics(
            button: true,
            label: 'Play this audiobook',
            value: subtitle,
            onTap: onTap,
            excludeSemantics: true,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: maxCardWidth,
                minHeight: pill.pillHeight,
                maxHeight: maxCardHeight,
              ),
              child: DecoratedBox(
                key: const ValueKey<String>('reader-floating-switch-bar'),
                decoration: BoxDecoration(
                  color: readerSurfaceChrome(palette),
                  borderRadius: radius,
                  border: Border.all(
                    color: palette.line,
                    width: _kFloatingSwitchBorderWidth,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: palette.isDark ? 0.42 : 0.16,
                      ),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Material(
                  color: Colors.transparent,
                  borderRadius: radius,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    borderRadius: radius,
                    onTap: onTap,
                    child: SingleChildScrollView(
                      physics: const ClampingScrollPhysics(),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: _kFloatingSwitchVerticalPadding,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.play_circle_filled,
                              size: iconSize,
                              color: palette.accent,
                            ),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Play this audiobook',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    strutStyle: _kSwitchBarTitleStrut,
                                    style: _kSwitchBarTitleStyle.copyWith(
                                      color: palette.ink,
                                    ),
                                  ),
                                  const SizedBox(
                                    height: _kFloatingSwitchTitleSubtitleGap,
                                  ),
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    strutStyle: _kSwitchBarSubtitleStrut,
                                    style: _kSwitchBarSubtitleStyle.copyWith(
                                      color: palette.muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Matches Apple `ReaderView.switchToAudiobookBar`: another audiobook owns
/// the shared player, so offer a single tap to switch playback onto THIS book
/// without leaving this reader or interrupting the other book until tapped.
class _SwitchToAudiobookBar extends StatelessWidget {
  final String activeBookTitle;
  final bool activeBookPlaying;
  final VoidCallback? onTap;
  final ReaderPalette palette;

  const _SwitchToAudiobookBar({
    required this.activeBookTitle,
    required this.activeBookPlaying,
    required this.onTap,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final subtitle = activeBookTitle.isNotEmpty
        ? '“$activeBookTitle” is ${activeBookPlaying ? 'playing' : 'paused'}'
        : (activeBookPlaying
              ? 'Another audiobook is playing'
              : 'Another audiobook is paused');
    return Semantics(
      button: true,
      label: 'Play this audiobook',
      child: Material(
        key: const ValueKey<String>('reader-switch-audio-bar'),
        color: readerSurfaceChrome(palette),
        child: InkWell(
          onTap: onTap,
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: palette.line, width: 0.5)),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.play_circle_filled,
                    size: 24,
                    color: palette.accent,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Play this audiobook',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: palette.muted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AttachAudiobookBar extends StatelessWidget {
  final VoidCallback onTap;
  final ReaderPalette palette;
  const _AttachAudiobookBar({required this.onTap, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('reader-attach-audio-bar'),
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        border: Border(top: BorderSide(color: palette.line, width: 0.5)),
      ),
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              child: Row(
                children: [
                  Icon(
                    Icons.headphones_outlined,
                    size: 18,
                    color: palette.muted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'No audiobook attached',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: palette.muted, fontSize: 14),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Semantics(
                    button: true,
                    label: 'Attach audiobook',
                    onTap: onTap,
                    excludeSemantics: true,
                    child: Material(
                      color: palette.accent,
                      borderRadius: BorderRadius.circular(18),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: onTap,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add, size: 16, color: palette.background),
                              const SizedBox(width: 4),
                              Text(
                                'Attach…',
                                style: TextStyle(
                                  color: palette.background,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _ReadAlongMenuAction { off, word, sentence, realign }

class _FullAudioPanel extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final ReaderPalette palette;
  final String chapterLabel;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final bool hasAlignment;
  final bool isAligning;
  final VoidCallback onAlign;
  final VoidCallback onChapters;
  final VoidCallback? onBedside;
  final Future<void> Function(double seconds)? onSeek;
  final Future<void> Function(Duration delta)? onSkip;

  const _FullAudioPanel({
    required this.player,
    required this.palette,
    required this.chapterLabel,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    required this.hasAlignment,
    required this.isAligning,
    required this.onAlign,
    required this.onChapters,
    this.onBedside,
    this.onSeek,
    this.onSkip,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final pos = player.position;
        final dur = player.duration ?? Duration.zero;
        final maxMs = math.max(1, dur.inMilliseconds);
        final valMs = pos.inMilliseconds.clamp(0, maxMs);

        return Container(
          key: const ValueKey<String>('reader-full-audio-panel'),
          width: double.infinity,
          decoration: BoxDecoration(
            color: readerSurfaceChrome(palette),
            border: Border(top: BorderSide(color: palette.line, width: 0.5)),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final shellHeight =
                  _ReaderShellMetrics.heightOf(context) ??
                  MediaQuery.sizeOf(context).height;
              final shortViewport = shellHeight < 500;
              final tightHeight =
                  constraints.hasBoundedHeight && constraints.maxHeight < 170;
              final compact = shortViewport || tightHeight;

              final body = Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: compact
                      ? _buildCompactBody(
                          context,
                          pos: pos,
                          dur: dur,
                          maxMs: maxMs,
                          valMs: valMs,
                        )
                      : _buildStandardBody(
                          context,
                          pos: pos,
                          dur: dur,
                          maxMs: maxMs,
                          valMs: valMs,
                        ),
                ),
              );
              if (!constraints.hasBoundedHeight) {
                return body;
              }
              return SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: body,
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildStandardBody(
    BuildContext context, {
    required Duration pos,
    required Duration dur,
    required int maxMs,
    required int valMs,
  }) {
    final chips = _buildChips();
    final iconInk = palette.ink.withValues(alpha: 0.85);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 10, 22, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildScrubber(context, maxMs: maxMs, valMs: valMs),
          const SizedBox(height: 2),
          Row(
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    formatDuration(pos),
                    maxLines: 1,
                    style: _timeStyle(palette.muted),
                  ),
                ),
              ),
              Expanded(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    chapterLabel,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ),
              ),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    formatDuration(dur),
                    maxLines: 1,
                    style: _timeStyle(palette.muted),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _PanelSkipBtn(
                icon: CupertinoIcons.gobackward_15,
                tooltip: 'Back 15 seconds',
                diameter: 40,
                iconSize: 26,
                color: iconInk,
                onTap: player.isReady
                    ? () => (onSkip ?? player.skip)(-kAudiobookSkipInterval)
                    : null,
              ),
              const SizedBox(width: 28),
              _CirclePlayBtn(
                player: player,
                palette: palette,
                diameter: 52,
                iconSize: 28,
              ),
              const SizedBox(width: 28),
              _PanelSkipBtn(
                icon: CupertinoIcons.goforward_15,
                tooltip: 'Forward 15 seconds',
                diameter: 40,
                iconSize: 26,
                color: iconInk,
                onTap: player.isReady
                    ? () => (onSkip ?? player.skip)(kAudiobookSkipInterval)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 8,
              children: chips,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactBody(
    BuildContext context, {
    required Duration pos,
    required Duration dur,
    required int maxMs,
    required int valMs,
  }) {
    final chips = _buildChips();
    final iconInk = palette.ink.withValues(alpha: 0.85);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              // Leave room for the scrubber at large text scales, and let
              // shorter timestamps use only the width they need.
              final gap = math.min(8.0, constraints.maxWidth / 4);
              final timestampWidth = (constraints.maxWidth - 2 * gap) / 4;
              Widget timestamp(Duration time) => ConstrainedBox(
                constraints: BoxConstraints(maxWidth: timestampWidth),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    formatDuration(time),
                    maxLines: 1,
                    style: _timeStyle(palette.muted),
                  ),
                ),
              );
              return Row(
                children: [
                  timestamp(pos),
                  SizedBox(width: gap),
                  Expanded(
                    child: _buildScrubber(context, maxMs: maxMs, valMs: valMs),
                  ),
                  SizedBox(width: gap),
                  timestamp(dur),
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _PanelSkipBtn(
                icon: CupertinoIcons.gobackward_15,
                tooltip: 'Back 15 seconds',
                diameter: 34,
                iconSize: 22,
                color: iconInk,
                onTap: player.isReady
                    ? () => (onSkip ?? player.skip)(-kAudiobookSkipInterval)
                    : null,
              ),
              const SizedBox(width: 6),
              _CirclePlayBtn(
                player: player,
                palette: palette,
                diameter: 40,
                iconSize: 22,
              ),
              const SizedBox(width: 6),
              _PanelSkipBtn(
                icon: CupertinoIcons.goforward_15,
                tooltip: 'Forward 15 seconds',
                diameter: 34,
                iconSize: 22,
                color: iconInk,
                onTap: player.isReady
                    ? () => (onSkip ?? player.skip)(kAudiobookSkipInterval)
                    : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < chips.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          chips[i],
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScrubber(
    BuildContext context, {
    required int maxMs,
    required int valMs,
  }) {
    return Semantics(
      label: 'Audiobook position',
      child: SizedBox(
        height: 24,
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: palette.accent,
            inactiveTrackColor: palette.line,
            thumbColor: palette.accent,
            overlayColor: palette.accent.withValues(alpha: 0.16),
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          ),
          child: Slider(
            min: 0,
            max: maxMs.toDouble(),
            value: valMs.toDouble(),
            semanticFormatterCallback: (v) =>
                formatDuration(Duration(milliseconds: v.round())),
            onChanged: player.isReady
                ? (v) => (onSeek ?? player.seekSeconds)(v / 1000.0)
                : null,
          ),
        ),
      ),
    );
  }

  List<Widget> _buildChips() => [
    _SpeedChip(player: player, palette: palette),
    _SleepChip(player: player, palette: palette),
    if (hasAlignment)
      _ReadAlongChip(
        mode: readAlongMode,
        isAligning: isAligning,
        onChanged: onReadAlongModeChanged,
        onRealign: onAlign,
        palette: palette,
      )
    else
      _AlignChip(isAligning: isAligning, onTap: onAlign, palette: palette),
    _ActionChip(
      label: 'Chapters',
      palette: palette,
      onTap: onChapters,
    ),
    if (onBedside != null)
      _ActionChip(
        key: const ValueKey<String>('reader-bedside-chip'),
        label: 'Bedside',
        palette: palette,
        onTap: onBedside!,
      ),
  ];

  static TextStyle _timeStyle(Color c) => TextStyle(
    color: c,
    fontSize: 12,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

class _CirclePlayBtn extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final ReaderPalette palette;
  final double diameter;
  final double iconSize;
  final VoidCallback? onPressed;
  final OrdinalSortKey? sortKey;

  const _CirclePlayBtn({
    required this.player,
    required this.palette,
    required this.diameter,
    required this.iconSize,
    this.onPressed,
    this.sortKey,
  });

  @override
  Widget build(BuildContext context) {
    final label = player.isPlaying ? 'Pause' : 'Play';
    final onTap = player.isReady ? (onPressed ?? player.togglePlay) : null;
    return Semantics(
      button: true,
      sortKey: sortKey,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: Material(
          color: palette.accent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: diameter,
              height: diameter,
              child: Icon(
                player.isPlaying ? Icons.pause : Icons.play_arrow,
                color: palette.onAccent,
                size: iconSize,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelSkipBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final double diameter;
  final double iconSize;
  final Color color;
  final VoidCallback? onTap;

  const _PanelSkipBtn({
    required this.icon,
    required this.tooltip,
    required this.diameter,
    required this.iconSize,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: tooltip,
      onTap: onTap,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: diameter,
              height: diameter,
              child: Icon(icon, size: iconSize, color: color),
            ),
          ),
        ),
      ),
    );
  }
}

class _PanelChipSurface extends StatelessWidget {
  final String label;
  final ReaderPalette palette;
  final bool active;
  final bool emphasized;
  final Widget? leading;

  const _PanelChipSurface({
    required this.label,
    required this.palette,
    this.active = false,
    this.emphasized = false,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    final bg = emphasized
        ? palette.accent
        : active
        ? palette.accent.withValues(alpha: 0.16)
        : palette.line;
    final fg = emphasized
        ? palette.background
        : active
        ? palette.accent
        : palette.ink;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontWeight: emphasized || active
                  ? FontWeight.w600
                  : FontWeight.w500,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionChip extends StatelessWidget {
  final String label;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _ActionChip({
    super.key,
    required this.label,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: true,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: _PanelChipSurface(label: label, palette: palette),
        ),
      ),
    );
  }
}

class _SpeedChip extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final ReaderPalette palette;

  const _SpeedChip({required this.player, required this.palette});

  static String _formatSpeed(double rate) {
    if ((rate - rate.roundToDouble()).abs() < 0.001) {
      return '${rate.round()}×';
    }
    final fixed = rate.toStringAsFixed(2);
    final trimmed = fixed.endsWith('0')
        ? fixed.substring(0, fixed.length - 1)
        : fixed;
    return '$trimmed×';
  }

  @override
  Widget build(BuildContext context) {
    final nonDefault = (player.rate - 1.0).abs() > 0.001;
    return PopupMenuButton<double>(
      tooltip: 'Playback speed',
      color: palette.background,
      onSelected: player.setRate,
      itemBuilder: (_) => [
        for (final r in kAudiobookPlaybackRates)
          PopupMenuItem<double>(
            value: r,
            child: Text(
              _formatSpeed(r),
              style: TextStyle(
                color: (r - player.rate).abs() < 0.001
                    ? palette.accent
                    : palette.ink,
                fontWeight: (r - player.rate).abs() < 0.001
                    ? FontWeight.w600
                    : FontWeight.w400,
              ),
            ),
          ),
      ],
      child: Semantics(
        button: true,
        label: 'Playback speed ${_formatSpeed(player.rate)}',
        excludeSemantics: true,
        child: _PanelChipSurface(
          label: _formatSpeed(player.rate),
          palette: palette,
          active: nonDefault,
        ),
      ),
    );
  }
}

class _SleepChip extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final ReaderPalette palette;

  const _SleepChip({required this.player, required this.palette});

  static const _options = <(String, Duration?)>[
    ('Off', null),
    ('5 min', Duration(minutes: 5)),
    ('15 min', Duration(minutes: 15)),
    ('30 min', Duration(minutes: 30)),
    ('45 min', Duration(minutes: 45)),
    ('60 min', Duration(minutes: 60)),
  ];

  @override
  Widget build(BuildContext context) {
    final left = player.sleepRemaining;
    final label = left == null
        ? 'Sleep'
        : (left.inSeconds >= 60
              ? '${(left.inSeconds / 60).ceil()}m'
              : '${left.inSeconds}s');
    return PopupMenuButton<Duration?>(
      tooltip: 'Sleep timer',
      color: palette.background,
      onSelected: player.setSleepTimer,
      itemBuilder: (_) => [
        for (final (l, d) in _options)
          PopupMenuItem<Duration?>(
            value: d,
            child: Text(l, style: TextStyle(color: palette.ink)),
          ),
      ],
      child: Semantics(
        button: true,
        label: 'Sleep timer $label',
        excludeSemantics: true,
        child: _PanelChipSurface(
          label: label,
          palette: palette,
          active: player.hasSleepTimer,
        ),
      ),
    );
  }
}

class _ReadAlongChip extends StatelessWidget {
  final ReadAlongMode mode;
  final bool isAligning;
  final ValueChanged<ReadAlongMode> onChanged;
  final VoidCallback onRealign;
  final ReaderPalette palette;

  const _ReadAlongChip({
    required this.mode,
    required this.isAligning,
    required this.onChanged,
    required this.onRealign,
    required this.palette,
  });

  static String _labelFor(ReadAlongMode m) => switch (m) {
    ReadAlongMode.off => 'Off',
    ReadAlongMode.word => 'Word',
    ReadAlongMode.sentence => 'Sentence',
  };

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<_ReadAlongMenuAction>(
      tooltip: 'Read-along highlight',
      color: palette.background,
      onSelected: (action) {
        switch (action) {
          case _ReadAlongMenuAction.off:
            onChanged(ReadAlongMode.off);
          case _ReadAlongMenuAction.word:
            onChanged(ReadAlongMode.word);
          case _ReadAlongMenuAction.sentence:
            onChanged(ReadAlongMode.sentence);
          case _ReadAlongMenuAction.realign:
            if (!isAligning) onRealign();
        }
      },
      itemBuilder: (_) => [
        for (final entry in const [
          (_ReadAlongMenuAction.sentence, ReadAlongMode.sentence, 'Sentence'),
          (_ReadAlongMenuAction.word, ReadAlongMode.word, 'Word'),
          (_ReadAlongMenuAction.off, ReadAlongMode.off, 'Off'),
        ])
          PopupMenuItem<_ReadAlongMenuAction>(
            value: entry.$1,
            child: Text(
              entry.$3,
              style: TextStyle(
                color: mode == entry.$2 ? palette.accent : palette.ink,
                fontWeight: mode == entry.$2
                    ? FontWeight.w600
                    : FontWeight.w400,
              ),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<_ReadAlongMenuAction>(
          value: _ReadAlongMenuAction.realign,
          enabled: !isAligning,
          child: Text(
            isAligning ? 'Aligning…' : 'Re-align audio',
            style: TextStyle(
              color: isAligning ? palette.muted : palette.accent,
            ),
          ),
        ),
      ],
      child: Semantics(
        button: true,
        label: 'Read-along highlight ${_labelFor(mode)}',
        excludeSemantics: true,
        child: _PanelChipSurface(
          label: _labelFor(mode),
          palette: palette,
          leading: isAligning
              ? SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(palette.accent),
                  ),
                )
              : null,
        ),
      ),
    );
  }
}

class _AlignChip extends StatelessWidget {
  final bool isAligning;
  final VoidCallback onTap;
  final ReaderPalette palette;

  const _AlignChip({
    required this.isAligning,
    required this.onTap,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final onPressed = isAligning ? null : onTap;
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: isAligning ? 'Aligning audio' : 'Align audio with text',
      onTap: onPressed,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onPressed,
          child: _PanelChipSurface(
            label: isAligning ? 'Aligning…' : 'Align',
            palette: palette,
            emphasized: true,
            leading: isAligning
                ? SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation(palette.background),
                    ),
                  )
                : Icon(Icons.auto_awesome, size: 13, color: palette.background),
          ),
        ),
      ),
    );
  }
}

// (Alignment progress UI moved to `alignment_progress_screen.dart` so both
// ReaderScreen and LibraryScreen share one reading-themed view.)
