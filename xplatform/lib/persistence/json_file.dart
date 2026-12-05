import 'dart:convert';
import 'dart:io';

Future<Object?> readJsonFile(File file) =>
    file.openRead().transform(utf8.decoder).transform(json.decoder).single;

Future<void> writeJsonFileAtomically(File file, Object value) async {
  final staging = await file.parent.createTemp('.json-');
  try {
    final temporary = File('${staging.path}/data');
    final output = temporary.openWrite();
    try {
      JsonUtf8Encoder(
        null,
        null,
        64 * 1024,
      ).startChunkedConversion(output).add(value);
    } finally {
      await output.close();
    }
    await temporary.rename(file.path);
  } finally {
    try {
      await staging.delete(recursive: true);
    } catch (_) {}
  }
}
