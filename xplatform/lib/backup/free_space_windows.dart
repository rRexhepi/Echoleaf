import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _GetDiskFreeSpaceExWNative =
    Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);
typedef _GetDiskFreeSpaceExWDart =
    int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Uint64>, Pointer<Uint64>);

/// Free bytes available to this user on the volume holding [path]
/// (kernel32 `GetDiskFreeSpaceExW`), or null when Windows cannot say.
int? windowsFreeBytes(String path) {
  if (!Platform.isWindows) return null;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final getFree = kernel32
        .lookupFunction<_GetDiskFreeSpaceExWNative, _GetDiskFreeSpaceExWDart>(
          'GetDiskFreeSpaceExW',
        );
    return using((arena) {
      final available = arena<Uint64>();
      final ok = getFree(
        path.toNativeUtf16(allocator: arena),
        available,
        nullptr,
        nullptr,
      );
      return ok != 0 ? available.value : null;
    });
  } catch (_) {
    return null;
  }
}
