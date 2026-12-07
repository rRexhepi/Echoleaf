package com.rexhep.inkandecho

import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Registers Echoleaf's native MediaExtractor/MediaCodec channels on a
 * FlutterEngine (both MainActivity's cached engine and flutter_foreground_task's
 * background service engine) and tears them down when that engine is destroyed.
 */
class NativeAudioDecoderPlugin : FlutterPlugin {
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var streamHandler: NativeAudioDecoder.StreamSessionHandler? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val messenger = binding.binaryMessenger
        val handler = NativeAudioDecoder.createStreamHandler()
        streamHandler = handler
        methodChannel = MethodChannel(messenger, NativeAudioDecoder.CHANNEL).apply {
            setMethodCallHandler { call, result ->
                if (call.method == NativeAudioDecoder.METHOD_ACK_STREAM) {
                    handler.handleAck(call, result)
                } else {
                    NativeAudioDecoder.handle(call, result)
                }
            }
        }
        eventChannel = EventChannel(messenger, NativeAudioDecoder.STREAM_CHANNEL).apply {
            setStreamHandler(handler)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        streamHandler?.onCancel(null)
        streamHandler = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
    }

    companion object {
        fun registerWith(flutterEngine: FlutterEngine) {
            if (!flutterEngine.plugins.has(NativeAudioDecoderPlugin::class.java)) {
                flutterEngine.plugins.add(NativeAudioDecoderPlugin())
            }
        }

        val foregroundTaskLifecycleListener: FlutterForegroundTaskLifecycleListener =
            object : FlutterForegroundTaskLifecycleListener {
                override fun onEngineCreate(flutterEngine: FlutterEngine?) {
                    if (flutterEngine != null) {
                        registerWith(flutterEngine)
                    }
                }

                override fun onTaskStart(starter: FlutterForegroundTaskStarter) = Unit
                override fun onTaskRepeatEvent() = Unit
                override fun onTaskDestroy() = Unit
                override fun onEngineWillDestroy() = Unit
            }
    }
}
