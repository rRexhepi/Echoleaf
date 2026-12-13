import 'dart:async';
import 'dart:io';

import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';

/// Words `w<from>` to `w<from + count - 1>`, fifty to a paragraph.
String bookWords(int from, int count) {
  final paragraphs = <String>[];
  for (var start = from; start < from + count; start += 50) {
    final end = (start + 50).clamp(0, from + count);
    paragraphs.add([for (var i = start; i < end; i++) 'w$i'].join(' '));
  }
  return paragraphs.join('\n\n');
}

/// Book A of `restore-place.md` section 8: T = 10,000 words.
List<TextSegment> restoreBookA() => [
  const TextSegment(id: 'cover', title: 'Cover', text: ''),
  TextSegment(id: 'one', title: 'Chapter One', text: bookWords(0, 3000)),
  TextSegment(id: 'two', title: 'Chapter Two', text: bookWords(3000, 3000)),
  TextSegment(id: 'three', text: bookWords(6000, 4000)),
  const TextSegment(id: 'four', text: ''),
];

/// Book B: 10,000 words in one untitled segment.
List<TextSegment> restoreBookB() => [
  TextSegment(id: 'only', text: bookWords(0, 10000)),
];

SyncBackupProgress backupAt(int word, {double? audio, DateTime? stamp}) =>
    SyncBackupProgress(
      wordIndex: word,
      audioSeconds: audio,
      percent: word * 100 ~/ 10000,
      updatedAt: stamp ?? DateTime.utc(2026, 12, 9),
    );

/// Hands the store a restored sync with the [progress] a test chooses, as
/// [AlignmentService.importSyncBackup] would after reading a backup file.
class RestoreAlignmentService extends AlignmentService {
  RestoreAlignmentService({required super.storage, required this.directory});

  final Directory directory;
  SyncBackupProgress? progress;
  bool matchesBook = true;
  double backupDurationSeconds = 0;
  int imports = 0;

  /// Holds each import open until completed, when set.
  Completer<void>? gate;

  /// The map published by the import: narration at [narratedWord] of
  /// segment [narratedSegment] from 100 s to 102 s.
  String narratedSegment = 'one';
  int narratedWord = 0;

  @override
  Future<
    ({
      AlignmentMap? map,
      String? path,
      bool transcriptCacheFailed,
      SyncBackupProgress? progress,
      bool matchesBook,
      double audioDurationSeconds,
      SharedAnnotationList? annotations,
      String? alignmentError,
    })
  >
  importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
  }) async {
    imports++;
    await gate?.future;
    final map = AlignmentMap(
      createdAt: DateTime.utc(2026, 12, 9),
      modelIdentifier: TranscriptionModel.standardModelIdentifier,
      words: [
        WordAnchor(
          segmentId: narratedSegment,
          wordIndex: narratedWord,
          startSeconds: 100,
          endSeconds: 102,
          confidence: 1,
        ),
      ],
      sentences: [
        SentenceAnchor(
          segmentId: narratedSegment,
          sentenceIndex: 0,
          startSeconds: 100,
          endSeconds: 102,
        ),
      ],
    );
    final file = File('${directory.path}/alignment.json')
      ..writeAsStringSync(map.toJsonString());
    return (
      map: map,
      path: file.path,
      transcriptCacheFailed: false,
      progress: progress,
      matchesBook: matchesBook,
      audioDurationSeconds: backupDurationSeconds,
      annotations: null,
      alignmentError: null,
    );
  }

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) async* {
    final map = AlignmentMap(
      createdAt: DateTime.utc(2026, 12, 10),
      modelIdentifier: TranscriptionModel.standardModelIdentifier,
      words: [
        WordAnchor(
          segmentId: narratedSegment,
          wordIndex: narratedWord,
          startSeconds: 100,
          endSeconds: 102,
          confidence: 1,
        ),
      ],
      sentences: [
        SentenceAnchor(
          segmentId: narratedSegment,
          sentenceIndex: 0,
          startSeconds: 100,
          endSeconds: 102,
        ),
      ],
    );
    File('${directory.path}/alignment.json')
        .writeAsStringSync(map.toJsonString());
    onAlignmentCommitted?.call();
    yield const AlignStage('Done', fraction: 1.0);
  }
}
