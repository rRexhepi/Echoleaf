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

  const ReaderHeader({
    super.key,
    required this.title,
    required this.palette,
    required this.onBack,
    required this.onReaderSettings,
    this.readerSettingsFocusNode,
    required this.onChapters,
    required this.onOverflow,
  });

  @override
  Widget build(BuildContext context) {
    final shellHeight =
        _ReaderShellMetrics.heightOf(context) ??
        MediaQuery.sizeOf(context).height;
    final compactHeight = shellHeight < 460;
    final height = compactHeight ? _kHeaderHeight : 50.0;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        border: Border(
          bottom: BorderSide(color: palette.line, width: 0.5),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final tight = constraints.maxWidth < 240;
          final btnSize = tight ? 30.0 : 36.0;
          final hPad = tight ? 4.0 : 10.0;
          final gap = tight ? 0.0 : 2.0;
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: hPad),
            child: Row(
              children: [
                _HeaderActionBtn(
                  tooltip: 'Back to library',
                  size: btnSize,
                  palette: palette,
                  onTap: onBack,
                  child: const Icon(CupertinoIcons.chevron_back, size: 20),
                ),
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
                _HeaderActionBtn(
                  tooltip: 'Reading settings',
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
                ),
                SizedBox(width: gap),
                _HeaderActionBtn(
                  tooltip: 'Contents',
                  size: btnSize,
                  palette: palette,
                  onTap: onChapters,
                  child: const Icon(Icons.menu, size: 20),
                ),
                SizedBox(width: gap),
                _HeaderActionBtn(
                  tooltip: 'More options',
                  size: btnSize,
                  palette: palette,
                  onTap: onOverflow,
                  child: const Icon(Icons.more_horiz, size: 20),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _HeaderActionBtn extends StatelessWidget {
  final Widget child;
  final String tooltip;
  final double size;
  final ReaderPalette palette;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  const _HeaderActionBtn({
    required this.child,
    required this.tooltip,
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
