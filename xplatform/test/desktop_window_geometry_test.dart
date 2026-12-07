import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String? _findPosixCppCompiler() {
  if (Platform.isWindows) {
    return null;
  }
  for (final candidate in const ['c++', 'clang++', 'g++']) {
    try {
      final result = Process.runSync('which', [candidate]);
      if (result.exitCode == 0) {
        final path = (result.stdout as String).trim();
        if (path.isNotEmpty) return path;
      }
    } on ProcessException {
      return null;
    }
  }
  return null;
}

void main() {
  group('Desktop window geometry math', () {
    test(
      'Native C++ window_geometry_math behavior tests pass under C++14 & C++17',
      () {
        final compiler = _findPosixCppCompiler();
        if (compiler == null) {
          return;
        }
        final tmpDir =
            Directory.systemTemp.createTempSync('echoleaf_geom_test_');
        try {
          for (final stdFlag in const ['-std=c++14', '-std=c++17']) {
            final bin = '${tmpDir.path}/geom_test_${stdFlag.substring(5)}';
            final compile = Process.runSync(compiler, [
              stdFlag,
              '-Wall',
              '-Wextra',
              '-Werror',
              '-fno-exceptions',
              '-Idesktop',
              'desktop/window_geometry_math_test.cc',
              '-o',
              bin,
            ]);
            expect(
              compile.exitCode,
              0,
              reason: '$stdFlag compile failed:\n${compile.stderr}',
            );
            final run = Process.runSync(bin, const []);
            expect(
              run.exitCode,
              0,
              reason: '$stdFlag math test failed:\n${run.stderr}',
            );
          }
        } finally {
          tmpDir.deleteSync(recursive: true);
        }
      },
      skip: Platform.isWindows
          ? 'Native C++ math suite compiles with POSIX c++ on Linux/macOS'
          : false,
    );
  });
}
