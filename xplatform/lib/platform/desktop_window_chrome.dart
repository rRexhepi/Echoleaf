import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../reader/reader_settings.dart';
import '../theme.dart';

/// Method channel bridging desktop app-owned window chrome (Linux GTK
/// headerbar CSS on GNOME/Wayland and Windows DWM caption/text attributes on
/// supported Windows 10/11 builds).
const MethodChannel kDesktopWindowChromeChannel = MethodChannel(
  'com.rexhep.inkandecho/desktop_window_chrome',
);

/// Test hook overriding whether the current host supports desktop window
/// chrome synchronization. When `null`, defaults to Linux and Windows.
@visibleForTesting
bool? debugDesktopWindowChromeSupportedOverride;

/// Returns whether the current host uses the desktop window chrome channel.
bool isDesktopWindowChromeSupported() {
  final override = debugDesktopWindowChromeSupportedOverride;
  if (override != null) return override;
  if (kIsWeb) return false;
  return Platform.isLinux || Platform.isWindows;
}

/// Immutable opaque RGB palette sent to the native desktop runner when
/// Match reading theme is active.
@immutable
class DesktopWindowChromeSpec {
  final int backgroundRgb24;
  final int foregroundRgb24;
  final int borderRgb24;
  final bool isDark;

  const DesktopWindowChromeSpec({
    required this.backgroundRgb24,
    required this.foregroundRgb24,
    required this.borderRgb24,
    required this.isDark,
  });

  factory DesktopWindowChromeSpec.fromPalette(ReaderPalette palette) {
    final bg = palette.background;
    final fg = Color.alphaBlend(palette.ink, bg);
    final border = Color.alphaBlend(palette.line, bg);
    return DesktopWindowChromeSpec(
      backgroundRgb24: CustomReaderThemeColors.toRgb24(bg),
      foregroundRgb24: CustomReaderThemeColors.toRgb24(fg),
      borderRgb24: CustomReaderThemeColors.toRgb24(border),
      isDark: isDarkPageColor(bg),
    );
  }

  Map<String, Object> toMethodArgs() => <String, Object>{
    'background': backgroundRgb24,
    'foreground': foregroundRgb24,
    'border': borderRgb24,
    'isDark': isDark,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopWindowChromeSpec &&
          other.backgroundRgb24 == backgroundRgb24 &&
          other.foregroundRgb24 == foregroundRgb24 &&
          other.borderRgb24 == borderRgb24 &&
          other.isDark == isDark;

  @override
  int get hashCode =>
      Object.hash(backgroundRgb24, foregroundRgb24, borderRgb24, isDark);

  @override
  String toString() =>
      'DesktopWindowChromeSpec('
      'bg=#${backgroundRgb24.toRadixString(16).padLeft(6, '0')}, '
      'fg=#${foregroundRgb24.toRadixString(16).padLeft(6, '0')}, '
      'border=#${borderRgb24.toRadixString(16).padLeft(6, '0')}, '
      'isDark=$isDark)';
}

/// Applies [spec] to the desktop runner's app-owned title bar, or resets to
/// system-managed decoration when [spec] is `null`.
///
/// No-ops cleanly on non-desktop platforms, unbridged embedders, and
/// unsupported desktop environments.
Future<void> applyDesktopWindowChrome(
  DesktopWindowChromeSpec? spec, {
  MethodChannel channel = kDesktopWindowChromeChannel,
}) async {
  if (!isDesktopWindowChromeSupported()) return;
  try {
    if (spec == null) {
      await channel.invokeMethod<bool>('resetChrome');
    } else {
      await channel.invokeMethod<bool>('setChrome', spec.toMethodArgs());
    }
  } on MissingPluginException {
    // Expected in headless unit/widget tests and platforms without the bridge.
  } on PlatformException {
    // Graceful fallback: keep system-managed window chrome if the OS rejects
    // an unsupported attribute or has no active window.
  }
}

/// Synchronizes app-owned desktop window chrome from the root appearance
/// subtree, respecting system high contrast and deduplicating identical states.
class DesktopWindowChromeScope extends StatefulWidget {
  final bool active;
  final DesktopWindowChromeSpec? spec;
  final MethodChannel channel;
  final Widget child;

  const DesktopWindowChromeScope({
    super.key,
    required this.active,
    required this.spec,
    this.channel = kDesktopWindowChromeChannel,
    required this.child,
  });

  @override
  State<DesktopWindowChromeScope> createState() =>
      _DesktopWindowChromeScopeState();
}

class _DesktopWindowChromeScopeState extends State<DesktopWindowChromeScope> {
  bool _hasSynced = false;
  DesktopWindowChromeSpec? _lastSyncedSpec;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(covariant DesktopWindowChromeScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (!widget.active) return;
    final highContrast = MediaQuery.highContrastOf(context);
    final effective = highContrast ? null : widget.spec;
    if (_hasSynced && effective == _lastSyncedSpec) return;
    _hasSynced = true;
    _lastSyncedSpec = effective;
    unawaited(applyDesktopWindowChrome(effective, channel: widget.channel));
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
