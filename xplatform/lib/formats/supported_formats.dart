import 'dart:io';

import 'package:file_picker/file_picker.dart';

/// Canonical file format registry for Echoleaf on Flutter (Android, Windows,
/// and Linux).
///
/// Both file pickers and user-facing rejection messages derive from these lists
/// so the app never advertises a format it cannot open or rejects one with a
/// misleading error.
abstract final class SupportedFormats {
  /// Ebook extensions parsed natively in pure Dart on Android, Windows, and
  /// Linux.
  static const List<String> builtInEbookExtensions = [
    'epub',
    'mobi',
    'prc',
    'azw',
  ];

  /// Ebook extensions supported on Android (all built in; PDF uses PDFBox via
  /// `read_pdf_text`).
  static const List<String> androidEbookExtensions = [
    'epub',
    'mobi',
    'prc',
    'azw',
    'pdf',
  ];

  /// Additional text-based ebook extensions supported on Windows and Linux via
  /// Calibre's `ebook-convert`. Comic/image-only archives (such as `.cbz`/`.cbr`)
  /// are intentionally omitted because they do not supply text for alignment.
  static const List<String> desktopCalibreEbookExtensions = [
    'pdf',
    'azw3',
    'rtf',
    'docx',
    'lit',
    'fb2',
    'odt',
    'txt',
    'html',
    'htm',
  ];

  /// All ebook extensions supported on desktop (Windows and Linux).
  static const List<String> desktopEbookExtensions = [
    ...builtInEbookExtensions,
    ...desktopCalibreEbookExtensions,
  ];

  /// Audio extensions supported across Android, Windows, and Linux.
  ///
  /// DRM-free `.m4p` files play normally; copy-protected `.m4p` and `.m4b`
  /// files are detected via probe/container protection evidence and rejected
  /// with [drmAudioMessage].
  static const List<String> audioExtensions = [
    'm4b',
    'm4a',
    'm4p',
    'mp3',
    'wav',
    'aac',
    'flac',
    'ogg',
    'opus',
    'mp4',
  ];

  static final Set<String> _builtInEbookSet = Set<String>.unmodifiable(
    builtInEbookExtensions,
  );

  static final Set<String> _androidEbookSet = Set<String>.unmodifiable(
    androidEbookExtensions,
  );

  static final Set<String> _desktopCalibreEbookSet = Set<String>.unmodifiable(
    desktopCalibreEbookExtensions,
  );

  static final Set<String> _audioExtensionSet = Set<String>.unmodifiable(
    audioExtensions,
  );

  static const Set<String> scrivenerExtensions = {'scriv', 'scrivx'};
  static const Set<String> kf8Extensions = {'azw3'};

  static const String drmAudioMessage =
      "This audiobook is copy-protected (DRM), so it can't be played.";

  static const String unreadableAudioMessage =
      "This audio file can't be read — it may be damaged.";

  static const String drmEbookMessage =
      "This ebook is copy-protected (DRM), so it can't be imported.";

  static const String unreadableEbookMessage =
      "This ebook file can't be read — it may be damaged.";

  /// Extracts the lowercase file extension without a leading dot, or `''` if
  /// the path has no extension (or starts with a dot only).
  static String extensionOf(String pathOrName) {
    final normalized = pathOrName.replaceAll('\\', '/');
    final slash = normalized.lastIndexOf('/');
    final base = slash >= 0 ? normalized.substring(slash + 1) : normalized;
    final dot = base.lastIndexOf('.');
    if (dot <= 0 || dot >= base.length - 1) return '';
    return base.substring(dot + 1).toLowerCase();
  }

  static List<String> ebookExtensions({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid)
          ? androidEbookExtensions
          : desktopEbookExtensions;

  static bool isBuiltInEbookExtension(String ext, {bool? isAndroid}) {
    final lower = ext.toLowerCase();
    if (isAndroid ?? Platform.isAndroid) {
      return _androidEbookSet.contains(lower);
    }
    return _builtInEbookSet.contains(lower);
  }

  static bool isDesktopCalibreEbookExtension(String ext) =>
      _desktopCalibreEbookSet.contains(ext.toLowerCase());

  static bool isSupportedEbookExtension(String ext, {bool? isAndroid}) {
    final lower = ext.toLowerCase();
    if (isAndroid ?? Platform.isAndroid) {
      return _androidEbookSet.contains(lower);
    }
    return _builtInEbookSet.contains(lower) ||
        _desktopCalibreEbookSet.contains(lower);
  }

  static bool isSupportedAudioExtension(String ext) =>
      _audioExtensionSet.contains(ext.toLowerCase());

  /// Android's SAF greys out extensions without a registered MIME type (such as
  /// `.mobi`, `.prc`, `.azw`, `.m4b`, `.m4p`, and `.opus` on some providers),
  /// so Android picks with [FileType.any] and validates against the canonical
  /// lists immediately after selection.
  static FileType ebookPickerFileType({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid) ? FileType.any : FileType.custom;

  static List<String>? ebookPickerExtensions({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid) ? null : desktopEbookExtensions;

  static FileType audioPickerFileType({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid) ? FileType.any : FileType.custom;

  static List<String>? audioPickerExtensions({bool? isAndroid}) =>
      (isAndroid ?? Platform.isAndroid) ? null : audioExtensions;

  static String formatExtensionList(List<String> extensions) {
    if (extensions.isEmpty) return '';
    final dotted = [for (final ext in extensions) '.$ext'];
    if (dotted.length == 1) return dotted.single;
    if (dotted.length == 2) return '${dotted[0]} and ${dotted[1]}';
    return '${dotted.sublist(0, dotted.length - 1).join(', ')}, and ${dotted.last}';
  }

  static String supportedEbooksSummary({bool? isAndroid}) {
    if (isAndroid ?? Platform.isAndroid) {
      return formatExtensionList(androidEbookExtensions);
    }
    final builtIn = formatExtensionList(builtInEbookExtensions);
    final calibre = formatExtensionList(desktopCalibreEbookExtensions);
    return '$builtIn (built in), plus $calibre with Calibre';
  }

  static String get supportedAudioSummary =>
      formatExtensionList(audioExtensions);

  static String unsupportedEbookMessage(String ext, {bool? isAndroid}) {
    final lower = ext.toLowerCase();
    final android = isAndroid ?? Platform.isAndroid;
    final supported = supportedEbooksSummary(isAndroid: android);
    if (scrivenerExtensions.contains(lower)) {
      return "Scrivener files (.$lower) aren't supported. Export as EPUB first. Supported ebook formats: $supported.";
    }
    if (android && kf8Extensions.contains(lower)) {
      return "Kindle KF8 (.$lower) files aren't supported on Android. Convert to EPUB with Calibre first. Supported ebook formats: $supported.";
    }
    if (lower.isEmpty) {
      return "This ebook format isn't supported. Supported ebook formats: $supported.";
    }
    return ".$lower files aren't supported as ebooks. Supported ebook formats: $supported.";
  }

  static String unsupportedAudioMessage(String ext) {
    final lower = ext.toLowerCase();
    final supported = supportedAudioSummary;
    if (lower.isEmpty) {
      return "This file format isn't supported for audio. Supported audio formats: $supported.";
    }
    return ".$lower files aren't supported for audio. Supported audio formats: $supported.";
  }

  static String unsupportedAudioCodecMessage({bool? isAndroid}) {
    final android = isAndroid ?? Platform.isAndroid;
    return android
        ? "This file's audio codec isn't supported on Android."
        : "This file's audio codec isn't supported on this device.";
  }
}

enum AudioAttachErrorKind {
  drmProtected,
  unsupportedFormat,
  unsupportedCodec,
  unreadable,
}

/// Typed, user-facing audio attach rejection. Implements [FormatException] so
/// callers catching `FormatException` continue to handle it uniformly.
class AudioAttachException implements FormatException {
  final AudioAttachErrorKind kind;
  @override
  final String message;
  @override
  final dynamic source;
  @override
  final int? offset = null;

  const AudioAttachException(this.kind, this.message, {this.source});

  const AudioAttachException.drmProtected({Object? source})
    : this(
        AudioAttachErrorKind.drmProtected,
        SupportedFormats.drmAudioMessage,
        source: source,
      );

  const AudioAttachException.unreadable({Object? source})
    : this(
        AudioAttachErrorKind.unreadable,
        SupportedFormats.unreadableAudioMessage,
        source: source,
      );

  factory AudioAttachException.unsupportedFormat(String ext, {Object? source}) =>
      AudioAttachException(
        AudioAttachErrorKind.unsupportedFormat,
        SupportedFormats.unsupportedAudioMessage(ext),
        source: source,
      );

  factory AudioAttachException.unsupportedCodec({
    bool? isAndroid,
    Object? source,
  }) => AudioAttachException(
    AudioAttachErrorKind.unsupportedCodec,
    SupportedFormats.unsupportedAudioCodecMessage(isAndroid: isAndroid),
    source: source,
  );

  @override
  String toString() => message;
}
