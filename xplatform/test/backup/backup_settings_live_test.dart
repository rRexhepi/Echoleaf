import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/audio_player.dart' show restoredPlaybackRate;
import 'package:ink_and_echo/backup/backup_settings_store.dart';
import 'package:ink_and_echo/main.dart'
    show AppThemeChoice, kAppThemePref, loadAppThemeChoice;
import 'package:ink_and_echo/reader/reader_settings.dart'
    show ReaderTheme, kReaderThemePref, loadReaderSettings;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('finding 11: restoring the same rate twice reaches live players both times', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final seen = <double>[];
    void listener() {
      final value = restoredPlaybackRate.value;
      if (value != null) seen.add(value.rate);
    }

    restoredPlaybackRate.addListener(listener);
    addTearDown(() => restoredPlaybackRate.removeListener(listener));
    const settings = {
      'values': {'playback.rate': 1.5},
    };
    await restoreBackupSettings(prefs, settings);
    await restoreBackupSettings(prefs, settings);
    expect(seen, [1.5, 1.5]);
  });

  test('restoring appearance.mode without reader.theme stores the reader theme in use, not the app mode', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await restoreBackupSettings(prefs, const {
      'values': {'appearance.mode': 'system'},
    });
    expect(prefs.getString(kAppThemePref), 'system');
    expect(loadAppThemeChoice(prefs), AppThemeChoice.system);
    expect(prefs.getString(kReaderThemePref), 'paper');
    final exported = await settingsForBackup(prefs);
    final values = exported['values'] as Map<String, Object?>;
    expect(values['appearance.mode'], 'system');
    expect(values['reader.theme'], 'paper');
  });

  test('restoring appearance.mode never changes an unset reader theme (Swift persists it at launch)', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    expect(loadReaderSettings(prefs).theme, ReaderTheme.paper);
    await restoreBackupSettings(prefs, const {
      'values': {'appearance.mode': 'dark'},
    });
    expect(
      loadReaderSettings(prefs).theme,
      ReaderTheme.paper,
      reason: 'the reader keeps its theme, as on Apple where reader.theme is always stored',
    );
  });

  test('a kept future reader.theme survives a re-export after appearance.mode is restored', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await restoreBackupSettings(prefs, const {
      'values': {'appearance.mode': 'dark', 'reader.theme': 'someFutureTheme'},
    });
    final exported = await settingsForBackup(prefs);
    final values = exported['values'] as Map<String, Object?>;
    expect(values['reader.theme'], 'someFutureTheme');
  });

  test('a future reader.theme kept by an earlier restore survives the pin of a later one', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await restoreBackupSettings(prefs, const {
      'values': {'reader.theme': 'someFutureTheme'},
    });
    expect(prefs.getString(kReaderThemePref), isNull);
    await restoreBackupSettings(prefs, const {
      'values': {'appearance.mode': 'dark'},
    });
    expect(prefs.getString(kReaderThemePref), 'paper');
    final values = (await settingsForBackup(prefs))['values'] as Map<String, Object?>;
    expect(values['reader.theme'], 'someFutureTheme');
  });
}
