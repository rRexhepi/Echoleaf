import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// The image type of [bytes] from its first bytes (never from a name).
String? sniffCoverFormat(List<int> bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'png';
  }
  return null;
}

/// A cover ready for the archive: `cover.jpg` or `cover.png`. Flutter keeps
/// covers with no extension; the type comes from the bytes, and a cover of
/// another type is converted to JPEG (FORMAT.md section 3). Null when the
/// file is missing, too large, or cannot be read as an image.
Future<({Uint8List bytes, String extension})?> coverForBackup(
  String path, {
  required int maxBytes,
}) async {
  final file = File(path);
  try {
    if (!await file.exists() || await file.length() > maxBytes) return null;
    final bytes = await file.readAsBytes();
    final format = sniffCoverFormat(bytes);
    if (format != null) return (bytes: bytes, extension: format);
    final converted = await Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      return decoded == null ? null : img.encodeJpg(decoded, quality: 90);
    });
    if (converted == null || converted.length > maxBytes) return null;
    return (bytes: converted, extension: 'jpg');
  } catch (_) {
    return null;
  }
}
