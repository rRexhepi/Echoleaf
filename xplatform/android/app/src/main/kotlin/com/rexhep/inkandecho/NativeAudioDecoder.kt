package com.rexhep.inkandecho

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

// Android audio decoder slot — replaces the ffmpeg-kit dependency on this
// platform. Uses MediaExtractor + MediaCodec to probe and decode any audio
// file the system supports (m4b / m4a / m4p / mp3 / wav / aac / flac / ogg /
// opus / mp4), downmixes to mono, and resamples to 16 kHz (or whatever the
// caller asks for) before writing a minimal s16le WAV. Mirrors the high-level
// shape of FfmpegRunner so the Dart side stays platform-agnostic.
//
// Why we own this: ffmpeg-kit's published x86_64 .aar crashes at JNI_OnLoad
// on every modern Android emulator, blocking the app from even starting.
// MediaExtractor / MediaCodec are platform APIs available since API 16 —
// no third-party native dep, no 16 KB page-size compliance work to chase.
object NativeAudioDecoder {
    const val CHANNEL = "inkandecho/native_decoder"
    const val STREAM_CHANNEL = "inkandecho/native_decoder_stream"
    const val METHOD_ACK_STREAM = "ackStream"
    private const val TIMEOUT_US = 10_000L
    private const val STREAM_BUFFER_BYTES = 64 * 1024
    private val workerPool = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "decode" -> {
                val source = call.argument<String>("source")
                val output = call.argument<String>("output")
                if (source == null || output == null) {
                    result.error("invalid_args", "Missing source or output path", null)
                    return
                }
                val start = (call.argument<Number>("startSeconds") ?: 0).toDouble()
                val duration = call.argument<Number?>("durationSeconds")?.toDouble()
                val sampleRate = (call.argument<Number>("sampleRate") ?: 16000).toInt()
                val channels = (call.argument<Number>("channels") ?: 1).toInt()
                workerPool.execute {
                    try {
                        decode(source, output, start, duration, sampleRate, channels)
                        mainHandler.post { result.success(null) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("decode_failed", e.message ?: e.javaClass.simpleName, e.stackTraceToString())
                        }
                    }
                }
            }
            "duration" -> {
                val source = call.argument<String>("source")
                if (source == null) {
                    result.error("invalid_args", "Missing source path", null)
                    return
                }
                workerPool.execute {
                    try {
                        val seconds = durationSeconds(source)
                        mainHandler.post { result.success(seconds) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("duration_failed", e.message ?: e.javaClass.simpleName, e.stackTraceToString())
                        }
                    }
                }
            }
            "probe" -> {
                val source = call.argument<String>("source")
                if (source == null) {
                    result.error("invalid_args", "Missing source path", null)
                    return
                }
                workerPool.execute {
                    try {
                        val outcome = probe(source)
                        mainHandler.post { result.success(outcome) }
                    } catch (e: Exception) {
                        mainHandler.post {
                            result.error("probe_failed", e.message ?: e.javaClass.simpleName, e.stackTraceToString())
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun hasDrmMetadata(extractor: MediaExtractor): Boolean {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && extractor.drmInitData != null) {
                return true
            }
        } catch (_: Exception) {}
        try {
            val pssh = extractor.psshInfo
            if (pssh != null && pssh.isNotEmpty()) {
                return true
            }
        } catch (_: Exception) {}
        return false
    }

    private fun isSampleEncrypted(extractor: MediaExtractor): Boolean {
        val flags = extractor.sampleFlags
        if (flags >= 0 && (flags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED) != 0) {
            return true
        }
        return try {
            extractor.getSampleCryptoInfo(MediaCodec.CryptoInfo())
        } catch (_: Exception) {
            false
        }
    }

    private fun extractDurationSeconds(inputFormat: MediaFormat, sourcePath: String): Double {
        if (inputFormat.containsKey(MediaFormat.KEY_DURATION)) {
            val us = inputFormat.getLong(MediaFormat.KEY_DURATION)
            if (us > 0L) return us / 1_000_000.0
        }
        return try {
            durationSeconds(sourcePath)
        } catch (_: Exception) {
            0.0
        }
    }

    private fun probe(sourcePath: String): Map<String, Any?> {
        val file = File(sourcePath)
        if (!file.exists() || !file.isFile || file.length() <= 0L) {
            return mapOf("status" to "unreadable", "detail" to "File is missing or empty")
        }

        val extractor = MediaExtractor()
        try {
            try {
                extractor.setDataSource(sourcePath)
            } catch (e: Exception) {
                return mapOf("status" to "unreadable", "detail" to (e.message ?: e.javaClass.simpleName))
            }

            if (hasDrmMetadata(extractor)) {
                return mapOf("status" to "drm", "detail" to "DRM metadata detected by MediaExtractor")
            }

            val trackIndex = (0 until extractor.trackCount).firstOrNull { i ->
                extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return mapOf("status" to "unreadable", "detail" to "No audio track found")

            extractor.selectTrack(trackIndex)
            val inputFormat = extractor.getTrackFormat(trackIndex)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME)
                ?: return mapOf("status" to "unreadable", "detail" to "Missing audio MIME type")

            if (isSampleEncrypted(extractor)) {
                return mapOf("status" to "drm", "detail" to "Encrypted audio samples")
            }

            val durationSec = extractDurationSeconds(inputFormat, sourcePath)

            val codec = try {
                MediaCodec.createDecoderByType(mime)
            } catch (e: IllegalArgumentException) {
                return mapOf("status" to "unsupported", "detail" to "No decoder for $mime")
            } catch (e: Exception) {
                val msg = e.message ?: ""
                if (msg.contains("not found", ignoreCase = true) ||
                    msg.contains("unsupported", ignoreCase = true)
                ) {
                    return mapOf("status" to "unsupported", "detail" to "No decoder for $mime")
                }
                return mapOf("status" to "unreadable", "detail" to (msg.ifEmpty { e.javaClass.simpleName }))
            }

            var started = false
            try {
                try {
                    codec.configure(inputFormat, null, null, 0)
                } catch (e: IllegalArgumentException) {
                    return mapOf("status" to "unsupported", "detail" to "Unsupported format for $mime")
                } catch (e: MediaCodec.CodecException) {
                    val info = "${e.message ?: ""} ${e.diagnosticInfo}"
                    if (info.contains("unsupported", ignoreCase = true)) {
                        return mapOf("status" to "unsupported", "detail" to "Unsupported format for $mime")
                    }
                    return mapOf("status" to "unreadable", "detail" to (e.message ?: e.javaClass.simpleName))
                }
                codec.start()
                started = true

                val bufferInfo = MediaCodec.BufferInfo()
                var doneInput = false
                var decodedBytes = 0
                var iterations = 0

                while (iterations < 120 && decodedBytes == 0) {
                    iterations++
                    if (!doneInput) {
                        if (isSampleEncrypted(extractor)) {
                            return mapOf("status" to "drm", "detail" to "Encrypted audio sample")
                        }
                        val inIdx = codec.dequeueInputBuffer(TIMEOUT_US)
                        if (inIdx >= 0) {
                            val inBuf = codec.getInputBuffer(inIdx)!!
                            val size = extractor.readSampleData(inBuf, 0)
                            if (size < 0) {
                                codec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                doneInput = true
                            } else {
                                if (isSampleEncrypted(extractor)) {
                                    return mapOf("status" to "drm", "detail" to "Encrypted audio sample")
                                }
                                codec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }

                    val outIdx = codec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                    when {
                        outIdx >= 0 -> {
                            if (bufferInfo.size > 0) {
                                decodedBytes += bufferInfo.size
                            }
                            codec.releaseOutputBuffer(outIdx, false)
                            if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                                break
                            }
                        }
                        outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {}
                        outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    }
                }

                if (decodedBytes > 0) {
                    return mapOf("status" to "playable", "durationSeconds" to durationSec)
                }
                return mapOf("status" to "unreadable", "detail" to "No decodable audio frames")
            } catch (e: MediaCodec.CryptoException) {
                return mapOf("status" to "drm", "detail" to (e.message ?: "CryptoException"))
            } catch (e: Exception) {
                return mapOf("status" to "unreadable", "detail" to (e.message ?: e.javaClass.simpleName))
            } finally {
                if (started) {
                    try { codec.stop() } catch (_: Exception) {}
                }
                try { codec.release() } catch (_: Exception) {}
            }
        } finally {
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    /**
     * Per-stream credit window guarding native-to-Dart PCM event emission.
     *
     * When [maxCredits] <= 0 (stock delivery), [acquireCredit] returns
     * immediately without blocking so Normal/Fast behavior stays unchanged.
     * When [maxCredits] > 0, at most [maxCredits] unacknowledged 64 KiB events
     * (`emittedEvents - ackedEvents <= maxCredits`) may be in flight at once;
     * [cancel] wakes and interrupts any blocked decode thread immediately, and
     * [acknowledge] uses a monotonic cumulative `consumedEvents` watermark
     * clamped to [emittedEvents] so duplicated or out-of-order same-stream ACKs
     * are strictly idempotent.
     */
    internal class ActiveStream(
        val streamId: Long?,
        val maxCredits: Int,
        val sink: EventChannel.EventSink,
    ) {
        private val cancelled = AtomicBoolean(false)
        private val creditLock = ReentrantLock()
        private val creditCondition = creditLock.newCondition()
        private var emittedEvents: Long = 0L
        private var ackedEvents: Long = 0L
        private var terminated: Boolean = false
        private var thread: Thread? = null

        fun isCancelled(): Boolean = cancelled.get()

        fun attachThread(decodeThread: Thread) {
            creditLock.withLock {
                thread = decodeThread
                if (cancelled.get()) {
                    decodeThread.interrupt()
                }
            }
        }

        fun acquireCredit(): Boolean {
            if (maxCredits <= 0) return !cancelled.get()
            val window = maxCredits.toLong()
            creditLock.withLock {
                while ((emittedEvents - ackedEvents) >= window && !cancelled.get()) {
                    try {
                        creditCondition.await()
                    } catch (_: InterruptedException) {
                        if (cancelled.get()) return false
                    }
                }
                if (cancelled.get()) return false
                emittedEvents += 1L
                return true
            }
        }

        fun acknowledge(consumedEvents: Long) {
            if (maxCredits <= 0 || consumedEvents <= 0L) return
            creditLock.withLock {
                if (cancelled.get() || terminated) return
                val boundedWatermark = minOf(consumedEvents, emittedEvents)
                if (boundedWatermark <= ackedEvents) return
                ackedEvents = boundedWatermark
                creditCondition.signalAll()
            }
        }

        fun markTerminated() {
            creditLock.withLock {
                terminated = true
                creditCondition.signalAll()
            }
        }

        fun cancel() {
            cancelled.set(true)
            creditLock.withLock {
                creditCondition.signalAll()
                thread?.interrupt()
            }
        }
    }

    /**
     * Per-plugin [EventChannel.StreamHandler] with scoped `ackStream` routing.
     *
     * Each FlutterEngine registers its own [NativeAudioDecoderPlugin], so
     * stream state and ACKs stay isolated per engine and per [ActiveStream.streamId].
     */
    class StreamSessionHandler internal constructor() : EventChannel.StreamHandler {
        private val stateLock = Any()
        private var activeStream: ActiveStream? = null

        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            if (events == null || arguments == null) return
            val args = arguments as? Map<*, *> ?: run {
                events.error("invalid_args", "Expected map arguments for streamDecode", null)
                return
            }
            val source = args["source"] as? String
            if (source.isNullOrEmpty()) {
                events.error("invalid_args", "Missing source path", null)
                return
            }
            val sampleRate = (args["sampleRate"] as? Number)?.toInt() ?: 16000
            val channels = (args["channels"] as? Number)?.toInt() ?: 1
            val streamId = (args["streamId"] as? Number)?.toLong()
            val maxInFlightEvents = (args["maxInFlightEvents"] as? Number)?.toInt() ?: 0
            if (maxInFlightEvents > 0 && streamId == null) {
                events.error("invalid_args", "Bounded stream requires streamId", null)
                return
            }

            val stream = ActiveStream(
                streamId = streamId,
                maxCredits = if (maxInFlightEvents > 0) maxInFlightEvents else 0,
                sink = events,
            )
            val previous: ActiveStream?
            synchronized(stateLock) {
                previous = activeStream
                activeStream = stream
            }
            previous?.cancel()

            val decodeThread = Thread({
                try {
                    streamDecode(source, sampleRate, channels, stream)
                } catch (e: Exception) {
                    if (!stream.isCancelled()) {
                        mainHandler.post {
                            if (!stream.isCancelled()) {
                                stream.sink.error("stream_failed", e.message, e.stackTraceToString())
                            }
                        }
                    }
                } finally {
                    stream.markTerminated()
                    synchronized(stateLock) {
                        if (activeStream === stream) {
                            activeStream = null
                        }
                    }
                }
            }, "NativeAudioDecoder-stream")
            stream.attachThread(decodeThread)
            decodeThread.start()
        }

        override fun onCancel(arguments: Any?) {
            val current: ActiveStream?
            synchronized(stateLock) {
                current = activeStream
                activeStream = null
            }
            current?.cancel()
        }

        fun handleAck(call: MethodCall, result: MethodChannel.Result) {
            val streamId = call.argument<Number>("streamId")?.toLong()
            val consumedEvents = call.argument<Number>("consumedEvents")?.toLong() ?: 0L
            if (streamId != null && consumedEvents > 0L) {
                val current = synchronized(stateLock) { activeStream }
                if (current != null && current.streamId == streamId) {
                    current.acknowledge(consumedEvents)
                }
            }
            result.success(null)
        }
    }

    fun createStreamHandler(): StreamSessionHandler = StreamSessionHandler()

    private fun streamDecode(
        sourcePath: String,
        targetSampleRate: Int,
        targetChannels: Int,
        stream: ActiveStream,
    ) {
        require(targetChannels == 1)

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var started = false
        try {
            extractor.setDataSource(sourcePath)

            val trackIndex = (0 until extractor.trackCount).firstOrNull { i ->
                extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("No audio track in $sourcePath")
            extractor.selectTrack(trackIndex)
            val inputFormat = extractor.getTrackFormat(trackIndex)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME)!!

            val dec = MediaCodec.createDecoderByType(mime)
            codec = dec
            dec.configure(inputFormat, null, null, 0)
            dec.start()
            started = true

            var sourceSampleRate = if (inputFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                maxOf(1, inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE))
            } else {
                48000
            }
            var sourceChannels = if (inputFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                maxOf(1, inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
            } else {
                1
            }
            var ratio = sourceSampleRate.toDouble() / targetSampleRate.toDouble()
            var srcAccum = 0.0

            val bufferInfo = MediaCodec.BufferInfo()
            var doneInput = false
            var doneOutput = false

            val emit = ByteBuffer.allocate(STREAM_BUFFER_BYTES).order(ByteOrder.LITTLE_ENDIAN)

            while (!doneOutput && !stream.isCancelled()) {
                if (!doneInput) {
                    val inIdx = dec.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val inBuf = dec.getInputBuffer(inIdx)!!
                        val size = extractor.readSampleData(inBuf, 0)
                        if (size < 0) {
                            dec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            doneInput = true
                        } else {
                            dec.queueInputBuffer(inIdx, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }

                val outIdx = dec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val newFormat = dec.outputFormat
                        if (newFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sourceSampleRate = maxOf(1, newFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE))
                        }
                        if (newFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            sourceChannels = maxOf(1, newFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                        }
                        ratio = sourceSampleRate.toDouble() / targetSampleRate.toDouble()
                    }
                    outIdx >= 0 -> {
                        try {
                            if (bufferInfo.size > 0) {
                                val outBuf = dec.getOutputBuffer(outIdx)!!
                                outBuf.position(bufferInfo.offset)
                                outBuf.limit(bufferInfo.offset + bufferInfo.size)
                                val shorts = outBuf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                                val frames = shorts.remaining() / sourceChannels
                                frameLoop@ for (f in 0 until frames) {
                                    var sum = 0
                                    for (c in 0 until sourceChannels) {
                                        sum += shorts.get(f * sourceChannels + c).toInt()
                                    }
                                    val mono = (sum / sourceChannels).toShort()
                                    srcAccum += 1.0
                                    while (srcAccum >= ratio) {
                                        srcAccum -= ratio
                                        if (emit.remaining() < 2) {
                                            if (!stream.acquireCredit()) {
                                                break@frameLoop
                                            }
                                            val chunk = ByteArray(emit.position())
                                            emit.flip()
                                            emit.get(chunk)
                                            emit.clear()
                                            if (!stream.isCancelled()) {
                                                mainHandler.post {
                                                    if (!stream.isCancelled()) {
                                                        stream.sink.success(chunk)
                                                    }
                                                }
                                            }
                                        }
                                        emit.putShort(mono)
                                    }
                                }
                            }
                        } finally {
                            dec.releaseOutputBuffer(outIdx, false)
                        }
                        if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            doneOutput = true
                        }
                    }
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                }
            }

            if (!stream.isCancelled()) {
                if (emit.position() > 0) {
                    if (stream.acquireCredit()) {
                        val tail = ByteArray(emit.position())
                        emit.flip()
                        emit.get(tail)
                        if (!stream.isCancelled()) {
                            mainHandler.post {
                                if (!stream.isCancelled()) {
                                    stream.sink.success(tail)
                                }
                            }
                        }
                    }
                }
                if (!stream.isCancelled()) {
                    mainHandler.post {
                        if (!stream.isCancelled()) {
                            stream.sink.endOfStream()
                        }
                    }
                }
            }
        } finally {
            if (started) {
                try { codec?.stop() } catch (_: Exception) {}
            }
            try { codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    private fun durationSeconds(path: String): Double {
        val mmr = MediaMetadataRetriever()
        return try {
            mmr.setDataSource(path)
            val ms = mmr.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
            ms / 1000.0
        } finally {
            mmr.release()
        }
    }

    private fun decode(
        sourcePath: String,
        outputPath: String,
        startSeconds: Double,
        durationSeconds: Double?,
        targetSampleRate: Int,
        targetChannels: Int,
    ) {
        require(targetChannels == 1) { "Only mono output supported (whisper needs mono)" }

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        var out: BufferedOutputStream? = null
        var started = false
        var pcmBytes = 0L

        try {
            extractor.setDataSource(sourcePath)

            val trackIndex = (0 until extractor.trackCount).firstOrNull { i ->
                extractor.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("No audio track in $sourcePath")
            extractor.selectTrack(trackIndex)
            val inputFormat = extractor.getTrackFormat(trackIndex)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME)!!

            val dec = MediaCodec.createDecoderByType(mime)
            codec = dec
            dec.configure(inputFormat, null, null, 0)
            dec.start()
            started = true

            // Seek before the first packet pump. SEEK_TO_PREVIOUS_SYNC ensures
            // we land at a decodable keyframe; the input PTS filter below skips
            // anything before the requested start.
            if (startSeconds > 0) {
                extractor.seekTo(
                    (startSeconds * 1_000_000).toLong(),
                    MediaExtractor.SEEK_TO_PREVIOUS_SYNC,
                )
            }
            val startUs = (startSeconds * 1_000_000).toLong()
            val endUs = durationSeconds?.let { ((startSeconds + it) * 1_000_000).toLong() }

            val stream = BufferedOutputStream(FileOutputStream(outputFileTruncated(outputPath)))
            out = stream
            // Reserve 44 bytes for the WAV header; we'll rewrite it once we know
            // the final PCM byte count.
            stream.write(ByteArray(44))

            // Resampling state — accumulate fractional source samples per emitted
            // target sample. Linear nearest-neighbor is fine here; whisper is
            // robust to mild aliasing and skipping the polyphase filter keeps
            // the per-chunk latency low on long audiobooks.
            var sourceSampleRate = if (inputFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                maxOf(1, inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE))
            } else {
                48000
            }
            var sourceChannels = if (inputFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                maxOf(1, inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
            } else {
                1
            }
            var ratio = sourceSampleRate.toDouble() / targetSampleRate.toDouble()
            var srcAccum = 0.0

            val bufferInfo = MediaCodec.BufferInfo()
            var doneInput = false
            var doneOutput = false

            val emit = ByteBuffer.allocate(8192).order(ByteOrder.LITTLE_ENDIAN)

            while (!doneOutput) {
                if (!doneInput) {
                    val inIdx = dec.dequeueInputBuffer(TIMEOUT_US)
                    if (inIdx >= 0) {
                        val inBuf = dec.getInputBuffer(inIdx)!!
                        val size = extractor.readSampleData(inBuf, 0)
                        if (size < 0) {
                            dec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            doneInput = true
                        } else {
                            val pts = extractor.sampleTime
                            if (endUs != null && pts >= endUs) {
                                dec.queueInputBuffer(inIdx, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                doneInput = true
                            } else {
                                dec.queueInputBuffer(inIdx, 0, size, pts, 0)
                                extractor.advance()
                            }
                        }
                    }
                }

                val outIdx = dec.dequeueOutputBuffer(bufferInfo, TIMEOUT_US)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        // Some codecs change sample rate / channel layout after
                        // the first packet (e.g. parametric AAC). Re-sync.
                        val newFormat = dec.outputFormat
                        if (newFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sourceSampleRate = maxOf(1, newFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE))
                        }
                        if (newFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            sourceChannels = maxOf(1, newFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT))
                        }
                        ratio = sourceSampleRate.toDouble() / targetSampleRate.toDouble()
                    }
                    outIdx >= 0 -> {
                        if (bufferInfo.size > 0 && bufferInfo.presentationTimeUs >= startUs) {
                            val outBuf = dec.getOutputBuffer(outIdx)!!
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            val shorts = outBuf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                            val frames = shorts.remaining() / sourceChannels
                            emit.clear()
                            for (f in 0 until frames) {
                                var sum = 0
                                for (c in 0 until sourceChannels) {
                                    sum += shorts.get(f * sourceChannels + c).toInt()
                                }
                                val mono = (sum / sourceChannels).toShort()
                                srcAccum += 1.0
                                while (srcAccum >= ratio) {
                                    srcAccum -= ratio
                                    if (emit.remaining() < 2) {
                                        stream.write(emit.array(), 0, emit.position())
                                        pcmBytes += emit.position()
                                        emit.clear()
                                    }
                                    emit.putShort(mono)
                                }
                            }
                            if (emit.position() > 0) {
                                stream.write(emit.array(), 0, emit.position())
                                pcmBytes += emit.position()
                            }
                        }
                        dec.releaseOutputBuffer(outIdx, false)
                        if (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            doneOutput = true
                        }
                    }
                    outIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                }
            }

            stream.flush()
        } finally {
            try { out?.close() } catch (_: Exception) {}
            if (started) {
                try { codec?.stop() } catch (_: Exception) {}
            }
            try { codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }

        RandomAccessFile(outputPath, "rw").use { raf ->
            raf.seek(0)
            raf.write(buildWavHeader(targetSampleRate, targetChannels, pcmBytes.toInt()))
        }
    }

    private fun outputFileTruncated(path: String): String = path

    private fun buildWavHeader(sampleRate: Int, channels: Int, dataLen: Int): ByteArray {
        val bb = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        bb.put("RIFF".toByteArray(Charsets.US_ASCII))
        bb.putInt(36 + dataLen)
        bb.put("WAVE".toByteArray(Charsets.US_ASCII))
        bb.put("fmt ".toByteArray(Charsets.US_ASCII))
        bb.putInt(16)
        bb.putShort(1)
        bb.putShort(channels.toShort())
        bb.putInt(sampleRate)
        bb.putInt(sampleRate * channels * 2)
        bb.putShort((channels * 2).toShort())
        bb.putShort(16)
        bb.put("data".toByteArray(Charsets.US_ASCII))
        bb.putInt(dataLen)
        return bb.array()
    }
}
