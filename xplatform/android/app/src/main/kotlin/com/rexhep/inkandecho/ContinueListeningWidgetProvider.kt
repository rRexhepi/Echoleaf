package com.rexhep.inkandecho

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import java.io.File
import java.io.IOException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Android home-screen and Samsung Galaxy Flip Flex Window "Continue listening"
 * widget. Reads safe public book metadata published by [EcholeafAudioHandler]
 * through `home_widget` and routes play/pause and 15s skip taps to the
 * existing `audio_service` MediaSession without creating a second coordinator.
 */
class ContinueListeningWidgetProvider : HomeWidgetProvider() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.getBooleanExtra(HomeWidgetPlugin.TRIGGERED_FROM_HOME_WIDGET, false)) {
            hasLiveSessionUpdate = true
        }
        super.onReceive(context, intent)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        for (widgetId in appWidgetIds) {
            val options = appWidgetManager.getAppWidgetOptions(widgetId)
            val views = buildRemoteViews(context, widgetData, options)
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle,
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        val widgetData = HomeWidgetPlugin.getData(context)
        val views = buildRemoteViews(context, widgetData, newOptions)
        appWidgetManager.updateAppWidget(appWidgetId, views)
    }

    private fun buildRemoteViews(
        context: Context,
        widgetData: SharedPreferences,
        options: Bundle?,
    ): RemoteViews {
        val minHeightDp = options?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0) ?: 0
        val useTallLayout = minHeightDp >= TALL_LAYOUT_MIN_HEIGHT_DP
        val layoutRes = if (useTallLayout) {
            R.layout.widget_continue_listening_tall
        } else {
            R.layout.widget_continue_listening
        }

        val hasBookFlag = widgetData.getBoolean(KEY_HAS_BOOK, false)
        val title = widgetData.getString(KEY_TITLE, null)?.trim().orEmpty()
        val subtitle = widgetData.getString(KEY_SUBTITLE, null)?.trim().orEmpty()
        val coverPath = widgetData.getString(KEY_COVER_PATH, null)
        // Only trust stored `is_playing` when this process has received a live
        // update from Dart; after process death or reboot, show paused/Play.
        val isPlaying = hasLiveSessionUpdate && widgetData.getBoolean(KEY_IS_PLAYING, false)
        val hasBook = hasBookFlag && title.isNotEmpty()

        val launchAppIntent = HomeWidgetLaunchIntent.getActivity(
            context,
            MainActivity::class.java,
        )

        val views = RemoteViews(context.packageName, layoutRes)
        views.setOnClickPendingIntent(R.id.widget_root, launchAppIntent)
        views.setOnClickPendingIntent(R.id.widget_open_area, launchAppIntent)
        views.setOnClickPendingIntent(R.id.widget_cover_container, launchAppIntent)

        if (hasBook) {
            if (useTallLayout) {
                val statusRes = if (isPlaying) {
                    R.string.widget_status_now_playing
                } else {
                    R.string.widget_status_continue_listening
                }
                views.setTextViewText(R.id.widget_status, context.getString(statusRes))
            }
            views.setTextViewText(R.id.widget_title, title)
            if (subtitle.isNotEmpty()) {
                views.setTextViewText(R.id.widget_subtitle, subtitle)
                views.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
            } else {
                views.setViewVisibility(R.id.widget_subtitle, View.GONE)
            }
        } else {
            if (useTallLayout) {
                views.setTextViewText(
                    R.id.widget_status,
                    context.getString(R.string.widget_status_continue_listening),
                )
            }
            views.setTextViewText(
                R.id.widget_title,
                context.getString(R.string.widget_empty_title),
            )
            views.setTextViewText(
                R.id.widget_subtitle,
                context.getString(R.string.widget_empty_subtitle),
            )
            views.setViewVisibility(R.id.widget_subtitle, View.VISIBLE)
        }

        val coverBitmap = if (hasBook) {
            decodeSafeRoundedCover(context, coverPath, COVER_MAX_PX)
        } else {
            null
        }
        if (coverBitmap != null) {
            views.setImageViewBitmap(R.id.widget_cover, coverBitmap)
            views.setViewVisibility(R.id.widget_cover, View.VISIBLE)
            views.setViewVisibility(R.id.widget_cover_placeholder, View.GONE)
        } else {
            views.setViewVisibility(R.id.widget_cover, View.GONE)
            views.setViewVisibility(R.id.widget_cover_placeholder, View.VISIBLE)
        }

        val playIconRes = if (hasBook && isPlaying) {
            R.drawable.ic_widget_pause
        } else {
            R.drawable.ic_widget_play
        }
        val playDescRes = if (hasBook && isPlaying) {
            R.string.widget_action_pause
        } else {
            R.string.widget_action_play
        }
        views.setImageViewResource(R.id.widget_btn_play_pause, playIconRes)
        views.setContentDescription(R.id.widget_btn_play_pause, context.getString(playDescRes))

        val iconAlpha = if (hasBook) 255 else 110
        views.setInt(R.id.widget_btn_rewind, "setImageAlpha", iconAlpha)
        views.setInt(R.id.widget_btn_play_pause, "setImageAlpha", iconAlpha)
        views.setInt(R.id.widget_btn_forward, "setImageAlpha", iconAlpha)

        if (hasBook) {
            views.setOnClickPendingIntent(
                R.id.widget_btn_rewind,
                ContinueListeningWidgetActionReceiver.buildPendingIntent(
                    context,
                    ContinueListeningWidgetActionReceiver.ACTION_REWIND_15S,
                ),
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_play_pause,
                ContinueListeningWidgetActionReceiver.buildPendingIntent(
                    context,
                    ContinueListeningWidgetActionReceiver.ACTION_TOGGLE_PLAY_PAUSE,
                ),
            )
            views.setOnClickPendingIntent(
                R.id.widget_btn_forward,
                ContinueListeningWidgetActionReceiver.buildPendingIntent(
                    context,
                    ContinueListeningWidgetActionReceiver.ACTION_FORWARD_15S,
                ),
            )
        } else {
            views.setOnClickPendingIntent(R.id.widget_btn_rewind, launchAppIntent)
            views.setOnClickPendingIntent(R.id.widget_btn_play_pause, launchAppIntent)
            views.setOnClickPendingIntent(R.id.widget_btn_forward, launchAppIntent)
        }

        return views
    }

    private fun decodeSafeRoundedCover(
        context: Context,
        rawPath: String?,
        maxEdgePx: Int,
    ): Bitmap? {
        if (rawPath.isNullOrBlank()) return null
        val file = try {
            val booksRoot = File(context.filesDir.canonicalFile, "Books")
            val candidate = File(rawPath).canonicalFile
            val prefix = booksRoot.path + File.separator
            if (!candidate.path.startsWith(prefix) || !candidate.isFile) {
                return null
            }
            candidate
        } catch (_: IOException) {
            return null
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val srcWidth = bounds.outWidth
        val srcHeight = bounds.outHeight
        if (srcWidth <= 0 || srcHeight <= 0) return null

        var sampleSize = 1
        while (max(srcWidth / sampleSize, srcHeight / sampleSize) > maxEdgePx * 2) {
            sampleSize *= 2
        }

        val decodeOptions = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeFile(file.path, decodeOptions) ?: return null
        val scaled = scaleDownIfNeeded(decoded, maxEdgePx)
        if (scaled !== decoded) {
            decoded.recycle()
        }
        val rounded = roundCorners(scaled)
        if (rounded !== scaled) {
            scaled.recycle()
        }
        return rounded
    }

    private fun scaleDownIfNeeded(bitmap: Bitmap, maxEdgePx: Int): Bitmap {
        val largest = max(bitmap.width, bitmap.height)
        if (largest <= maxEdgePx) return bitmap
        val ratio = maxEdgePx.toFloat() / largest.toFloat()
        val targetWidth = max(1, (bitmap.width * ratio).roundToInt())
        val targetHeight = max(1, (bitmap.height * ratio).roundToInt())
        return Bitmap.createScaledBitmap(bitmap, targetWidth, targetHeight, true)
    }

    private fun roundCorners(source: Bitmap): Bitmap {
        val output = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(output)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = BitmapShader(source, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        }
        val radius = min(source.width, source.height) * 0.10f
        canvas.drawRoundRect(
            RectF(0f, 0f, source.width.toFloat(), source.height.toFloat()),
            radius,
            radius,
            paint,
        )
        return output
    }

    companion object {
        const val KEY_BOOK_ID = "book_id"
        const val KEY_TITLE = "title"
        const val KEY_SUBTITLE = "subtitle"
        const val KEY_COVER_PATH = "cover_path"
        const val KEY_IS_PLAYING = "is_playing"
        const val KEY_HAS_BOOK = "has_book"
        const val KEY_LAST_COMMAND_TOKEN = "last_command_token"

        // Matches widget_continue_listening_tall.xml worst-case vertical budget (~261dp)
        // with headroom while still activating on Flip Flex Window (~339dp) and tall 4x4 grids.
        private const val TALL_LAYOUT_MIN_HEIGHT_DP = 270
        private const val COVER_MAX_PX = 256

        @Volatile
        private var hasLiveSessionUpdate = false
    }
}
