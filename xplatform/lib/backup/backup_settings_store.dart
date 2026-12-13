import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

import '../annotations/annotation_types.dart';
import '../audio/audio_player.dart' show publishRestoredPlaybackRate;
import '../main.dart';
import '../reader/page_turn_mode.dart';
import '../reader/reader_settings.dart';
import '../state/library_store.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/whisper_config.dart';
import 'backup_settings.dart';

/// Every stored preference, as the pure settings code reads it.
Map<String, Object?> preferencesSnapshot(SharedPreferences prefs) => {
  for (final key in prefs.getKeys()) key: prefs.get(key),
};

/// settings.json for a backup: the device's settings plus what earlier
/// restores kept (FORMAT.md section 6).
Future<Map<String, Object?>> settingsForBackup(SharedPreferences prefs) async {
  await flushReaderSettingsSaves();
  return buildSettingsExport(
    prefs: preferencesSnapshot(prefs),
    kept: KeptSettings.parse(prefs.getString(BackupSettingsKeys.keptSettings)),
  );
}

/// Restores settings.json: applies what this build knows, keeps the rest in
/// `inkandecho.backup.keptSettings`, and updates the live settings so open
/// screens change at once (section 6). [store] takes a restored alignment
/// choice.
Future<SettingsRestorePlan> restoreBackupSettings(
  SharedPreferences prefs,
  Object? settings, {
  LibraryStore? store,
}) async {
  await flushReaderSettingsSaves();
  final plan = planSettingsRestore(
    settings: settings,
    prefs: preferencesSnapshot(prefs),
    kept: KeptSettings.parse(prefs.getString(BackupSettingsKeys.keptSettings)),
  );
  for (final entry in plan.writes.entries) {
    final value = entry.value;
    if (entry.key == BackupSettingsKeys.appTheme && value is String) {
      // saveAppThemeChoice sets the migration flag, else a raw `system`
      // would read as `reading`. It also stores the reader theme the device
      // uses now when none was saved, as Apple's launch migration does:
      // restoring the app's appearance never changes the reader's theme.
      await saveAppThemeChoice(prefs, AppThemeChoice.values.byName(value));
    } else if (value is String) {
      await prefs.setString(entry.key, value);
    } else if (value is bool) {
      await prefs.setBool(entry.key, value);
    } else if (value is num) {
      await prefs.setDouble(entry.key, value.toDouble());
    }
  }
  await prefs.setString(BackupSettingsKeys.keptSettings, plan.kept.encode());
  _publishLiveSettings(prefs, plan.writes, store);
  return plan;
}

void _publishLiveSettings(
  SharedPreferences prefs,
  Map<String, Object> writes,
  LibraryStore? store,
) {
  bool wrote(String key) => writes.containsKey(key);
  if (wrote(BackupSettingsKeys.appTheme)) {
    activeAppThemeChoice.value = loadAppThemeChoice(prefs);
  }
  if (writes.keys.any((k) => k.startsWith('inkandecho.reader.'))) {
    activeReaderSettings.value = loadReaderSettings(prefs);
  }
  if (wrote(kPageTurnModePref)) {
    activePageTurnMode.value = loadPageTurnMode(prefs);
  }
  final color = writes['inkandecho.defaultHighlightColor'];
  if (color is String) {
    activeDefaultHighlightColor.value = HighlightColor.values.byName(color);
  }
  final swipe = writes[BackupSettingsKeys.swipeToFlip];
  if (swipe is bool) activeSwipeToFlipEnabled.value = swipe;
  if (wrote(kReadAlongModePref)) {
    activeReadAlongMode.value = loadReadAlongMode(prefs);
  }
  if (wrote(kAlignmentChoicePref)) {
    final choice = loadAlignmentChoice(prefs);
    activeAlignmentChoice.value = choice;
    activeTranscriptionPerformance.value = choice.performance;
    store?.setAlignmentChoice(choice);
    // As the app's own setter: the pool is sized at spawn time.
    if (store != null) {
      unawaited(
        Future<void>.sync(store.alignment.resetTranscriberPool).catchError((
          Object error,
        ) {
          debugPrint('alignment pool reset after restore failed: $error');
        }),
      );
    }
  }
  final rate = writes['inkandecho.playbackRate'];
  if (rate is num) publishRestoredPlaybackRate(rate.toDouble());
}

/// When the last backup was saved here ("Last backup" under the buttons).
DateTime? lastLibraryBackupAt(SharedPreferences prefs) {
  final raw = prefs.getString(BackupSettingsKeys.lastBackupAt);
  return raw == null ? null : DateTime.tryParse(raw)?.toLocal();
}

Future<void> rememberLibraryBackup(SharedPreferences prefs, DateTime when) =>
    prefs.setString(BackupSettingsKeys.lastBackupAt, when.toUtc().toIso8601String());
