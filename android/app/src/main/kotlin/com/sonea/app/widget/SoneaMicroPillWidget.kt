package com.sonea.app.widget

import android.content.Context
import android.graphics.Bitmap
import android.widget.RemoteViews
import com.sonea.app.R

class SoneaMicroPillWidget : SoneaWidgetBase() {

    override fun buildRemoteViews(
        context: Context,
        appWidgetId: Int,
        snapshot: SoneaWidgetSnapshot,
        sharedCoverBitmap: Bitmap?
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.sonea_widget_micro_pill)

        views.setInt(R.id.sw_bg, "setColorFilter", snapshot.surfaceColor)
        views.setInt(R.id.sw_accent_bar, "setColorFilter", snapshot.accentColor)

        views.setTextViewText(R.id.sw_title, snapshot.title)
        views.setTextColor(R.id.sw_title, snapshot.textColor)
        views.setTextViewText(R.id.sw_artist, snapshot.artist)
        views.setTextColor(R.id.sw_artist, snapshot.subtextColor)

        applyEqualizerIndicator(views, snapshot)

        SoneaWidgetUpdater.bindCoverOrPlaceholder(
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
