import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/update/update_service.dart';

/// An [UpdateController] for widget tests that pump `InkAndEchoApp`.
///
/// Without one the app builds its own controller, whose startup check runs
/// the real update fetch. On Windows that is `curl.exe` against GitHub, and
/// its 10 s timeout timer is still pending when the test ends. With no app
/// version the check stops before any fetch, and the fetcher throws in case
/// that ever changes. Disposed in the test's teardown.
UpdateController quietUpdateController() {
  final controller = UpdateController(
    schedulePeriodicChecks: false,
    loadAppVersion: () async => null,
    fetch: (uri, {required headers, required timeout}) =>
        throw StateError('widget tests must not fetch the update feed'),
  );
  addTearDown(controller.dispose);
  return controller;
}
