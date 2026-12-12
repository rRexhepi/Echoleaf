import 'package:flutter/foundation.dart';

import 'transcription_model.dart';
import 'whisper_config.dart';

/// User-selectable alignment setting combining the Whisper model and device
/// CPU/memory load budget.
///
/// Stored by enum [name] in SharedPreferences under [kAlignmentChoicePref]
/// (`normal`, `fast`, `light`, `lightFast`).
enum AlignmentChoice {
  /// Default. Whisper base.en with balanced device load.
  normal(
    title: 'Normal',
    note: 'Most accurate sync.',
    model: TranscriptionModel.standard,
    performance: TranscriptionPerformance.balanced,
  ),

  /// Fast model with full device load.
  fast(
    title: 'Fast',
    note: 'Quicker, slightly less precise sync.',
    model: TranscriptionModel.fast,
    performance: TranscriptionPerformance.max,
  ),

  /// Whisper base.en with low CPU and memory load.
  light(
    title: 'Light',
    note: 'Same accuracy, easier on older phones; takes longer.',
    model: TranscriptionModel.standard,
    performance: TranscriptionPerformance.light,
  ),

  /// Fast model with low CPU and memory load.
  lightFast(
    title: 'Light and fast',
    note: 'For older phones that want it quicker; least precise.',
    model: TranscriptionModel.fast,
    performance: TranscriptionPerformance.light,
  );

  const AlignmentChoice({
    required this.title,
    required this.note,
    required this.model,
    required this.performance,
  });

  /// User-facing choice title shared across Apple and Flutter.
  final String title;

  /// One-line plain-language note shown beneath the choice in Settings.
  final String note;

  /// Underlying Whisper model for this choice.
  final TranscriptionModel model;

  /// Underlying worker/thread budget for this choice.
  final TranscriptionPerformance performance;

  /// Parses a stored enum name, returning `null` for absent or unknown values.
  static AlignmentChoice? tryParse(String? raw) {
    if (raw == null) return null;
    for (final choice in AlignmentChoice.values) {
      if (choice.name == raw) return choice;
    }
    return null;
  }

  /// Parses a stored enum name, defaulting to [AlignmentChoice.normal].
  static AlignmentChoice parse(String? raw) =>
      tryParse(raw) ?? AlignmentChoice.normal;

  /// The choice the app uses from the stored values: [choice] when it is
  /// stored (unknown names read as normal), else the legacy separate model
  /// and performance keys migrated ([migrateFromLegacy]), else normal.
  static AlignmentChoice fromStored({
    required String? choice,
    required String? legacyModel,
    required String? legacyPerformance,
  }) {
    if (choice != null) return tryParse(choice) ?? AlignmentChoice.normal;
    if (legacyModel == null && legacyPerformance == null) {
      return AlignmentChoice.normal;
    }
    return migrateFromLegacy(
      model: TranscriptionModel.parse(legacyModel),
      performance: TranscriptionPerformanceCodec.parse(
        legacyPerformance,
        fallback: TranscriptionPerformance.balanced,
      ),
    );
  }

  /// Maps legacy separate model + performance preferences to the nearest
  /// unified [AlignmentChoice]:
  /// - standard + light -> [light]
  /// - standard + balanced or max -> [normal]
  /// - fast + light -> [lightFast]
  /// - fast + balanced or max -> [fast]
  static AlignmentChoice migrateFromLegacy({
    required TranscriptionModel model,
    required TranscriptionPerformance performance,
  }) {
    final isLight = performance == TranscriptionPerformance.light;
    switch (model) {
      case TranscriptionModel.standard:
        return isLight ? AlignmentChoice.light : AlignmentChoice.normal;
      case TranscriptionModel.fast:
        return isLight ? AlignmentChoice.lightFast : AlignmentChoice.fast;
    }
  }
}

/// Live notifier for the active [AlignmentChoice], mirroring
/// `activePageTurnMode` and `activeReadAlongMode` so pushed Settings routes
/// rebuild immediately when the user switches choices.
final ValueNotifier<AlignmentChoice> activeAlignmentChoice =
    ValueNotifier<AlignmentChoice>(AlignmentChoice.normal);
