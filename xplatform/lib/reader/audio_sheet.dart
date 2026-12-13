import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../audio/audio_player.dart';
import '../persistence/library_storage.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Full-controls audio modal sheet (still reachable from the reader overflow
/// menu). Applies an explicit [ReaderPalette] when supplied so Paper, White,
/// Sepia, Dark, and Black reader themes stay visually consistent.
class AudioSheet extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final StoredBook book;
  final bool hasAlignment;
  final bool isAligning;
  final VoidCallback onAlign;
  final VoidCallback? onBedside;
  final Future<void> Function(double seconds)? onSeek;
  final Future<void> Function(Duration delta)? onSkip;
  final ReaderPalette? palette;

  const AudioSheet({
    super.key,
    required this.player,
    required this.book,
    required this.hasAlignment,
    required this.isAligning,
    required this.onAlign,
    this.onBedside,
    this.onSeek,
    this.onSkip,
    this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final effectivePalette = palette ?? resolveCurrentReaderPalette(context);
    final colors = readerColorsFromPalette(effectivePalette);
    final bg = effectivePalette.background;
    final ink = effectivePalette.ink;
    final inkSoft = colors.inkSoft;
    final muted = effectivePalette.muted;
    final accent = effectivePalette.accent;
    final onAccent = effectivePalette.onAccent;
    final line = effectivePalette.line;
    final chipBg = colors.canvasCool;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableHeight = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height;
        final isShortViewport = availableHeight < 500;
        final handleGap = isShortViewport ? 10.0 : 18.0;
        final authorGap = isShortViewport ? 8.0 : 22.0;
        final transportGap = isShortViewport ? 8.0 : 14.0;
        final pillsGap = isShortViewport ? 12.0 : 22.0;
        final bottomGap = isShortViewport ? 12.0 : 24.0;

        return Theme(
          data: buildReaderThemeData(
            effectivePalette,
            platform: Theme.of(context).platform,
          ),
          child: DraggableScrollableSheet(
      initialChildSize: isShortViewport ? 0.88 : 0.55,
      minChildSize: 0.40,
      maxChildSize: isShortViewport ? 0.96 : 0.90,
      expand: false,
      builder: (_, scroll) => Container(
        key: const ValueKey<String>('reader_audio_sheet_surface'),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          border: Border(top: BorderSide(color: line)),
        ),
        child: SafeArea(
          top: false,
          child: ListenableBuilder(
          listenable: player,
          builder: (_, _) {
            final pos = player.position;
            final dur = player.duration ?? Duration.zero;
            final maxMs = dur.inMilliseconds <= 0 ? 1 : dur.inMilliseconds;
            return SingleChildScrollView(
              controller: scroll,
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: line,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  SizedBox(height: handleGap),
                  Text(
                    book.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    book.author,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: muted, fontSize: 12),
                  ),
                  SizedBox(height: authorGap),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      activeTrackColor: accent,
                      inactiveTrackColor: line,
                      thumbColor: accent,
                      overlayColor: accent.withValues(alpha: 0.18),
                      trackHeight: 4,
                    ),
                    child: Slider(
                      min: 0,
                      max: maxMs.toDouble(),
                      value: pos.inMilliseconds.clamp(0, maxMs).toDouble(),
                      onChanged: (v) =>
                          (onSeek ?? player.seekSeconds)(v / 1000.0),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(formatDuration(pos), style: _mono(muted)),
                        Text(
                          '-${formatDuration(dur - pos > Duration.zero ? dur - pos : Duration.zero)}',
                          style: _mono(muted),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(height: transportGap),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _CircleControl(
                        icon: CupertinoIcons.gobackward_15,
                        label: 'Back 15 seconds',
                        size: 26,
                        onTap: player.isReady
                            ? () => (onSkip ?? player.skip)(
                                -kAudiobookSkipInterval,
                              )
                            : null,
                        iconColor: inkSoft,
                      ),
                      _BigPlayBtn(
                        player: player,
                        accent: accent,
                        onAccent: onAccent,
                      ),
                      _CircleControl(
                        icon: CupertinoIcons.goforward_15,
                        label: 'Forward 15 seconds',
                        size: 26,
                        onTap: player.isReady
                            ? () => (onSkip ?? player.skip)(
                                kAudiobookSkipInterval,
                              )
                            : null,
                        iconColor: inkSoft,
                      ),
                    ],
                  ),
                  SizedBox(height: pillsGap),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      _RatePill(
                        player: player,
                        bg: bg,
                        chipBg: chipBg,
                        ink: ink,
                        accent: accent,
                        line: line,
                      ),
                      _SleepPill(
                        player: player,
                        bg: bg,
                        chipBg: chipBg,
                        ink: ink,
                        accent: accent,
                        line: line,
                      ),
                      _AlignPill(
                        hasAlignment: hasAlignment,
                        isAligning: isAligning,
                        onTap: onAlign,
                        chipBg: chipBg,
                        accent: accent,
                        onAccent: onAccent,
                      ),
                      if (onBedside != null && book.audioPath != null)
                        _BedsidePill(
                          onTap: onBedside!,
                          chipBg: chipBg,
                          ink: ink,
                          accent: accent,
                          line: line,
                        ),
                    ],
                  ),
                  SizedBox(height: bottomGap),
                ],
              ),
            );
          },
        ),
        ),
      ),
      ),
        );
      },
    );
  }

  static TextStyle _mono(Color c) => TextStyle(
    color: c,
    fontSize: 12,
    fontFeatures: const [FontFeature.tabularFigures()],
  );
}

class _CircleControl extends StatelessWidget {
  final IconData icon;
  final String label;
  final double size;
  final VoidCallback? onTap;
  final Color iconColor;
  const _CircleControl({
    required this.icon,
    required this.label,
    required this.size,
    required this.onTap,
    required this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: label,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 52,
            height: 52,
            alignment: Alignment.center,
            child: Icon(icon, size: size, color: iconColor),
          ),
        ),
      ),
    );
  }
}

class _BigPlayBtn extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final Color accent;
  final Color onAccent;
  const _BigPlayBtn({
    required this.player,
    required this.accent,
    required this.onAccent,
  });

  @override
  Widget build(BuildContext context) {
    final onTap = player.isReady ? player.togglePlay : null;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: player.isPlaying ? 'Pause' : 'Play',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: accent,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: 60,
            height: 60,
            child: Icon(
              player.isPlaying ? Icons.pause : Icons.play_arrow,
              color: onAccent,
              size: 30,
            ),
          ),
        ),
      ),
    );
  }
}

class _RatePill extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final Color bg;
  final Color chipBg;
  final Color ink;
  final Color accent;
  final Color line;
  const _RatePill({
    required this.player,
    required this.bg,
    required this.chipBg,
    required this.ink,
    required this.accent,
    required this.line,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: 'Playback rate',
      color: bg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: line),
      ),
      onSelected: player.setRate,
      itemBuilder: (_) => [
        for (final r in kAudiobookPlaybackRates)
          PopupMenuItem(
            value: r,
            child: Text(
              formatPlaybackRate(r),
              style: TextStyle(
                color: r == player.rate ? accent : ink,
                fontWeight: r == player.rate
                    ? FontWeight.w600
                    : FontWeight.w400,
              ),
            ),
          ),
      ],
      child: _Pill(
        text: formatPlaybackRate(player.rate),
        icon: Icons.speed,
        chipBg: chipBg,
        ink: ink,
        accent: accent,
        line: line,
      ),
    );
  }
}

class _SleepPill extends StatelessWidget {
  final InkAndEchoAudioPlayer player;
  final Color bg;
  final Color chipBg;
  final Color ink;
  final Color accent;
  final Color line;
  const _SleepPill({
    required this.player,
    required this.bg,
    required this.chipBg,
    required this.ink,
    required this.accent,
    required this.line,
  });

  @override
  Widget build(BuildContext context) {
    const options = <(String, Duration?)>[
      ('Off', null),
      ('15 min', Duration(minutes: 15)),
      ('30 min', Duration(minutes: 30)),
      ('45 min', Duration(minutes: 45)),
      ('60 min', Duration(minutes: 60)),
    ];
    final left = player.sleepRemaining;
    final label = left == null
        ? 'Sleep'
        : (left.inSeconds >= 60
              ? '${(left.inSeconds / 60).ceil()}m'
              : '${left.inSeconds}s');
    return PopupMenuButton<Duration?>(
      tooltip: 'Sleep timer',
      color: bg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: line),
      ),
      onSelected: player.setSleepTimer,
      itemBuilder: (_) => [
        for (final (l, d) in options)
          PopupMenuItem(
            value: d,
            child: Text(l, style: TextStyle(color: ink)),
          ),
      ],
      child: _Pill(
        text: label,
        icon: Icons.bedtime_outlined,
        chipBg: chipBg,
        ink: ink,
        accent: accent,
        line: line,
        active: player.hasSleepTimer,
      ),
    );
  }
}

class _AlignPill extends StatelessWidget {
  final bool hasAlignment;
  final bool isAligning;
  final VoidCallback onTap;
  final Color chipBg;
  final Color accent;
  final Color onAccent;
  const _AlignPill({
    required this.hasAlignment,
    required this.isAligning,
    required this.onTap,
    required this.chipBg,
    required this.accent,
    required this.onAccent,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: hasAlignment ? chipBg : accent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: isAligning ? null : onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isAligning)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation(
                      hasAlignment ? accent : onAccent,
                    ),
                  ),
                )
              else
                Icon(
                  hasAlignment ? Icons.refresh : Icons.auto_awesome,
                  size: 14,
                  color: hasAlignment ? accent : onAccent,
                ),
              const SizedBox(width: 6),
              Text(
                hasAlignment ? 'Re-align' : 'Align',
                style: TextStyle(
                  color: hasAlignment ? accent : onAccent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BedsidePill extends StatelessWidget {
  final VoidCallback onTap;
  final Color chipBg;
  final Color ink;
  final Color accent;
  final Color line;

  const _BedsidePill({
    required this.onTap,
    required this.chipBg,
    required this.ink,
    required this.accent,
    required this.line,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: true,
      label: 'Bedside',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        key: const ValueKey<String>('audio_sheet_bedside_pill'),
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onTap,
          child: _Pill(
            text: 'Bedside',
            icon: Icons.nights_stay_outlined,
            chipBg: chipBg,
            ink: ink,
            accent: accent,
            line: line,
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final IconData icon;
  final Color chipBg;
  final Color ink;
  final Color accent;
  final Color line;
  final bool active;
  const _Pill({
    required this.text,
    required this.icon,
    required this.chipBg,
    required this.ink,
    required this.accent,
    required this.line,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final fg = active ? accent : ink;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: active ? accent.withValues(alpha: 0.16) : chipBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: active ? accent : line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 6),
          Text(
            text,
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
