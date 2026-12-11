import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Records file picks and answers each with [next] (null = cancelled).
class FakeFilePicker extends FilePicker {
  final List<List<String>?> pickedExtensions = [];
  FilePickerResult? next;
  List<String> savedPaths = [];
  String? saveTo;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    pickedExtensions.add(allowedExtensions);
    final result = next;
    next = null;
    return result;
  }

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    final to = saveTo;
    if (to != null) savedPaths.add(to);
    return to;
  }
}
