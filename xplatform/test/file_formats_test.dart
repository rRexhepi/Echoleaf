import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/formats/supported_formats.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/import/mobi_importer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/whisper/android_native_decoder.dart';
import 'package:ink_and_echo/whisper/ffmpeg_runner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SupportedFormats canonical registry', () {
    test('unifies picker extensions and diagnostic summaries per platform', () {
      expect(
        SupportedFormats.ebookExtensions(isAndroid: true),
        const ['epub', 'mobi', 'prc', 'azw', 'pdf'],
      );
      expect(
        SupportedFormats.ebookExtensions(isAndroid: false),
        const [
          'epub',
          'mobi',
          'prc',
          'azw',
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
        ],
      );
      expect(
        SupportedFormats.ebookExtensions(isAndroid: false),
        isNot(contains('kf8')),
      );
      expect(
        SupportedFormats.audioExtensions,
        const [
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
        ],
      );

      // Android uses FileType.any (SAF MIME workaround); desktop uses custom
      // with the exact canonical extension lists.
      expect(
        SupportedFormats.ebookPickerFileType(isAndroid: true),
        FileType.any,
      );
      expect(SupportedFormats.ebookPickerExtensions(isAndroid: true), isNull);
      expect(
        SupportedFormats.ebookPickerFileType(isAndroid: false),
        FileType.custom,
      );
      expect(
        SupportedFormats.ebookPickerExtensions(isAndroid: false),
        SupportedFormats.desktopEbookExtensions,
      );

      expect(
        SupportedFormats.audioPickerFileType(isAndroid: true),
        FileType.any,
      );
      expect(SupportedFormats.audioPickerExtensions(isAndroid: true), isNull);
      expect(
        SupportedFormats.audioPickerFileType(isAndroid: false),
        FileType.custom,
      );
      expect(
        SupportedFormats.audioPickerExtensions(isAndroid: false),
        SupportedFormats.audioExtensions,
      );

      // Every canonical extension appears in its platform's summary string.
      final androidSummary = SupportedFormats.supportedEbooksSummary(
        isAndroid: true,
      );
      for (final ext in SupportedFormats.androidEbookExtensions) {
        expect(androidSummary, contains('.$ext'));
      }
      final desktopSummary = SupportedFormats.supportedEbooksSummary(
        isAndroid: false,
      );
      for (final ext in SupportedFormats.desktopEbookExtensions) {
        expect(desktopSummary, contains('.$ext'));
      }
      final audioSummary = SupportedFormats.supportedAudioSummary;
      for (final ext in SupportedFormats.audioExtensions) {
        expect(audioSummary, contains('.$ext'));
      }
    });

    test('produces clear messages for Scrivener, KF8, and unknown formats', () {
      final scrivDesktop = SupportedFormats.unsupportedEbookMessage(
        'scrivx',
        isAndroid: false,
      );
      expect(scrivDesktop, contains('Scrivener'));
      expect(scrivDesktop, contains('.scrivx'));
      expect(scrivDesktop, contains('.epub'));
      expect(scrivDesktop, contains('.azw3'));

      final scrivAndroid = SupportedFormats.unsupportedEbookMessage(
        'scriv',
        isAndroid: true,
      );
      expect(scrivAndroid, contains('Scrivener'));
      expect(scrivAndroid, contains('.epub'));
      expect(scrivAndroid, contains('.pdf'));
      expect(scrivAndroid, isNot(contains('.azw3')));

      final azw3Android = SupportedFormats.unsupportedEbookMessage(
        'azw3',
        isAndroid: true,
      );
      expect(azw3Android, contains('Kindle KF8'));
      expect(azw3Android, contains('.azw3'));
      expect(azw3Android, contains('.epub'));

      final unknownAudio = SupportedFormats.unsupportedAudioMessage('wma');
      expect(unknownAudio, contains('.wma'));
      expect(unknownAudio, contains('.m4b'));
      expect(unknownAudio, contains('.m4p'));
      expect(unknownAudio, contains('.ogg'));
      expect(unknownAudio, contains('.opus'));

      expect(
        SupportedFormats.drmAudioMessage,
        "This audiobook is copy-protected (DRM), so it can't be played.",
      );
      expect(
        SupportedFormats.unreadableAudioMessage,
        contains("can't be read"),
      );
    });
  });

  group('Container DRM inspection (evidence-based, no extension guessing)', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('echoleaf-drm-probe-');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('detects FairPlay drms/sinf, CENC enca/tenc, Audible aax, and .aa', () async {
      final fairplayM4p = File('${temp.path}/fairplay.m4p')
        ..writeAsBytesSync(_syntheticIsoBmff(sampleEntryType: 'drms'));
      expect(await hasContainerDrmEvidence(fairplayM4p), isTrue);

      final cencM4b = File('${temp.path}/cenc.m4b')
        ..writeAsBytesSync(_syntheticIsoBmff(sampleEntryType: 'enca'));
      expect(await hasContainerDrmEvidence(cencM4b), isTrue);

      final audibleAax = File('${temp.path}/book.aax')
        ..writeAsBytesSync(
          _syntheticIsoBmff(majorBrand: 'aax ', sampleEntryType: 'aavd'),
        );
      expect(await hasContainerDrmEvidence(audibleAax), isTrue);

      final audibleAa = File('${temp.path}/book.aa')
        ..writeAsBytesSync(
          Uint8List.fromList([0, 0, 1, 0, 0x57, 0x90, 0x75, 0x36, 0, 0, 0, 0]),
        );
      expect(await hasContainerDrmEvidence(audibleAa), isTrue);

      // Clear MP4/M4P with plain mp4a sample entry must NOT report DRM.
      final clearM4p = File('${temp.path}/clear.m4p')
        ..writeAsBytesSync(_syntheticIsoBmff(sampleEntryType: 'mp4a'));
      expect(await hasContainerDrmEvidence(clearM4p), isFalse);

      // Fake .aax with plain text bytes must NOT be guessed as DRM.
      final fakeAax = File('${temp.path}/fake.aax')
        ..writeAsStringSync('not actually audible drm');
      expect(await hasContainerDrmEvidence(fakeAax), isFalse);
      final fakeAaxProbe = await probeAudioFile(fakeAax);
      expect(fakeAaxProbe.status, AudioProbeStatus.unsupportedFormat);

      // Real Audible .aax container evidence IS classified as DRM.
      final realAaxProbe = await probeAudioFile(audibleAax);
      expect(realAaxProbe.status, AudioProbeStatus.drmProtected);
    });
  });

  group('AndroidNativeDecoder.probe method channel contract', () {
    const channel = MethodChannel('inkandecho/native_decoder');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('maps playable, drm, unsupported, and unreadable responses', () async {
      Map<String, Object?> nextResponse = {
        'status': 'playable',
        'durationSeconds': 7.25,
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'probe');
            return nextResponse;
          });

      var res = await AndroidNativeDecoder.probe('/tmp/sample.opus');
      expect(res.status, AudioProbeStatus.playable);
      expect(res.durationSeconds, closeTo(7.25, 0.001));

      nextResponse = {'status': 'drm', 'detail': 'Encrypted audio samples'};
      res = await AndroidNativeDecoder.probe('/tmp/protected.m4b');
      expect(res.status, AudioProbeStatus.drmProtected);

      nextResponse = {'status': 'unsupported', 'detail': 'No decoder'};
      res = await AndroidNativeDecoder.probe('/tmp/weird.ogg');
      expect(res.status, AudioProbeStatus.unsupportedFormat);

      nextResponse = {'status': 'unreadable', 'detail': 'Corrupt container'};
      res = await AndroidNativeDecoder.probe('/tmp/damaged.m4b');
      expect(res.status, AudioProbeStatus.unreadable);
    });

    test('handles Android Ogg/Opus decode and duration channel calls', () async {
      final seenCalls = <(String, Map<Object?, Object?>)>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            seenCalls.add((
              call.method,
              Map<Object?, Object?>.from(call.arguments as Map),
            ));
            if (call.method == 'duration') return 7.0;
            return null;
          });

      expect(
        await AndroidNativeDecoder.durationSeconds('/tmp/sample.ogg'),
        closeTo(7.0, 0.001),
      );
      await AndroidNativeDecoder.decode(
        sourcePath: '/tmp/sample.opus',
        outputPath: '/tmp/out.wav',
      );
      expect(seenCalls.map((c) => c.$1), ['duration', 'decode']);
      expect(seenCalls[0].$2['source'], '/tmp/sample.ogg');
      expect(seenCalls[1].$2['source'], '/tmp/sample.opus');
      expect(seenCalls[1].$2['sampleRate'], 16000);
      expect(seenCalls[1].$2['channels'], 1);
    });
  });

  group('Ebook import validation and DRM / damage errors', () {
    late Directory temp;
    late LibraryStorage storage;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('echoleaf-ebook-formats-');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('rejects Scrivener, comic archives, and .kf8 on both platforms', () async {
      final scrivx = File('${temp.path}/manuscript.scrivx')
        ..writeAsStringSync('<ScrivenerProject/>');
      final cbz = File('${temp.path}/comic.cbz')..writeAsStringSync('zip');
      final kf8 = File('${temp.path}/book.kf8')..writeAsStringSync('kf8');

      for (final isAndroid in [true, false]) {
        final store = LibraryStore(
          storage: storage,
          isAndroidOverride: isAndroid,
        );
        addTearDown(store.dispose);

        expect(await store.importBook(scrivx), isNull);
        expect(store.lastError, contains('Scrivener'));
        expect(store.lastError, contains('.epub'));

        expect(await store.importBook(cbz), isNull);
        expect(store.lastError, contains('.cbz'));
        expect(store.lastError, contains('.epub'));

        expect(await store.importBook(kf8), isNull);
        expect(store.lastError, contains('.kf8'));
        expect(store.lastError, isNot(contains('.kf8,')));
      }
    });

    test('rejects .azw3 on Android with supported list, routes to Calibre on desktop', () async {
      final azw3 = File('${temp.path}/book.azw3')..writeAsStringSync('data');

      final androidStore = LibraryStore(
        storage: storage,
        isAndroidOverride: true,
      );
      addTearDown(androidStore.dispose);
      expect(await androidStore.importBook(azw3), isNull);
      expect(androidStore.lastError, contains('Kindle KF8'));
      expect(androidStore.lastError, contains('.epub'));
      expect(androidStore.lastError, contains('.pdf'));
      expect(androidStore.lastError, isNot(contains('requires Calibre')));

      // Desktop accepts .azw3 and hands it to Calibre (never rejecting as
      // unsupported).
      final desktopStore = LibraryStore(
        storage: storage,
        isAndroidOverride: false,
      );
      addTearDown(desktopStore.dispose);
      expect(await desktopStore.importBook(azw3), isNull);
      expect(
        desktopStore.lastError,
        isNot(contains("aren't supported")),
      );
    });

    test('rejects DRM-protected EPUB and MOBI clearly, allows font-obfuscated EPUB', () async {
      final drmEpub = File('${temp.path}/drm.epub')
        ..writeAsBytesSync(_syntheticEpub(
          encryptionXml: '''
<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
  </enc:EncryptedData>
</encryption>
''',
        ));
      final store = LibraryStore(storage: storage, isAndroidOverride: false);
      addTearDown(store.dispose);

      expect(await store.importBook(drmEpub), isNull);
      expect(store.lastError, SupportedFormats.drmEbookMessage);
      expect(store.lastError, isNot(contains('ImporterError:')));

      final fontObfuscatedEpub = File('${temp.path}/fonts.epub')
        ..writeAsBytesSync(_syntheticEpub(
          encryptionXml: '''
<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
  </enc:EncryptedData>
</encryption>
''',
        ));
      final imported = await const EPUBImporter().importBook(fontObfuscatedEpub);
      expect(imported.title, 'Test Book');

      final damagedEpub = File('${temp.path}/damaged.epub')
        ..writeAsStringSync('not a zip');
      expect(await store.importBook(damagedEpub), isNull);
      expect(store.lastError, SupportedFormats.unreadableEbookMessage);

      final drmMobi = File('${temp.path}/drm.mobi')
        ..writeAsBytesSync(_syntheticMobi(encryption: 2));
      await expectLater(
        const MOBIImporter().importBook(drmMobi),
        throwsA(
          isA<ImporterError>().having(
            (e) => e.message,
            'message',
            SupportedFormats.drmEbookMessage,
          ),
        ),
      );
      expect(await store.importBook(drmMobi), isNull);
      expect(store.lastError, SupportedFormats.drmEbookMessage);

      final damagedMobi = File('${temp.path}/damaged.mobi')
        ..writeAsStringSync('short');
      expect(await store.importBook(damagedMobi), isNull);
      expect(store.lastError, SupportedFormats.unreadableEbookMessage);
    });
  });

  group('Audio attach probes, errors, and state preservation', () {
    late Directory temp;
    late LibraryStorage storage;
    late LibraryStore store;
    late bool hasFfmpeg;

    setUpAll(() async {
      try {
        final ff = await Process.run('ffmpeg', ['-version']);
        final fp = await Process.run('ffprobe', ['-version']);
        hasFfmpeg = ff.exitCode == 0 && fp.exitCode == 0;
      } catch (_) {
        hasFfmpeg = false;
      }
    });

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('echoleaf-audio-formats-');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      store = LibraryStore(storage: storage, isAndroidOverride: false);
    });

    tearDown(() async {
      store.dispose();
      await temp.delete(recursive: true);
    });

    Future<({StoredBook book, File audioFile, File alignmentFile, File chaptersFile})>
    seedAlignedBook() async {
      final dir = await storage.bookDir('book-1');
      final audio = await File('${dir.path}/audiobook.wav')
          .writeAsBytes(_silentWavBytes(sampleCount: 3200, fillByte: 1));
      final alignmentFile = await File('${dir.path}/alignment.json')
          .writeAsString('{"version":1,"words":[],"sentences":[]}');
      final chaptersFile = await File('${dir.path}/chapters.json')
          .writeAsString('{"chapters":[{"title":"Part 1","startSeconds":0.0}]}');
      final book = StoredBook(
        id: 'book-1',
        title: 'Seeded Book',
        author: 'Author',
        segments: const [TextSegment(id: 'c1', text: 'Hello world.')],
        audioPath: audio.path,
        audioOriginalFileName: 'original.wav',
        alignmentPath: alignmentFile.path,
        addedAt: DateTime.utc(2026),
        currentSegmentIndex: 0,
        currentPageInChapter: 2,
        currentAudioSeconds: 42.5,
      );
      await storage.save(book);
      await store.load();
      return (
        book: book,
        audioFile: audio,
        alignmentFile: alignmentFile,
        chaptersFile: chaptersFile,
      );
    }

    Future<void> expectSeededStatePreserved(
      ({StoredBook book, File audioFile, File alignmentFile, File chaptersFile}) seeded,
    ) async {
      final persisted = (await storage.find(seeded.book.id))!;
      expect(persisted.audioPath, seeded.audioFile.path);
      expect(persisted.audioOriginalFileName, 'original.wav');
      expect(persisted.alignmentPath, seeded.alignmentFile.path);
      expect(persisted.currentSegmentIndex, 0);
      expect(persisted.currentPageInChapter, 2);
      expect(persisted.currentAudioSeconds, 42.5);
      expect(await seeded.audioFile.exists(), isTrue);
      expect(await seeded.alignmentFile.exists(), isTrue);
      expect(
        await seeded.alignmentFile.readAsString(),
        '{"version":1,"words":[],"sentences":[]}',
      );
      expect(await seeded.chaptersFile.exists(), isTrue);
    }

    test('rejects FairPlay m4p, CENC m4b, damaged m4b, and unsupported files while preserving existing audio, settings, and alignment', () async {
      final seeded = await seedAlignedBook();

      // 1) FairPlay-protected .m4p (drms + sinf) -> DRM message
      final fairplayM4p = File('${temp.path}/fairplay.m4p')
        ..writeAsBytesSync(_syntheticIsoBmff(sampleEntryType: 'drms'));
      await expectLater(
        store.attachAudio(seeded.book, fairplayM4p),
        throwsA(
          isA<AudioAttachException>()
              .having((e) => e.kind, 'kind', AudioAttachErrorKind.drmProtected)
              .having((e) => e.message, 'message', SupportedFormats.drmAudioMessage),
        ),
      );
      await expectSeededStatePreserved(seeded);

      // 2) Damaged .m4b -> unreadable message (NOT DRM)
      final damagedM4b = File('${temp.path}/damaged.m4b')
        ..writeAsStringSync('not valid mp4 bytes');
      if (hasFfmpeg) {
        await expectLater(
          store.attachAudio(seeded.book, damagedM4b),
          throwsA(
            isA<AudioAttachException>()
                .having((e) => e.kind, 'kind', AudioAttachErrorKind.unreadable)
                .having(
                  (e) => e.message,
                  'message',
                  SupportedFormats.unreadableAudioMessage,
                ),
          ),
        );
        await expectSeededStatePreserved(seeded);
      }

      // 3) Unsupported format (.scrivx / .wma) -> unsupported message naming formats
      final scrivx = File('${temp.path}/notes.scrivx')
        ..writeAsStringSync('<ScrivenerProject/>');
      await expectLater(
        store.attachAudio(seeded.book, scrivx),
        throwsA(
          isA<AudioAttachException>()
              .having(
                (e) => e.kind,
                'kind',
                AudioAttachErrorKind.unsupportedFormat,
              )
              .having((e) => e.message, 'message', contains('.scrivx'))
              .having((e) => e.message, 'message', contains('.m4b'))
              .having((e) => e.message, 'message', contains('.ogg'))
              .having((e) => e.message, 'message', contains('.opus')),
        ),
      );
      await expectSeededStatePreserved(seeded);

      // 4) Multipart attach with one DRM or damaged part preserves current files
      final goodWav = File('${temp.path}/part1.wav')
        ..writeAsBytesSync(_silentWavBytes(sampleCount: 1600, fillByte: 2));
      await expectLater(
        store.attachAudioParts(seeded.book, [goodWav, fairplayM4p]),
        throwsA(
          isA<AudioAttachException>().having(
            (e) => e.kind,
            'kind',
            AudioAttachErrorKind.drmProtected,
          ),
        ),
      );
      await expectSeededStatePreserved(seeded);

      if (hasFfmpeg) {
        await expectLater(
          store.attachAudioParts(seeded.book, [goodWav, damagedM4b]),
          throwsA(
            isA<AudioAttachException>().having(
              (e) => e.kind,
              'kind',
              AudioAttachErrorKind.unreadable,
            ),
          ),
        );
        await expectSeededStatePreserved(seeded);
      }
    });

    test('attaches real ogg, opus, and clear m4p; rejects real CENC protected m4b', () async {
      if (!hasFfmpeg) return;

      final oggPath = '${temp.path}/sample.ogg';
      final opusPath = '${temp.path}/sample.opus';
      final clearM4pPath = '${temp.path}/clear.m4p';
      final protectedM4bPath = '${temp.path}/protected.m4b';

      Future<void> gen(List<String> args) async {
        final r = await Process.run('ffmpeg', ['-y', '-v', 'error', ...args]);
        expect(r.exitCode, 0, reason: 'ffmpeg ${args.join(' ')}: ${r.stderr}');
      }

      await gen([
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1',
        '-ac', '2', '-c:a', 'vorbis', '-strict', '-2', oggPath,
      ]);
      await gen([
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1',
        '-c:a', 'libopus', opusPath,
      ]);
      await gen([
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1',
        '-c:a', 'aac', '-f', 'mp4', clearM4pPath,
      ]);
      await gen([
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=1',
        '-c:a', 'aac',
        '-encryption_scheme', 'cenc-aes-ctr',
        '-encryption_key', '76a6c65c5ea762046bd749a2e632ccbb',
        '-encryption_kid', 'a7e61c373e219033c21091fa607bf3b8',
        '-f', 'mp4', protectedM4bPath,
      ]);

      // Direct platform probe verification.
      expect((await FfmpegRunner.instance.probeAudio(oggPath)).isPlayable, isTrue);
      expect((await FfmpegRunner.instance.probeAudio(opusPath)).isPlayable, isTrue);
      expect((await FfmpegRunner.instance.probeAudio(clearM4pPath)).isPlayable, isTrue);
      expect(
        (await FfmpegRunner.instance.probeAudio(protectedM4bPath)).status,
        AudioProbeStatus.drmProtected,
      );

      final seeded = await seedAlignedBook();

      // Protected CENC m4b rejected without touching existing audio/alignment.
      await expectLater(
        store.attachAudio(seeded.book, File(protectedM4bPath)),
        throwsA(
          isA<AudioAttachException>()
              .having((e) => e.kind, 'kind', AudioAttachErrorKind.drmProtected)
              .having((e) => e.message, 'message', SupportedFormats.drmAudioMessage),
        ),
      );
      await expectSeededStatePreserved(seeded);

      // Clear m4p attaches cleanly (both single and multi-part!).
      final withClearM4p = await store.attachAudio(
        seeded.book,
        File(clearM4pPath),
      );
      expect(withClearM4p.audioPath, endsWith('audiobook.m4p'));
      expect(await File(withClearM4p.audioPath!).exists(), isTrue);

      final clearM4pPart2 = await File(clearM4pPath).copy('${temp.path}/clear2.m4p');
      final withMultipartM4p = await store.attachAudioParts(
        withClearM4p,
        [File(clearM4pPath), clearM4pPart2],
      );
      expect(withMultipartM4p.audioPath, endsWith('audiobook.m4p'));

      // Ogg and Opus attach cleanly.
      final withOgg = await store.attachAudio(withMultipartM4p, File(oggPath));
      expect(withOgg.audioPath, endsWith('audiobook.ogg'));

      final withOpus = await store.attachAudio(withOgg, File(opusPath));
      expect(withOpus.audioPath, endsWith('audiobook.opus'));
    });

    test('verifies shared /tmp/echoleaf-formats.FbOK9C fixtures when present', () async {
      final sharedDir = Directory('/tmp/echoleaf-formats.FbOK9C');
      if (!sharedDir.existsSync() || !hasFfmpeg) return;

      final ogg = File('${sharedDir.path}/sample.ogg');
      final opus = File('${sharedDir.path}/sample.opus');
      final clearM4p = File('${sharedDir.path}/clear.m4p');
      final protectedM4b = File('${sharedDir.path}/protected.m4b');
      final damagedM4b = File('${sharedDir.path}/damaged.m4b');
      final scrivx = File('${sharedDir.path}/example.scrivx');

      if (ogg.existsSync()) {
        expect((await probeAudioFile(ogg)).status, AudioProbeStatus.playable);
      }
      if (opus.existsSync()) {
        expect((await probeAudioFile(opus)).status, AudioProbeStatus.playable);
      }
      if (clearM4p.existsSync()) {
        expect((await probeAudioFile(clearM4p)).status, AudioProbeStatus.playable);
      }
      if (protectedM4b.existsSync()) {
        expect(await hasContainerDrmEvidence(protectedM4b), isTrue);
        expect(
          (await probeAudioFile(protectedM4b)).status,
          AudioProbeStatus.drmProtected,
        );
      }
      if (damagedM4b.existsSync()) {
        expect(await hasContainerDrmEvidence(damagedM4b), isFalse);
        expect(
          (await probeAudioFile(damagedM4b)).status,
          AudioProbeStatus.unreadable,
        );
      }
      if (scrivx.existsSync()) {
        expect(
          (await probeAudioFile(scrivx)).status,
          AudioProbeStatus.unsupportedFormat,
        );
      }
    });
  });
}

Uint8List _box(String type, Uint8List payload) {
  final out = ByteData(8 + payload.length);
  out.setUint32(0, 8 + payload.length, Endian.big);
  for (var i = 0; i < 4; i++) {
    out.setUint8(4 + i, type.codeUnitAt(i));
  }
  final bytes = out.buffer.asUint8List();
  bytes.setRange(8, 8 + payload.length, payload);
  return bytes;
}

Uint8List _concat(List<Uint8List> chunks) {
  final builder = BytesBuilder(copy: false);
  for (final c in chunks) {
    builder.add(c);
  }
  return builder.toBytes();
}

Uint8List _syntheticIsoBmff({
  String majorBrand = 'M4B ',
  required String sampleEntryType,
}) {
  final ftypPayload = Uint8List(12);
  ftypPayload.setRange(0, 4, ascii.encode(majorBrand));
  ftypPayload.setRange(8, 12, ascii.encode('isom'));
  final ftyp = _box('ftyp', ftypPayload);

  // AudioSampleEntry v0 payload: 28 bytes fixed fields.
  final sampleEntryPayload = Uint8List(28);
  final sampleEntry = _box(sampleEntryType, sampleEntryPayload);
  final stsdHeader = ByteData(8)..setUint32(4, 1, Endian.big);
  final stsd = _box(
    'stsd',
    _concat([stsdHeader.buffer.asUint8List(), sampleEntry]),
  );
  final stbl = _box('stbl', stsd);
  final minf = _box('minf', stbl);
  final mdia = _box('mdia', minf);
  final trak = _box('trak', mdia);
  final moov = _box('moov', trak);
  return _concat([ftyp, moov]);
}

Uint8List _syntheticEpub({String? encryptionXml}) {
  final archive = Archive();
  void addText(String path, String content) {
    final data = utf8.encode(content);
    archive.addFile(ArchiveFile(path, data.length, data));
  }

  addText('mimetype', 'application/epub+zip');
  addText(
    'META-INF/container.xml',
    '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''',
  );
  if (encryptionXml != null) {
    addText('META-INF/encryption.xml', encryptionXml);
  }
  addText(
    'OEBPS/content.opf',
    '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Test Book</dc:title>
    <dc:creator>Test Author</dc:creator>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>''',
  );
  addText(
    'OEBPS/ch1.xhtml',
    '<html><body><h1>Chapter 1</h1><p>Hello from test epub.</p></body></html>',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Uint8List _syntheticMobi({required int encryption}) {
  // Minimal PalmDB header (78 bytes) + 1 record entry (8 bytes) + record 0 (256 bytes).
  const rec0Offset = 78 + 8;
  final data = Uint8List(rec0Offset + 256);
  final bd = ByteData.sublistView(data);
  data.setRange(0, 9, ascii.encode('Test MOBI'));
  data.setRange(60, 64, ascii.encode('BOOK'));
  data.setRange(64, 68, ascii.encode('MOBI'));
  bd.setUint16(76, 1, Endian.big); // 1 record
  bd.setUint32(78, rec0Offset, Endian.big);

  // PalmDOC header inside record 0:
  bd.setUint16(rec0Offset + 0, 1, Endian.big); // compression = none
  bd.setUint32(rec0Offset + 4, 16, Endian.big); // text length
  bd.setUint16(rec0Offset + 8, 0, Endian.big); // text record count
  bd.setUint16(rec0Offset + 10, 4096, Endian.big); // record size
  bd.setUint16(rec0Offset + 12, encryption, Endian.big); // encryption
  return data;
}

Uint8List _silentWavBytes({required int sampleCount, required int fillByte}) {
  final dataLength = sampleCount * 2;
  final bytes = ByteData(44 + dataLength);
  void writeAscii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      bytes.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  bytes.setUint32(4, 36 + dataLength, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 1, Endian.little);
  bytes.setUint32(24, 16000, Endian.little);
  bytes.setUint32(28, 32000, Endian.little);
  bytes.setUint16(32, 2, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  bytes.setUint32(40, dataLength, Endian.little);
  for (var i = 0; i < dataLength; i++) {
    bytes.setUint8(44 + i, fillByte);
  }
  return bytes.buffer.asUint8List();
}
