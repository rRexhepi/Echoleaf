import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/audio_player.dart' show restoredPlaybackRate;
import 'package:ink_and_echo/backup/backup_settings_store.dart';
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
}
