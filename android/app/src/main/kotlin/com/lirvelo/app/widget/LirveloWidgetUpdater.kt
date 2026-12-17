package com.lirvelo.app.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.PowerManager
import android.util.Log
import android.widget.RemoteViews
import com.lirvelo.app.R
import java.io.File
import java.util.concurrent.Executors

object LirveloWidgetUpdater {
    private const val TAG = "LirveloWidgetUpdater"
    private const val MAX_CACHE_ENTRIES = 8
    const val MAX_BITMAP_DIM_PX = 192
    private const val MAX_COVER_FILE_BYTES = 16L * 1024L * 1024L
    private val executor = Executors.newSingleThreadExecutor()
    internal val widgetExecutor: java.util.concurrent.Executor = executor

    private val bitmapLock = Any()
    private val bitmapCache = LinkedHashMap<String, Bitmap>(MAX_CACHE_ENTRIES, 0.75f, true)

    private val allProviders: List<LirveloWidgetBase> = listOf(
        LirveloMicroPillWidget(),
        LirveloStudioCardWidget(),
        LirveloCoverTileWidget(),
        LirveloUpNextDeskWidget(),
        LirveloQuickMixDockWidget()
    )

    fun refreshAllAsync(context: Context, force: Boolean = true) {
        val appCtx = context.applicationContext
        executor.execute {
            refreshAllBlocking(appCtx, force = force)
        }
    }

    fun isScreenInteractive(context: Context): Boolean {
        val powerManager =
            context.applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        return powerManager?.isInteractive != false
    }

    fun hasActiveMicroPillWidget(context: Context): Boolean {
        val appCtx = context.applicationContext
        return try {
            val manager = AppWidgetManager.getInstance(appCtx)
            manager.getAppWidgetIds(
                ComponentName(appCtx, LirveloMicroPillWidget::class.java)
            ).isNotEmpty()
        } catch (_: Exception) {
            false
        }
    }

    internal fun updateMicroPillProgressIfEligible(
        isInteractive: Boolean,
        activeMicroPillIds: IntArray,
        positionMs: Long,
        durationMs: Long,
        writeProgress: (Long, Long) -> Unit,
        applyPartialUpdate: (IntArray, Int) -> Unit
    ): Boolean {
        if (!isInteractive) return false
        if (activeMicroPillIds.isEmpty()) return false
        writeProgress(positionMs, durationMs)
        val permille = LirveloWidgetStore.computeProgressPermille(positionMs, durationMs)
        applyPartialUpdate(activeMicroPillIds, permille)
        return true
    }

    fun updateMicroPillProgressAsync(
        context: Context,
        positionMs: Long,
        durationMs: Long
    ) {
        val appCtx = context.applicationContext
        executor.execute {
            try {
                if (!isScreenInteractive(appCtx)) {
                    return@execute
                }
                val manager = AppWidgetManager.getInstance(appCtx)
                val ids = manager.getAppWidgetIds(
                    ComponentName(appCtx, LirveloMicroPillWidget::class.java)
                )
                updateMicroPillProgressIfEligible(
                    isInteractive = true,
                    activeMicroPillIds = ids,
                    positionMs = positionMs,
                    durationMs = durationMs,
                    writeProgress = { pos, dur ->
                        LirveloWidgetStore.writeProgress(appCtx, pos, dur)
                    },
                    applyPartialUpdate = { activeIds, permille ->
                        val partialViews =
                            RemoteViews(appCtx.packageName, R.layout.lirvelo_widget_micro_pill)
                        partialViews.setProgressBar(R.id.sw_progress_bar, 1000, permille, false)
                        manager.partiallyUpdateAppWidget(activeIds, partialViews)
                    }
                )
            } catch (t: Throwable) {
                Log.e(TAG, "updateMicroPillProgressAsync failed", t)
            }
        }
    }

    fun refreshAllBlocking(context: Context, @Suppress("UNUSED_PARAMETER") force: Boolean = true) {
        val appCtx = context.applicationContext
        val snapshot = try {
            LirveloWidgetStore.read(appCtx)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to read snapshot", e)
            LirveloWidgetStore.defaultSnapshot()
        }
        val manager = AppWidgetManager.getInstance(appCtx)
        val activeIdsByProvider = allProviders.map { provider ->
            provider to try {
                manager.getAppWidgetIds(ComponentName(appCtx, provider::class.java))
            } catch (_: Exception) {
                IntArray(0)
            }
        }
        val totalActive = activeIdsByProvider.sumOf { it.second.size }
        if (totalActive == 0) return

        // Decode & scale cover artwork ONCE per update pass (<= 192x192 RGB_565)
        // to eliminate Binder TransactionTooLargeException across all 5 widgets.
        val sharedCoverBitmap = decodeCachedCover(appCtx, snapshot.coverPath, MAX_BITMAP_DIM_PX)

        for ((provider, ids) in activeIdsByProvider) {
            if (ids.isEmpty()) continue
            for (appWidgetId in ids) {
                try {
                    val views = provider.buildRemoteViews(
                        appCtx,
                        appWidgetId,
                        snapshot,
                        sharedCoverBitmap
                    )
                    manager.updateAppWidget(appWidgetId, views)
                } catch (t: Throwable) {
                    Log.e(
                        TAG,
                        "Failed to update ${provider::class.java.simpleName} #$appWidgetId",
                        t
                    )
                }
            }
        }
    }

    fun refreshSingleBlocking(
        context: Context,
        provider: LirveloWidgetBase,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int
    ) {
        val appCtx = context.applicationContext
        val snapshot = try {
            LirveloWidgetStore.read(appCtx)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to read snapshot for #$appWidgetId", e)
            LirveloWidgetStore.defaultSnapshot()
        }
        val sharedCoverBitmap = decodeCachedCover(appCtx, snapshot.coverPath, MAX_BITMAP_DIM_PX)
        try {
            val views = provider.buildRemoteViews(
                appCtx,
                appWidgetId,
                snapshot,
                sharedCoverBitmap
            )
            appWidgetManager.updateAppWidget(appWidgetId, views)
        } catch (t: Throwable) {
            Log.e(
                TAG,
                "Widget render failed for #$appWidgetId (${provider::class.java.simpleName})",
                t
            )
            try {
                val fallback = RemoteViews(appCtx.packageName, R.layout.lirvelo_widget_micro_pill)
                fallback.setTextViewText(R.id.sw_title, "Lirvelo")
                fallback.setTextViewText(R.id.sw_artist, "Tap to open")
                provider.attachFallbackOpenApp(appCtx, fallback, R.id.sw_root, appWidgetId)
                appWidgetManager.updateAppWidget(appWidgetId, fallback)
            } catch (fallbackErr: Throwable) {
                Log.e(TAG, "Fallback render failed for #$appWidgetId", fallbackErr)
            }
        }
    }

    fun bindCoverOrPlaceholder(
        context: Context,
        views: RemoteViews,
        viewId: Int,
        coverPath: String?,
        maxDimPx: Int,
        predecodedBitmap: Bitmap? = null
    ) {
        val bitmap = if (predecodedBitmap != null && !predecodedBitmap.isRecycled) {
            predecodedBitmap
        } else {
            decodeCachedCover(context, coverPath, maxDimPx)
        }
        if (bitmap != null && !bitmap.isRecycled) {
            views.setImageViewBitmap(viewId, bitmap)
        } else {
            views.setImageViewResource(viewId, R.drawable.lirvelo_w_placeholder)
        }
    }

    fun decodeCachedCover(context: Context, path: String?, maxDimPx: Int): Bitmap? {
        val safeFile = resolveAllowedCoverFile(context, path) ?: return null
        val safeMax = maxDimPx.coerceIn(48, MAX_BITMAP_DIM_PX)
        val cacheKey = "${safeFile.absolutePath}|${safeFile.lastModified()}|$safeMax"

        synchronized(bitmapLock) {
            val hit = bitmapCache[cacheKey]
            if (hit != null && !hit.isRecycled) {
                return hit
            }
        }

        val decoded = decodeSampledBitmap(safeFile.absolutePath, safeMax) ?: return null
        synchronized(bitmapLock) {
            bitmapCache[cacheKey] = decoded
            while (bitmapCache.size > MAX_CACHE_ENTRIES) {
                val eldestKey = bitmapCache.entries.firstOrNull()?.key ?: break
                bitmapCache.remove(eldestKey)
            }
        }
        return decoded
    }

    /**
     * Restricts widget cover reads strictly to Lirvelo's own app storage & cache roots
     * to prevent path-traversal or arbitrary-file disclosure (CWE-22).
     */
    private fun resolveAllowedCoverFile(context: Context, rawPath: String?): File? {
        if (rawPath.isNullOrBlank() || rawPath.contains('\u0000')) return null
        return try {
            val appCtx = context.applicationContext
            val allowedRoots = listOfNotNull(
                appCtx.filesDir,
                appCtx.cacheDir,
                File(appCtx.dataDir, "app_flutter")
            )
            val candidate = com.lirvelo.app.PathSecurity.resolvePathInsideAnyDirectory(rawPath, allowedRoots)
                ?: return null
            if (!candidate.exists() || !candidate.isFile) return null
            val len = candidate.length()
            if (len <= 0L || len > MAX_COVER_FILE_BYTES) null else candidate
        } catch (_: Exception) {
            Log.w(TAG, "Rejected cover path validation")
            null
        }
    }

    private fun decodeSampledBitmap(path: String, maxDimPx: Int): Bitmap? {
        val cappedDim = maxDimPx.coerceIn(48, MAX_BITMAP_DIM_PX)
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            val outW = bounds.outWidth
            val outH = bounds.outHeight
            if (outW <= 0 || outH <= 0) return null

            var inSampleSize = 1
            val halfW = outW / 2
            val halfH = outH / 2
            while ((halfW / inSampleSize) >= cappedDim && (halfH / inSampleSize) >= cappedDim) {
                inSampleSize *= 2
            }
            while ((outW / inSampleSize) > MAX_BITMAP_DIM_PX * 2 || (outH / inSampleSize) > MAX_BITMAP_DIM_PX * 2) {
                inSampleSize *= 2
            }

            val opts = BitmapFactory.Options().apply {
                this.inSampleSize = inSampleSize
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            val decoded = BitmapFactory.decodeFile(path, opts) ?: return null
            if (decoded.width > cappedDim || decoded.height > cappedDim) {
                val scale = cappedDim.toFloat() / maxOf(decoded.width, decoded.height).toFloat()
                val w = (decoded.width * scale).toInt().coerceIn(1, MAX_BITMAP_DIM_PX)
                val h = (decoded.height * scale).toInt().coerceIn(1, MAX_BITMAP_DIM_PX)
                val scaled = Bitmap.createScaledBitmap(decoded, w, h, true)
                if (scaled != decoded) decoded.recycle()
                scaled
            } else {
                decoded
            }
        } catch (oom: OutOfMemoryError) {
            Log.e(TAG, "OOM decoding widget cover; clearing cache", oom)
            synchronized(bitmapLock) {
                bitmapCache.clear()
            }
            null
        } catch (e: Exception) {
            Log.e(TAG, "decodeSampledBitmap failed", e)
            null
        }
    }
}
