package com.lirvelo.app

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.UUID

internal class LibraryPickers(private val activity: Activity) {
    private val pickCoverRequestCode = 7303
    private val pickPlaylistRequestCode = 7304
    private val playlistExtensions = setOf("csv", "m3u", "m3u8", "xspf", "jspf")
    private val maxPlaylistBytes = 10 * 1024 * 1024L
    private var pendingCoverResult: MethodChannel.Result? = null
    private var pendingPlaylistResult: MethodChannel.Result? = null
    private var pendingCoverOutputPath: String? = null
    private val allowedCoverDirs = setOf("playlist_covers", "track_covers")

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "pickPlaylistFile" -> launchPlaylistPicker(result)
            "pickPlaylistCoverImage" -> {
                val outputPath = call.argument<String>("outputPath")
                val targetDir = call.argument<String>("targetDir") ?: "playlist_covers"
                val validated = validateCoverOutputPath(outputPath, targetDir)
                if (validated == null) {
                    result.error("invalid_arg", "Invalid playlist cover destination path", null)
                } else {
                    launchCoverPicker(validated.absolutePath, result)
                }
            }
            "pickTrackCoverImage" -> {
                val outputPath = call.argument<String>("outputPath")
                val validated = validateCoverOutputPath(outputPath, "track_covers")
                if (validated == null) {
                    result.error("invalid_arg", "Invalid track cover destination path", null)
                } else {
                    launchCoverPicker(validated.absolutePath, result)
                }
            }
            else -> return false
        }
        return true
    }

    fun clear() {
        MainActivityChannelOwnership.failAndClearPendingResult(pendingCoverResult) {
            pendingCoverResult = null
            pendingCoverOutputPath = null
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingPlaylistResult) {
            pendingPlaylistResult = null
        }
    }

    /**
     * Ensures cover output stays strictly within an allowlisted cover directory
     * inside filesDir (CWE-22 path traversal prevention).
     */
    private fun validateCoverOutputPath(rawPath: String?, targetDir: String): File? {
        if (targetDir !in allowedCoverDirs) return null
        val allowedDir = File(activity.applicationContext.filesDir, targetDir)
        return PathSecurity.validateCoverOutputPath(rawPath, allowedDir)
    }

    private fun launchCoverPicker(outputPath: String, result: MethodChannel.Result) {
        if (pendingCoverResult != null) {
            result.error("picker_busy", "Image picker already active", null)
            return
        }
        pendingCoverResult = result
        pendingCoverOutputPath = outputPath
        val pickIntent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                type = "image/*"
            }
        } else {
            Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "image/*"
                addCategory(Intent.CATEGORY_OPENABLE)
            }
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(pickIntent, pickCoverRequestCode)
        } catch (e: Exception) {
            pendingCoverResult = null
            pendingCoverOutputPath = null
            result.error("picker_error", e.message, null)
        }
    }

    private fun launchPlaylistPicker(result: MethodChannel.Result) {
        if (pendingPlaylistResult != null) {
            result.error("picker_busy", null, null)
            return
        }
        pendingPlaylistResult = result
        try {
            // Document providers can give the same playlist extension different MIME types.
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                type = "*/*"
                addCategory(Intent.CATEGORY_OPENABLE)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, pickPlaylistRequestCode)
        } catch (e: Exception) {
            pendingPlaylistResult = null
            result.error("picker_error", e.message, null)
        }
    }

    private fun handlePickedPlaylist(resultCode: Int, uri: Uri?) {
        val callback = pendingPlaylistResult ?: return
        pendingPlaylistResult = null
        if (resultCode != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return
        }
        Thread {
            var errorCode = "playlist_file_read"
            var directory: File? = null
            var file: File? = null
            try {
                val name = activity.contentResolver.query(
                    uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
                )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                val extension = name?.substringAfterLast('.', "")?.lowercase(Locale.ROOT)
                if (name == null || extension !in playlistExtensions ||
                    name.any { it == '/' || it == '\\' || it.isISOControl() }) {
                    activity.runOnUiThread { callback.error("playlist_file_type", null, null) }
                    return@Thread
                }
                val staging = File(activity.cacheDir, "playlist-import-${UUID.randomUUID()}")
                check(staging.mkdir())
                directory = staging
                val target = File(staging, name)
                file = target
                val source = checkNotNull(activity.contentResolver.openInputStream(uri))
                source.use { input ->
                    target.outputStream().use { output ->
                        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                        var total = 0L
                        while (true) {
                            val count = input.read(buffer)
                            if (count == -1) break
                            total += count
                            if (total > maxPlaylistBytes) {
                                errorCode = "playlist_file_size"
                                error("Playlist file exceeds the import size limit")
                            }
                            output.write(buffer, 0, count)
                        }
                    }
                }
                activity.runOnUiThread { callback.success(target.absolutePath) }
            } catch (e: Exception) {
                file?.delete()
                directory?.delete()
                activity.runOnUiThread { callback.error(errorCode, e.message, null) }
            }
        }.start()
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == pickPlaylistRequestCode) {
            handlePickedPlaylist(resultCode, data?.data)
            return
        }
        if (requestCode != pickCoverRequestCode) return

        val callback = pendingCoverResult
        val outPath = pendingCoverOutputPath
        pendingCoverResult = null
        pendingCoverOutputPath = null

        if (callback == null || outPath == null) return
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            callback.success(null)
            return
        }

        Thread {
            try {
                val saved = copyAndResizePickedImage(uri, outPath, maxDimPx = 1024)
                activity.runOnUiThread { callback.success(saved) }
            } catch (e: Exception) {
                activity.runOnUiThread { callback.error("cover_save_failed", e.message, null) }
            }
        }.start()
    }

    private fun readExifOrientation(uri: Uri): Int {
        return try {
            activity.contentResolver.openInputStream(uri)?.use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }
    }

    private fun applyExifOrientation(bitmap: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
            }
            else -> return bitmap
        }
        val transformed = Bitmap.createBitmap(
            bitmap,
            0,
            0,
            bitmap.width,
            bitmap.height,
            matrix,
            true
        )
        if (transformed != bitmap) {
            bitmap.recycle()
        }
        return transformed
    }

    private fun copyAndResizePickedImage(uri: Uri, outputPath: String, maxDimPx: Int): String {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        activity.contentResolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, bounds)
        }
        val outW = bounds.outWidth
        val outH = bounds.outHeight
        if (outW <= 0 || outH <= 0) {
            throw IllegalArgumentException("Selected file is not a valid image")
        }

        val orientation = readExifOrientation(uri)

        var inSampleSize = 1
        while ((outW / inSampleSize) > maxDimPx * 2 || (outH / inSampleSize) > maxDimPx * 2) {
            inSampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            this.inSampleSize = inSampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = activity.contentResolver.openInputStream(uri)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, decodeOpts)
        } ?: throw IllegalStateException("Failed to decode picked image")

        val oriented = applyExifOrientation(decoded, orientation)

        val finalBitmap = if (oriented.width > maxDimPx || oriented.height > maxDimPx) {
            val scale = maxDimPx.toFloat() / maxOf(oriented.width, oriented.height).toFloat()
            val w = (oriented.width * scale).toInt().coerceAtLeast(1)
            val h = (oriented.height * scale).toInt().coerceAtLeast(1)
            val scaled = Bitmap.createScaledBitmap(oriented, w, h, true)
            if (scaled != oriented) oriented.recycle()
            scaled
        } else {
            oriented
        }

        val targetFile = File(outputPath)
        targetFile.parentFile?.mkdirs()
        val tmpFile = File("$outputPath.tmp")
        try {
            FileOutputStream(tmpFile).use { fos ->
                if (!finalBitmap.compress(Bitmap.CompressFormat.JPEG, 92, fos)) {
                    throw IllegalStateException("JPEG compression failed")
                }
            }
            if (targetFile.exists()) targetFile.delete()
            if (!tmpFile.renameTo(targetFile)) {
                tmpFile.copyTo(targetFile, overwrite = true)
                tmpFile.delete()
            }
        } finally {
            finalBitmap.recycle()
            if (tmpFile.exists()) tmpFile.delete()
        }
        return targetFile.absolutePath
    }
}
