import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Preference key for the user's chosen [PageTurnMode].
const kPageTurnModePref = 'inkandecho.pageTurnMode';

/// Legacy boolean preference key from earlier builds (`Page-turn animations`).
///
/// Read only when [kPageTurnModePref] is absent so existing users keep their
/// off preference (`false` -> [PageTurnMode.none]) while Android upgrades to
/// [PageTurnMode.slide] by default and desktop stays on [PageTurnMode.curl].
const kLegacyAnimationsPref = 'inkandecho.animationsEnabled';

/// How pages transition on tap, drag, keyboard navigation, and programmatic
/// turns (`animateToPage`, including read-along page follow).
enum PageTurnMode {
  curl,
  slide,
  none;

  /// Platform default when no explicit [kPageTurnModePref] has been saved.
  /// Android defaults to [slide]; Windows, Linux, and macOS default to [curl].
  static PageTurnMode defaultForPlatform({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid)
          ? PageTurnMode.slide
          : PageTurnMode.curl;

  /// Parses a stored enum name, returning `null` for absent or unknown values.
  static PageTurnMode? tryParse(String? raw) {
    if (raw == null) return null;
    for (final mode in PageTurnMode.values) {
      if (mode.name == raw) return mode;
    }
    return null;
  }
}

/// Live notifier for the active [PageTurnMode], mirroring
/// `activeTranscriptionPerformance` so pushed Settings routes rebuild
/// immediately when the user switches options.
final ValueNotifier<PageTurnMode> activePageTurnMode =
    ValueNotifier<PageTurnMode>(PageTurnMode.defaultForPlatform());

/// Loads [PageTurnMode] from [prefs], migrating legacy
/// [kLegacyAnimationsPref] when [kPageTurnModePref] is unset:
/// - Explicit [kPageTurnModePref] always wins.
/// - Legacy `false` migrates to [PageTurnMode.none] on all platforms.
/// - Legacy `true` or absent uses the platform default ([PageTurnMode.slide]
///   on Android, [PageTurnMode.curl] on desktop).
PageTurnMode loadPageTurnMode(
  SharedPreferences? prefs, {
  bool? isAndroid,
}) {
  final fallback = PageTurnMode.defaultForPlatform(isAndroid: isAndroid);
  final raw = prefs?.getString(kPageTurnModePref);
  if (raw != null) {
    return PageTurnMode.tryParse(raw) ?? fallback;
  }
  final legacy = prefs?.getBool(kLegacyAnimationsPref);
  if (legacy == false) return PageTurnMode.none;
  return fallback;
}

/// Persists an explicit [PageTurnMode] choice under [kPageTurnModePref].
Future<void> savePageTurnMode(
  SharedPreferences prefs,
  PageTurnMode mode,
) => prefs.setString(kPageTurnModePref, mode.name);
