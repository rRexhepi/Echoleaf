package com.rexhep.inkandecho

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import com.ryanheise.audioservice.AudioService
import es.antonborri.home_widget.HomeWidgetPlugin
import java.util.concurrent.atomic.AtomicLong

/**
 * Non-exported broadcast receiver that dispatches widget play/pause and 15s
 * skip taps through `audio_service`'s existing [AudioService] / MediaSession.
 *
 * Uses [MediaBrowserCompat] binding rather than `startForegroundService` so
 * paused and cold-start `-15s`/`+15s` skips never violate Android's
 * foreground-service contract, while keeping [AudioService] bound until Dart's
 * `EcholeafAudioHandler` acknowledges command completion (after load, seek/play,
 * disk persistence flush, and widget update) via `HomeWidgetPreferences`.
 */
class ContinueListeningWidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        if (intent == null) return
        val bookId = intent.getStringExtra(EXTRA_BOOK_ID)?.takeIf { it.isNotBlank() } ?: return

        val command = when (intent.action) {
            ACTION_TOGGLE_PLAY_PAUSE -> COMMAND_TOGGLE
            ACTION_REWIND_15S -> COMMAND_REWIND
            ACTION_FORWARD_15S -> COMMAND_FORWARD
            else -> return
        }

        val pendingResult = goAsync()
        val token = "${SystemClock.elapsedRealtimeNanos()}_${tokenCounter.incrementAndGet()}"
        WidgetMediaDispatcher(
            appContext = context.applicationContext,
            command = command,
            bookId = bookId,
            token = token,
            pendingResult = pendingResult,
        ).start()
    }

    private class WidgetMediaDispatcher(
        private val appContext: Context,
        private val command: String,
        private val bookId: String,
        private val token: String,
        private val pendingResult: PendingResult,
    ) {
        private val mainHandler = Handler(Looper.getMainLooper())
        private val widgetPrefs = HomeWidgetPlugin.getData(appContext)
        private var mediaBrowser: MediaBrowserCompat? = null
        private var prefListener: SharedPreferences.OnSharedPreferenceChangeListener? = null
        private var finished = false
        private var dispatched = false
        private var readinessRetries = 0

        private val overallTimeout = Runnable {
            Log.w(TAG, "Timed out awaiting completion for widget command=$command token=$token")
            finish()
        }

        fun start() {
            mainHandler.postDelayed(overallTimeout, OVERALL_TIMEOUT_MS)

            // Hold a strong reference (SharedPreferences uses a WeakHashMap)
            // and finish only when Dart writes the exact completion token.
            val listener = SharedPreferences.OnSharedPreferenceChangeListener { prefs, key ->
                if (!finished &&
                    key == ContinueListeningWidgetProvider.KEY_LAST_COMMAND_TOKEN &&
                    prefs.getString(key, null) == token
                ) {
                    finish()
                }
            }
            prefListener = listener
            widgetPrefs.registerOnSharedPreferenceChangeListener(listener)

            val browser = MediaBrowserCompat(
                appContext,
                ComponentName(appContext, AudioService::class.java),
                object : MediaBrowserCompat.ConnectionCallback() {
                    override fun onConnected() {
                        handleConnected()
                    }

                    override fun onConnectionSuspended() {
                        finish()
                    }

                    override fun onConnectionFailed() {
                        Log.w(TAG, "Failed to bind AudioService for widget command=$command")
                        finish()
                    }
                },
                null,
            )
            mediaBrowser = browser
            try {
                browser.connect()
            } catch (e: RuntimeException) {
                Log.w(TAG, "Exception binding AudioService for widget command=$command", e)
                finish()
            }
        }

        private fun handleConnected() {
            if (finished) return
            val browser = mediaBrowser ?: return finish()
            val controller = try {
                MediaControllerCompat(appContext, browser.sessionToken)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to create MediaControllerCompat for $command", e)
                finish()
                return
            }

            val state = controller.playbackState?.state ?: PlaybackStateCompat.STATE_NONE
            val serviceWarmWithState =
                state == PlaybackStateCompat.STATE_PLAYING ||
                    state == PlaybackStateCompat.STATE_PAUSED ||
                    state == PlaybackStateCompat.STATE_BUFFERING ||
                    state == PlaybackStateCompat.STATE_CONNECTING

            if (serviceWarmWithState) {
                dispatchWidgetCommand(controller)
            } else {
                // Service may be cold-starting, recovering after onDestroy
                // (where AudioServicePlugin's static flutterReady flag remains
                // true until the new Dart isolate registers its handler), or
                // warm-idle. Subscribe to the root folder until
                // EcholeafAudioHandler responds with its 3 root items.
                probeHandlerReadinessAndDispatch(controller)
            }
        }

        private fun probeHandlerReadinessAndDispatch(controller: MediaControllerCompat) {
            if (finished || dispatched) return
            val browser = mediaBrowser ?: return finish()
            if (!browser.isConnected) return finish()

            browser.subscribe(
                BROWSABLE_ROOT_ID,
                object : MediaBrowserCompat.SubscriptionCallback() {
                    override fun onChildrenLoaded(
                        parentId: String,
                        children: MutableList<MediaBrowserCompat.MediaItem>,
                    ) {
                        safeUnsubscribe(browser)
                        if (finished || dispatched) return
                        if (children.isEmpty()) {
                            scheduleReadinessRetry(controller)
                            return
                        }
                        dispatchWidgetCommand(controller)
                    }

                    override fun onError(parentId: String) {
                        safeUnsubscribe(browser)
                        if (finished || dispatched) return
                        scheduleReadinessRetry(controller)
                    }
                },
            )
        }

        private fun scheduleReadinessRetry(controller: MediaControllerCompat) {
            if (readinessRetries >= MAX_READINESS_RETRIES) {
                Log.w(TAG, "Audio handler not ready after $readinessRetries retries for $command")
                finish()
                return
            }
            readinessRetries++
            mainHandler.postDelayed(
                { probeHandlerReadinessAndDispatch(controller) },
                READINESS_RETRY_DELAY_MS,
            )
        }

        private fun dispatchWidgetCommand(controller: MediaControllerCompat) {
            if (finished || dispatched) return
            dispatched = true

            val extras = Bundle().apply {
                putString(EXTRA_BOOK_ID, bookId)
                putString(EXTRA_COMMAND, command)
                putString(EXTRA_TOKEN, token)
            }
            controller.transportControls.sendCustomAction(ACTION_WIDGET_COMMAND, extras)
        }

        private fun safeUnsubscribe(browser: MediaBrowserCompat) {
            try {
                browser.unsubscribe(BROWSABLE_ROOT_ID)
            } catch (_: RuntimeException) {
            }
        }

        private fun finish() {
            if (finished) return
            finished = true
            mainHandler.removeCallbacksAndMessages(null)

            prefListener?.let { listener ->
                try {
                    widgetPrefs.unregisterOnSharedPreferenceChangeListener(listener)
                } catch (_: RuntimeException) {
                }
            }
            prefListener = null

            mediaBrowser?.let { browser ->
                safeUnsubscribe(browser)
                // Always disconnect unconditionally so a pending binding is
                // released even if the timeout fires before onConnected().
                try {
                    browser.disconnect()
                } catch (_: RuntimeException) {
                }
            }
            mediaBrowser = null

            try {
                pendingResult.finish()
            } catch (_: RuntimeException) {
            }
        }
    }

    companion object {
        private const val TAG = "EcholeafWidgetAction"
        private const val BROWSABLE_ROOT_ID = "root"

        const val ACTION_TOGGLE_PLAY_PAUSE =
            "com.rexhep.inkandecho.widget.ACTION_TOGGLE_PLAY_PAUSE"
        const val ACTION_REWIND_15S = "com.rexhep.inkandecho.widget.ACTION_REWIND_15S"
        const val ACTION_FORWARD_15S = "com.rexhep.inkandecho.widget.ACTION_FORWARD_15S"

        private const val ACTION_WIDGET_COMMAND = "com.rexhep.inkandecho.action.WIDGET_COMMAND"
        private const val EXTRA_BOOK_ID = "bookId"
        private const val EXTRA_COMMAND = "command"
        private const val EXTRA_TOKEN = "token"
        private const val COMMAND_TOGGLE = "toggle"
        private const val COMMAND_REWIND = "rewind"
        private const val COMMAND_FORWARD = "forward"

        private const val REQ_TOGGLE = 4101
        private const val REQ_REWIND = 4102
        private const val REQ_FORWARD = 4103

        private const val OVERALL_TIMEOUT_MS = 8500L
        private const val READINESS_RETRY_DELAY_MS = 150L
        private const val MAX_READINESS_RETRIES = 25

        private val tokenCounter = AtomicLong(0)

        fun buildPendingIntent(
            context: Context,
            action: String,
            bookId: String,
        ): PendingIntent {
            val intent = Intent(context, ContinueListeningWidgetActionReceiver::class.java).apply {
                this.action = action
                putExtra(EXTRA_BOOK_ID, bookId)
                data = Uri.Builder()
                    .scheme("echoleaf")
                    .authority("continue-listening-widget")
                    .appendPath(bookId)
                    .build()
            }
            val requestCode = when (action) {
                ACTION_TOGGLE_PLAY_PAUSE -> REQ_TOGGLE
                ACTION_REWIND_15S -> REQ_REWIND
                ACTION_FORWARD_15S -> REQ_FORWARD
                else -> 4100
            }
            return PendingIntent.getBroadcast(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
    }
}
