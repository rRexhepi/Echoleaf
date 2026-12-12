package com.rexhep.inkandecho

import android.os.StatFs
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/**
 * Free bytes on the volume that holds a path (StatFs), so a library backup
 * or restore can refuse before it fills the phone.
 */
class FreeSpacePlugin : FlutterPlugin {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                if (call.method != METHOD_FREE_BYTES) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("invalid_args", "Missing path", null)
                    return@setMethodCallHandler
                }
                try {
                    result.success(StatFs(path).availableBytes)
                } catch (error: IllegalArgumentException) {
                    result.success(null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    companion object {
        const val CHANNEL = "inkandecho/free_space"
        const val METHOD_FREE_BYTES = "freeBytes"

        fun registerWith(flutterEngine: FlutterEngine) {
            if (!flutterEngine.plugins.has(FreeSpacePlugin::class.java)) {
                flutterEngine.plugins.add(FreeSpacePlugin())
            }
        }
    }
}
