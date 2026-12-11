package com.lirvelo.app.widget

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.os.Build
import android.widget.RemoteViews
import com.lirvelo.app.R

class LirveloMicroPillWidget : LirveloWidgetBase() {

    override fun buildRemoteViews(
        context: Context,
        appWidgetId: Int,
        snapshot: LirveloWidgetSnapshot,
        sharedCoverBitmap: Bitmap?
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.lirvelo_widget_micro_pill)

        views.setInt(R.id.sw_bg, "setColorFilter", snapshot.surfaceColor)
        val permille = LirveloWidgetStore.computeProgressPermille(
            snapshot.positionMs,
            snapshot.durationMs
        )
        views.setProgressBar(R.id.sw_progress_bar, 1000, permille, false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                views.setColorStateList(
                    R.id.sw_progress_bar,
                    "setProgressTintList",
                    ColorStateList.valueOf(snapshot.accentColor)
                )
                views.setColorStateList(
                    R.id.sw_progress_bar,
                    "setProgressBackgroundTintList",
                    ColorStateList.valueOf(snapshot.borderColor)
                )
            } catch (_: Exception) {
                // Keep default XML drawable tints on devices rejecting RemoteViews ColorStateList.
            }
        }

        views.setTextViewText(R.id.sw_title, snapshot.title)
        views.setTextColor(R.id.sw_title, snapshot.textColor)
        views.setTextViewText(R.id.sw_artist, snapshot.artist)
        views.setTextColor(R.id.sw_artist, snapshot.subtextColor)

        applyEqualizerIndicator(views, snapshot)

        LirveloWidgetUpdater.bindCoverOrPlaceholder(
            context = context,
            views = views,
            viewId = R.id.sw_cover,
            coverPath = snapshot.coverPath,
            maxDimPx = 160,
            predecodedBitmap = sharedCoverBitmap
        )
        views.setInt(R.id.sw_btn_prev, "setColorFilter", snapshot.textColor)
        applyPlayPauseIcon(views, R.id.sw_btn_play_bg, R.id.sw_btn_play, snapshot)
        views.setInt(R.id.sw_btn_next, "setColorFilter", snapshot.textColor)

        attachOpenApp(
            context,
            views,
            R.id.sw_root,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_OPEN_APP)
        )
        attachWidgetAction(
            context,
            views,
            R.id.sw_btn_prev,
            ACTION_PREVIOUS,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_PREV)
        )
        attachWidgetAction(
            context,
            views,
            R.id.sw_btn_play,
            ACTION_PLAY_PAUSE,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_PLAY_PAUSE)
        )
        attachWidgetAction(
            context,
            views,
            R.id.sw_btn_next,
            ACTION_NEXT,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_NEXT)
        )

        return views
    }
}
