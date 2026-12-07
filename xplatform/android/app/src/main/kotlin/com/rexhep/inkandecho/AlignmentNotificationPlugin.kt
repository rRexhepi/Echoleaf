package com.rexhep.inkandecho

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Posts one-shot dismissible terminal Android notifications when background
 * audiobook alignment finishes or fails (the ongoing foreground-service
 * notification on serviceId 5552 disappears as soon as the service stops).
 * Registered on both MainActivity's FlutterEngine and flutter_foreground_task's
 * background service FlutterEngine.
 */
class AlignmentNotificationPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null
    private var appContext: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result -> handle(call, result) }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            METHOD_SHOW_TERMINAL -> {
                val title = call.argument<String>("title")
                val body = call.argument<String>("body")
                val bookId = call.argument<String>("bookId") ?: ""
                val accentColor = call.argument<Number>("accentColor")?.toInt()
                if (title.isNullOrEmpty() || body.isNullOrEmpty()) {
                    result.error("invalid_args", "Missing title or body", null)
                    return
                }
                val context = appContext
                if (context == null) {
                    result.success(false)
                    return
                }
                val posted = postTerminalNotification(
                    context = context,
                    title = title,
                    body = body,
                    bookId = bookId,
                    accentColor = accentColor,
                )
                result.success(posted)
            }
            else -> result.notImplemented()
        }
    }

    private fun postTerminalNotification(
        context: Context,
        title: String,
        body: String,
        bookId: String,
        accentColor: Int?,
    ): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            if (!granted) return false
        }
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val existing = manager.getNotificationChannel(RESULT_CHANNEL_ID)
                if (existing == null) {
                    val channel = NotificationChannel(
                        RESULT_CHANNEL_ID,
                        RESULT_CHANNEL_NAME,
                        NotificationManager.IMPORTANCE_DEFAULT,
                    ).apply {
                        description = RESULT_CHANNEL_DESCRIPTION
                    }
                    manager.createNotificationChannel(channel)
                }
            }

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    PendingIntent.FLAG_IMMUTABLE
                } else {
                    0
                }
            val notificationId = RESULT_NOTIFICATION_BASE_ID + (bookId.hashCode() and 0x0FFF)
            val contentIntent = PendingIntent.getActivity(
                context,
                notificationId,
                launchIntent,
                pendingFlags,
            )

            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, RESULT_CHANNEL_ID)
            } else {
                Notification.Builder(context)
            }

            val iconRes = context.applicationInfo.icon
            if (iconRes != 0) {
                builder.setSmallIcon(iconRes)
            }
            builder
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(Notification.BigTextStyle().bigText(body))
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_STATUS)
                .setContentIntent(contentIntent)
            if (accentColor != null) {
                builder.setColor(accentColor)
            }

            manager.notify(notificationId, builder.build())
            true
        } catch (_: Throwable) {
            false
        }
    }

    companion object {
        const val CHANNEL = "com.rexhep.inkandecho/alignment_notifications"
        const val METHOD_SHOW_TERMINAL = "showTerminalNotification"
        private const val RESULT_CHANNEL_ID = "com.rexhep.inkandecho.transcription.result"
        private const val RESULT_CHANNEL_NAME = "Audiobook alignment results"
        private const val RESULT_CHANNEL_DESCRIPTION =
            "Notifications when background audiobook alignment finishes or fails."
        private const val RESULT_NOTIFICATION_BASE_ID = 5553

        fun registerWith(flutterEngine: FlutterEngine) {
            if (!flutterEngine.plugins.has(AlignmentNotificationPlugin::class.java)) {
                flutterEngine.plugins.add(AlignmentNotificationPlugin())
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
