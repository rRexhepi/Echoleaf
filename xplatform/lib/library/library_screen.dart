import 'dart:async' show StreamSubscription, unawaited;
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart' show launchUrl;

import '../annotations/annotation_types.dart';
import '../audio/audio_coordinator.dart';
import '../formats/supported_formats.dart';
import '../main.dart'
    show
        AppThemeChoice,
        activeAppThemeChoice,
        activeDefaultHighlightColor,
        activeReadAlongMode,
        activeSwipeToFlipEnabled;
import '../persistence/library_storage.dart';
import '../platform/form_factor.dart';
import '../reader/alignment_notice_host.dart';
import '../reader/alignment_progress_screen.dart';
import '../reader/page_turn_mode.dart';
import '../reader/read_along_tracker.dart';
import '../reader/reader_screen.dart';
import '../settings/settings_screen.dart';
import '../state/library_store.dart';
import '../theme.dart';
import '../update/update_banner.dart';
import '../update/update_service.dart';
import '../widgets/app_dialog.dart';
import '../whisper/alignment_choice.dart';
import '../widgets/app_header.dart';
import '../widgets/app_primary_action.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/app_file_io.dart';
import 'audiobook_offer.dart';
import 'book_removal_backup.dart';
import 'library_widgets.dart';

class LibraryScreen extends StatefulWidget {
  final LibraryStore store;
  final AudioCoordinator? audioCoordinator;
  final UpdateController? updateController;
  final UpdateUrlLauncher updateUrlLauncher;
  final AppThemeChoice currentTheme;
  final ValueChanged<AppThemeChoice> onThemeChanged;
  final PageTurnMode pageTurnMode;
  final ValueChanged<PageTurnMode> onPageTurnModeChanged;
  final HighlightColor defaultHighlightColor;
  final ValueChanged<HighlightColor> onDefaultHighlightColorChanged;
  final bool swipeToFlipEnabled;
  final ValueChanged<bool> onSwipeToFlipChanged;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final AlignmentChoice alignmentChoice;
  final ValueChanged<AlignmentChoice>? onAlignmentChoiceChanged;
  final ValueChanged<String?> onOpenBook;

  /// Stands in for the save dialog or share sheet in tests.
  @visibleForTesting
  final AppFileExporter? exportFileOverride;

  const LibraryScreen({
    super.key,
    required this.store,
    this.audioCoordinator,
    this.updateController,
    this.updateUrlLauncher = launchUrl,
    required this.currentTheme,
    required this.onThemeChanged,
    required this.pageTurnMode,
    required this.onPageTurnModeChanged,
    required this.defaultHighlightColor,
    required this.onDefaultHighlightColorChanged,
    required this.swipeToFlipEnabled,
    required this.onSwipeToFlipChanged,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    this.alignmentChoice = AlignmentChoice.normal,
    this.onAlignmentChoiceChanged,
    required this.onOpenBook,
    @visibleForTesting this.exportFileOverride,
  });

  /// Pushes the app's Settings. The reader opens it too (brief 40 C11).
  void openSettings(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([
            store,
            activeAppThemeChoice,
            activeDefaultHighlightColor,
            activeSwipeToFlipEnabled,
            activeAlignmentChoice,
            activePageTurnMode,
            activeReadAlongMode,
          ]),
          builder: (_, _) => SettingsScreen(
            currentTheme: activeAppThemeChoice.value,
            onThemeChanged: onThemeChanged,
            pageTurnMode: activePageTurnMode.value,
            onPageTurnModeChanged: onPageTurnModeChanged,
            defaultHighlightColor: activeDefaultHighlightColor.value,
            onDefaultHighlightColorChanged:
                onDefaultHighlightColorChanged,
            swipeToFlipEnabled: activeSwipeToFlipEnabled.value,
            onSwipeToFlipChanged: onSwipeToFlipChanged,
            supportsSwipeToFlip: isDesktop,
            readAlongMode: activeReadAlongMode.value,
            onReadAlongModeChanged: onReadAlongModeChanged,
            alignmentChoice: store.alignmentChoice,
            onAlignmentChoiceChanged: onAlignmentChoiceChanged,
            updateController: updateController,
            urlLauncher: updateUrlLauncher,
            libraryStore: store,
          ),
        ),
      ),
    );
  }

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  StreamSubscription<String>? _backupNotices;

  @override
  void initState() {
    super.initState();
    if (!widget.store.isLoaded) widget.store.ensureLoaded();
    _listenForBackupNotices();
  }

  /// "Restored from your library backup: <title>" when an import picks up
  /// a library backup's waiting data (brief 41).
  void _listenForBackupNotices() {
    _backupNotices = widget.store.backupNotices.listen((message) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(message)),
      );
    });
  }

  @override
  void didUpdateWidget(LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      unawaited(_backupNotices?.cancel());
      _listenForBackupNotices();
    }
  }

  @override
  void dispose() {
    unawaited(_backupNotices?.cancel());
    super.dispose();
  }

  Future<void> _pickAndImport() async {
    final FilePickerResult? result;
    try {
      result = await FilePicker.platform.pickFiles(
        type: SupportedFormats.ebookPickerFileType(),
        allowedExtensions: SupportedFormats.ebookPickerExtensions(),
        withData: false,
      );
    } catch (e) {
      if (!mounted) return;
      // file_picker on Linux throws UnimplementedError when none of
      // zenity/qarma/kdialog is installed; tell the user how to fix it.
      final msg = Platform.isLinux
          ? 'File picker failed: install zenity (`sudo apt install zenity`) '
                'or kdialog and try again.'
          : 'File picker failed: $e';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      return;
    }
    if (result == null || result.files.single.path == null) return;
    final picked = File(result.files.single.path!);
    final book = await widget.store.importBook(
      picked,
      originalFileName: result.files.single.name,
    );
    if (!mounted) return;
    if (book == null && widget.store.lastError != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(widget.store.lastError!)));
    } else if (book != null) {
      _openReader(book, justImported: true);
    }
  }

  void _openReader(
    StoredBook book, {
    bool justImported = false,
    bool openAudioPicker = false,
  }) {
    widget.onOpenBook(book.id);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ReaderScreen(
          store: widget.store,
          book: book,
          audioCoordinator: widget.audioCoordinator,
          pageTurnMode: widget.pageTurnMode,
          defaultHighlightColor: widget.defaultHighlightColor,
          swipeToFlipEnabled: widget.swipeToFlipEnabled,
          readAlongMode: widget.readAlongMode,
          onOpened: widget.onOpenBook,
          justImportedWithoutAudio: justImported && book.audioPath == null,
          openAudioPickerOnStart: openAudioPicker,
          onOpenSettings: _openSettings,
        ),
      ),
    );
  }

  void _openAlignmentProgress(StoredBook book) {
    final job = widget.store.alignmentJobFor(book.id);
    if (job == null || job.isCompleted) return;
    openAlignmentProgressScreen(
      context: context,
      store: widget.store,
      book: book,
      job: job,
    );
  }

  Future<void> _showInFolder(StoredBook book) async {
    final path = await widget.store.bookDirPath(book);
    if (Platform.isMacOS) {
      await Process.run('open', [path]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [path]);
    } else if (Platform.isWindows) {
      await Process.run('explorer', [path]);
    }
  }

  Future<void> _reimportBook(StoredBook book) async {
    final updated = await widget.store.reimportBook(book);
    if (!mounted) return;
    if (updated == null && widget.store.lastError != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(widget.store.lastError!)));
    }
  }

  /// Asks before removing [book], first offering the export that keeps its
  /// work (brief 40 C10). After an export it asks Remove / Cancel again,
  /// without the extra button, as Apple does. A share sheet that cannot say
  /// whether the file went anywhere ([exported] is
  /// [AppFileExportOutcome.sharedUnconfirmed]) gets a re-ask that does not
  /// claim the export was saved.
  Future<void> _confirmDelete(
    StoredBook book, {
    AppFileExportOutcome? exported,
  }) async {
    final backup = exported != null
        ? null
        : await removalBackupFor(widget.store, book);
    if (!mounted) return;
    final choice = await showAppConfirmChoiceDialog(
      context: context,
      title: exported == null
          ? 'Remove “${book.title}”?'
          : 'Remove “${book.title}” from your library?',
      message: switch (exported) {
        null =>
          'Removes the EPUB, audio, alignment, and annotations '
              'for this book from this device.',
        AppFileExportOutcome.sharedUnconfirmed =>
          'Make sure the export was saved before you remove the book.',
        _ => 'Export saved.',
      },
      confirmLabel: 'Remove',
      alternateLabel: backup?.buttonLabel,
      destructive: true,
    );
    if (!mounted) return;
    switch (choice) {
      case AppConfirmChoice.cancel:
        return;
      case AppConfirmChoice.alternate:
        final outcome = await _exportBeforeRemoving(book, backup!);
        if (outcome != null && mounted) {
          await _confirmDelete(book, exported: outcome);
        }
        return;
      case AppConfirmChoice.confirm:
        break;
    }
    try {
      await widget.store.delete(book);
      await forgetAudiobookOffer(book.id);
    } on FormatException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  /// The export's outcome, or null when it was cancelled or failed.
  Future<AppFileExportOutcome?> _exportBeforeRemoving(
    StoredBook book,
    RemovalBackup backup,
  ) async {
    final failure = backup == RemovalBackup.sync
        ? 'Could not export sync backup'
        : 'Could not export annotations';
    String? message;
    try {
      final outcome = await exportRemovalBackup(
        context: context,
        store: widget.store,
        book: book,
        backup: backup,
        exporter: widget.exportFileOverride,
      );
      return outcome == AppFileExportOutcome.cancelled ? null : outcome;
    } on FormatException catch (error) {
      message = '$failure. ${error.message}';
    } catch (error) {
      message = '$failure. $error';
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
    return null;
  }

  void _openSettings() => widget.openSettings(context);

  String get _importLabel => 'Import book';

  StoredBook? _continueBook(List<StoredBook> books) {
    StoredBook? best;
    DateTime? bestAt;
    for (final book in books) {
      if (!book.hasBeenOpened) continue;
      final at = book.lastRecencyAt;
      if (best == null) {
        best = book;
        bestAt = at;
        continue;
      }
      if (at != null && (bestAt == null || at.isAfter(bestAt))) {
        best = book;
        bestAt = at;
      }
    }
    return best;
  }

  Widget _buildBookTile(StoredBook book, InkAndEchoColors colors) {
    final job = widget.store.alignmentJobFor(book.id);
    return BookTile(
      book: book,
      colors: colors,
      alignmentJob: job != null && !job.isCompleted ? job : null,
      onOpenAlignmentProgress: () => _openAlignmentProgress(book),
      onTap: () => _openReader(book),
      onRemove: () => _confirmDelete(book),
      onShowInFolder: () => _showInFolder(book),
      onReimport: () => _reimportBook(book),
      // Hidden while an alignment holds the book's files, like the reader's
      // Attach.
      onAddAudiobook: job == null || job.isCompleted
          ? () => _openReader(book, openAudioPicker: true)
          : null,
    );
  }

  double _tileMainAxisExtent(BuildContext context, double tileWidth) {
    final coverHeight = tileWidth / 0.66;
    final textScaler = MediaQuery.textScalerOf(context);
    final titleHeight = textScaler.scale(14) * 1.25 * 2;
    final authorHeight = textScaler.scale(12) * 1.45;
    final metaLineHeight = textScaler.scale(12) * 1.45;
    final metaLines =
        (textScaler.scale(12) * 11.5 > tileWidth || textScaler.scale(12) > 16)
        ? 2
        : 1;
    return coverHeight +
        10 +
        titleHeight +
        authorHeight +
        4 +
        metaLineHeight * metaLines +
        (metaLines > 1 ? 2 : 0) +
        14;
  }

  Widget _buildStandardGridSliver(
    BuildContext context,
    List<StoredBook> books,
    InkAndEchoColors colors, {
    required double availableWidth,
    required double horizontalPad,
    required double spacing,
    required double maxExtent,
    required double topPadding,
  }) {
    final innerWidth = math.max(1.0, availableWidth - horizontalPad * 2);
    final crossAxisCount = math.max(
      1,
      ((innerWidth + spacing) / (maxExtent + spacing)).ceil(),
    );
    final tileWidth =
        (innerWidth - spacing * (crossAxisCount - 1)) / crossAxisCount;
    final mainAxisExtent = _tileMainAxisExtent(context, tileWidth);

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(horizontalPad, topPadding, horizontalPad, 96),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: crossAxisCount,
          mainAxisSpacing: spacing,
          crossAxisSpacing: spacing,
          mainAxisExtent: mainAxisExtent,
        ),
        delegate: SliverChildBuilderDelegate(
          (_, i) => _buildBookTile(books[i], colors),
          childCount: books.length,
        ),
      ),
    );
  }

  Widget _buildVerticalFoldBookCollection(
    BuildContext context,
    List<StoredBook> books,
    StoredBook? hero,
    InkAndEchoColors colors,
    List<FoldFreeSpan> panes, {
    required double availableWidth,
    required double horizontalPad,
    required double spacing,
    required double maxExtent,
  }) {
    const foldHalfGap = 12.0;
    final paneContentStarts = <double>[];
    final paneInnerWidths = <double>[];
    final paneCols = <int>[];
    var uniformTileWidth = double.infinity;

    for (final pane in panes) {
      final leftPad = pane.start <= 0.5 ? horizontalPad : foldHalfGap;
      final rightPad =
          pane.end >= availableWidth - 0.5 ? horizontalPad : foldHalfGap;
      final paneInner = math.max(1.0, pane.length - leftPad - rightPad);
      final cols = math.max(
        1,
        ((paneInner + spacing) / (maxExtent + spacing)).ceil(),
      );
      final tileW = (paneInner - spacing * (cols - 1)) / cols;
      paneContentStarts.add(pane.start + leftPad);
      paneInnerWidths.add(paneInner);
      paneCols.add(cols);
      if (tileW < uniformTileWidth) uniformTileWidth = tileW;
    }

    final totalColsPerRow = paneCols.fold<int>(0, (sum, c) => sum + c);
    final rowCount = (books.length / totalColsPerRow).ceil();
    final mainAxisExtent = _tileMainAxisExtent(context, uniformTileWidth);

    final heroPaneStart = paneContentStarts.first;
    final heroPaneInner = paneInnerWidths.first;
    final heroRightInset = math.max(
      horizontalPad,
      availableWidth - (heroPaneStart + heroPaneInner),
    );

    return CustomScrollView(
      key: const PageStorageKey<String>('library_books_scroll'),
      slivers: [
        if (hero != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              heroPaneStart,
              16,
              heroRightInset,
              4,
            ),
            sliver: SliverToBoxAdapter(
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.min(640.0, heroPaneInner),
                  ),
                  child: ContinueBookCard(
                    book: hero,
                    colors: colors,
                    onTap: () => _openReader(hero),
                  ),
                ),
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.only(top: 16, bottom: 96),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, rowIndex) {
              var bookCursor = rowIndex * totalColsPerRow;
              var cursor = 0.0;
              final rowChildren = <Widget>[];
              for (var p = 0; p < panes.length; p++) {
                final contentStart = paneContentStarts[p];
                final paneInner = paneInnerWidths[p];
                final leadingGap = contentStart - cursor;
                if (leadingGap > 0) rowChildren.add(SizedBox(width: leadingGap));

                final cols = paneCols[p];
                final paneTiles = <Widget>[];
                for (var c = 0; c < cols; c++) {
                  if (c > 0) paneTiles.add(SizedBox(width: spacing));
                  if (bookCursor < books.length) {
                    final book = books[bookCursor++];
                    paneTiles.add(
                      SizedBox(
                        width: uniformTileWidth,
                        height: mainAxisExtent,
                        child: _buildBookTile(book, colors),
                      ),
                    );
                  } else {
                    paneTiles.add(
                      SizedBox(
                        width: uniformTileWidth,
                        height: mainAxisExtent,
                      ),
                    );
                  }
                }
                rowChildren.add(
                  SizedBox(
                    width: paneInner,
                    height: mainAxisExtent,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: paneTiles,
                    ),
                  ),
                );
                cursor = contentStart + paneInner;
              }
              final trailingGap = availableWidth - cursor;
              if (trailingGap > 0) {
                rowChildren.add(SizedBox(width: trailingGap));
              }

              return Padding(
                padding: EdgeInsets.only(
                  bottom: rowIndex < rowCount - 1 ? spacing : 0,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: rowChildren,
                ),
              );
            }, childCount: rowCount),
          ),
        ),
      ],
    );
  }

  Widget _buildBookCollection(BuildContext context, List<StoredBook> books) {
    final hero = _continueBook(books);
    final colors = context.colors;
    final media = MediaQuery.of(context);
    final metrics = WindowMetrics.of(context);
    return ViewportOriginLayoutBuilder(
      fallbackOrigin: (_, constraints) => Offset(
        isMobile ? media.viewPadding.left : 0.0,
        math.max(
          0.0,
          media.size.height - constraints.maxHeight - media.viewInsets.bottom,
        ),
      ),
      builder: (context, constraints, localOrigin) {
        const horizontalPad = 16.0;
        const spacing = 20.0;
        const maxExtent = 200.0;
        final bodySize = constraints.biggest;

        // Tabletop (horizontal half-opened fold or horizontal hinge):
        // Continue card (or library summary) above the fold, scrollable book
        // grid strictly below so tiles never scroll across the hinge.
        final tabletop = metrics.tabletopFold?.toLocal(
          localOrigin: localOrigin,
          localSize: bodySize,
        );
        if (tabletop != null &&
            tabletop.start >= 140.0 &&
            bodySize.height - tabletop.end >= 200.0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: tabletop.start,
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: horizontalPad,
                      vertical: 12,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: hero != null
                          ? ContinueBookCard(
                              book: hero,
                              colors: colors,
                              onTap: () => _openReader(hero),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.menu_book_outlined,
                                  size: 28,
                                  color: colors.accent,
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    '${books.length} ${books.length == 1 ? 'book' : 'books'} in your library',
                                    style: TextStyle(
                                      color: colors.ink,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: math.max(1.0, tabletop.thickness),
                child: Center(
                  child: Divider(
                    height: 1,
                    thickness: 1,
                    color: colors.hairline,
                  ),
                ),
              ),
              Expanded(
                child: CustomScrollView(
                  key: const PageStorageKey<String>('library_books_scroll'),
                  slivers: [
                    _buildStandardGridSliver(
                      context,
                      books,
                      colors,
                      availableWidth: bodySize.width,
                      horizontalPad: horizontalPad,
                      spacing: spacing,
                      maxExtent: maxExtent,
                      topPadding: 16,
                    ),
                  ],
                ),
              ),
            ],
          );
        }

        // Vertical fold(s) (Fold unfolded, book posture, off-center fold,
        // trifold): keep columns strictly inside usable fold-free panes (>= 160
        // dp) so a narrow side strip never causes a fallback across a crease.
        final localVerticalFolds = projectFoldsToLocal(
          metrics.verticalFolds,
          localOrigin: localOrigin,
          localSize: bodySize,
        );
        if (localVerticalFolds.isNotEmpty) {
          final panes = computeFoldFreeSpans(
            bodySize.width,
            localVerticalFolds,
          );
          final usablePanes = [
            for (final pane in panes)
              if (pane.length >= 160.0) pane,
          ];
          if (usablePanes.isNotEmpty) {
            return _buildVerticalFoldBookCollection(
              context,
              books,
              hero,
              colors,
              usablePanes,
              availableWidth: bodySize.width,
              horizontalPad: horizontalPad,
              spacing: spacing,
              maxExtent: maxExtent,
            );
          }
        }

        return CustomScrollView(
          key: const PageStorageKey<String>('library_books_scroll'),
          slivers: [
            if (hero != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(
                  horizontalPad,
                  16,
                  horizontalPad,
                  4,
                ),
                sliver: SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: ContinueBookCard(
                        book: hero,
                        colors: colors,
                        onTap: () => _openReader(hero),
                      ),
                    ),
                  ),
                ),
              ),
            _buildStandardGridSliver(
              context,
              books,
              colors,
              availableWidth: bodySize.width,
              horizontalPad: horizontalPad,
              spacing: spacing,
              maxExtent: maxExtent,
              topPadding: 16,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlignmentNoticeHost.ensure(
      context: context,
      store: widget.store,
      child: AppScaffold(
        header: AppHeader(
          title: 'Echoleaf',
          leading: AppHeaderAction(
            icon: Icons.settings_outlined,
            onTap: _openSettings,
            tooltip: 'Settings',
          ),
        ),
        primaryAction: ListenableBuilder(
          listenable: widget.store,
          builder: (_, _) => AppPrimaryAction(
            icon: Icons.add,
            label: widget.store.isImporting ? 'Importing…' : _importLabel,
            busy: widget.store.isImporting,
            onPressed: _pickAndImport,
          ),
        ),
        body: ListenableBuilder(
          listenable: Listenable.merge([
            widget.store,
            if (widget.updateController != null) widget.updateController!,
          ]),
          builder: (_, _) {
            if (!widget.store.isLoaded) {
              return const Center(child: CircularProgressIndicator());
            }
            final controller = widget.updateController;
            final updateRelease =
                controller != null && controller.showLibraryBanner
                    ? controller.availableRelease
                    : null;
            final content = widget.store.books.isEmpty
                ? LibraryEmptyState(colors: context.colors)
                : _buildBookCollection(context, widget.store.books);
            final metrics = WindowMetrics.of(context);
            FoldFreeSpan? bannerPane;
            if (metrics.hasVerticalFold && metrics.horizontalPanes.isNotEmpty) {
              for (final pane in metrics.horizontalPanes) {
                if (pane.length >= 260.0) {
                  bannerPane = pane;
                  break;
                }
              }
              bannerPane ??= metrics.horizontalPanes.reduce(
                (a, b) => a.length >= b.length ? a : b,
              );
            }
            final bannerLeftOffset = bannerPane?.start ?? 0.0;
            final bannerMaxWidth = bannerPane != null
                ? math.min(640.0, bannerPane.length)
                : 640.0;
            return Column(
              children: [
                if (updateRelease != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: EdgeInsets.only(left: bannerLeftOffset),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: bannerMaxWidth),
                        child: UpdateNoticeBanner(
                          release: updateRelease,
                          downloadUri: controller!.downloadUri,
                          urlLauncher: widget.updateUrlLauncher,
                          claimAnnouncement: controller.claimAnnouncementFor,
                          onLater: () => unawaited(
                            controller.dismissForVersion(updateRelease.version),
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(child: content),
              ],
            );
          },
        ),
      ),
    );
  }
}
