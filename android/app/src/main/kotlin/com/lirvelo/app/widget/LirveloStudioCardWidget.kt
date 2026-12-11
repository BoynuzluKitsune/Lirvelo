package com.lirvelo.app.widget

import android.content.Context
import android.graphics.Bitmap
import android.view.View
import android.widget.RemoteViews
import com.lirvelo.app.R

class LirveloStudioCardWidget : LirveloWidgetBase() {

    override fun buildRemoteViews(
        context: Context,
        appWidgetId: Int,
        snapshot: LirveloWidgetSnapshot,
        sharedCoverBitmap: Bitmap?
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.lirvelo_widget_studio_card)

        views.setInt(R.id.sw_bg, "setColorFilter", snapshot.surfaceColor)
        views.setTextViewText(R.id.sw_title, snapshot.title)
        views.setTextColor(R.id.sw_title, snapshot.textColor)
        views.setTextViewText(R.id.sw_artist, snapshot.artist)
        views.setTextColor(R.id.sw_artist, snapshot.subtextColor)

        applyEqualizerIndicator(views, snapshot)

        val cleanFormat = snapshot.format.trim()
        if (cleanFormat.isNotEmpty()) {
            views.setViewVisibility(R.id.sw_format_badge, View.VISIBLE)
            views.setTextViewText(R.id.sw_format_badge, cleanFormat)
            views.setTextColor(R.id.sw_format_badge, snapshot.accentColor)
        } else {
            views.setViewVisibility(R.id.sw_format_badge, View.GONE)
        }

        LirveloWidgetUpdater.bindCoverOrPlaceholder(
            context = context,
            views = views,
            viewId = R.id.sw_cover,
            coverPath = snapshot.coverPath,
            maxDimPx = 160,
            predecodedBitmap = sharedCoverBitmap
        )

        val shuffleTint = if (snapshot.isShuffleEnabled) snapshot.accentColor else snapshot.subtextColor
        views.setInt(R.id.sw_btn_shuffle, "setColorFilter", shuffleTint)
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
            R.id.sw_btn_shuffle,
            ACTION_TOGGLE_SHUFFLE,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_SHUFFLE)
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
