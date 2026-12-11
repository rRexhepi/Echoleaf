import 'dart:async';

import 'package:flutter/material.dart';

import '../state/library_store.dart';
import 'model_download_prompt.dart';
import 'reader_theme.dart';

/// Listens to [LibraryStore.alignmentOutcomes] and presents reading-themed
/// terminal notices (completion, 0-anchor warning, failure) regardless of
/// which route is active (Reader, Library, Settings, or another book).
///
/// Mounted once at the app root inside `MaterialApp.builder` (`isRootHost: true`),
/// with a deduplicated fallback helper ([ensure]) for standalone widget tests
/// that mount [LibraryScreen] or [ReaderScreen] directly.
class AlignmentNoticeHost extends StatefulWidget {
  final LibraryStore store;
  final Widget child;
  final bool isRootHost;

  const AlignmentNoticeHost({
    super.key,
    required this.store,
    required this.child,
    this.isRootHost = true,
  });

  /// Returns [child] unchanged when an ancestor [AlignmentNoticeHost] is
  /// already active for [store], otherwise wraps [child] in a local host.
  static Widget ensure({
    required BuildContext context,
    required LibraryStore store,
    required Widget child,
  }) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_AlignmentNoticeHostScope>();
    if (scope != null && identical(scope.store, store)) {
      return child;
    }
    return AlignmentNoticeHost(
      store: store,
      isRootHost: false,
      child: child,
    );
  }

  @override
  State<AlignmentNoticeHost> createState() => _AlignmentNoticeHostState();
}

class _AlignmentNoticeHostScope extends InheritedWidget {
  final LibraryStore store;

  const _AlignmentNoticeHostScope({
    required this.store,
    required super.child,
  });

  @override
  bool updateShouldNotify(_AlignmentNoticeHostScope oldWidget) =>
      !identical(oldWidget.store, store);
}

class _AlignmentNoticeHostState extends State<AlignmentNoticeHost> {
  static final Expando<int> _lastPresentedOutcomeId = Expando<int>(
    'alignmentNoticeLastPresentedOutcomeId',
  );

  StreamSubscription<AlignmentOutcome>? _sub;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant AlignmentNoticeHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _sub?.cancel();
      _subscribe();
    }
  }

  void _subscribe() {
    _sub = widget.store.alignmentOutcomes.listen(_handleOutcome);
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _handleOutcome(AlignmentOutcome outcome) {
    if (!mounted) return;
    if (outcome.kind == AlignmentOutcomeKind.cancelled) return;
    if (!widget.isRootHost) {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
    }
    final lastId = _lastPresentedOutcomeId[widget.store] ?? 0;
    if (outcome.id <= lastId) return;
    _lastPresentedOutcomeId[widget.store] = outcome.id;

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    final palette = resolveCurrentReaderPalette(context);
    final bookTitle = outcome.bookTitle.trim().isNotEmpty
        ? outcome.bookTitle.trim()
        : 'Book';

    final String message;
    String? actionLabel;
    VoidCallback? onAction;
    Duration duration = const Duration(seconds: 5);

    switch (outcome.kind) {
      case AlignmentOutcomeKind.completed:
        message =
            'Alignment complete · $bookTitle (${outcome.wordAnchorCount} anchors)';
      case AlignmentOutcomeKind.completedEmpty:
        message =
            'Alignment finished for $bookTitle, but no anchors landed. The audiobook may not match this EPUB.';
        actionLabel = 'Retry';
        onAction = () => unawaited(_retry(outcome));
        duration = const Duration(seconds: 6);
      case AlignmentOutcomeKind.failed:
        final detail = (outcome.errorMessage ?? '').trim();
        message = detail.isEmpty
            ? 'Alignment failed for $bookTitle.'
            : 'Alignment failed for $bookTitle: $detail';
        actionLabel = 'Retry';
        onAction = () => unawaited(_retry(outcome));
        duration = const Duration(seconds: 6);
      case AlignmentOutcomeKind.cancelled:
        return;
    }

    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        buildReaderSnackBar(
          key: const ValueKey<String>('alignment_terminal_notice'),
          palette: palette,
          message: message,
          actionLabel: actionLabel,
          onAction: onAction,
          duration: duration,
        ),
      );
  }

  /// A context under the app's Navigator. The root host is mounted in
  /// `MaterialApp.builder`, above the Navigator, so a dialog shown from its
  /// own context would find no Navigator.
  BuildContext? _dialogContext() {
    if (Navigator.maybeOf(context) != null) return context;
    NavigatorState? navigator;
    void visit(Element element) {
      if (navigator != null) return;
      if (element is StatefulElement && element.state is NavigatorState) {
        navigator = element.state as NavigatorState;
        return;
      }
      element.visitChildElements(visit);
    }

    context.visitChildElements(visit);
    return navigator?.overlay?.context;
  }

  bool _retryAsking = false;

  Future<void> _retry(AlignmentOutcome outcome) async {
    final book = widget.store.bookById(outcome.bookId);
    final dialogContext = _dialogContext();
    if (book == null || dialogContext == null || _retryAsking) return;
    // A retry asks before downloading the speech model, as Align does (C8),
    // one question at a time.
    _retryAsking = true;
    final bool proceed;
    try {
      proceed = await confirmSpeechModelDownload(
        context: dialogContext,
        store: widget.store,
        book: book,
        model: outcome.model,
      );
    } finally {
      _retryAsking = false;
    }
    if (!proceed || !mounted) return;
    try {
      widget.store.startAlignment(
        book,
        model: outcome.model,
        performance: outcome.performance,
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isRootHost) {
      return widget.child;
    }
    return _AlignmentNoticeHostScope(
      store: widget.store,
      child: widget.child,
    );
  }
}
