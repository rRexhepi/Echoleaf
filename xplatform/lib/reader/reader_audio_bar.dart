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
    );
  }
}

/// Floating playback pill shown over the page while reader chrome is hidden
/// and this book's audiobook is actively playing (or paused directly from this
/// pill until resumed or full bars are shown).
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
        if (constraints.maxHeight < 64 || constraints.maxWidth < 120) {
          return const SizedBox.shrink();
        }
        // Float cleanly above the 46 px global progress footer (mockup:
        // bottom 52 px), clamping down only on very short viewports.
        final bottomInset = math.min(
          52.0,
          math.max(6.0, constraints.maxHeight - 58.0),
        );
        final maxPillWidth = math.min(248.0, constraints.maxWidth - 24.0);
        final iconInk = palette.ink.withValues(alpha: 0.85);

        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: Container(
                height: 50,
                width: maxPillWidth,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: palette.chrome,
                  borderRadius: BorderRadius.circular(25),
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
                    width: 232,
                    height: 50,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _FloatingSkipBtn(
                          icon: CupertinoIcons.gobackward_15,
                          tooltip: 'Back 15 seconds',
                          color: iconInk,
                          onTap: player.isReady
                              ? () => player.skip(-kAudiobookSkipInterval)
                              : null,
                        ),
                        _CirclePlayBtn(
                          player: player,
                          palette: palette,
                          diameter: 34,
                          iconSize: 20,
                          onPressed: _onTogglePlayFromPill,
                        ),
                        _FloatingSkipBtn(
                          icon: CupertinoIcons.goforward_15,
                          tooltip: 'Forward 15 seconds',
                          color: iconInk,
                          onTap: player.isReady
                              ? () => player.skip(kAudiobookSkipInterval)
                              : null,
                        ),
                        Semantics(
                          label: 'Audio progress',
                          value: '${(progress * 100).round()}%',
                          child: SizedBox(
                            width: 54,
                            height: 3,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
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
                          label: 'Show audio controls',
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
                                  width: 30,
                                  height: 30,
                                  child: Icon(
                                    Icons.keyboard_arrow_up_rounded,
                                    size: 22,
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
  final Color color;
  final VoidCallback? onTap;

  const _FloatingSkipBtn({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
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
              width: 32,
              height: 32,
              child: Icon(icon, size: 20, color: color),
            ),
          ),
        ),
      ),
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
        color: palette.chrome,
        child: InkWell(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line, width: 0.5)),
            ),
            child: Row(
              children: [
                Icon(Icons.play_circle_filled, size: 24, color: palette.accent),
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
      decoration: BoxDecoration(
        color: palette.chrome,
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
          width: double.infinity,
          decoration: BoxDecoration(
            color: palette.chrome,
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

              return SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                child: Center(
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
                ),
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
              Text(formatDuration(pos), style: _timeStyle(palette.muted)),
              Expanded(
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
              Text(formatDuration(dur), style: _timeStyle(palette.muted)),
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
                    ? () => player.skip(-kAudiobookSkipInterval)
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
                    ? () => player.skip(kAudiobookSkipInterval)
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
          Row(
            children: [
              Text(formatDuration(pos), style: _timeStyle(palette.muted)),
              const SizedBox(width: 8),
              Expanded(
                child: _buildScrubber(context, maxMs: maxMs, valMs: valMs),
              ),
              const SizedBox(width: 8),
              Text(formatDuration(dur), style: _timeStyle(palette.muted)),
            ],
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
                    ? () => player.skip(-kAudiobookSkipInterval)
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
                    ? () => player.skip(kAudiobookSkipInterval)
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
                ? (v) => player.seekSeconds(v / 1000.0)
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

  const _CirclePlayBtn({
    required this.player,
    required this.palette,
    required this.diameter,
    required this.iconSize,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final label = player.isPlaying ? 'Pause' : 'Play';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Tooltip(
        message: label,
        child: Material(
          color: palette.accent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: player.isReady ? (onPressed ?? player.togglePlay) : null,
            child: SizedBox(
              width: diameter,
              height: diameter,
              child: Icon(
                player.isPlaying ? Icons.pause : Icons.play_arrow,
                color: palette.background,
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
      label: tooltip,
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
    required this.label,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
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
    return Semantics(
      button: true,
      label: isAligning ? 'Aligning audio' : 'Align audio with text',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: isAligning ? null : onTap,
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

// ---------------------------------------------------------------------------
// Alignment fullscreen — first-run overlay matching iOS `alignmentFullscreen`.
// ---------------------------------------------------------------------------
class _CoverThumb extends StatelessWidget {
  final StoredBook book;
  final InkAndEchoColors colors;
  const _CoverThumb({required this.book, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120,
      height: 180,
      decoration: BoxDecoration(
        color: colors.canvasDeep,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: colors.hairline),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: book.coverPath != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Image.file(File(book.coverPath!), fit: BoxFit.cover),
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(
                  book.title,
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.inkSoft,
                    fontSize: 12,
                    height: 1.2,
                  ),
                ),
              ),
            ),
    );
  }
}

class _PhaseTick extends StatelessWidget {
  final String label;
  final bool isActive;
  final bool isDone;
  final InkAndEchoColors colors;
  const _PhaseTick({
    required this.label,
    required this.isActive,
    required this.isDone,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final dotColor = isActive
        ? colors.accent
        : isDone
        ? colors.accent.withValues(alpha: 0.55)
        : colors.hairlineStrong;
    final textColor = isActive ? colors.ink : colors.inkMuted;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(height: 6),
        Text(
          label,
          style: TextStyle(
            color: textColor,
            fontSize: 10,
            fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
            letterSpacing: 0.6,
          ),
        ),
      ],
    );
  }
}
