import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Optional ONNX Runtime session options passed through pinned sherpa-onnx
/// 1.13.1's `provider[:config_file]` syntax (`sherpa-onnx/csrc/session.cc`).
///
/// Any null field is omitted so ONNX Runtime keeps its default behavior.
class WhisperSessionOptions {
  const WhisperSessionOptions({
    this.enableMemPattern,
    this.enableCpuMemArena,
  });

  static const defaults = WhisperSessionOptions();

  /// Maps to `EnableMemPattern=0|1` in sherpa-onnx's provider config file.
  final bool? enableMemPattern;

  /// Maps to `EnableCpuMemArena=0|1` in sherpa-onnx's provider config file.
  final bool? enableCpuMemArena;

  bool get isEmpty =>
      enableMemPattern == null && enableCpuMemArena == null;

  String toConfigFileContents() {
    final buf = StringBuffer();
    if (enableMemPattern != null) {
      buf.writeln('EnableMemPattern=${enableMemPattern! ? 1 : 0}');
    }
    if (enableCpuMemArena != null) {
      buf.writeln('EnableCpuMemArena=${enableCpuMemArena! ? 1 : 0}');
    }
    return buf.toString();
  }

  @override
  bool operator ==(Object other) =>
      other is WhisperSessionOptions &&
      other.enableMemPattern == enableMemPattern &&
      other.enableCpuMemArena == enableCpuMemArena;

  @override
  int get hashCode => Object.hash(enableMemPattern, enableCpuMemArena);

  @override
  String toString() =>
      'WhisperSessionOptions(enableMemPattern: $enableMemPattern, '
      'enableCpuMemArena: $enableCpuMemArena)';
}

/// Optional Windows short-path resolver override for unit tests.
@visibleForTesting
typedef WindowsShortPathResolver = String? Function(String longPath);

/// Ephemeral per-worker provider config file for sherpa-onnx 1.13.1.
///
/// `sherpa-onnx/csrc/session.cc` reads the file synchronously inside
/// `OfflineRecognizer` construction using narrow `std::ifstream` and calls
/// `SHERPA_ONNX_EXIT(-1)` (terminating the process) if the path cannot be
/// opened. This helper:
/// - creates an OS-unique temp directory (`createTempSync`) per worker init
///   so parallel workers, Android foreground service isolates, and inline
///   fallbacks never race on a fixed path and never mutate process-wide `cwd`;
/// - verifies the file exists and reads back identically before returning;
/// - on Windows, requires a strictly printable ASCII path (probing Win32
///   `GetShortPathNameW` when the user profile contains non-ASCII characters)
///   and returns `null` if no representable path exists so the caller falls
///   back safely to the plain provider string (`cpu` / `xnnpack`).
class WhisperProviderConfigFile {
  WhisperProviderConfigFile._(this._tempDir, this.nativePath);

  final Directory _tempDir;

  /// Verified path safe to append after `baseProvider:` for sherpa-onnx.
  final String nativePath;

  /// Conservative native `MAX_PATH` limit (260 including trailing NUL) for
  /// Windows narrow `std::ifstream` paths without `\\?\` extended prefixes.
  @visibleForTesting
  static const int windowsMaxAnsiPathLength = 259;

  bool _disposed = false;

  String providerStringFor(String baseProvider) => '$baseProvider:$nativePath';

  static WhisperProviderConfigFile? tryCreate({
    required List<String> candidateDirs,
    required WhisperSessionOptions options,
    @visibleForTesting bool? isWindowsOverride,
    bool? isAndroidOverride,
    @visibleForTesting WindowsShortPathResolver? windowsShortPathResolver,
  }) {
    if (options.isEmpty) return null;
    final contents = options.toConfigFileContents();
    if (contents.trim().isEmpty) return null;

    final isWindows = isWindowsOverride ?? Platform.isWindows;
    final isAndroid = isAndroidOverride ?? Platform.isAndroid;

    final dirs = <String>[];
    final seen = <String>{};
    for (final d in candidateDirs) {
      if (d.isNotEmpty && seen.add(d)) {
        dirs.add(d);
      }
    }
    if (dirs.isEmpty && !isAndroid) {
      final sysTemp = Directory.systemTemp.path;
      if (sysTemp.isNotEmpty && seen.add(sysTemp)) {
        dirs.add(sysTemp);
      }
    }

    for (final dirPath in dirs) {
      Directory? tempDir;
      try {
        final parent = Directory(dirPath);
        if (!parent.existsSync()) continue;
        tempDir = parent.createTempSync('inkecho-ort-');
        final file = File('${tempDir.path}${Platform.pathSeparator}s.cfg');
        file.writeAsStringSync(contents, flush: true);
        if (!file.existsSync() || file.readAsStringSync() != contents) {
          _deleteQuietly(tempDir);
          continue;
        }

        final String? resolvedPath;
        if (isWindows) {
          resolvedPath = _resolveWindowsAsciiPath(
            file.path,
            expectedContents: contents,
            shortPathResolver: windowsShortPathResolver,
          );
        } else {
          resolvedPath = isSafeNativeConfigPath(file.path) ? file.path : null;
        }

        if (resolvedPath == null) {
          _deleteQuietly(tempDir);
          continue;
        }

        return WhisperProviderConfigFile._(tempDir, resolvedPath);
      } catch (_) {
        _deleteQuietly(tempDir);
      }
    }
    if (kDebugMode) {
      debugPrint(
        'WhisperProviderConfigFile: unable to create session config file; '
        'falling back to plain execution provider.',
      );
    }
    return null;
  }

  /// Removes the ephemeral directory and config file. Safe to call repeatedly.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _deleteQuietly(_tempDir);
  }

  static void _deleteQuietly(Directory? dir) {
    if (dir == null) return;
    try {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {}
  }

  /// Validates that [path] will survive `SplitProviderAndConfig`'s `Trim()`
  /// unchanged and contains no control/newline/NUL characters.
  @visibleForTesting
  static bool isSafeNativeConfigPath(String path) {
    if (path.isEmpty || path != path.trim()) return false;
    for (var i = 0; i < path.length; i++) {
      final c = path.codeUnitAt(i);
      if (c < 0x20 || c == 0x7F) return false;
    }
    return true;
  }

  /// Strictly printable ASCII (`0x20..0x7E`) so Windows narrow `std::ifstream`
  /// opens the exact same path regardless of active ANSI code page.
  @visibleForTesting
  static bool isStrictAsciiPath(String path) {
    if (!isSafeNativeConfigPath(path)) return false;
    for (var i = 0; i < path.length; i++) {
      final c = path.codeUnitAt(i);
      if (c > 0x7E) return false;
    }
    return true;
  }

  /// Validates both strict printable ASCII and Windows native `MAX_PATH`
  /// (260 including NUL) so narrow `std::ifstream` can open [path] reliably.
  @visibleForTesting
  static bool isValidWindowsNativePath(String path) =>
      isStrictAsciiPath(path) && path.length <= windowsMaxAnsiPathLength;

  static String? _resolveWindowsAsciiPath(
    String filePath, {
    required String expectedContents,
    WindowsShortPathResolver? shortPathResolver,
  }) {
    if (isValidWindowsNativePath(filePath)) {
      return filePath;
    }
    final shortPath = (shortPathResolver ?? _windowsGetShortPathName)(filePath);
    if (shortPath == null || !isValidWindowsNativePath(shortPath)) {
      return null;
    }
    try {
      final f = File(shortPath);
      if (!f.existsSync() || f.readAsStringSync() != expectedContents) {
        return null;
      }
      return shortPath;
    } catch (_) {
      return null;
    }
  }

  /// Pure `dart:ffi` call to Win32 `GetShortPathNameW` (no external `ffi` pub
  /// dependency, no `cwd` mutation). Returns `null` on failure or non-Windows.
  static String? _windowsGetShortPathName(String longPath) {
    if (!Platform.isWindows) return null;
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final localAlloc = kernel32
          .lookupFunction<
            Pointer<Void> Function(Uint32, IntPtr),
            Pointer<Void> Function(int, int)
          >('LocalAlloc');
      final localFree = kernel32
          .lookupFunction<
            Pointer<Void> Function(Pointer<Void>),
            Pointer<Void> Function(Pointer<Void>)
          >('LocalFree');
      final getShortPathNameW = kernel32
          .lookupFunction<
            Uint32 Function(Pointer<Uint16>, Pointer<Uint16>, Uint32),
            int Function(Pointer<Uint16>, Pointer<Uint16>, int)
          >('GetShortPathNameW');

      const lptr = 0x0040;
      final units = longPath.codeUnits;
      final inRaw = localAlloc(lptr, (units.length + 1) * 2);
      if (inRaw == nullptr) return null;
      Pointer<Void> outRaw = nullptr;
      try {
        final inPtr = inRaw.cast<Uint16>();
        final inView = inPtr.asTypedList(units.length + 1);
        for (var i = 0; i < units.length; i++) {
          inView[i] = units[i];
        }
        inView[units.length] = 0;

        final requiredLen = getShortPathNameW(inPtr, nullptr, 0);
        if (requiredLen == 0) return null;

        outRaw = localAlloc(lptr, requiredLen * 2);
        if (outRaw == nullptr) return null;
        final outPtr = outRaw.cast<Uint16>();
        final written = getShortPathNameW(inPtr, outPtr, requiredLen);
        if (written == 0 || written >= requiredLen) return null;

        return String.fromCharCodes(outPtr.asTypedList(written));
      } finally {
        if (outRaw != nullptr) localFree(outRaw);
        localFree(inRaw);
      }
    } catch (_) {
      return null;
    }
  }
}
