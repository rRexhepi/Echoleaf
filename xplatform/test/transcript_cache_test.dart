import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';

const _audioHash =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

AudioWord _word(String text, {double start = 0.25, double end = 0.5}) =>
    AudioWord(text: text, startSeconds: start, endSeconds: end, confidence: 1);

void main() {
  group('TranscriptionModel', () {
    test('defines expected identifiers, directories, files and URLs', () {
      expect(
        TranscriptionModel.standard.modelIdentifier,
        'sherpa-onnx-whisper-base.en-int8',
      );
      expect(
        Aligner.defaultModelIdentifier,
        TranscriptionModel.standardModelIdentifier,
      );
      expect(
        TranscriptionModel.standard.modelIdentifier,
        TranscriptionModel.standardModelIdentifier,
      );
      expect(
        TranscriptionModel.standard.directoryName,
        'sherpa_onnx_whisper_base_en',
      );
      expect(
        TranscriptionModel.standard.huggingFaceRoot,
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-base.en/resolve/main',
      );
      expect(TranscriptionModel.standard.fileNames, [
        'base.en-encoder.int8.onnx',
        'base.en-decoder.int8.onnx',
        'base.en-tokens.txt',
      ]);

      expect(
        TranscriptionModel.fast.modelIdentifier,
        'sherpa-onnx-whisper-tiny.en-int8',
      );
      expect(
        TranscriptionModel.fast.directoryName,
        'sherpa_onnx_whisper_tiny_en',
      );
      expect(
        TranscriptionModel.fast.huggingFaceRoot,
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny.en/resolve/main',
      );
      expect(TranscriptionModel.fast.fileNames, [
        'tiny.en-encoder.int8.onnx',
        'tiny.en-decoder.int8.onnx',
        'tiny.en-tokens.txt',
      ]);
    });

    test('parses stored enum names with standard fallback', () {
      expect(TranscriptionModel.parse('standard'), TranscriptionModel.standard);
      expect(TranscriptionModel.parse('fast'), TranscriptionModel.fast);
      expect(TranscriptionModel.parse(null), TranscriptionModel.standard);
      expect(TranscriptionModel.parse(''), TranscriptionModel.standard);
      expect(TranscriptionModel.parse('light'), TranscriptionModel.standard);
      expect(TranscriptionModel.parse('tiny.en'), TranscriptionModel.standard);
    });
  });

  group('TranscriptCache', () {
    late Directory temp;
    late TranscriptCache cache;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-cache-test-');
      cache = TranscriptCache(directory: temp);
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('keys base.en and tiny.en separately so they never collide', () async {
      await cache.write(
        _audioHash,
        AudioTranscript(
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
          words: [_word('standard-word')],
        ),
      );
      await cache.write(
        _audioHash,
        AudioTranscript(
          modelIdentifier: TranscriptionModel.fast.modelIdentifier,
          words: [_word('fast-word')],
        ),
      );

      expect(
        File(
          '${temp.path}/$_audioHash-${TranscriptionModel.standard.modelIdentifier}.json',
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          '${temp.path}/$_audioHash-${TranscriptionModel.fast.modelIdentifier}.json',
        ).existsSync(),
        isTrue,
      );

      final standard = await cache.read(
        _audioHash,
        modelIdentifier: TranscriptionModel.standard.modelIdentifier,
      );
      final fast = await cache.read(
        _audioHash,
        modelIdentifier: TranscriptionModel.fast.modelIdentifier,
      );

      expect(
        standard?.modelIdentifier,
        TranscriptionModel.standard.modelIdentifier,
      );
      expect(standard?.words.single.text, 'standard-word');
      expect(fast?.modelIdentifier, TranscriptionModel.fast.modelIdentifier);
      expect(fast?.words.single.text, 'fast-word');
    });

    test(
      'reads legacy unkeyed cache with omitted or explicit standard ID as standard only and misses for fast',
      () async {
        final legacyFile = File('${temp.path}/$_audioHash.json');
        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'words': [_word('legacy-omitted').toJson()],
          }),
        );

        final omittedStandard = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
        );
        expect(
          omittedStandard?.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
        expect(omittedStandard?.words.single.text, 'legacy-omitted');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fast.modelIdentifier,
          ),
          isNull,
        );

        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'modelIdentifier': TranscriptionModel.standardModelIdentifier,
            'words': [_word('legacy-explicit').toJson()],
          }),
        );

        final explicitStandard = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
        );
        expect(
          explicitStandard?.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
        expect(explicitStandard?.words.single.text, 'legacy-explicit');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fast.modelIdentifier,
          ),
          isNull,
        );
      },
    );

    test(
      'standard falls back to Apple openai_whisper-base.en backup caches after its own cache, while fast never does',
      () async {
        // Older Brief 01 SHA-only restore tagged openai_whisper-base.en.
        final legacyFile = File('${temp.path}/$_audioHash.json');
        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'modelIdentifier': TranscriptCache.appleStandardModelIdentifier,
            'words': [_word('apple-legacy').toJson()],
          }),
        );

        final fromLegacyApple = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        expect(
          fromLegacyApple?.modelIdentifier,
          TranscriptCache.appleStandardModelIdentifier,
        );
        expect(fromLegacyApple?.words.single.text, 'apple-legacy');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fastModelIdentifier,
          ),
          isNull,
        );

        // Keyed Apple openai_whisper-base.en takes precedence over legacy Apple.
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptCache.appleStandardModelIdentifier,
            words: [_word('apple-keyed')],
          ),
        );
        final fromKeyedApple = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        expect(
          fromKeyedApple?.modelIdentifier,
          TranscriptCache.appleStandardModelIdentifier,
        );
        expect(fromKeyedApple?.words.single.text, 'apple-keyed');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fastModelIdentifier,
          ),
          isNull,
        );

        // Standard's own legacy cache beats Apple fallback.
        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'words': [_word('own-legacy')],
          }),
        );
        final fromOwnLegacy = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        expect(
          fromOwnLegacy?.modelIdentifier,
          TranscriptionModel.standardModelIdentifier,
        );
        expect(fromOwnLegacy?.words.single.text, 'own-legacy');

        // Standard's own keyed cache beats everything.
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptionModel.standardModelIdentifier,
            words: [_word('own-keyed')],
          ),
        );
        final fromOwnKeyed = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standardModelIdentifier,
        );
        expect(
          fromOwnKeyed?.modelIdentifier,
          TranscriptionModel.standardModelIdentifier,
        );
        expect(fromOwnKeyed?.words.single.text, 'own-keyed');
      },
    );

    test(
      'fast falls back only to Apple openai_whisper-tiny.en retaining its ID, ignores untagged/base caches, and standard never reads fast caches',
      () async {
        // Untagged legacy SHA-only cache and base.en caches must miss for fast.
        final legacyFile = File('${temp.path}/$_audioHash.json');
        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'words': [_word('untagged-legacy').toJson()],
          }),
        );
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fastModelIdentifier,
          ),
          isNull,
        );

        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptCache.appleStandardModelIdentifier,
            words: [_word('apple-base-keyed')],
          ),
        );
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fastModelIdentifier,
          ),
          isNull,
        );
        await File(
          '${temp.path}/$_audioHash-${TranscriptCache.appleStandardModelIdentifier}.json',
        ).delete();

        // Legacy SHA-only tagged openai_whisper-tiny.en is readable by fast only.
        await legacyFile.writeAsString(
          jsonEncode({
            'version': 2,
            'modelIdentifier': TranscriptCache.appleFastModelIdentifier,
            'words': [_word('apple-tiny-legacy').toJson()],
          }),
        );

        final fromLegacyAppleFast = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.fastModelIdentifier,
        );
        expect(
          fromLegacyAppleFast?.modelIdentifier,
          TranscriptCache.appleFastModelIdentifier,
        );
        expect(fromLegacyAppleFast?.words.single.text, 'apple-tiny-legacy');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.standardModelIdentifier,
          ),
          isNull,
        );

        // Keyed Apple openai_whisper-tiny.en takes precedence over legacy Apple fast.
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptCache.appleFastModelIdentifier,
            words: [_word('apple-tiny-keyed')],
          ),
        );
        final fromKeyedAppleFast = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.fastModelIdentifier,
        );
        expect(
          fromKeyedAppleFast?.modelIdentifier,
          TranscriptCache.appleFastModelIdentifier,
        );
        expect(fromKeyedAppleFast?.words.single.text, 'apple-tiny-keyed');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.standardModelIdentifier,
          ),
          isNull,
        );

        // Fast's own keyed sherpa-onnx-whisper-tiny.en-int8 beats Apple tiny.en.
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptionModel.fastModelIdentifier,
            words: [_word('own-tiny-keyed')],
          ),
        );
        final fromOwnFast = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.fastModelIdentifier,
        );
        expect(
          fromOwnFast?.modelIdentifier,
          TranscriptionModel.fastModelIdentifier,
        );
        expect(fromOwnFast?.words.single.text, 'own-tiny-keyed');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.standardModelIdentifier,
          ),
          isNull,
        );
      },
    );

    test(
      'prefers model-keyed standard file over legacy unkeyed file',
      () async {
        await File('${temp.path}/$_audioHash.json').writeAsString(
          jsonEncode({
            'version': 2,
            'words': [_word('legacy-word').toJson()],
          }),
        );
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptionModel.standard.modelIdentifier,
            words: [_word('keyed-word')],
          ),
        );

        final standard = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
        );
        expect(standard?.words.single.text, 'keyed-word');
      },
    );

    test(
      'legacy file tagged with non-standard model does not satisfy standard read',
      () async {
        await File('${temp.path}/$_audioHash.json').writeAsString(
          jsonEncode({
            'version': 2,
            'modelIdentifier': 'openai_whisper-small.en',
            'words': [_word('apple-word').toJson()],
          }),
        );

        final standard = await cache.read(
          _audioHash,
          modelIdentifier: TranscriptionModel.standard.modelIdentifier,
        );
        expect(standard, isNull);

        // Export still preserves the legacy file's stored model provenance.
        final exported = await cache.readForExport(
          _audioHash,
          preferredModel: 'openai_whisper-small.en',
        );
        expect(exported?.modelIdentifier, 'openai_whisper-small.en');
        expect(exported?.words.single.text, 'apple-word');
      },
    );

    test(
      'rejects mismatched model inside a keyed file and corrupt payloads',
      () async {
        final fastKey = TranscriptCache.cacheKey(
          _audioHash,
          TranscriptionModel.fast.modelIdentifier,
        );
        await File('${temp.path}/$fastKey.json').writeAsString(
          jsonEncode({
            'version': 2,
            'modelIdentifier': TranscriptionModel.standard.modelIdentifier,
            'words': [_word('wrong-model').toJson()],
          }),
        );

        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fast.modelIdentifier,
          ),
          isNull,
        );

        await File(
          '${temp.path}/$fastKey.json',
        ).writeAsString('not valid json');
        expect(
          await cache.read(
            _audioHash,
            modelIdentifier: TranscriptionModel.fast.modelIdentifier,
          ),
          isNull,
        );
      },
    );

    test('rejects invalid audio hash and unsafe model identifiers', () async {
      await expectLater(
        () => cache.read('not-a-sha'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => cache.read(_audioHash, modelIdentifier: '../outside'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: '../outside',
            words: [_word('nope')],
          ),
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test(
      'readForExport prefers matching model before sorted fallback and legacy',
      () async {
        await File('${temp.path}/$_audioHash.json').writeAsString(
          jsonEncode({
            'version': 2,
            'words': [_word('legacy-base').toJson()],
          }),
        );
        await cache.write(
          _audioHash,
          AudioTranscript(
            modelIdentifier: TranscriptionModel.fast.modelIdentifier,
            words: [_word('tiny-word')],
          ),
        );

        // Preferred standard hits legacy base.en ahead of keyed tiny.en.
        final standardExport = await cache.readForExport(
          _audioHash,
          preferredModel: TranscriptionModel.standard.modelIdentifier,
        );
        expect(
          standardExport?.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
        expect(standardExport?.words.single.text, 'legacy-base');

        // Preferred fast hits keyed tiny.en.
        final fastExport = await cache.readForExport(
          _audioHash,
          preferredModel: TranscriptionModel.fast.modelIdentifier,
        );
        expect(
          fastExport?.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
        expect(fastExport?.words.single.text, 'tiny-word');

        // Unknown preferred model falls back to keyed cache (tiny.en).
        final otherExport = await cache.readForExport(
          _audioHash,
          preferredModel: 'openai_whisper-base.en',
        );
        expect(
          otherExport?.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
      },
    );
  });
}
