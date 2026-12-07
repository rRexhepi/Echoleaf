import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String? _findCppCompiler() {
  for (final candidate in const ['c++', 'clang++', 'g++']) {
    final result = Process.runSync('which', [candidate]);
    if (result.exitCode == 0) {
      final path = (result.stdout as String).trim();
      if (path.isNotEmpty) return path;
    }
  }
  return null;
}

void main() {
  group('Desktop window geometry parity & math', () {
    test('Linux and Windows window_geometry_math.h stay identical', () {
      final linuxHeader = File('linux/runner/window_geometry_math.h');
      final windowsHeader = File('windows/runner/window_geometry_math.h');
      expect(linuxHeader.existsSync(), isTrue);
      expect(windowsHeader.existsSync(), isTrue);
      expect(
        windowsHeader.readAsStringSync(),
        equals(linuxHeader.readAsStringSync()),
      );
    });

    test('Linux and Windows runners wire geometry restore, min size, and F11',
        () {
      final linuxApp = File('linux/runner/my_application.cc').readAsStringSync();
      final linuxGeom =
          File('linux/runner/window_geometry.cc').readAsStringSync();
      final winMain = File('windows/runner/main.cpp').readAsStringSync();
      final winWindow =
          File('windows/runner/win32_window.cpp').readAsStringSync();

      expect(linuxApp, contains('desktop_window_geometry_attach(window)'));
      expect(linuxGeom, contains('GDK_HINT_MIN_SIZE'));
      expect(linuxGeom, contains('GDK_KEY_F11'));
      expect(linuxGeom, contains('gtk_window_maximize'));
      expect(linuxGeom, contains('gtk_window_move'));

      expect(winMain, contains('CreateWithSavedGeometry'));
      expect(winMain, contains('VK_F11'));
      expect(winWindow, contains('WM_GETMINMAXINFO'));
      expect(winWindow, contains('SW_SHOWMAXIMIZED'));
      expect(winWindow, contains('ToggleFullscreen'));
    });

    test('Native C++ window_geometry_math tests pass under C++14 & C++17', () {
      final compiler = _findCppCompiler();
      if (compiler == null) {
        return;
      }
      final tmpDir = Directory.systemTemp.createTempSync('echoleaf_geom_test_');
      try {
        // Test Linux header under Linux's C++14 + -Wall -Werror -fno-exceptions.
        final linuxBin = '${tmpDir.path}/geom_linux_test';
        final compileLinux = Process.runSync(compiler, [
          '-std=c++14',
          '-Wall',
          '-Wextra',
          '-Werror',
          '-fno-exceptions',
          'linux/runner/window_geometry_math_test.cc',
          '-o',
          linuxBin,
        ]);
        expect(
          compileLinux.exitCode,
          0,
          reason: 'Linux C++14 compile failed:\n${compileLinux.stderr}',
        );
        final runLinux = Process.runSync(linuxBin, const []);
        expect(
          runLinux.exitCode,
          0,
          reason: 'Linux math test failed:\n${runLinux.stderr}',
        );

        // Test Windows header under Windows's C++17 + -fno-exceptions.
        final windowsBin = '${tmpDir.path}/geom_windows_test';
        final compileWindows = Process.runSync(compiler, [
          '-std=c++17',
          '-Wall',
          '-Wextra',
          '-Werror',
          '-fno-exceptions',
          '-DTEST_WINDOWS_HEADER',
          'linux/runner/window_geometry_math_test.cc',
          '-o',
          windowsBin,
        ]);
        expect(
          compileWindows.exitCode,
          0,
          reason: 'Windows C++17 compile failed:\n${compileWindows.stderr}',
        );
        final runWindows = Process.runSync(windowsBin, const []);
        expect(
          runWindows.exitCode,
          0,
          reason: 'Windows math test failed:\n${runWindows.stderr}',
        );
      } finally {
        tmpDir.deleteSync(recursive: true);
      }
    });
  });
}
