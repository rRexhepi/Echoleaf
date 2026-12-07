import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';

final _iosProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress.inkecho-sync.json',
);

final _androidProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress-android.inkecho-sync.json',
);

final _legacyIosFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup.inkecho-sync.json',
);

final _legacyAndroidFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-android.inkecho-sync.json',
);

Map<String, dynamic> _readJsonMap(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

Object? _sortKeys(Object? value) {
  if (value is Map<String, dynamic>) {
    final sorted = <String, Object?>{};
    final keys = value.keys.toList()..sort();
    for (final key in keys) {
      sorted[key] = _sortKeys(value[key]);
    }
    return sorted;
  }
  if (value is List) {
    return value.map(_sortKeys).toList(growable: false);
  }
  return value;
}

String _canonicalPrettyJson(Map<String, dynamic> value) =>
    '${const JsonEncoder.withIndent('  ').convert(_sortKeys(value))}\n';

List<AudioWord> _fixtureTranscriptWords() => const [
  AudioWord(text: 'Call', startSeconds: 0.25, endSeconds: 0.5, confidence: 1),
  AudioWord(text: 'me', startSeconds: 0.5, endSeconds: 0.75, confidence: 1),
  AudioWord(
    text: 'Ishmael.',
    startSeconds: 0.75,
    endSeconds: 1.25,
    confidence: 1,
  ),
  AudioWord(text: 'Café', startSeconds: 1.75, endSeconds: 2.25, confidence: 1),
  AudioWord(text: 'déjà', startSeconds: 2.25, endSeconds: 2.75, confidence: 1),
  AudioWord(text: 'vu.', startSeconds: 2.75, endSeconds: 3.25, confidence: 1),
];

void main() {
  test(
    'decodes, reconstructs, and re-encodes the shared iOS progress fixture',
    () async {
      final rawText = _iosProgressFixture.readAsStringSync();
      final rawJson = _readJsonMap(_iosProgressFixture);

      final decoded = await SyncBackup.read(_iosProgressFixture);
      final expectedProgress = SyncBackupProgress(
        wordIndex: 2,
        audioSeconds: null,
        percent: 33,
        updatedAt: DateTime.utc(2026, 12, 7, 13, 15, 0, 123),
      );
      expect(decoded.progress, expectedProgress);
      expect(decoded.progress!.audioSeconds, isNull);
      expect(decoded.progress!.updatedAt.isUtc, isTrue);
      expect(decoded.toJson(), rawJson);
      expect(_canonicalPrettyJson(decoded.toJson()), rawText);

      final reconstructed = SyncBackup(
        createdAt: DateTime.utc(2026, 5, 7, 17, 42, 57),
        app: (platform: 'ios', version: '0.2.2'),
        audio: (
          sha256:
              '924d76feaef3acfd453ceb9eaa5e56aae4b1ba1c22d6eca419895ec6430f9747',
          durationSeconds: 3.5,
          originalFileName: 'Fixture.m4b',
        ),
        partsSha256: const [
          '1d731f7cc5e0f60e06ee6cf1c7ece3e71610f69591fb35230a6c80be598818f7',
          '5f17509f8a020dd210a4d7c9a9b2295aaa70e4fa8d6f835604c188d56a4c3f3e',
        ],
        transcript: AudioTranscript(
          modelIdentifier: 'openai_whisper-base.en',
          words: _fixtureTranscriptWords(),
        ),
        alignment: rawJson['alignment'] as Map<String, dynamic>,
        book: (
          title: 'Fixture',
          author: 'Test Author',
          wordListSha256:
              'bc1dce8dad34af1c2461dc3f70ac596d3fb701cb521c4184ed794f0dc7300d3c',
        ),
        progress: expectedProgress,
      );

      final encodedJson = reconstructed.toJson();
      expect(encodedJson['format'], 1);
      expect(encodedJson, rawJson);
      expect(_canonicalPrettyJson(encodedJson), rawText);

      final encodedProgress = encodedJson['progress'] as Map<String, dynamic>;
      expect(encodedProgress.keys.toSet(), {
        'wordIndex',
        'audioSeconds',
        'percent',
        'updatedAt',
      });
      expect(encodedProgress.containsKey('audioSeconds'), isTrue);
      expect(encodedProgress['audioSeconds'], isNull);

      final dir = await Directory.systemTemp.createTemp('inkecho-progress-');
      addTearDown(() => dir.delete(recursive: true));
      final outFile = File('${dir.path}/roundtrip-ios.inkecho-sync.json');
      await reconstructed.write(outFile);
      expect(outFile.readAsStringSync(), contains('"audioSeconds":null'));
      final reread = await SyncBackup.read(outFile);
      expect(reread.progress, expectedProgress);
      expect(_canonicalPrettyJson(reread.toJson()), rawText);
    },
  );

  test(
    'decodes, reconstructs, and re-encodes the shared Android progress fixture',
    () async {
      final rawText = _androidProgressFixture.readAsStringSync();
      final rawJson = _readJsonMap(_androidProgressFixture);

      final decoded = await SyncBackup.read(_androidProgressFixture);
      final expectedProgress = SyncBackupProgress(
        wordIndex: 4,
        audioSeconds: 2.25,
        percent: 66,
        updatedAt: DateTime.utc(2026, 12, 7, 13, 15, 1, 456),
      );
      expect(decoded.progress, expectedProgress);
      expect(decoded.progress!.updatedAt.isUtc, isTrue);
      expect(decoded.toJson(), rawJson);
      expect(_canonicalPrettyJson(decoded.toJson()), rawText);

      final reconstructed = SyncBackup(
        createdAt: DateTime.utc(2026, 5, 7, 17, 42, 57),
        app: (platform: 'android', version: '0.1.8'),
        audio: (
          sha256:
              '924d76feaef3acfd453ceb9eaa5e56aae4b1ba1c22d6eca419895ec6430f9747',
          durationSeconds: 3.5,
          originalFileName: 'Fixture.m4b',
        ),
        transcript: AudioTranscript(
          modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
          words: _fixtureTranscriptWords(),
        ),
        alignment: rawJson['alignment'] as Map<String, dynamic>,
        book: (
          title: 'Fixture',
          author: 'Test Author',
          wordListSha256:
              'bc1dce8dad34af1c2461dc3f70ac596d3fb701cb521c4184ed794f0dc7300d3c',
        ),
        progress: expectedProgress,
      );

      final encodedJson = reconstructed.toJson();
      expect(encodedJson['format'], 1);
      expect(encodedJson, rawJson);
      expect(_canonicalPrettyJson(encodedJson), rawText);

      final dir = await Directory.systemTemp.createTemp('inkecho-progress-');
      addTearDown(() => dir.delete(recursive: true));
      final outFile = File('${dir.path}/roundtrip-android.inkecho-sync.json');
      await reconstructed.write(outFile);
      final reread = await SyncBackup.read(outFile);
      expect(reread.progress, expectedProgress);
      expect(_canonicalPrettyJson(reread.toJson()), rawText);
    },
  );

  test(
    'preserves exact old behavior for legacy fixtures and absent/null progress',
    () async {
      for (final file in [_legacyIosFixture, _legacyAndroidFixture]) {
        final raw = _readJsonMap(file);
        final backup = await SyncBackup.read(file);
        expect(backup.progress, isNull);
        final encoded = backup.toJson();
        expect(encoded['format'], 1);
        expect(encoded.containsKey('progress'), isFalse);
        expect(encoded, raw);
      }

      final withNullProgress = {
        ..._readJsonMap(_legacyIosFixture),
        'progress': null,
      };
      final decodedNull = SyncBackup.fromJson(withNullProgress);
      expect(decodedNull.progress, isNull);
      expect(decodedNull.toJson().containsKey('progress'), isFalse);
    },
  );

  test(
    'encodes updatedAt as UTC ISO8601 with three fractional digits truncated to millisecond',
    () {
      final cases = <(DateTime, String)>[
        (DateTime.utc(2026, 12, 7, 13, 15, 0), '2026-12-07T13:15:00.000Z'),
        (
          DateTime.utc(2026, 12, 7, 13, 15, 0, 7, 999),
          '2026-12-07T13:15:00.007Z',
        ),
        (
          DateTime.utc(2026, 12, 7, 13, 15, 0, 123, 999),
          '2026-12-07T13:15:00.123Z',
        ),
        (
          DateTime.utc(2026, 12, 7, 23, 59, 59, 999, 999),
          '2026-12-07T23:59:59.999Z',
        ),
        (
          DateTime.utc(2026, 12, 7, 13, 15, 0, 456, 789).toLocal(),
          '2026-12-07T13:15:00.456Z',
        ),
      ];

      for (final (dt, expected) in cases) {
        final progress = SyncBackupProgress(
          wordIndex: 0,
          audioSeconds: null,
          percent: 0,
          updatedAt: dt,
        );
        expect(progress.toJson()['updatedAt'], expected);
      }
    },
  );

  test('decodes whole and fractional UTC ISO8601 updatedAt values', () {
    final cases = <(String, DateTime, String)>[
      (
        '2026-12-07T13:15:00Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0),
        '2026-12-07T13:15:00.000Z',
      ),
      (
        '2026-12-07T13:15:00.5Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0, 500),
        '2026-12-07T13:15:00.500Z',
      ),
      (
        '2026-12-07T13:15:00.05Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0, 50),
        '2026-12-07T13:15:00.050Z',
      ),
      (
        '2026-12-07T13:15:00.123Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0, 123),
        '2026-12-07T13:15:00.123Z',
      ),
      (
        '2026-12-07T13:15:00.123456Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0, 123, 456),
        '2026-12-07T13:15:00.123Z',
      ),
      (
        '2026-12-07T13:15:00.999999999Z',
        DateTime.utc(2026, 12, 7, 13, 15, 0, 999, 999),
        '2026-12-07T13:15:00.999Z',
      ),
      (
        '2024-02-29T23:59:59.001Z',
        DateTime.utc(2024, 2, 29, 23, 59, 59, 1),
        '2024-02-29T23:59:59.001Z',
      ),
    ];

    for (final (rawTimestamp, expectedDate, expectedEncoded) in cases) {
      final json = _readJsonMap(_iosProgressFixture);
      (json['progress'] as Map<String, dynamic>)['updatedAt'] = rawTimestamp;
      final backup = SyncBackup.fromJson(json);
      expect(backup.progress!.updatedAt, expectedDate);
      expect(backup.progress!.updatedAt.isUtc, isTrue);
      expect(
        (backup.toJson()['progress'] as Map<String, dynamic>)['updatedAt'],
        expectedEncoded,
      );
    }
  });

  test('accepts boundary values and tolerates unknown keys', () {
    final base = _readJsonMap(_iosProgressFixture);
    base['futureTopLevelKey'] = {'nested': true};
    base['progress'] = {
      'wordIndex': 0,
      'audioSeconds': 0,
      'percent': 0,
      'updatedAt': '2026-12-07T13:15:00Z',
      'unknownProgressKey': 'ignored',
    };
    final atStart = SyncBackup.fromJson(base);
    expect(
      atStart.progress,
      SyncBackupProgress(
        wordIndex: 0,
        audioSeconds: 0.0,
        percent: 0,
        updatedAt: DateTime.utc(2026, 12, 7, 13, 15, 0),
      ),
    );
    expect(
      (atStart.toJson()['progress'] as Map<String, dynamic>).keys.toSet(),
      {'wordIndex', 'audioSeconds', 'percent', 'updatedAt'},
    );

    final atEnd = _readJsonMap(_iosProgressFixture);
    atEnd['progress'] = {
      'wordIndex': 12345,
      'audioSeconds': null,
      'percent': 100,
      'updatedAt': '2026-12-07T13:15:00.000Z',
    };
    final decodedEnd = SyncBackup.fromJson(atEnd);
    expect(decodedEnd.progress!.wordIndex, 12345);
    expect(decodedEnd.progress!.audioSeconds, isNull);
    expect(decodedEnd.progress!.percent, 100);
  });

  test(
    'rejects missing required keys, invalid types, out-of-range values, and bad timestamps',
    () {
      Map<String, dynamic> withProgress(Object? progressValue) => {
        ..._readJsonMap(_iosProgressFixture),
        'progress': progressValue,
      };

      Map<String, dynamic> validProgress() => {
        'wordIndex': 2,
        'audioSeconds': 1.5,
        'percent': 33,
        'updatedAt': '2026-12-07T13:15:00.123Z',
      };

      // Wrong container type for progress.
      for (final badContainer in ['invalid', 42, true, <Object>[]]) {
        expect(
          () => SyncBackup.fromJson(withProgress(badContainer)),
          throwsFormatException,
        );
      }

      // Missing each of the four required keys (including audioSeconds!).
      for (final requiredKey in [
        'wordIndex',
        'audioSeconds',
        'percent',
        'updatedAt',
      ]) {
        final missing = validProgress()..remove(requiredKey);
        expect(
          () => SyncBackup.fromJson(withProgress(missing)),
          throwsFormatException,
          reason: 'missing $requiredKey should fail',
        );
      }

      // Invalid wordIndex values.
      for (final badWordIndex in [-1, -100, 2.0, 2.5, '2', null, true]) {
        expect(
          () => SyncBackup.fromJson(
            withProgress({...validProgress(), 'wordIndex': badWordIndex}),
          ),
          throwsFormatException,
          reason: 'wordIndex=$badWordIndex should fail',
        );
      }

      // Invalid audioSeconds values.
      for (final badAudio in [
        -0.001,
        -1,
        double.nan,
        double.infinity,
        double.negativeInfinity,
        '1.5',
        true,
        <Object>[],
      ]) {
        expect(
          () => SyncBackup.fromJson(
            withProgress({...validProgress(), 'audioSeconds': badAudio}),
          ),
          throwsFormatException,
          reason: 'audioSeconds=$badAudio should fail',
        );
      }

      // Invalid percent values.
      for (final badPercent in [-1, 101, 33.0, 33.5, '33', null, false]) {
        expect(
          () => SyncBackup.fromJson(
            withProgress({...validProgress(), 'percent': badPercent}),
          ),
          throwsFormatException,
          reason: 'percent=$badPercent should fail',
        );
      }

      // Invalid updatedAt values.
      for (final badTimestamp in [
        '',
        'not-a-date',
        '2026-12-07',
        '2026-12-07T13:15:00',
        '2026-12-07T13:15:00.123',
        '2026-12-07T13:15:00+02:00',
        '2026-12-07T13:15:00-05:00',
        '2026-12-07T13:15:00+00:00',
        '2026-12-07 13:15:00Z',
        '2026-12-07T13:15:00.Z',
        '2026-12-07t13:15:00z',
        '2026-02-29T00:00:00Z',
        '2026-04-31T00:00:00Z',
        '2026-13-01T00:00:00Z',
        '2026-12-07T24:00:00Z',
        '2026-12-07T13:60:00Z',
        '2026-12-07T13:15:60Z',
        '2026-12-07T13:15:00Z\n',
        null,
        1733577300,
      ]) {
        expect(
          () => SyncBackup.fromJson(
            withProgress({...validProgress(), 'updatedAt': badTimestamp}),
          ),
          throwsFormatException,
          reason: 'updatedAt=$badTimestamp should fail',
        );
      }
    },
  );

  test('supports const construction and UTC-normalized value equality', () {
    final utc = DateTime.utc(2026, 12, 7, 13, 15, 0, 123);
    final a = SyncBackupProgress(
      wordIndex: 2,
      audioSeconds: null,
      percent: 33,
      updatedAt: utc,
    );
    final b = SyncBackupProgress(
      wordIndex: 2,
      audioSeconds: null,
      percent: 33,
      updatedAt: utc.toLocal(),
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
  });
}
