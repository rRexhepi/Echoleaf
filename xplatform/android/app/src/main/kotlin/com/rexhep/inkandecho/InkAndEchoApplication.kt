package com.rexhep.inkandecho

import android.app.Application
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin

/**
 * Registers the native decoder plugin hook once per process so
 * flutter_foreground_task's separate background FlutterEngine always receives
 * the decoder channels, even if Android starts or restarts ForegroundService
 * without MainActivity.
 */
class InkAndEchoApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(
            NativeAudioDecoderPlugin.foregroundTaskLifecycleListener,
        )
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(
            AlignmentNotificationPlugin.foregroundTaskLifecycleListener,
        )
    }
}
