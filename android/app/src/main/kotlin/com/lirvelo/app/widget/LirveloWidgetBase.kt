package com.lirvelo.app.widget

import android.app.ActivityOptions
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import android.view.View
import android.widget.RemoteViews
import com.lirvelo.app.MainActivity
import com.lirvelo.app.R
import io.flutter.embedding.engine.FlutterEngineCache

abstract class LirveloWidgetBase : AppWidgetProvider() {

    abstract fun buildRemoteViews(
        context: Context,
        appWidgetId: Int,
        snapshot: LirveloWidgetSnapshot,
        sharedCoverBitmap: Bitmap? = null
    ): RemoteViews

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val appCtx = context.applicationContext
        val idsCopy = appWidgetIds.copyOf()
        val pending: PendingResult? = try {
            goAsync()
        } catch (_: Throwable) {
            null
        }
        dispatchUpdateAsync(pending) {
            performUpdateBlocking(appCtx, appWidgetManager, idsCopy)
        }
    }

    internal fun dispatchUpdateAsync(
        pending: PendingResult?,
        finishPending: (() -> Unit)? = pending?.let { { it.finish() } },
        executor: java.util.concurrent.Executor = LirveloWidgetUpdater.widgetExecutor,
        work: () -> Unit
    ) {
        try {
            executor.execute {
                try {
                    work()
                } catch (t: Throwable) {
                    Log.e(TAG, "Async widget onUpdate failed", t)
                } finally {
                    try {
                        finishPending?.invoke()
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to dispatch async widget onUpdate", t)
            try {
                finishPending?.invoke()
            } catch (_: Throwable) {
            }
        }
    }

    private fun performUpdateBlocking(
        appCtx: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        val snapshot = try {
            LirveloWidgetStore.read(appCtx)
        } catch (e: Exception) {
            Log.e(TAG, "Snapshot read failed", e)
            LirveloWidgetStore.defaultSnapshot()
        }
        val sharedCoverBitmap = LirveloWidgetUpdater.decodeCachedCover(
            appCtx,
            snapshot.coverPath,
            LirveloWidgetUpdater.MAX_BITMAP_DIM_PX
        )
        for (appWidgetId in appWidgetIds) {
            try {
                val views = buildRemoteViews(appCtx, appWidgetId, snapshot, sharedCoverBitmap)
                appWidgetManager.updateAppWidget(appWidgetId, views)
            } catch (t: Throwable) {
                Log.e(TAG, "Widget render failed for #$appWidgetId (${this::class.java.simpleName})", t)
                try {
                    val fallback = RemoteViews(appCtx.packageName, R.layout.lirvelo_widget_micro_pill)
                    fallback.setTextViewText(R.id.sw_title, "Lirvelo")
                    fallback.setTextViewText(R.id.sw_artist, "Tap to open")
                    attachFallbackOpenApp(appCtx, fallback, R.id.sw_root, appWidgetId)
                    appWidgetManager.updateAppWidget(appWidgetId, fallback)
                } catch (fallbackErr: Throwable) {
                    Log.e(TAG, "Fallback render failed for #$appWidgetId", fallbackErr)
                }
            }
        }
        if (this is LirveloMicroPillWidget && appWidgetIds.isNotEmpty()) {
            LirveloWidgetBridgePlugin.notifyWidgetTopologyChanged(appCtx, refreshProgress = true)
        }
    }

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        LirveloWidgetBridgePlugin.notifyWidgetTopologyChanged(
            context,
            refreshProgress = this is LirveloMicroPillWidget
        )
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        LirveloWidgetBridgePlugin.notifyWidgetTopologyChanged(context, refreshProgress = false)
    }

    override fun onDeleted(context: Context, appWidgetIds: IntArray) {
        super.onDeleted(context, appWidgetIds)
        LirveloWidgetBridgePlugin.notifyWidgetTopologyChanged(context, refreshProgress = false)
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        LirveloWidgetUpdater.refreshSingleBlocking(context, this, appWidgetManager, appWidgetId)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        val action = intent.action ?: return
        if (!isAllowedWidgetAction(action)) return

        val payload = buildValidatedActionPayload(action, intent) ?: return

        // 1. Live dispatch straight into AudioService's persistent FlutterEngine.
        if (LirveloWidgetBridgePlugin.tryDispatchLive(payload)) {
            return
        }

        // 2. Warm cached engine fallback: forward transport keys directly via MediaButtonReceiver.
        val engineId = com.ryanheise.audioservice.AudioServicePlugin.getFlutterEngineId()
        val hasWarmEngine = FlutterEngineCache.getInstance().get(engineId) != null
        val keyCode = mediaKeyCodeForAction(action)
        if (hasWarmEngine && keyCode != null) {
            sendMediaButtonKey(context, keyCode)
            return
        }

        // 3. Cold fallback: persist action for startup consumption.
        LirveloWidgetStore.savePendingAction(context, payload)
        LirveloWidgetBridgePlugin.queuePendingAction(payload)
    }

    protected fun widgetRequestCode(appWidgetId: Int, actionOrdinal: Int): Int {
        return appWidgetId * 31 + actionOrdinal
    }

    internal fun attachFallbackOpenApp(
        context: Context,
        views: RemoteViews,
        viewId: Int,
        appWidgetId: Int
    ) {
        attachOpenApp(
            context = context,
            views = views,
            viewId = viewId,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_FALLBACK_OPEN)
        )
    }

    protected fun attachOpenApp(
        context: Context,
        views: RemoteViews,
        viewId: Int,
        requestCode: Int,
        openNowPlaying: Boolean = false
    ) {
        val intent = Intent(
            if (openNowPlaying) ACTION_OPEN_NOW_PLAYING else Intent.ACTION_MAIN
        ).apply {
            component = ComponentName(context, MainActivity::class.java)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            if (openNowPlaying) {
                putExtra(EXTRA_WIDGET_ACTION, ACTION_OPEN_NOW_PLAYING)
            }
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val opts = ActivityOptions.makeBasic()
                .setPendingIntentCreatorBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                )
                .toBundle()
            PendingIntent.getActivity(context, requestCode, intent, flags, opts)
        } else {
            PendingIntent.getActivity(context, requestCode, intent, flags)
        }
        views.setOnClickPendingIntent(viewId, pi)
    }

    /**
     * Routes every interactive widget control through translucent WidgetActionActivity
     * so taps work identically whether AudioService is warm (<30ms MediaSession dispatch)
     * or process-dead on Android 12-15 / Xiaomi HyperOS (foreground exemption).
     */
    protected fun attachWidgetAction(
        context: Context,
        views: RemoteViews,
        viewId: Int,
        action: String,
        requestCode: Int,
        queueIndex: Int? = null,
        playlistId: Int? = null
    ) {
        if (!isAllowedWidgetAction(action)) return
        val intent = Intent(action).apply {
            component = ComponentName(context, WidgetActionActivity::class.java)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_NO_ANIMATION or
                Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
            putExtra(EXTRA_WIDGET_ACTION, action)
            if (queueIndex != null && queueIndex in 0..MAX_QUEUE_INDEX) {
                putExtra(EXTRA_QUEUE_INDEX, queueIndex)
            }
            if (playlistId != null && playlistId > 0) {
                putExtra(EXTRA_PLAYLIST_ID, playlistId)
            }
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pi = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val opts = ActivityOptions.makeBasic()
                .setPendingIntentCreatorBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                )
                .toBundle()
            PendingIntent.getActivity(context, requestCode, intent, flags, opts)
        } else {
            PendingIntent.getActivity(context, requestCode, intent, flags)
        }
        views.setOnClickPendingIntent(viewId, pi)
    }

    protected fun applyPlayPauseIcon(
        views: RemoteViews,
        bgViewId: Int,
        btnViewId: Int,
        snapshot: LirveloWidgetSnapshot
    ) {
        views.setInt(bgViewId, "setColorFilter", snapshot.accentColor)
        val iconRes = if (snapshot.isPlaying) {
            R.drawable.lirvelo_w_ic_pause
        } else {
            R.drawable.lirvelo_w_ic_play
        }
        views.setImageViewResource(btnViewId, iconRes)
        views.setInt(btnViewId, "setColorFilter", snapshot.onAccentColor)
    }

    /**
     * Crash-safe playing wave equalizer animation:
     * - Paused: Stops animation and forces static equalizer bars (`lirvelo_w_eq_static`).
     * - API 31+: Smooth hardware AnimatedVectorDrawable inside ProgressBar tinted with theme accent.
     * - API 26..30 (or fallback): Theme-tinted 4-frame ViewFlipper equalizer wave.
     */
    protected fun applyEqualizerIndicator(
        views: RemoteViews,
        snapshot: LirveloWidgetSnapshot,
        activeTint: Int = snapshot.accentColor,
        pausedTint: Int = snapshot.subtextColor
    ) {
        if (!snapshot.isPlaying) {
            views.setProgressBar(R.id.sw_eq_avd, 100, 0, false)
            views.setViewVisibility(R.id.sw_eq_avd, View.GONE)
            views.setViewVisibility(R.id.sw_eq_flipper, View.GONE)
            views.setImageViewResource(R.id.sw_eq_static, R.drawable.lirvelo_w_eq_static)
            views.setInt(R.id.sw_eq_static, "setColorFilter", pausedTint)
            views.setViewVisibility(R.id.sw_eq_static, View.VISIBLE)
            return
        }

        views.setViewVisibility(R.id.sw_eq_static, View.GONE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                views.setProgressBar(R.id.sw_eq_avd, 100, 0, true)
                views.setColorStateList(
                    R.id.sw_eq_avd,
                    "setIndeterminateTintList",
                    ColorStateList.valueOf(activeTint)
                )
                views.setViewVisibility(R.id.sw_eq_avd, View.VISIBLE)
                views.setViewVisibility(R.id.sw_eq_flipper, View.GONE)
                return
            } catch (_: Exception) {
                Log.w(TAG, "AVD tint unavailable, falling back to ViewFlipper")
            }
        }

        views.setProgressBar(R.id.sw_eq_avd, 100, 0, false)
        views.setViewVisibility(R.id.sw_eq_avd, View.GONE)
        views.setInt(R.id.sw_eq_f0, "setColorFilter", activeTint)
        views.setInt(R.id.sw_eq_f1, "setColorFilter", activeTint)
        views.setInt(R.id.sw_eq_f2, "setColorFilter", activeTint)
        views.setInt(R.id.sw_eq_f3, "setColorFilter", activeTint)
        views.setViewVisibility(R.id.sw_eq_flipper, View.VISIBLE)
    }

    companion object {
        private const val TAG = "LirveloWidgetBase"
        private const val MAX_QUEUE_INDEX = 100_000

        const val ORDINAL_OPEN_APP = 0
        const val ORDINAL_PREV = 1
        const val ORDINAL_PLAY_PAUSE = 2
        const val ORDINAL_NEXT = 3
        const val ORDINAL_SHUFFLE = 4
        const val ORDINAL_QUICK_SHUFFLE = 5
        const val ORDINAL_PLAY_AREA = 6
        const val ORDINAL_FALLBACK_OPEN = 9
        const val ORDINAL_QUEUE_BASE = 10
        const val ORDINAL_PLAYLIST_BASE = 20

        const val EXTRA_WIDGET_ACTION = "lirvelo_widget_action"
        const val EXTRA_QUEUE_INDEX = "lirvelo_widget_queue_index"
        const val EXTRA_PLAYLIST_ID = "lirvelo_widget_playlist_id"

        const val ACTION_PREVIOUS = "com.lirvelo.app.WIDGET_PREVIOUS"
        const val ACTION_PLAY_PAUSE = "com.lirvelo.app.WIDGET_PLAY_PAUSE"
        const val ACTION_NEXT = "com.lirvelo.app.WIDGET_NEXT"
        const val ACTION_TOGGLE_SHUFFLE = "com.lirvelo.app.WIDGET_TOGGLE_SHUFFLE"
        const val ACTION_JUMP_QUEUE = "com.lirvelo.app.WIDGET_JUMP_QUEUE"
        const val ACTION_PLAY_SHUFFLED_ALL = "com.lirvelo.app.WIDGET_PLAY_SHUFFLED_ALL"
        const val ACTION_PLAY_PLAYLIST = "com.lirvelo.app.WIDGET_PLAY_PLAYLIST"
        const val ACTION_OPEN_NOW_PLAYING = "com.lirvelo.app.WIDGET_OPEN_NOW_PLAYING"

        val ALLOWED_WIDGET_ACTIONS: Set<String> = setOf(
            ACTION_PREVIOUS,
            ACTION_PLAY_PAUSE,
            ACTION_NEXT,
            ACTION_TOGGLE_SHUFFLE,
            ACTION_JUMP_QUEUE,
            ACTION_PLAY_SHUFFLED_ALL,
            ACTION_PLAY_PLAYLIST,
            ACTION_OPEN_NOW_PLAYING
        )

        fun isAllowedWidgetAction(action: String?): Boolean =
            action != null && action in ALLOWED_WIDGET_ACTIONS

        fun mediaKeyCodeForAction(action: String?): Int? = when (action) {
            ACTION_PLAY_PAUSE -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            ACTION_NEXT -> KeyEvent.KEYCODE_MEDIA_NEXT
            ACTION_PREVIOUS -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> null
        }

        fun sendMediaButtonKey(context: Context, keyCode: Int) {
            val receiver = ComponentName(
                context.packageName,
                "com.ryanheise.audioservice.MediaButtonReceiver"
            )
            val now = SystemClock.uptimeMillis()
            for (evAction in intArrayOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) {
                val mediaIntent = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
                    component = receiver
                    putExtra(
                        Intent.EXTRA_KEY_EVENT,
                        KeyEvent(now, now, evAction, keyCode, 0)
                    )
                }
                try {
                    context.sendBroadcast(mediaIntent)
                } catch (e: Exception) {
                    Log.e(TAG, "MediaButton broadcast failed for key=$keyCode", e)
                }
            }
        }

        fun buildValidatedActionPayload(action: String, intent: Intent): Map<String, Any>? {
            if (!isAllowedWidgetAction(action)) return null
            val payload = mutableMapOf<String, Any>("action" to action)
            when (action) {
                ACTION_JUMP_QUEUE -> {
                    val idx = intent.getIntExtra(EXTRA_QUEUE_INDEX, -1)
                    if (idx !in 0..MAX_QUEUE_INDEX) return null
                    payload["queueIndex"] = idx
                }
                ACTION_PLAY_PLAYLIST -> {
                    val plId = intent.getIntExtra(EXTRA_PLAYLIST_ID, -1)
                    if (plId <= 0) return null
                    payload["playlistId"] = plId
                }
            }
            return payload
        }
    }
}
