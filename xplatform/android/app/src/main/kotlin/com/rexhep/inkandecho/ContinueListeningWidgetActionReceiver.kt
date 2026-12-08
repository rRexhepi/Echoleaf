package com.rexhep.inkandecho

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.support.v4.media.session.PlaybackStateCompat
import android.util.Log
import com.ryanheise.audioservice.AudioService
import es.antonborri.home_widget.HomeWidgetPlugin

/**
 * Non-exported broadcast receiver that dispatches widget play/pause and 15s
 * skip taps through `audio_service`'s existing [AudioService] / MediaSession.
 *
 * Uses [MediaBrowserCompat] binding rather than `startForegroundService` so
 * paused and cold-start `-15s`/`+15s` skips never violate Android's
 * foreground-service contract, while still booting the single shared
 * `audio_service_engine` and waiting until Dart's `EcholeafAudioHandler` is
 * ready before issuing the transport command.
 */
class ContinueListeningWidgetActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action !in SUPPORTED_ACTIONS) return

        val pendingResult = goAsync()
        WidgetMediaDispatcher(
            appContext = context.applicationContext,
            action = action,
            pendingResult = pendingResult,
        ).start()
    }

    private class WidgetMediaDispatcher(
        private val appContext: Context,
        private val action: String,
        private val pendingResult: PendingResult,
    ) {
        private val mainHandler = Handler(Looper.getMainLooper())
        private var mediaBrowser: MediaBrowserCompat? = null
        private var mediaController: MediaControllerCompat? = null
        private var controllerCallback: MediaControllerCompat.Callback? = null
        private var finished = false
        private var dispatched = false
        private var readinessRetries = 0

        private val overallTimeout = Runnable {
            Log.w(TAG, "Timed out dispatching widget action: $action")
            finish()
        }

        private val finishAfterDispatch = Runnable { finish() }

        fun start() {
            mainHandler.postDelayed(overallTimeout, OVERALL_TIMEOUT_MS)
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
                        Log.w(TAG, "Failed to bind AudioService for widget action: $action")
                        finish()
                    }
                },
                null,
            )
            mediaBrowser = browser
            try {
                browser.connect()
            } catch (e: RuntimeException) {
                Log.w(TAG, "Exception binding AudioService for widget action: $action", e)
                finish()
            }
        }

        private fun handleConnected() {
            if (finished) return
            val browser = mediaBrowser ?: return finish()
            val controller = try {
                MediaControllerCompat(appContext, browser.sessionToken)
            } catch (e: Exception) {
                Log.w(TAG, "Failed to create MediaControllerCompat for $action", e)
                finish()
                return
            }
            mediaController = controller

            val state = controller.playbackState?.state ?: PlaybackStateCompat.STATE_NONE
            val serviceWarmWithState =
                state == PlaybackStateCompat.STATE_PLAYING ||
                    state == PlaybackStateCompat.STATE_PAUSED ||
                    state == PlaybackStateCompat.STATE_BUFFERING ||
                    state == PlaybackStateCompat.STATE_CONNECTING

            if (serviceWarmWithState) {
                dispatchTransportCommand(controller, state, wasCold = false)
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
                            // AudioService.onLoadChildren returns an empty list
                            // when listener == null before plugin attach.
                            scheduleReadinessRetry(controller)
                            return
                        }
                        val currentState =
                            controller.playbackState?.state ?: PlaybackStateCompat.STATE_NONE
                        dispatchTransportCommand(controller, currentState, wasCold = true)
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
                Log.w(TAG, "Audio handler not ready after $readinessRetries retries for $action")
                finish()
                return
            }
            readinessRetries++
            mainHandler.postDelayed(
                { probeHandlerReadinessAndDispatch(controller) },
                READINESS_RETRY_DELAY_MS,
            )
        }

        private fun dispatchTransportCommand(
            controller: MediaControllerCompat,
            state: Int,
            wasCold: Boolean,
        ) {
            if (finished || dispatched) return
            dispatched = true

            val callback = object : MediaControllerCompat.Callback() {
                override fun onPlaybackStateChanged(newState: PlaybackStateCompat?) {
                    if (finished) return
                    mainHandler.removeCallbacks(finishAfterDispatch)
                    mainHandler.postDelayed(finishAfterDispatch, POST_STATE_GRACE_MS)
                }
            }
            controllerCallback = callback
            controller.registerCallback(callback, mainHandler)

            val controls = controller.transportControls
            when (action) {
                ACTION_TOGGLE_PLAY_PAUSE -> {
                    val wasPlaying = HomeWidgetPlugin.getData(appContext)
                        .getBoolean(ContinueListeningWidgetProvider.KEY_IS_PLAYING, false)
                    val shouldPause =
                        state == PlaybackStateCompat.STATE_PLAYING ||
                            (state == PlaybackStateCompat.STATE_BUFFERING && wasPlaying)
                    if (shouldPause) {
                        controls.pause()
                    } else {
                        controls.play()
                    }
                }
                ACTION_REWIND_15S -> controls.rewind()
                ACTION_FORWARD_15S -> controls.fastForward()
            }

            val settleMs = if (wasCold) COLD_SETTLE_TIMEOUT_MS else WARM_SETTLE_TIMEOUT_MS
            mainHandler.postDelayed(finishAfterDispatch, settleMs)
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
            try {
                controllerCallback?.let { cb ->
                    mediaController?.unregisterCallback(cb)
                }
            } catch (_: RuntimeException) {
            }
            controllerCallback = null
            mediaController = null

            mediaBrowser?.let { browser ->
                safeUnsubscribe(browser)
                try {
                    if (browser.isConnected) {
                        browser.disconnect()
                    }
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

        private val SUPPORTED_ACTIONS = setOf(
            ACTION_TOGGLE_PLAY_PAUSE,
            ACTION_REWIND_15S,
            ACTION_FORWARD_15S,
        )

        private const val REQ_TOGGLE = 4101
        private const val REQ_REWIND = 4102
        private const val REQ_FORWARD = 4103

        private const val OVERALL_TIMEOUT_MS = 7500L
        private const val READINESS_RETRY_DELAY_MS = 150L
        private const val MAX_READINESS_RETRIES = 25
        private const val WARM_SETTLE_TIMEOUT_MS = 600L
        private const val COLD_SETTLE_TIMEOUT_MS = 2500L
        private const val POST_STATE_GRACE_MS = 150L

        fun buildPendingIntent(context: Context, action: String): PendingIntent {
            val intent = Intent(context, ContinueListeningWidgetActionReceiver::class.java).apply {
                this.action = action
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
