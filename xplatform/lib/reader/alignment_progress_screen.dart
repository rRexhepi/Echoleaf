import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../alignment/alignment_service.dart';
import '../audio/audio_player.dart' show formatDuration;
import '../persistence/library_storage.dart';
import '../platform/form_factor.dart';
import '../state/library_store.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Opens the full-screen reading-themed alignment progress view for [book] /
/// [job]. Can be launched from either [ReaderScreen] or [LibraryScreen];
/// choosing "Continue in background" or pressing Back pops directly back to
/// whichever screen opened it while alignment continues running in [store].
Future<void> openAlignmentProgressScreen({
  required BuildContext context,
  required LibraryStore store,
  required StoredBook book,
  required AlignmentJob job,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      settings: RouteSettings(name: 'alignment-progress/${book.id}'),
      builder: (_) => AlignmentProgressScreen(
        store: store,
        book: book,
        job: job,
      ),
    ),
  );
}

/// Full-screen alignment progress view rendered strictly in the current
/// reading theme ([activeReaderSettings]), even when opened from the
/// app-themed Library screen.
class AlignmentProgressScreen extends StatefulWidget {
  final LibraryStore store;
  final StoredBook book;
  final AlignmentJob job;

  const AlignmentProgressScreen({
    super.key,
    required this.store,
    required this.book,
    required this.job,
  });

  @override
  State<AlignmentProgressScreen> createState() =>
      _AlignmentProgressScreenState();
}

class _AlignmentProgressScreenState extends State<AlignmentProgressScreen> {
  static const _phases = ['Downloading', 'Transcribing', 'Aligning'];

  Timer? _ticker;
  Duration _elapsed = Duration.zero;
  late String _lastTickerLabel;
  bool _autoPopped = false;

  @override
  void initState() {
    super.initState();
    _lastTickerLabel = widget.job.lastStage.label;
    _resetTickerForLabel(_lastTickerLabel);
    widget.job.addListener(_onJobChanged);
    if (widget.job.isCompleted) {
      _scheduleAutoPop();
    }
  }

  @override
  void didUpdateWidget(covariant AlignmentProgressScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.job != widget.job) {
      oldWidget.job.removeListener(_onJobChanged);
      widget.job.addListener(_onJobChanged);
      _lastTickerLabel = widget.job.lastStage.label;
      _resetTickerForLabel(_lastTickerLabel);
      if (widget.job.isCompleted) {
        _scheduleAutoPop();
      }
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    widget.job.removeListener(_onJobChanged);
    super.dispose();
  }

  void _onJobChanged() {
    if (!mounted) return;
    if (widget.job.isCompleted) {
      _scheduleAutoPop();
      return;
    }
    final label = widget.job.lastStage.label;
    if (label != _lastTickerLabel) {
      _lastTickerLabel = label;
      _resetTickerForLabel(label);
    }
    setState(() {});
  }

  void _dismissOwnRoute() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final nav = Navigator.of(context);
    if (route.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(route);
    }
  }

  void _scheduleAutoPop() {
    if (_autoPopped) return;
    _autoPopped = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _dismissOwnRoute());
    WidgetsBinding.instance.scheduleFrame();
  }

  void _resetTickerForLabel(String label) {
    _ticker?.cancel();
    _ticker = null;
    _elapsed = Duration.zero;
    final s = label.toLowerCase();
    if (s.contains('transcrib') || s.contains('align')) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsed += const Duration(seconds: 1));
      });
    }
  }

  int _phaseIdxFor(AlignStage stage) {
    final s = stage.label.toLowerCase();
    if (s.startsWith('downloading') ||
        s.startsWith('preparing') ||
        s.startsWith('waiting') ||
        s.startsWith('hashing')) {
      return 0;
    }
    if (s.contains('transcrib')) return 1;
    if (s.contains('align') || s.contains('done') || s.contains('cached')) {
      return 2;
    }
    return 0;
  }

  void _continueInBackground() {
    _dismissOwnRoute();
  }

  void _cancelAlignment() {
    if (widget.job.isCancelling || widget.job.isCompleted) return;
    unawaited(widget.store.cancelAlignment(widget.book.id));
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ReaderSettings>(
      valueListenable: activeReaderSettings,
      builder: (context, readerSettings, _) {
        final palette = resolveCurrentReaderPalette(
          context,
          settings: readerSettings,
        );
        final readerTheme = buildReaderThemeData(
          palette,
          platform: Theme.of(context).platform,
        );
        final stage = widget.job.lastStage;
        final isCancelling = widget.job.isCancelling;
        final pct = stage.fraction == null
            ? null
            : (stage.fraction!.clamp(0.0, 1.0) * 100).round();
        final phaseIdx = _phaseIdxFor(stage);
        final inkSoft = readerInkSoft(palette);
        final surfaceChrome = readerSurfaceChrome(palette);
        final mediaPadding = MediaQuery.paddingOf(context);
        final metrics = WindowMetrics.of(context);

        Widget buildStatusHeader() => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              isCancelling ? 'CANCELLING ALIGNMENT' : 'ALIGNING · DO NOT QUIT',
              style: TextStyle(
                color: palette.accent,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              stage.label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: palette.ink,
                fontSize: 24,
                fontWeight: FontWeight.w600,
                height: 1.2,
              ),
            ),
          ],
        );

        Widget buildDescription() => ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Text(
            'Whisper is transcribing the audiobook on this device and anchoring each paragraph to where it lands in the audio. You can leave this screen open or continue in the background while it runs.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: inkSoft,
              fontSize: 14,
              height: 1.45,
            ),
          ),
        );

        Widget buildProgressAndPhases() => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: isCancelling ? null : stage.fraction,
                      backgroundColor: palette.line,
                      valueColor: AlwaysStoppedAnimation<Color>(palette.accent),
                      minHeight: 4,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          pct != null
                              ? '$pct%'
                              : (_ticker != null
                                    ? formatDuration(_elapsed)
                                    : ''),
                          style: TextStyle(
                            color: palette.muted,
                            fontSize: 11,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          _phases[phaseIdx],
                          style: TextStyle(color: palette.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _phases.length; i++) ...[
                    if (i > 0)
                      Container(width: 28, height: 1, color: palette.line),
                    _AlignmentPhaseTick(
                      label: _phases[i],
                      isActive: i == phaseIdx,
                      isDone: i < phaseIdx,
                      palette: palette,
                    ),
                  ],
                ],
              ),
            ),
          ],
        );

        Widget buildActions() => Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: const ValueKey<String>('alignment_continue_in_background'),
              onPressed: _continueInBackground,
              style: OutlinedButton.styleFrom(
                backgroundColor: surfaceChrome,
                foregroundColor: palette.ink,
                side: BorderSide(color: palette.line),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
              ),
              child: const Text('Continue in background'),
            ),
            TextButton(
              key: const ValueKey<String>('alignment_cancel_button'),
              onPressed: isCancelling ? null : _cancelAlignment,
              style: TextButton.styleFrom(
                foregroundColor: palette.accent,
                disabledForegroundColor: palette.muted,
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
              ),
              child: Text(isCancelling ? 'Cancelling…' : 'Cancel alignment'),
            ),
          ],
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: readerSystemUiOverlayStyle(palette),
          child: Theme(
            data: readerTheme,
            child: Scaffold(
              key: const ValueKey<String>('alignment_progress_screen'),
              backgroundColor: palette.background,
              body: SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final localOrigin = Offset(
                      mediaPadding.left,
                      mediaPadding.top,
                    );
                    final localSize = constraints.biggest;

                    // Horizontal fold (tabletop or flat landscape fold):
                    // cover + live progress above, description + actions below.
                    final horizontalFold =
                        (metrics.tabletopFold ??
                                (metrics.horizontalFolds.isNotEmpty
                                    ? metrics.horizontalFolds.first
                                    : null))
                            ?.toLocal(
                              localOrigin: localOrigin,
                              localSize: localSize,
                            );
                    if (horizontalFold != null &&
                        horizontalFold.start >= 220.0 &&
                        localSize.height - horizontalFold.end >= 180.0) {
                      return Column(
                        children: [
                          SizedBox(
                            height: horizontalFold.start,
                            child: Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 28,
                                  vertical: 16,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _AlignmentCoverThumb(
                                      book: widget.book,
                                      palette: palette,
                                    ),
                                    const SizedBox(height: 16),
                                    buildStatusHeader(),
                                    const SizedBox(height: 16),
                                    buildProgressAndPhases(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          SizedBox(height: horizontalFold.thickness),
                          Expanded(
                            child: Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 28,
                                  vertical: 16,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    buildDescription(),
                                    const SizedBox(height: 24),
                                    buildActions(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    }

                    // Vertical fold(s) (unfolded Fold, book posture, off-center
                    // fold, or trifold): keep cover/title and progress/actions
                    // strictly inside fold-free panes.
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
                      if (usablePanes.length >= 2) {
                        final coverPane = usablePanes[0];
                        var progressPane = usablePanes[1];
                        for (var i = 2; i < usablePanes.length; i++) {
                          if (usablePanes[i].length > progressPane.length) {
                            progressPane = usablePanes[i];
                          }
                        }
                        if (progressPane.length >= 280.0) {
                          final betweenGap =
                              (progressPane.start - coverPane.end)
                                  .clamp(0.0, double.infinity)
                                  .toDouble();
                          final trailingGap =
                              (localSize.width - progressPane.end)
                                  .clamp(0.0, double.infinity)
                                  .toDouble();
                          return Row(
                            children: [
                              if (coverPane.start > 0)
                                SizedBox(width: coverPane.start),
                              SizedBox(
                                width: coverPane.length,
                                child: Center(
                                  child: SingleChildScrollView(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 24,
                                      vertical: 20,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _AlignmentCoverThumb(
                                          book: widget.book,
                                          palette: palette,
                                        ),
                                        const SizedBox(height: 18),
                                        Text(
                                          widget.book.title,
                                          textAlign: TextAlign.center,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: palette.ink,
                                            fontSize: 18,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        if (widget.book.author
                                            .trim()
                                            .isNotEmpty) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            widget.book.author,
                                            textAlign: TextAlign.center,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: palette.muted,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (betweenGap > 0) SizedBox(width: betweenGap),
                              SizedBox(
                                width: progressPane.length,
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 28,
                                    vertical: 20,
                                  ),
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      minHeight: (constraints.maxHeight - 40)
                                          .clamp(0.0, double.infinity),
                                      minWidth: double.infinity,
                                    ),
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        const SizedBox(height: 8),
                                        Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            buildStatusHeader(),
                                            const SizedBox(height: 14),
                                            buildDescription(),
                                            const SizedBox(height: 24),
                                            buildProgressAndPhases(),
                                          ],
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 24,
                                            bottom: 8,
                                          ),
                                          child: buildActions(),
                                        ),
                                      ],
                                    ),
                                  ),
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
                        final trailingGap = (localSize.width - widest.end)
                            .clamp(0.0, double.infinity)
                            .toDouble();
                        return Row(
                          children: [
                            if (widest.start > 0) SizedBox(width: widest.start),
                            SizedBox(
                              width: widest.length,
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 28,
                                  vertical: 20,
                                ),
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: (constraints.maxHeight - 40)
                                        .clamp(0.0, double.infinity),
                                    minWidth: double.infinity,
                                  ),
                                  child: Column(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      const SizedBox(height: 8),
                                      Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          _AlignmentCoverThumb(
                                            book: widget.book,
                                            palette: palette,
                                          ),
                                          const SizedBox(height: 28),
                                          buildStatusHeader(),
                                          const SizedBox(height: 14),
                                          buildDescription(),
                                          const SizedBox(height: 26),
                                          buildProgressAndPhases(),
                                        ],
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          top: 28,
                                          bottom: 8,
                                        ),
                                        child: buildActions(),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            if (trailingGap > 0) SizedBox(width: trailingGap),
                          ],
                        );
                      }
                    }

                    // Standard single-column layout (phone, cover, desktop).
                    return SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 20,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: (constraints.maxHeight - 40).clamp(
                            0.0,
                            double.infinity,
                          ),
                          minWidth: double.infinity,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            const SizedBox(height: 8),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                _AlignmentCoverThumb(
                                  book: widget.book,
                                  palette: palette,
                                ),
                                const SizedBox(height: 28),
                                buildStatusHeader(),
                                const SizedBox(height: 14),
                                buildDescription(),
                                const SizedBox(height: 26),
                                buildProgressAndPhases(),
                              ],
                            ),
                            Padding(
                              padding: const EdgeInsets.only(
                                top: 28,
                                bottom: 8,
                              ),
                              child: buildActions(),
                            ),
                          ],
                        ),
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
}

class _AlignmentCoverThumb extends StatelessWidget {
  final StoredBook book;
  final ReaderPalette palette;

  const _AlignmentCoverThumb({required this.book, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 120,
      height: 180,
      decoration: BoxDecoration(
        color: readerSurfaceRecessed(palette),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.line),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: palette.isDark ? 0.36 : 0.16),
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
                    color: readerInkSoft(palette),
                    fontSize: 12,
                    height: 1.2,
                  ),
                ),
              ),
            ),
    );
  }
}

class _AlignmentPhaseTick extends StatelessWidget {
  final String label;
  final bool isActive;
  final bool isDone;
  final ReaderPalette palette;

  const _AlignmentPhaseTick({
    required this.label,
    required this.isActive,
    required this.isDone,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final dotColor = isActive
        ? palette.accent
        : isDone
        ? palette.accent.withValues(alpha: 0.55)
        : readerRuleStrong(palette);
    final textColor = isActive ? palette.ink : palette.muted;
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
