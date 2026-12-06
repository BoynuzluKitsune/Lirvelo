package com.sonea.app.widget

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Log
import android.widget.RemoteViews
import com.sonea.app.R
import java.io.File
import java.util.concurrent.Executors

object SoneaWidgetUpdater {
    private const val TAG = "SoneaWidgetUpdater"
    private const val MAX_CACHE_ENTRIES = 8
    private const val MAX_BITMAP_DIM_PX = 256
    private const val MAX_COVER_FILE_BYTES = 16L * 1024L * 1024L
    private val executor = Executors.newSingleThreadExecutor()

    private val bitmapLock = Any()
    private val bitmapCache = LinkedHashMap<String, Bitmap>(MAX_CACHE_ENTRIES, 0.75f, true)

    @Volatile
    private var lastRenderedKey: String? = null

    private val allProviders: List<SoneaWidgetBase> = listOf(
        SoneaMicroPillWidget(),
        SoneaStudioCardWidget(),
        SoneaCoverTileWidget(),
        SoneaUpNextDeskWidget(),
        SoneaQuickMixDockWidget()
    )

    fun refreshAllAsync(context: Context, force: Boolean = false) {
        val appCtx = context.applicationContext
        executor.execute {
            refreshAllBlocking(appCtx, force = force)
        }
    }

    fun refreshAllBlocking(context: Context, force: Boolean = false) {
        val appCtx = context.applicationContext
        val snapshot = try {
            SoneaWidgetStore.read(appCtx)
        } catch (e: Exception) {
            Log.e(TAG, "Failed to read snapshot", e)
            SoneaWidgetStore.defaultSnapshot()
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

        val idsSig = activeIdsByProvider.joinToString(",") { (_, ids) -> ids.joinToString(".") }
        val renderKey = "${snapshot.fingerprint()}#$idsSig"
        if (!force && renderKey == lastRenderedKey) {
            return
        }
        lastRenderedKey = renderKey

        for ((provider, ids) in activeIdsByProvider) {
            if (ids.isEmpty()) continue
            try {
                val views = provider.buildRemoteViews(appCtx, snapshot)
                for (id in ids) {
                    manager.updateAppWidget(id, views)
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to update ${provider::class.java.simpleName}", e)
            }
        }
    }

    fun bindCoverOrPlaceholder(
        context: Context,
        views: RemoteViews,
        viewId: Int,
        coverPath: String?,
        maxDimPx: Int
    ) {
        val bitmap = decodeCachedCover(context, coverPath, maxDimPx)
        if (bitmap != null) {
            views.setImageViewBitmap(viewId, bitmap)
        } else {
            views.setImageViewResource(viewId, R.drawable.sonea_w_placeholder)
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
     * Restricts widget cover reads strictly to Sonea's own app storage & cache roots
     * to prevent path-traversal or arbitrary-file disclosure (CWE-22).
     */
    private fun resolveAllowedCoverFile(context: Context, rawPath: String?): File? {
        if (rawPath.isNullOrBlank() || rawPath.contains('\u0000')) return null
        return try {
            val appCtx = context.applicationContext
            val candidate = File(rawPath).canonicalFile
            if (!candidate.exists() || !candidate.isFile) return null
            val len = candidate.length()
            if (len <= 0L || len > MAX_COVER_FILE_BYTES) return null

            val allowedRoots = listOfNotNull(
                appCtx.filesDir?.canonicalPath,
                appCtx.cacheDir?.canonicalPath,
                File(appCtx.dataDir, "app_flutter").canonicalPath
            ).map { if (it.endsWith(File.separator)) it else it + File.separator }

            val canonical = candidate.path
            val insideAppDir = allowedRoots.any { canonical.startsWith(it) }
            if (!insideAppDir) null else candidate
        } catch (e: Exception) {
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
