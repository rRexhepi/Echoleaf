/// The exact refusals of the library backup format (FORMAT.md sections 2,
/// 3 and 9). Both platforms show these words.
abstract final class BackupMessages {
  static const notValid = 'This is not a valid Echoleaf backup.';
  static const newer =
      'This backup was made by a newer Echoleaf. Update the app to restore it.';
  static const tooBigForOneFile =
      'Books and audio are too big to save in one backup here. '
      'Back up library data only.';
}

/// The whole archive is refused: nothing is restored.
class BackupArchiveRefused implements Exception {
  const BackupArchiveRefused([this.message = BackupMessages.notValid]);

  final String message;

  @override
  String toString() => message;
}

/// One entry could not be read (bad CRC, size, method, a limit): that book
/// is skipped, or the whole archive when the entry is the manifest.
class BackupEntryFailed implements Exception {
  const BackupEntryFailed(this.entryName, this.reason);

  final String entryName;
  final String reason;

  @override
  String toString() => '$entryName: $reason';
}

/// A source file changed size while it was being copied into a backup.
class BackupSourceChanged implements Exception {
  const BackupSourceChanged(this.path);

  final String path;

  @override
  String toString() => 'A file changed while it was being backed up.';
}
