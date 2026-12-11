import 'dart:io';

import 'package:flutter/material.dart';

import '../persistence/library_storage.dart';
import '../platform/form_factor.dart';
import '../state/library_store.dart';
import '../theme.dart';
import '../widgets/app_context_menu.dart';

class LibraryEmptyState extends StatelessWidget {
  static const _importHint = 'Choose Import book to add an ebook. '
      'Open it to attach a matching audiobook.';

  final InkAndEchoColors colors;
  const LibraryEmptyState({super.key, required this.colors});

  @override
  Widget build(BuildContext context) {
    final metrics = WindowMetrics.of(context);
    final media = MediaQuery.of(context);
    return ViewportOriginLayoutBuilder(
      fallbackOrigin: (_, constraints) => Offset(
        isMobile ? media.viewPadding.left : 0.0,
        (media.size.height - constraints.maxHeight - media.viewInsets.bottom)
            .clamp(0.0, double.infinity)
            .toDouble(),
      ),
      builder: (context, constraints, localOrigin) {
        final tabletopFold = metrics.tabletopFold?.toLocal(
          localOrigin: localOrigin,
          localSize: constraints.biggest,
        );
        if (tabletopFold != null &&
            tabletopFold.start >= 160.0 &&
            constraints.maxHeight - tabletopFold.end >= 120.0) {
          return Column(
            children: [
              SizedBox(
                height: tabletopFold.start,
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 36,
                      vertical: 12,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.menu_book_outlined,
                            size: 56,
                            color: colors.inkMuted,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Your library is quiet.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: colors.ink,
                              fontSize: 22,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(height: tabletopFold.thickness),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 36),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Text(
                        _importHint,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.inkMuted,
                          fontSize: 14,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        }
        final localVerticalFolds = projectFoldsToLocal(
          metrics.verticalFolds,
          localOrigin: localOrigin,
          localSize: constraints.biggest,
        );
        if (localVerticalFolds.isNotEmpty) {
          final panes = computeFoldFreeSpans(
            constraints.maxWidth,
            localVerticalFolds,
          );
          final usablePanes = [
            for (final pane in panes)
              if (pane.length >= 220.0) pane,
          ];
          if (usablePanes.length >= 2) {
            final artPane = usablePanes[0];
            var copyPane = usablePanes[1];
            for (var i = 2; i < usablePanes.length; i++) {
              if (usablePanes[i].length > copyPane.length) {
                copyPane = usablePanes[i];
              }
            }
            final betweenGap = (copyPane.start - artPane.end)
                .clamp(0.0, double.infinity)
                .toDouble();
            final trailingGap = (constraints.maxWidth - copyPane.end)
                .clamp(0.0, double.infinity)
                .toDouble();
            return Row(
              children: [
                if (artPane.start > 0) SizedBox(width: artPane.start),
                SizedBox(
                  width: artPane.length,
                  child: Center(
                    child: Icon(
                      Icons.menu_book_outlined,
                      size: 72,
                      color: colors.inkMuted,
                    ),
                  ),
                ),
                if (betweenGap > 0) SizedBox(width: betweenGap),
                SizedBox(
                  width: copyPane.length,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 28),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Your library is quiet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.ink,
                                fontSize: 22,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _importHint,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.inkMuted,
                                fontSize: 14,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (trailingGap > 0) SizedBox(width: trailingGap),
              ],
            );
          }
          if (usablePanes.length == 1) {
            final pane = usablePanes.single;
            final trailingGap = (constraints.maxWidth - pane.end)
                .clamp(0.0, double.infinity)
                .toDouble();
            return Row(
              children: [
                if (pane.start > 0) SizedBox(width: pane.start),
                SizedBox(
                  width: pane.length,
                  child: Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 36,
                        vertical: 16,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 440),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.menu_book_outlined,
                              size: 64,
                              color: colors.inkMuted,
                            ),
                            const SizedBox(height: 18),
                            Text(
                              'Your library is quiet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.ink,
                                fontSize: 22,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _importHint,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.inkMuted,
                                fontSize: 14,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (trailingGap > 0) SizedBox(width: trailingGap),
              ],
            );
          }
        }
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.menu_book_outlined,
                    size: 64,
                    color: colors.inkMuted,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'Your library is quiet.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.ink,
                      fontSize: 22,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _importHint,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: colors.inkMuted,
                      fontSize: 14,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class ContinueBookCard extends StatelessWidget {
  final StoredBook book;
  final InkAndEchoColors colors;
  final VoidCallback onTap;

  const ContinueBookCard({
    super.key,
    required this.book,
    required this.colors,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final percent = book.displayPercent;
    return Semantics(
      container: true,
      button: true,
      child: Material(
        key: const ValueKey<String>('library_continue_card'),
        color: colors.canvasCool,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.hairline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                _ContinueCoverThumb(
                  book: book,
                  colors: colors,
                  percent: percent,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'CONTINUE',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.0,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          height: 1.25,
                        ),
                      ),
                      if (book.author.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          book.author,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.inkMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      if (percent != null) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(2),
                                child: SizedBox(
                                  height: 3,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      ColoredBox(color: colors.hairline),
                                      FractionallySizedBox(
                                        alignment: Alignment.centerLeft,
                                        widthFactor: percent / 100.0,
                                        child: ColoredBox(color: colors.accent),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Semantics(
                              label: '$percent percent read',
                              excludeSemantics: true,
                              child: Text(
                                '$percent%',
                                key: ValueKey<String>(
                                  'library_continue_percent_${book.id}',
                                ),
                                style: TextStyle(
                                  color: colors.accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Icon(
                  Icons.arrow_circle_right_rounded,
                  size: 28,
                  color: colors.accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ContinueCoverThumb extends StatelessWidget {
  final StoredBook book;
  final InkAndEchoColors colors;
  final int? percent;

  const _ContinueCoverThumb({
    required this.book,
    required this.colors,
    required this.percent,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 48,
      height: 72,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.canvasDeep,
                border: Border.all(color: colors.hairline),
                borderRadius: BorderRadius.circular(4),
              ),
              child: book.coverPath != null
                  ? Image.file(
                      File(book.coverPath!),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Center(
                        child: Icon(
                          Icons.menu_book_outlined,
                          size: 20,
                          color: colors.inkMuted,
                        ),
                      ),
                    )
                  : Center(
                      child: Icon(
                        Icons.menu_book_outlined,
                        size: 20,
                        color: colors.inkMuted,
                      ),
                    ),
            ),
            if (percent != null && percent! > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 2.5,
                child: ColoredBox(
                  color: colors.hairline.withValues(alpha: 0.7),
                  child: FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: percent! / 100.0,
                    child: ColoredBox(color: colors.accent),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _BookAction { addAudiobook, showInFolder, reimport, remove }

class BookTile extends StatelessWidget {
  final StoredBook book;
  final InkAndEchoColors colors;
  final AlignmentJob? alignmentJob;
  final VoidCallback? onOpenAlignmentProgress;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final VoidCallback? onShowInFolder;
  final VoidCallback? onReimport;

  /// Opens the reader's attach flow. Offered while the book has no audio.
  final VoidCallback? onAddAudiobook;
  const BookTile({
    super.key,
    required this.book,
    required this.colors,
    this.alignmentJob,
    this.onOpenAlignmentProgress,
    required this.onTap,
    required this.onRemove,
    this.onShowInFolder,
    this.onReimport,
    this.onAddAudiobook,
  });

  @override
  Widget build(BuildContext context) {
    final items = <AppContextMenuItem<_BookAction>>[
      if (book.audioPath == null && onAddAudiobook != null)
        const AppContextMenuItem(
          value: _BookAction.addAudiobook,
          icon: Icons.headphones_outlined,
          label: 'Add Audiobook…',
        ),
      if (isDesktop && onShowInFolder != null)
        const AppContextMenuItem(
          value: _BookAction.showInFolder,
          icon: Icons.folder_open_outlined,
          label: 'Show in folder',
        ),
      if (onReimport != null)
        const AppContextMenuItem(
          value: _BookAction.reimport,
          icon: Icons.refresh_outlined,
          label: 'Re-import EPUB',
        ),
      const AppContextMenuItem(
        value: _BookAction.remove,
        icon: Icons.delete_outline,
        label: 'Remove from library',
        color: Colors.redAccent,
      ),
    ];
    final percent = book.displayPercent;
    final hasActiveAlignmentBadge =
        alignmentJob != null && !alignmentJob!.isCompleted;
    return AppContextMenu<_BookAction>(
      onPrimaryTap: onTap,
      onSelected: (a) {
        switch (a) {
          case _BookAction.addAudiobook:
            onAddAudiobook?.call();
          case _BookAction.showInFolder:
            onShowInFolder?.call();
          case _BookAction.reimport:
            onReimport?.call();
          case _BookAction.remove:
            onRemove();
        }
      },
      items: items,
      menuButtonLabel: isDesktop ? 'Actions for ${book.title}' : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 0.66,
            child: Stack(
              fit: StackFit.expand,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.canvasDeep,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: colors.hairline),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 6,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: book.coverPath != null
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: Image.file(
                            File(book.coverPath!),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => _CoverTitleFallback(
                              title: book.title,
                              colors: colors,
                            ),
                          ),
                        )
                      : _CoverTitleFallback(
                          title: book.title,
                          colors: colors,
                        ),
                ),
                if (percent != null && percent > 0 && !hasActiveAlignmentBadge)
                  Positioned(
                    left: 2,
                    right: 2,
                    bottom: 2,
                    height: 2.5,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(1.5),
                      child: ColoredBox(
                        color: colors.hairline.withValues(alpha: 0.75),
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: percent / 100.0,
                          child: ColoredBox(color: colors.accent),
                        ),
                      ),
                    ),
                  ),
                if (hasActiveAlignmentBadge)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: _LibraryAlignmentBadge(
                      bookId: book.id,
                      job: alignmentJob!,
                      colors: colors,
                      onTap: onOpenAlignmentProgress,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.ink,
              fontSize: 14,
              fontWeight: FontWeight.w500,
              height: 1.25,
            ),
          ),
          Text(
            book.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.inkMuted, fontSize: 12),
          ),
          if (percent != null || book.audioPath != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (percent != null)
                    Semantics(
                      label: '$percent percent read',
                      excludeSemantics: true,
                      child: Text(
                        '$percent%',
                        key: ValueKey<String>('book_tile_percent_${book.id}'),
                        style: TextStyle(
                          color: colors.inkSoft,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  if (book.audioPath != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.headphones, size: 12, color: colors.accent),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            book.alignmentPath != null ? 'aligned' : 'audio',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _CoverTitleFallback extends StatelessWidget {
  final String title;
  final InkAndEchoColors colors;
  const _CoverTitleFallback({required this.title, required this.colors});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          title,
          textAlign: TextAlign.center,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.inkSoft,
            fontSize: 14,
            height: 1.25,
          ),
        ),
      ),
    );
  }
}

class _LibraryAlignmentBadge extends StatelessWidget {
  final String bookId;
  final AlignmentJob job;
  final InkAndEchoColors colors;
  final VoidCallback? onTap;

  const _LibraryAlignmentBadge({
    required this.bookId,
    required this.job,
    required this.colors,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: job,
      builder: (_, _) {
        if (job.isCompleted) return const SizedBox.shrink();
        final stage = job.lastStage;
        final pct = stage.fraction == null
            ? null
            : (stage.fraction!.clamp(0.0, 1.0) * 100).round();
        final label = job.isCancelling
            ? 'Cancelling…'
            : (pct != null ? 'Aligning $pct%' : 'Aligning…');
        return Semantics(
          button: true,
          label: '$label. Tap to view alignment progress.',
          excludeSemantics: true,
          child: Material(
            key: ValueKey<String>('library_alignment_badge_$bookId'),
            color: colors.canvas.withValues(alpha: 0.94),
            elevation: 2,
            shape: StadiumBorder(
              side: BorderSide(color: colors.accent.withValues(alpha: 0.65)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        value: job.isCancelling ? null : stage.fraction,
                        valueColor: AlwaysStoppedAnimation<Color>(
                          colors.accent,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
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
