import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../platform/form_factor.dart';

enum AppFileExportOutcome { shared, saved, cancelled }

/// Adaptive file export atom.
///
/// - Mobile (Android/iOS): writes to a temporary file via [writeFile], hands it
///   to the OS share sheet, then cleans up the temporary directory.
/// - Desktop: opens a native save dialog and writes directly to the chosen path.
Future<AppFileExportOutcome> shareOrSaveAppFile({
  required BuildContext context,
  required String dialogTitle,
  required String fileName,
  required String mimeType,
  required List<String> allowedExtensions,
  required Future<void> Function(File destination) writeFile,
}) async {
  if (isMobile) {
    final renderObject = context.findRenderObject();
    final origin = renderObject is RenderBox
        ? renderObject.localToGlobal(Offset.zero) & renderObject.size
        : null;
    final temp = await (await getTemporaryDirectory()).createTemp(
      'inkecho-export-',
    );
    try {
      final file = File('${temp.path}/$fileName');
      await writeFile(file);
      if (!context.mounted) return AppFileExportOutcome.cancelled;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: mimeType)],
          title: dialogTitle,
          sharePositionOrigin: origin,
        ),
      );
      return AppFileExportOutcome.shared;
    } finally {
      await temp.delete(recursive: true);
    }
  }

  final path = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: allowedExtensions,
    lockParentWindow: true,
  );
  if (path == null || !context.mounted) return AppFileExportOutcome.cancelled;
  await writeFile(File(path));
  return AppFileExportOutcome.saved;
}

/// Adaptive single-file picker for non-media files such as `.inkecho-sync.json`.
///
/// Android's SAF greys out custom extensions without a registered MIME type, so
/// Android opens with [FileType.any] while other platforms filter by
/// [allowedExtensions]. Returns `null` if cancelled.
Future<File?> pickAppFile({
  required String dialogTitle,
  required List<String> allowedExtensions,
}) async {
  final useAny = Platform.isAndroid;
  final result = await FilePicker.platform.pickFiles(
    dialogTitle: dialogTitle,
    type: useAny ? FileType.any : FileType.custom,
    allowedExtensions: useAny ? null : allowedExtensions,
    lockParentWindow: true,
  );
  if (result == null || result.files.isEmpty) return null;
  final path = result.files.single.path;
  if (path == null) {
    throw const FormatException('The selected file is unavailable.');
  }
  return File(path);
}
