part of 'reader_screen.dart';

/// Immersive top chrome strip shown when reader bars are visible.
///
/// Unified across mobile and desktop per Brief 21: Back, book/chapter title,
/// `Aa` reading settings, Contents, and overflow menu preserving existing
/// annotations/audio/sync actions. Uses the system UI font (never the reading
/// typeface) and explicit [ReaderPalette] tokens.
class ReaderHeader extends StatelessWidget {
  final String title;
  final ReaderPalette palette;
  final VoidCallback onBack;
  final VoidCallback onReaderSettings;
  final FocusNode? readerSettingsFocusNode;
  final VoidCallback onChapters;
  final VoidCallback onOverflow;
  final List<FoldFeature> verticalFolds;

  const ReaderHeader({
    super.key,
    required this.title,
    required this.palette,
    required this.onBack,
    required this.onReaderSettings,
    this.readerSettingsFocusNode,
    required this.onChapters,
    required this.onOverflow,
    this.verticalFolds = const [],
  });

  @override
  Widget build(BuildContext context) {
    final shellHeight =
        _ReaderShellMetrics.heightOf(context) ??
        MediaQuery.sizeOf(context).height;
    final compactHeight = shellHeight < 460;
    final height = compactHeight ? _kHeaderHeight : 50.0;
    final header = Container(
      height: height,
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        border: Border(
          bottom: BorderSide(color: palette.line, width: 0.5),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxWidth = constraints.maxWidth;
          final tight = maxWidth < 240;
          final btnSize = tight ? 30.0 : 36.0;
          final hPad = tight ? 4.0 : 10.0;
          final gap = tight ? 0.0 : 2.0;

          final backBtn = _HeaderActionBtn(
            tooltip: 'Back to library',
            sortKey: const OrdinalSortKey(0),
            size: btnSize,
            palette: palette,
            onTap: onBack,
            child: const Icon(CupertinoIcons.chevron_back, size: 20),
          );
          final aaBtn = _HeaderActionBtn(
            tooltip: 'Reading settings',
            sortKey: const OrdinalSortKey(1),
            size: btnSize,
            palette: palette,
            focusNode: readerSettingsFocusNode,
            onTap: onReaderSettings,
            child: Text(
              'Aa',
              style: TextStyle(
                color: palette.accent,
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.2,
              ),
            ),
          );
          final contentsBtn = _HeaderActionBtn(
            tooltip: 'Contents',
            sortKey: const OrdinalSortKey(2),
            size: btnSize,
            palette: palette,
            onTap: onChapters,
            child: const Icon(Icons.menu, size: 20),
          );
          final moreBtn = _HeaderActionBtn(
            tooltip: 'More options',
            sortKey: const OrdinalSortKey(3),
            size: btnSize,
            palette: palette,
            onTap: onOverflow,
            child: const Icon(Icons.more_horiz, size: 20),
          );

          if (verticalFolds.isNotEmpty) {
            final spans = computeFoldFreeSpans(maxWidth, verticalFolds);
            if (spans.length >= 2) {
              final leftSpan = spans.first;
              final rightSpan = spans.last;
              final actionsNeeded = 3 * btnSize + 2 * gap + 2 * hPad;
              if (leftSpan.length >= btnSize + 48.0 &&
                  rightSpan.length >= actionsNeeded) {
                return Row(
                  children: [
                    if (leftSpan.start > 0) SizedBox(width: leftSpan.start),
                    SizedBox(
                      width: leftSpan.length,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: Row(
                          children: [
                            backBtn,
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                title,
                                textAlign: TextAlign.start,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.ink,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(
                      width: math.max(0.0, rightSpan.start - leftSpan.end),
                    ),
                    SizedBox(
                      width: rightSpan.length,
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: hPad),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            aaBtn,
                            SizedBox(width: gap),
                            contentsBtn,
                            SizedBox(width: gap),
                            moreBtn,
                          ],
                        ),
                      ),
                    ),
                    if (maxWidth - rightSpan.end > 0)
                      SizedBox(width: maxWidth - rightSpan.end),
                  ],
                );
              }
              // Extreme off-center fold: place full header in the widest pane.
              var best = spans.first;
              for (final s in spans.skip(1)) {
                if (s.length > best.length) best = s;
              }
              return Row(
                children: [
                  if (best.start > 0) SizedBox(width: best.start),
                  SizedBox(
                    width: best.length,
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: hPad),
                      child: Row(
                        children: [
                          backBtn,
                          Expanded(
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: tight ? 4 : 8,
                              ),
                              child: Text(
                                title,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.ink,
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                          aaBtn,
                          SizedBox(width: gap),
                          contentsBtn,
                          SizedBox(width: gap),
                          moreBtn,
                        ],
                      ),
                    ),
                  ),
                  if (maxWidth - best.end > 0)
                    SizedBox(width: maxWidth - best.end),
                ],
              );
            }
          }

          return Padding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            child: Row(
              children: [
                backBtn,
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: tight ? 4 : 8),
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.ink,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                aaBtn,
                SizedBox(width: gap),
                contentsBtn,
                SizedBox(width: gap),
                moreBtn,
              ],
            ),
          );
        },
      ),
    );
    // Keep the header controls together so the page cannot interrupt them.
    return Semantics(container: true, explicitChildNodes: true, child: header);
  }
}

class _HeaderActionBtn extends StatelessWidget {
  final Widget child;
  final String tooltip;
  final OrdinalSortKey sortKey;
  final double size;
  final ReaderPalette palette;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  const _HeaderActionBtn({
    required this.child,
    required this.tooltip,
    required this.sortKey,
    required this.size,
    required this.palette,
    this.focusNode,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      sortKey: sortKey,
      excludeSemantics: true,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            focusNode: focusNode,
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: size,
              height: size,
              child: Center(
                child: IconTheme.merge(
                  data: IconThemeData(color: palette.accent),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
