import 'dart:convert';

import '../reader/reader_settings.dart'
    show CustomReaderThemeColors, readerThemeFromStored;
import '../whisper/alignment_choice.dart';

/// settings.json and the kept-settings store (FORMAT.md section 6), as pure
/// functions over a snapshot of the raw preference store (key to bool, int,
/// double or String). The applier in `backup_settings_store.dart` writes the
/// result to SharedPreferences and updates the live settings.
abstract final class BackupSettingsKeys {
  static const keptSettings = 'inkandecho.backup.keptSettings';
  static const lastBackupAt = 'inkandecho.backup.lastBackupAt';

  static const appTheme = 'inkandecho.theme';
  static const appThemeMigrated = 'inkandecho.didMigrateThemeToMatchReading';
  static const pageTurnMode = 'inkandecho.pageTurnMode';
  static const swipeToFlip = 'inkandecho.swipeToFlipEnabled';

  /// The Flutter family's own section (raw keys).
  static const flutterSection = [pageTurnMode, swipeToFlip];
}

/// How one canonical key is stored on Flutter.
class _FlutterKey {
  const _FlutterKey(this.raw, this.decode, this.encode, [this.fallback]);

  /// The SharedPreferences key.
  final String raw;

  /// Raw stored value to canonical value, null when absent or unusable.
  final Object? Function(Object? raw) decode;

  /// Canonical value to the raw value to store, null when this build cannot
  /// apply it (it is kept instead).
  final Object? Function(Object? canonical) encode;

  /// The canonical value the app uses while the key is absent (its
  /// default), null when the app has no fixed one (the reader text size
  /// depends on the screen).
  final Object? fallback;
}

Object? _oneOf(Object? value, Set<String> allowed) =>
    value is String && allowed.contains(value) ? value : null;

Object? _bool(Object? value) => value is bool ? value : null;

/// Any integer-valued or fractional JSON number, stored as a double.
double? _number(Object? value) =>
    value is num && value.isFinite ? value.toDouble() : null;

/// A number written back canonically: whole numbers as integers (Swift
/// writes 1.0 as 1), others as they are.
Object? _canonicalNumber(Object? value) {
  final n = _number(value);
  if (n == null) return null;
  return n == n.roundToDouble() && n.abs() < 1e15 ? n.toInt() : n;
}

const _appModes = {'reading', 'light', 'dark', 'system'};
const _readerThemes = {
  'paper', 'white', 'sepia', 'sage', 'mist', 'blush', 'slate', 'midnight',
  'amberNight', 'dark', 'black', 'system', 'custom',
};
const _flutterFonts = {'literata', 'sourceSerif', 'atkinson'};
const _margins = {'narrow', 'normal', 'wide'};
const _twoPages = {'auto', 'always', 'never'};
const _readAlong = {'off', 'word', 'sentence'};
const _alignment = {'normal', 'fast', 'light', 'lightFast'};
const _highlightColors = {'amber', 'sage', 'rose', 'slate', 'plum'};
const _lineSpacings = [1.2, 1.5, 1.7, 2.0];
const _pageTurnModes = {'curl', 'slide', 'none'};

bool _customColorsApply(Object? value) =>
    value is String && CustomReaderThemeColors.tryParse(value) != null;

final Map<String, _FlutterKey> _flutterKeys = {
  'appearance.mode': _FlutterKey(
    'inkandecho.theme',
    (raw) => _oneOf(raw, _appModes),
    (v) => _oneOf(v, _appModes),
    'reading',
  ),
  'reader.theme': _FlutterKey(
    'inkandecho.reader.theme',
    (raw) => _oneOf(raw, _readerThemes),
    (v) => _oneOf(v, _readerThemes),
    'paper',
  ),
  'reader.customColors': _FlutterKey(
    'inkandecho.reader.customColors',
    (raw) => raw is String && raw.isNotEmpty ? raw : null,
    (v) => _customColorsApply(v) ? v : null,
    'F4EFE6:1F1A14',
  ),
  'reader.font': _FlutterKey(
    'inkandecho.reader.font',
    (raw) => _oneOf(raw, _flutterFonts),
    (v) => _oneOf(v, _flutterFonts),
    'literata',
  ),
  'reader.size': _FlutterKey(
    'inkandecho.reader.size',
    _canonicalNumber,
    (v) {
      final n = _number(v);
      return n != null && n >= 14 && n <= 32 ? n : null;
    },
  ),
  'reader.lineSpacing': _FlutterKey(
    'inkandecho.reader.lineSpacing',
    _canonicalNumber,
    (v) {
      final n = _number(v);
      return n != null && _lineSpacings.any((s) => (s - n).abs() < 1e-9)
          ? n
          : null;
    },
    1.5,
  ),
  'reader.margins': _FlutterKey(
    'inkandecho.reader.margins',
    (raw) => _oneOf(raw, _margins),
    (v) => _oneOf(v, _margins),
    'normal',
  ),
  'reader.twoPages': _FlutterKey(
    'inkandecho.reader.twoPages',
    (raw) => _oneOf(raw, _twoPages),
    (v) => _oneOf(v, _twoPages),
    'auto',
  ),
  'reader.justify': _FlutterKey('inkandecho.reader.justify', _bool, _bool, false),
  'reader.indent': _FlutterKey('inkandecho.reader.indent', _bool, _bool, true),
  'reader.dropCap': _FlutterKey('inkandecho.reader.dropCap', _bool, _bool, false),
  'reader.scroll': _FlutterKey('inkandecho.reader.scroll', _bool, _bool, false),
  'readAlong.mode': _FlutterKey(
    'inkandecho.readAlongMode',
    (raw) => _oneOf(raw, _readAlong),
    (v) => _oneOf(v, _readAlong),
    'sentence',
  ),
  'alignment.choice': _FlutterKey(
    'inkandecho.alignmentChoice',
    (raw) => _oneOf(raw, _alignment),
    (v) => _oneOf(v, _alignment),
    'normal',
  ),
  'playback.rate': _FlutterKey(
    'inkandecho.playbackRate',
    _canonicalNumber,
    (v) {
      final n = _number(v);
      return n != null && n >= 0.5 && n <= 2.0 ? n : null;
    },
    1,
  ),
  'annotations.defaultColor': _FlutterKey(
    'inkandecho.defaultHighlightColor',
    (raw) => _oneOf(raw, _highlightColors),
    (v) => _oneOf(v, _highlightColors),
    'amber',
  ),
};

/// The canonical keys this build knows.
Iterable<String> get flutterCanonicalSettingKeys => _flutterKeys.keys;

Object? _flutterPlatformValue(String key, Object? value) => switch (key) {
  BackupSettingsKeys.pageTurnMode => _oneOf(value, _pageTurnModes),
  BackupSettingsKeys.swipeToFlip => _bool(value),
  _ => null,
};

bool _jsonEqual(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// The kept-settings store, `inkandecho.backup.keptSettings`.
class KeptSettings {
  KeptSettings({
    Map<String, Map<String, Object?>>? values,
    Map<String, Map<String, Object?>>? platform,
  }) : values = values ?? {},
       platform = platform ?? {};

  /// Canonical key to `{value, deviceValueAtRestore?}`.
  final Map<String, Map<String, Object?>> values;

  /// Family (`apple`, `flutter`) to raw keys.
  final Map<String, Map<String, Object?>> platform;

  bool get isEmpty => values.isEmpty && platform.values.every((m) => m.isEmpty);

  static KeptSettings parse(Object? raw) {
    Object? decoded = raw;
    if (raw is String) {
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        return KeptSettings();
      }
    }
    if (decoded is! Map<String, dynamic>) return KeptSettings();
    final values = <String, Map<String, Object?>>{};
    final rawValues = decoded['values'];
    if (rawValues is Map<String, dynamic>) {
      rawValues.forEach((key, entry) {
        if (entry is Map<String, dynamic> && entry.containsKey('value')) {
          values[key] = Map<String, Object?>.from(entry);
        }
      });
    }
    final platform = <String, Map<String, Object?>>{};
    final rawPlatform = decoded['platform'];
    if (rawPlatform is Map<String, dynamic>) {
      rawPlatform.forEach((family, keys) {
        if (keys is Map<String, dynamic>) {
          platform[family] = Map<String, Object?>.from(keys);
        }
      });
    }
    return KeptSettings(values: values, platform: platform);
  }

  Map<String, Object?> toJson() => {
    'values': values,
    'platform': {
      for (final entry in platform.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value,
    },
  };

  String encode() => jsonEncode(toJson());
}

/// What restoring settings.json changes.
class SettingsRestorePlan {
  const SettingsRestorePlan({
    required this.writes,
    required this.kept,
    required this.appliedKeys,
    required this.keptKeys,
  });

  /// Raw keys to store (String, bool or double). `inkandecho.theme` goes
  /// through `saveAppThemeChoice` in the applier.
  final Map<String, Object> writes;
  final KeptSettings kept;

  /// Canonical keys and Flutter raw keys that were applied.
  final List<String> appliedKeys;

  /// Canonical keys kept for a later backup instead of applied.
  final List<String> keptKeys;
}

/// The device's canonical value for [canonicalKey] in [prefs], or null when
/// absent or unusable.
Object? deviceCanonicalValue(Map<String, Object?> prefs, String canonicalKey) {
  final mapping = _flutterKeys[canonicalKey];
  if (mapping == null) return null;
  return mapping.decode(prefs[mapping.raw]);
}

/// The value the device actually uses for [canonicalKey]: the stored one,
/// else the app's default. Kept settings compare this, so saving every
/// reader key at its unchanged value (as the reader settings sheet does)
/// does not count as the person changing it.
Object? deviceEffectiveValue(Map<String, Object?> prefs, String canonicalKey) {
  String? text(String key) => prefs[key] is String ? prefs[key] as String : null;
  // These two follow the app's own legacy migrations, as the loaders do.
  switch (canonicalKey) {
    case 'reader.theme':
      return readerThemeFromStored(
        readerTheme: text('inkandecho.reader.theme'),
        legacyAppTheme: text('inkandecho.theme'),
      ).name;
    case 'alignment.choice':
      return AlignmentChoice.fromStored(
        choice: text('inkandecho.alignmentChoice'),
        legacyModel: text('inkandecho.transcriptionModel'),
        legacyPerformance: text('inkandecho.transcriptionPerformance'),
      ).name;
  }
  return deviceCanonicalValue(prefs, canonicalKey) ??
      _flutterKeys[canonicalKey]?.fallback;
}

/// Plans a restore of settings.json [settings] onto [prefs] with the kept
/// store [kept] (section 6, T2): known keys are applied (absent keys stay
/// untouched), the rest go to the kept store with the device's own value at
/// restore time. The Apple section is kept as is.
SettingsRestorePlan planSettingsRestore({
  required Object? settings,
  required Map<String, Object?> prefs,
  required KeptSettings kept,
}) {
  final writes = <String, Object>{};
  final applied = <String>[];
  final keptKeys = <String>[];
  final nextValues = <String, Map<String, Object?>>{
    for (final e in kept.values.entries) e.key: Map.of(e.value),
  };
  final nextPlatform = <String, Map<String, Object?>>{
    for (final e in kept.platform.entries) e.key: Map.of(e.value),
  };
  if (settings is! Map<String, dynamic>) {
    return SettingsRestorePlan(
      writes: writes,
      kept: KeptSettings(values: nextValues, platform: nextPlatform),
      appliedKeys: applied,
      keptKeys: keptKeys,
    );
  }
  final values = settings['values'];
  if (values is Map<String, dynamic>) {
    values.forEach((key, value) {
      final mapping = _flutterKeys[key];
      final encoded = mapping?.encode(value);
      if (mapping != null && encoded != null) {
        writes[mapping.raw] = encoded;
        applied.add(key);
        nextValues.remove(key);
        return;
      }
      final device = deviceEffectiveValue(prefs, key);
      nextValues[key] = {
        'value': value,
        'deviceValueAtRestore': ?device,
      };
      keptKeys.add(key);
    });
  }
  final platform = settings['platform'];
  if (platform is Map<String, dynamic>) {
    platform.forEach((family, keys) {
      if (keys is! Map<String, dynamic>) return;
      if (family == 'flutter') {
        keys.forEach((rawKey, value) {
          final usable = _flutterPlatformValue(rawKey, value);
          if (usable != null) {
            writes[rawKey] = usable;
            applied.add(rawKey);
            nextPlatform['flutter']?.remove(rawKey);
          } else {
            (nextPlatform['flutter'] ??= {})[rawKey] = value;
          }
        });
      } else {
        final section = nextPlatform[family] ??= {};
        section.addAll(keys);
      }
    });
  }
  return SettingsRestorePlan(
    writes: writes,
    kept: KeptSettings(values: nextValues, platform: nextPlatform),
    appliedKeys: applied,
    keptKeys: keptKeys,
  );
}

/// Builds settings.json from the device's [prefs] and the kept store
/// (section 6): only keys present on the device, a kept value while the
/// device still has the value it had at restore, unknown keys and the other
/// family's section as stored.
Map<String, Object?> buildSettingsExport({
  required Map<String, Object?> prefs,
  required KeptSettings kept,
}) {
  final values = <String, Object?>{};
  for (final entry in _flutterKeys.entries) {
    final device = entry.value.decode(prefs[entry.value.raw]);
    if (device != null) values[entry.key] = device;
  }
  kept.values.forEach((key, stored) {
    final value = stored['value'];
    if (!_flutterKeys.containsKey(key)) {
      values[key] = value;
      return;
    }
    final device = deviceEffectiveValue(prefs, key);
    if (_jsonEqual(device, stored['deviceValueAtRestore'])) {
      values[key] = value;
    }
  });
  final flutter = <String, Object?>{
    for (final key in BackupSettingsKeys.flutterSection)
      if (_flutterPlatformValue(key, prefs[key]) != null) key: prefs[key],
  };
  final platform = <String, Object?>{
    for (final entry in kept.platform.entries)
      if (entry.key != 'flutter' && entry.value.isNotEmpty)
        entry.key: entry.value,
    'flutter': {...?kept.platform['flutter'], ...flutter},
  };
  return {
    'settingsVersion': 1,
    'values': values,
    'platform': platform,
  };
}
