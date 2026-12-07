import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/whisper/android_native_decoder.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_isolate.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';

class _AckCall {
  const _AckCall({required this.streamId, required this.consumedEvents});
  final int streamId;
  final int consumedEvents;
}

/// Simulates the native `EventChannel('inkandecho/native_decoder_stream')`
/// + `MethodChannel('inkandecho/native_decoder')` pair inside a Flutter test.
class _FakeNativeDecoderChannels {
  static const _methodChannelName = 'inkandecho/native_decoder';
  static const _streamChannelName = 'inkandecho/native_decoder_stream';
  static const _codec = StandardMethodCodec();

  final List<Map<Object?, Object?>> listenArgs = [];
  int cancelCalls = 0;
  final List<_AckCall> acks = [];
  bool failAck = false;
  void Function(int streamId, int count)? onAck;

  TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void install() {
    _messenger.setMockMethodCallHandler(
      const MethodChannel(_methodChannelName),
      (MethodCall call) async {
        if (call.method == 'ackStream') {
          if (failAck) {
            throw PlatformException(
              code: 'ack_failed',
              message: 'simulated ack failure',
            );
          }
          final args = call.arguments as Map<Object?, Object?>;
          final streamId = (args['streamId'] as num).toInt();
          final consumedEvents = (args['consumedEvents'] as num).toInt();
          acks.add(_AckCall(streamId: streamId, consumedEvents: consumedEvents));
          onAck?.call(streamId, consumedEvents);
          return null;
        }
        return null;
      },
    );

    _messenger.setMockMethodCallHandler(
      const MethodChannel(_streamChannelName),
      (MethodCall call) async {
        if (call.method == 'listen') {
          listenArgs.add(
            Map<Object?, Object?>.from(call.arguments as Map<Object?, Object?>),
          );
          return null;
        }
        if (call.method == 'cancel') {
          cancelCalls++;
          return null;
        }
        return null;
      },
    );
  }

  void uninstall() {
    _messenger.setMockMethodCallHandler(
      const MethodChannel(_methodChannelName),
      null,
    );
    _messenger.setMockMethodCallHandler(
      const MethodChannel(_streamChannelName),
      null,
    );
  }

  Future<void> emitData(Uint8List bytes) => _messenger.handlePlatformMessage(
    _streamChannelName,
    _codec.encodeSuccessEnvelope(bytes),
    (_) {},
  );

  Future<void> emitError(String code, String message) =>
      _messenger.handlePlatformMessage(
        _streamChannelName,
        _codec.encodeErrorEnvelope(code: code, message: message),
        (_) {},
      );

  Future<void> emitDone() =>
      _messenger.handlePlatformMessage(_streamChannelName, null, (_) {});
}

class _CapturingPool implements WhisperInferencePool {
  _CapturingPool({this.onTranscribe});

  final Future<List<AudioWord>> Function(int index, Float32List samples)?
  onTranscribe;
  final List<int> sampleLengths = [];

  @override
  int get size => 1;

  @override
  Future<List<AudioWord>> transcribe(Float32List samples, int sampleRate) {
    final idx = sampleLengths.length;
    sampleLengths.add(samples.length);
    if (onTranscribe != null) {
      return onTranscribe!(idx, samples);
    }
    return Future.value([
      AudioWord(
        text: 'chunk$idx',
        startSeconds: 0.5,
        endSeconds: 1.0,
        confidence: 1.0,
      ),
    ]);
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeNativeDecoderChannels channels;

  setUp(() {
    channels = _FakeNativeDecoderChannels()..install();
  });

  tearDown(() {
    channels.uninstall();
  });

  test(
    'WhisperConfig enables bounded Android PCM only for mobile Light budgets',
    () {
      final mobileLight = WhisperConfig.forHostSpecs(
        level: TranscriptionPerformance.light,
        isMobile: true,
        cores: 8,
        totalRamMb: 8192,
      );
      final mobileBalanced = WhisperConfig.forHostSpecs(
        level: TranscriptionPerformance.balanced,
        isMobile: true,
        cores: 8,
        totalRamMb: 8192,
      );
      final mobileMax = WhisperConfig.forHostSpecs(
        level: TranscriptionPerformance.max,
        isMobile: true,
        cores: 8,
        totalRamMb: 8192,
      );
      final desktopLight = WhisperConfig.forHostSpecs(
        level: TranscriptionPerformance.light,
        isMobile: false,
        cores: 8,
        totalRamMb: 16384,
      );

      expect(
        mobileLight.androidPcmMaxInFlightEvents,
        WhisperConfig.lightAndroidPcmMaxInFlightEvents,
      );
      expect(mobileBalanced.androidPcmMaxInFlightEvents, isNull);
      expect(mobileMax.androidPcmMaxInFlightEvents, isNull);
      expect(desktopLight.androidPcmMaxInFlightEvents, isNull);
      expect(AndroidNativeDecoder.defaultAckBatchSize(8), 4);
      expect(AndroidNativeDecoder.defaultAckBatchSize(1), 1);
    },
  );

  test(
    'stock streamDecode omits credit args and sends zero ackStream calls',
    () async {
      final stream = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/book.m4b',
      );
      final received = <Uint8List>[];
      final done = Completer<void>();
      final sub = stream.listen(received.add, onDone: done.complete);

      // Flush onListen method call.
      await Future<void>.delayed(Duration.zero);
      expect(channels.listenArgs, hasLength(1));
      expect(channels.listenArgs.single, {
        'source': '/tmp/book.m4b',
        'sampleRate': 16000,
        'channels': 1,
      });
      expect(channels.listenArgs.single.containsKey('streamId'), isFalse);
      expect(
        channels.listenArgs.single.containsKey('maxInFlightEvents'),
        isFalse,
      );

      for (var i = 0; i < 10; i++) {
        await channels.emitData(Uint8List.fromList([i, i + 1]));
      }
      await channels.emitDone();
      await done.future;
      await sub.cancel();

      expect(received, hasLength(10));
      expect(channels.acks, isEmpty);
    },
  );

  test(
    'bounded streamDecode pauses ACKs while StreamIterator is idle and batches ACKs on consumption',
    () async {
      final stream = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/book.m4b',
        maxInFlightEvents: 8,
        ackBatchSize: 4,
      );
      final iter = StreamIterator<Uint8List>(stream);

      // Start reading event 0.
      final firstMove = iter.moveNext();
      await Future<void>.delayed(Duration.zero);

      expect(channels.listenArgs, hasLength(1));
      final args = channels.listenArgs.single;
      final streamId = (args['streamId'] as num).toInt();
      expect(streamId, greaterThan(0));
      expect(args['maxInFlightEvents'], 8);

      // Native emits a full 8-event window immediately.
      for (var i = 0; i < 8; i++) {
        await channels.emitData(Uint8List.fromList([i]));
      }

      // Dart consumes only event 0 and pauses (simulating Whisper inference).
      expect(await firstMove, isTrue);
      expect(iter.current, Uint8List.fromList([0]));
      await Future<void>.delayed(Duration.zero);
      // Events 1..7 remain paused in the subscription — zero ACKs sent!
      expect(channels.acks, isEmpty);

      // Consume events 1, 2, 3 -> event 3 hits batch size 4 -> cumulative watermark 4.
      for (var i = 1; i <= 3; i++) {
        expect(await iter.moveNext(), isTrue);
        expect(iter.current, Uint8List.fromList([i]));
      }
      await Future<void>.delayed(Duration.zero);
      expect(channels.acks, hasLength(1));
      expect(channels.acks.single.streamId, streamId);
      expect(channels.acks.single.consumedEvents, 4);

      // Consume events 4..7 -> triggers second ACK with cumulative watermark 8.
      for (var i = 4; i <= 7; i++) {
        expect(await iter.moveNext(), isTrue);
        expect(iter.current, Uint8List.fromList([i]));
      }
      await Future<void>.delayed(Duration.zero);
      expect(channels.acks, hasLength(2));
      expect(channels.acks.last.streamId, streamId);
      expect(channels.acks.last.consumedEvents, 8);

      // Native emits a trailing 3-event partial batch (< ackBatchSize=4) and
      // completes; stream must finish cleanly without emitting another ACK.
      for (var i = 8; i < 11; i++) {
        await channels.emitData(Uint8List.fromList([i]));
      }
      await channels.emitDone();
      for (var i = 8; i < 11; i++) {
        expect(await iter.moveNext(), isTrue);
        expect(iter.current, Uint8List.fromList([i]));
      }
      expect(await iter.moveNext(), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(channels.acks, hasLength(2));
      await iter.cancel();
    },
  );

  test(
    'cancellation stops ACKs, notifies native cancel, and allocates a fresh streamId for the next stream',
    () async {
      final stream1 = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/book1.m4b',
        maxInFlightEvents: 4,
        ackBatchSize: 2,
      );
      final iter1 = StreamIterator<Uint8List>(stream1);
      final move1 = iter1.moveNext();
      await Future<void>.delayed(Duration.zero);
      final id1 = (channels.listenArgs.last['streamId'] as num).toInt();

      await channels.emitData(Uint8List.fromList([1]));
      await channels.emitData(Uint8List.fromList([2]));
      expect(await move1, isTrue);
      await iter1.cancel();
      await Future<void>.delayed(Duration.zero);

      expect(channels.cancelCalls, 1);
      expect(channels.acks, isEmpty);

      // Second stream must get a strictly higher streamId.
      final stream2 = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/book2.m4b',
        maxInFlightEvents: 4,
        ackBatchSize: 2,
      );
      final iter2 = StreamIterator<Uint8List>(stream2);
      unawaited(iter2.moveNext());
      await Future<void>.delayed(Duration.zero);
      final id2 = (channels.listenArgs.last['streamId'] as num).toInt();
      expect(id2, greaterThan(id1));

      await iter2.cancel();
      expect(channels.cancelCalls, 2);
    },
  );

  test(
    'propagates native stream errors and fails fast if ackStream channel throws',
    () async {
      // 1) Native stream error mid-stream propagates cleanly and cancels.
      final errStream = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/corrupt.m4b',
        maxInFlightEvents: 4,
        ackBatchSize: 2,
      );
      final errIter = StreamIterator<Uint8List>(errStream);
      final firstMove = errIter.moveNext();
      await Future<void>.delayed(Duration.zero);
      await channels.emitData(Uint8List.fromList([42, 43]));
      expect(await firstMove, isTrue);
      expect(errIter.current, Uint8List.fromList([42, 43]));

      final cancelBeforeErr = channels.cancelCalls;
      final errMove = errIter.moveNext();
      await Future<void>.delayed(Duration.zero);
      await channels.emitError('stream_failed', 'bad frame');
      await expectLater(
        errMove,
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'stream_failed'),
        ),
      );
      await errIter.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(channels.cancelCalls, greaterThan(cancelBeforeErr));
      expect(channels.acks, isEmpty);

      // 2) Broken ackStream channel surfaces error and cancels native stream.
      channels.failAck = true;
      final cancelCountBefore = channels.cancelCalls;
      final ackErrStream = AndroidNativeDecoder.streamDecode(
        sourcePath: '/tmp/book.m4b',
        maxInFlightEvents: 4,
        ackBatchSize: 2,
      );
      final errors = <Object>[];
      final done = Completer<void>();
      final sub = ackErrStream.listen(
        (_) {},
        onError: errors.add,
        onDone: done.complete,
      );
      await Future<void>.delayed(Duration.zero);
      await channels.emitData(Uint8List.fromList([1]));
      await channels.emitData(Uint8List.fromList([2]));
      await done.future;
      await sub.cancel();

      expect(errors, hasLength(1));
      expect(errors.single, isA<PlatformException>());
      expect(channels.cancelCalls, greaterThan(cancelCountBefore));
    },
  );

  test(
    'WhisperTranscriber Light mode keeps native credit window bounded across chunks with exact boundaries',
    () async {
      const maxCredits = 8;
      const eventBytes = 64 * 1024;
      // 2.5 chunks of 28 s at 16 kHz mono s16le (70 s = 2,240,000 bytes).
      const totalPcmBytes = 70 * 16000 * 2;
      final fullEvents = totalPcmBytes ~/ eventBytes;
      final tailBytes = totalPcmBytes % eventBytes;

      var emittedEvents = 0;
      var ackedEvents = 0;
      var peakInFlight = 0;
      var activeStreamId = -1;
      var finishedEmitting = false;
      var cancelled = false;

      Future<void> pumpNative() async {
        while (!cancelled &&
            !finishedEmitting &&
            (emittedEvents - ackedEvents) < maxCredits) {
          if (emittedEvents < fullEvents) {
            final idx = emittedEvents++;
            final inFlight = emittedEvents - ackedEvents;
            if (inFlight > peakInFlight) peakInFlight = inFlight;
            final chunk = Uint8List(eventBytes);
            chunk[0] = idx & 0xff;
            await channels.emitData(chunk);
          } else if (tailBytes > 0 && emittedEvents == fullEvents) {
            emittedEvents++;
            final inFlight = emittedEvents - ackedEvents;
            if (inFlight > peakInFlight) peakInFlight = inFlight;
            await channels.emitData(Uint8List(tailBytes));
            finishedEmitting = true;
            await channels.emitDone();
          } else {
            finishedEmitting = true;
            await channels.emitDone();
          }
        }
      }

      channels.onAck = (streamId, consumedEvents) {
        if (streamId != activeStreamId) return;
        final bounded =
            consumedEvents < emittedEvents ? consumedEvents : emittedEvents;
        if (bounded <= ackedEvents) return;
        ackedEvents = bounded;
        unawaited(pumpNative());
      };

      final chunk0Entered = Completer<void>();
      final releaseChunk0 = Completer<void>();
      final pool = _CapturingPool(
        onTranscribe: (idx, samples) async {
          if (idx == 0) {
            chunk0Entered.complete();
            await releaseChunk0.future;
          }
          return [
            AudioWord(
              text: 'w$idx',
              startSeconds: 0.5,
              endSeconds: 1.0,
              confidence: 1.0,
            ),
          ];
        },
      );

      final tempDir = await Directory.systemTemp.createTemp('inkecho-pcm-');
      try {
        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
            preferCpuProvider: true,
            sessionOptions: WhisperConfig.lightSessionOptions,
            androidPcmMaxInFlightEvents: maxCredits,
          ),
          applicationSupportDirectoryProvider: () async => tempDir,
          temporaryDirectoryProvider: () async => tempDir,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async => pool,
        );

        final boundedStream = AndroidNativeDecoder.streamDecode(
          sourcePath: '/tmp/70s.m4b',
          maxInFlightEvents: maxCredits,
        );

        final progressEvents = <TranscribeProgress>[];
        final runFuture = transcriber
            .transcribePcmStreamForTesting(
              boundedStream,
              model: TranscriptionModel.standard,
              performance: TranscriptionPerformance.light,
              totalSeconds: 70,
              onOpenPcmStream: () {
                Future<void>.delayed(Duration.zero, () {
                  activeStreamId =
                      (channels.listenArgs.last['streamId'] as num).toInt();
                  unawaited(pumpNative());
                });
              },
            )
            .forEach(progressEvents.add);

        await chunk0Entered.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // While chunk 0 is in Whisper inference, native must have stopped well
        // short of the full 35-event file and never exceeded maxCredits.
        expect(peakInFlight, lessThanOrEqualTo(maxCredits));
        expect(emittedEvents, lessThan(fullEvents));
        expect(finishedEmitting, isFalse);

        releaseChunk0.complete();
        await runFuture;
        cancelled = true;

        expect(peakInFlight, lessThanOrEqualTo(maxCredits));
        expect(finishedEmitting, isTrue);
        // Exact 28 s + 2 s overlap chunk sample lengths:
        // chunk 0: 28 s = 448,000 samples
        // chunk 1: 2 s overlap + 28 s = 480,000 samples
        // chunk 2 (tail): 2 s overlap + 14 s = 256,000 samples
        expect(pool.sampleLengths, [448000, 480000, 256000]);
        expect(progressEvents.last.fraction, 1.0);
        expect(progressEvents.last.words?.map((w) => w.text), [
          'w0',
          'w1',
          'w2',
        ]);
        await transcriber.dispose();
      } finally {
        await tempDir.delete(recursive: true);
      }
    },
  );
}
