import 'package:flutter/widgets.dart';

import '../persistence/library_storage.dart';
import '../state/library_store.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/transcription_model.dart';
import '../widgets/app_dialog.dart';
import 'reader_theme.dart';

/// The question asked before an alignment downloads its speech model, as
/// Apple's `AlignmentConsent.downloadSentence` plus "Download now?".
String speechModelDownloadQuestion(TranscriptionModel model) =>
    'Echoleaf downloads the ${model.displayName} speech model once, about '
    '${model.approximateDownloadMb} MB. Download now?';

/// Asks before an alignment of [book] downloads its speech model (brief 40
/// C8). True when the alignment may start: nothing to download, or the
/// person chose Download.
Future<bool> confirmSpeechModelDownload({
  required BuildContext context,
  required LibraryStore store,
  required StoredBook book,
  AlignmentChoice? choice,
  TranscriptionModel? model,
}) async {
  final needed = await store.modelDownloadNeededFor(
    book,
    choice: choice,
    model: model,
  );
  if (needed == null) return true;
  if (!context.mounted) return false;
  return showAppConfirmDialog(
    context: context,
    title: speechModelDownloadQuestion(needed),
    message: '',
    confirmLabel: 'Download',
    palette: resolveCurrentReaderPalette(context),
  );
}
