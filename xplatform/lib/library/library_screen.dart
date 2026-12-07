import 'dart:async' show unawaited;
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
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  @override
  void initState() {
    super.initState();
    if (!widget.store.isLoaded) widget.store.ensureLoaded();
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
      _openReader(book);
    }
  }

  void _openReader(StoredBook book) {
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

  Future<void> _confirmDelete(StoredBook book) async {
    final confirmed = await showAppConfirmDialog(
      context: context,
      title: 'Remove "${book.title}"?',
      message:
          'Removes the EPUB, audio, alignment, and annotations '
          'for this book from this device.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.store.delete(book);
    } on FormatException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    }
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ListenableBuilder(
          listenable: Listenable.merge([
            widget.store,
            activeAppThemeChoice,
            activeDefaultHighlightColor,
            activeSwipeToFlipEnabled,
            activeAlignmentChoice,
            activePageTurnMode,
            activeReadAlongMode,
          ]),
          builder: (_, _) => SettingsScreen(
            currentTheme: activeAppThemeChoice.value,
            onThemeChanged: widget.onThemeChanged,
            pageTurnMode: activePageTurnMode.value,
            onPageTurnModeChanged: widget.onPageTurnModeChanged,
            defaultHighlightColor: activeDefaultHighlightColor.value,
            onDefaultHighlightColorChanged:
                widget.onDefaultHighlightColorChanged,
            swipeToFlipEnabled: activeSwipeToFlipEnabled.value,
            onSwipeToFlipChanged: widget.onSwipeToFlipChanged,
            supportsSwipeToFlip: isDesktop,
            readAlongMode: activeReadAlongMode.value,
            onReadAlongModeChanged: widget.onReadAlongModeChanged,
            alignmentChoice: widget.store.alignmentChoice,
            onAlignmentChoiceChanged: widget.onAlignmentChoiceChanged,
            updateController: widget.updateController,
            urlLauncher: widget.updateUrlLauncher,
          ),
        ),
      ),
    );
  }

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

  Widget _buildBookCollection(BuildContext context, List<StoredBook> books) {
    final hero = _continueBook(books);
    final colors = context.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        const horizontalPad = 16.0;
        const spacing = 20.0;
        const maxExtent = 200.0;
        final innerWidth = math.max(
          1.0,
          constraints.maxWidth - horizontalPad * 2,
        );
        final crossAxisCount = math.max(
          1,
          ((innerWidth + spacing) / (maxExtent + spacing)).ceil(),
        );
        final tileWidth =
            (innerWidth - spacing * (crossAxisCount - 1)) / crossAxisCount;
        final coverHeight = tileWidth / 0.66;
        final textScaler = MediaQuery.textScalerOf(context);
        final titleHeight = textScaler.scale(14) * 1.25 * 2;
        final authorHeight = textScaler.scale(12) * 1.45;
        final metaLineHeight = textScaler.scale(12) * 1.45;
        final metaLines =
            (textScaler.scale(12) * 11.5 > tileWidth ||
                textScaler.scale(12) > 16)
            ? 2
            : 1;
        final mainAxisExtent =
            coverHeight +
            10 +
            titleHeight +
            authorHeight +
            4 +
            metaLineHeight * metaLines +
            (metaLines > 1 ? 2 : 0) +
            14;

        return CustomScrollView(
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
                  child: ContinueBookCard(
                    book: hero,
                    colors: colors,
                    onTap: () => _openReader(hero),
                  ),
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                hero != null ? 16 : 16,
                horizontalPad,
                96,
              ),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: crossAxisCount,
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                  mainAxisExtent: mainAxisExtent,
                ),
                delegate: SliverChildBuilderDelegate((_, i) {
                  final book = books[i];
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
                  );
                }, childCount: books.length),
              ),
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
            return Column(
              children: [
                if (updateRelease != null)
                  UpdateNoticeBanner(
                    release: updateRelease,
                    downloadUri: controller!.downloadUri,
                    urlLauncher: widget.updateUrlLauncher,
                    claimAnnouncement: controller.claimAnnouncementFor,
                    onLater: () => unawaited(
                      controller.dismissForVersion(updateRelease.version),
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
