import 'dart:convert';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/reader/reader_bookmark_style.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_test_support.dart';

Future<Map<String, dynamic>> _fixtureSettings() async {
  final dir = await BackupZipReader.open(
    fixtureFile('data-only.echoleaf-backup'),
  );
  final bytes = await BackupZipReader.readBytes(
    dir,
    dir.find('settings.json')!,
    limit: 1 << 20,
  );
  return jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
}

void main() {
  final applied = fixtureJson('applied-settings.json');
  final expected = fixtureJson('expected.json')['data-only.echoleaf-backup']
      as Map<String, dynamic>;

  test('restoring the data-only settings ends with appliedOnFlutter and keeps keptOnFlutter', () async {
    final settings = await _fixtureSettings();
    const deviceFont = 'atkinson';
    final prefs = <String, Object?>{'inkandecho.reader.font': deviceFont};
    final plan = planSettingsRestore(
      settings: settings,
      prefs: prefs,
      kept: KeptSettings(),
    );
    final appliedOnFlutter =
        applied['appliedOnFlutter'] as Map<String, dynamic>;
    expect(plan.writes.keys.toSet(), appliedOnFlutter.keys.toSet());
    appliedOnFlutter.forEach((key, value) {
      final written = plan.writes[key];
      if (value is num) {
        expect(written, isA<double>(), reason: '$key is stored with setDouble');
        expect(written, value.toDouble(), reason: key);
      } else {
        expect(written, value, reason: key);
      }
    });
    final kept = jsonDecode(jsonEncode(plan.kept.toJson()));
    final keptOnFlutter = jsonDecode(
      jsonEncode(applied['keptOnFlutter']).replaceAll(
        "<this device's font>",
        deviceFont,
      ),
    );
    expect(kept, keptOnFlutter);
  });

  test('the next backup writes the kept font while the device font is unchanged', () async {
    final settings = await _fixtureSettings();
    final prefs = <String, Object?>{'inkandecho.reader.font': 'atkinson'};
    final plan = planSettingsRestore(
      settings: settings,
      prefs: prefs,
      kept: KeptSettings(),
    );
    final after = {...prefs, ...plan.writes};
    final unchanged = buildSettingsExport(prefs: after, kept: plan.kept);
    final values = unchanged['values'] as Map<String, Object?>;
    expect(values['reader.font'], 'newYork');
    expect(values['reader.futureKnob'], {'level': 3, 'mode': 'x'});
    expect((unchanged['platform'] as Map)['apple'], {
      'inkandecho.librarySort': 'title',
      'inkandecho.backgroundAudio': true,
    });
    // Whole numbers go out as integers, as Swift writes them.
    expect(values['reader.size'], 20);
    expect(values['playback.rate'], 1.25);

    final changed = buildSettingsExport(
      prefs: {...after, 'inkandecho.reader.font': 'literata'},
      kept: plan.kept,
    );
    expect((changed['values'] as Map)['reader.font'], 'literata');
  });

  test('a device without a font key still writes the kept font', () async {
    final settings = await _fixtureSettings();
    final plan = planSettingsRestore(
      settings: settings,
      prefs: const {},
      kept: KeptSettings(),
    );
    expect(plan.kept.values['reader.font'], {'value': 'newYork'});
    final export = buildSettingsExport(prefs: plan.writes, kept: plan.kept);
    expect((export['values'] as Map)['reader.font'], 'newYork');
  });

  test('kept settings survive a second restore: per key the latest wins, other keys stay', () {
    final first = planSettingsRestore(
      settings: {
        'values': {'reader.futureKnob': 1, 'other.unknown': 'a'},
        'platform': {
          'apple': {'inkandecho.librarySort': 'title'},
        },
      },
      prefs: const {},
      kept: KeptSettings(),
    );
    final second = planSettingsRestore(
      settings: {
        'values': {'reader.futureKnob': 2},
        'platform': {
          'apple': {'inkandecho.showDuoCover': true},
        },
      },
      prefs: const {},
      kept: KeptSettings.parse(first.kept.encode()),
    );
    expect(second.kept.values['reader.futureKnob'], {'value': 2});
    expect(second.kept.values['other.unknown'], {'value': 'a'});
    expect(second.kept.platform['apple'], {
      'inkandecho.librarySort': 'title',
      'inkandecho.showDuoCover': true,
    });
    // Applying a key later drops its kept entry.
    final third = planSettingsRestore(
      settings: {
        'values': {'reader.font': 'literata'},
      },
      prefs: const {},
      kept: KeptSettings(values: {
        'reader.font': {'value': 'newYork'},
      }),
    );
    expect(third.kept.values.containsKey('reader.font'), isFalse);
    expect(third.writes['inkandecho.reader.font'], 'literata');
  });

  test('a key absent from the backup is never filled with a default', () {
    final plan = planSettingsRestore(
      settings: {
        'values': {'reader.margins': 'wide'},
      },
      prefs: const {'inkandecho.reader.justify': true},
      kept: KeptSettings(),
    );
    expect(plan.writes, {'inkandecho.reader.margins': 'wide'});
  });

  test('values this build cannot apply are kept with the device value', () {
    final plan = planSettingsRestore(
      settings: {
        'values': {
          'reader.lineSpacing': 1.33,
          'reader.size': 40,
          'reader.customColors': 'not a theme',
          'reader.twoPages': 'Auto',
        },
      },
      prefs: const {'inkandecho.reader.lineSpacing': 1.5},
      kept: KeptSettings(),
    );
    expect(plan.writes, isEmpty);
    expect(plan.kept.values['reader.lineSpacing'], {
      'value': 1.33,
      'deviceValueAtRestore': 1.5,
    });
    expect(plan.kept.values.keys, containsAll([
      'reader.size',
      'reader.customColors',
      'reader.twoPages',
    ]));
  });

  test('the custom theme string keeps an unknown trailing field and reads leaf and gilt', () async {
    final raw = expected['customColorsString'] as String;
    final parsed = CustomReaderThemeColors.tryParse(raw)!;
    final want = expected['customColorsParsesAs'] as Map<String, dynamic>;
    expect(CustomReaderThemeColors.formatRgbHex(parsed.page), want['page']);
    expect(CustomReaderThemeColors.formatRgbHex(parsed.text), want['text']);
    expect(CustomReaderThemeColors.formatRgbHex(parsed.accent!), want['accent']);
    expect(parsed.bookmarkTip.name, want['bookmarkTip']);
    expect(parsed.bookmarkColor, isNull, reason: 'accent');
    expect(want['bookmarkColor'], 'accent');
    expect(parsed.bookmarkFinish.name, want['bookmarkFinish']);
    expect(parsed.bookmarkTip, ReaderBookmarkTip.leaf);
    expect(parsed.bookmarkFinish, ReaderBookmarkFinish.gilt);

    // Saving another reader setting leaves the stored string as it was.
    SharedPreferences.setMockInitialValues({
      kReaderThemePref: 'custom',
      kReaderCustomColorsPref: raw,
    });
    final prefs = await SharedPreferences.getInstance();
    final loaded = loadReaderSettings(prefs);
    await saveReaderSettings(prefs, loaded.copyWith(justify: true));
    expect(prefs.getString(kReaderCustomColorsPref), raw);
    expect(prefs.getBool(kReaderJustifyPref), isTrue);

    // Editing the colours writes the new string.
    await saveReaderSettings(
      prefs,
      loaded.copyWith(
        customColors: CustomReaderThemeColors.normalized(
          page: const Color(0xFFFFFFFF),
          text: const Color(0xFF000000),
        ),
      ),
    );
    expect(prefs.getString(kReaderCustomColorsPref), 'FFFFFF:000000');
  });

  test('platform fixtures: Flutter keys only from the Flutter section', () async {
    final settings = await _fixtureSettings();
    final plan = planSettingsRestore(
      settings: settings,
      prefs: const {},
      kept: KeptSettings(),
    );
    expect(plan.writes['inkandecho.pageTurnMode'], 'slide');
    expect(plan.writes.containsKey('inkandecho.librarySort'), isFalse);
  });
}
