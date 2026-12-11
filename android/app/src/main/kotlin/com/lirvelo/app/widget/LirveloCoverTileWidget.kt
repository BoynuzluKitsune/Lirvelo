package com.lirvelo.app.widget

import android.content.Context
import android.graphics.Bitmap
import android.widget.RemoteViews
import com.lirvelo.app.R

class LirveloCoverTileWidget : LirveloWidgetBase() {

    override fun buildRemoteViews(
        context: Context,
        appWidgetId: Int,
        snapshot: LirveloWidgetSnapshot,
        sharedCoverBitmap: Bitmap?
    ): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.lirvelo_widget_cover_tile)

        views.setInt(R.id.sw_bg, "setColorFilter", snapshot.bgColor)
        LirveloWidgetUpdater.bindCoverOrPlaceholder(
            context = context,
            views = views,
            viewId = R.id.sw_cover,
            coverPath = snapshot.coverPath,
            maxDimPx = LirveloWidgetUpdater.MAX_BITMAP_DIM_PX,
            predecodedBitmap = sharedCoverBitmap
        )

        views.setTextViewText(R.id.sw_title, snapshot.title)
        applyEqualizerIndicator(
            views,
            snapshot,
            activeTint = snapshot.accentColor,
            pausedTint = 0xCCFFFFFF.toInt()
        )
        views.setInt(R.id.sw_btn_prev, "setColorFilter", 0xFFFFFFFF.toInt())
        applyPlayPauseIcon(views, R.id.sw_btn_play_bg, R.id.sw_btn_play, snapshot)
        views.setInt(R.id.sw_btn_next, "setColorFilter", 0xFFFFFFFF.toInt())

        attachOpenApp(
            context,
            views,
            R.id.sw_root,
            requestCode = widgetRequestCode(appWidgetId, ORDINAL_OPEN_APP),
            openNowPlaying = true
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
