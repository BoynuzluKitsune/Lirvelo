package com.lirvelo.app

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Environment
import android.os.storage.StorageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import com.ryanheise.audioservice.AudioServiceActivity
import com.lirvelo.app.widget.LirveloWidgetBase
import com.lirvelo.app.widget.LirveloWidgetBridgePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.UUID

internal class MainActivityChannelOwnership {
    private var activeOwner: Any? = null

    @Synchronized
    fun attach(owner: Any) {
        activeOwner = owner
    }

    @Synchronized
    fun detachIfOwned(owner: Any, clearHandler: () -> Unit): Boolean {
        if (activeOwner !== owner) return false
        activeOwner = null
        clearHandler()
        return true
    }

    companion object {
        val shared = MainActivityChannelOwnership()

        fun failAndClearPendingResult(
            pending: MethodChannel.Result?,
            clear: () -> Unit
        ) {
            clear()
            if (pending != null) {
                try {
                    pending.error("activity_destroyed", null, null)
                } catch (_: Exception) {
                }
            }
        }
    }
}

class MainActivity : AudioServiceActivity() {
    private val channelName = "com.lirvelo.app/library"
    private val audioRequestCode = 7301
    private val notifRequestCode = 7302
    private val pickCoverRequestCode = 7303
    private val pickPlaylistRequestCode = 7304
    private val playlistExtensions = setOf("csv", "m3u", "m3u8", "xspf", "jspf")
    private val maxPlaylistBytes = 10 * 1024 * 1024L

    private var pendingAudioResult: MethodChannel.Result? = null
    private var pendingNotifResult: MethodChannel.Result? = null
    private var pendingCoverResult: MethodChannel.Result? = null
    private var pendingPlaylistResult: MethodChannel.Result? = null
    private var pendingCoverOutputPath: String? = null
    private val allowedCoverDirs = setOf("playlist_covers", "track_covers")
    private val pendingScanStore = PendingScanCommitStore()
    private var libraryChannel: MethodChannel? = null
    private val channelOwnerToken = Any()

    private val audioPermission: String
        get() = if (Build.VERSION.SDK_INT >= 33) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Attach the engine-scoped widget bridge so background AudioService playback
        // keeps updating all 5 home-screen widgets even if MainActivity is destroyed.
        LirveloWidgetBridgePlugin.ensureAttached(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        libraryChannel = channel
        MainActivityChannelOwnership.shared.attach(channelOwnerToken)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "pickPlaylistFile" -> launchPlaylistPicker(result)
                "permissionStatus" -> result.success(permissionStatus())
                "requestAudioPermission" -> requestAudioPermission(result)
                "notificationPermissionStatus" -> result.success(notificationPermissionStatus())
                "requestNotificationPermission" -> requestNotificationPermission(result)
                "openAppSettings" -> {
                    startActivity(
                        Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        )
                    )
                    result.success(null)
                }
                "getDeviceDiagnostics" -> {
                    val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
                    val model = Build.MODEL?.trim().orEmpty()
                    val deviceModel = if (model.startsWith(manufacturer, ignoreCase = true)) {
                        model
                    } else {
                        "$manufacturer $model".trim()
                    }
                    result.success(
                        mapOf(
                            "androidVersion" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
                            "deviceModel" to deviceModel
                        )
                    )
                }
                "openExternalUrl" -> {
                    val rawUrl = call.argument<String>("url")
                    if (!isAllowedExternalUrl(rawUrl)) {
                        result.error("invalid_url", "URL is not in Lirvelo's HTTPS allowlist", null)
                    } else {
                        try {
                            val viewIntent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUrl)).apply {
                                addCategory(Intent.CATEGORY_BROWSABLE)
                            }
                            startActivity(viewIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("open_url_failed", e.message, null)
                        }
                    }
                }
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
                "queryAudio" -> {
                    val scanTiming = call.argument<Boolean>("scanTiming") == true
                    val forceFull = call.argument<Boolean>("forceFull") == true
                    val excludedSig = call.argument<String>("excludedFoldersSignature") ?: ""
                    Thread {
                        try {
                            val start = if (scanTiming) System.nanoTime() else 0L
                            val snapshot = queryAudioFiles(
                                forceFull = forceFull,
                                excludedFoldersSignature = excludedSig
                            )
                            val timedSnapshot = if (scanTiming) {
                                val elapsedUs = (System.nanoTime() - start) / 1000
                                android.util.Log.i(
                                    "Lirvelo",
                                    "scan_timing media_store_enumeration_us=$elapsedUs mode=${snapshot["scanMode"]}"
                                )
                                snapshot + ("nativeQueryUs" to elapsedUs)
                            } else snapshot
                            runOnUiThread { result.success(timedSnapshot) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("query_failed", e.message, null) }
                        }
                    }.start()
                }
                "commitScan" -> {
                    val scanId = call.argument<String>("scanId")
                    val toCommit = pendingScanStore.commit(scanId)
                    if (toCommit != null) {
                        MediaStoreIncrementalScanner.saveState(this, toCommit)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "discardScan" -> {
                    val scanId = call.argument<String>("scanId")
                    result.success(pendingScanStore.discard(scanId))
                }
                else -> result.notImplemented()
            }
        }

        handleWidgetIntent(intent)
    }

    private fun cleanupActivityResources() {
        val channel = libraryChannel
        libraryChannel = null
        MainActivityChannelOwnership.shared.detachIfOwned(channelOwnerToken) {
            channel?.setMethodCallHandler(null)
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingAudioResult) {
            pendingAudioResult = null
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingNotifResult) {
            pendingNotifResult = null
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingCoverResult) {
            pendingCoverResult = null
            pendingCoverOutputPath = null
        }
        MainActivityChannelOwnership.failAndClearPendingResult(pendingPlaylistResult) {
            pendingPlaylistResult = null
        }
        pendingScanStore.clearAll()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        cleanupActivityResources()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        cleanupActivityResources()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleWidgetIntent(intent)
    }

    private fun handleWidgetIntent(intent: Intent?) {
        val safeIntent = intent ?: return
        val rawAction = safeIntent.getStringExtra(LirveloWidgetBase.EXTRA_WIDGET_ACTION)
            ?: safeIntent.action
        val action = rawAction?.takeIf { LirveloWidgetBase.isAllowedWidgetAction(it) } ?: return

        val payload = LirveloWidgetBase.buildValidatedActionPayload(action, safeIntent)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_WIDGET_ACTION)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_QUEUE_INDEX)
        safeIntent.removeExtra(LirveloWidgetBase.EXTRA_PLAYLIST_ID)
        if (payload == null) return

        if (!LirveloWidgetBridgePlugin.tryDispatchLive(payload)) {
            LirveloWidgetBridgePlugin.queuePendingAction(payload)
        }
    }

    /**
     * Restricts external browser launches strictly to Lirvelo's HTTPS GitHub repository
     * and optional developer support links.
     */
    private fun isAllowedExternalUrl(rawUrl: String?): Boolean {
        if (rawUrl.isNullOrBlank() || rawUrl.length > 4096) return false
        if (rawUrl.any { it == '\u0000' || it == '\r' || it == '\n' }) return false
        val uri = try {
            Uri.parse(rawUrl)
        } catch (_: Exception) {
            return false
        }
        val scheme = uri.scheme?.lowercase() ?: return false
        val host = uri.host?.lowercase() ?: return false
        val path = uri.path ?: return false
        if (scheme != "https" || !uri.userInfo.isNullOrEmpty() || path.contains("..")) return false
        return when (host) {
            "github.com" ->
                path == "/BoynuzluKitsune/Lirvelo" ||
                    path == "/BoynuzluKitsune/Lirvelo/" ||
                    path.startsWith("/BoynuzluKitsune/Lirvelo/") ||
                    path == "/sponsors/BoynuzluKitsune" ||
                    path == "/sponsors/BoynuzluKitsune/"
            "buymeacoffee.com" ->
                path == "/kitsunerei" || path == "/kitsunerei/"
            else -> false
        }
    }

    /**
     * Ensures cover output stays strictly within an allowlisted cover directory
     * inside filesDir (CWE-22 path traversal prevention).
     */
    private fun validateCoverOutputPath(rawPath: String?, targetDir: String): File? {
        if (targetDir !in allowedCoverDirs) return null
        val allowedDir = File(applicationContext.filesDir, targetDir)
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
            startActivityForResult(pickIntent, pickCoverRequestCode)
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
            startActivityForResult(intent, pickPlaylistRequestCode)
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
                val name = contentResolver.query(
                    uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null
                )?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
                val extension = name?.substringAfterLast('.', "")?.lowercase(Locale.ROOT)
                if (name == null || extension !in playlistExtensions ||
                    name.any { it == '/' || it == '\\' || it.isISOControl() }) {
                    runOnUiThread { callback.error("playlist_file_type", null, null) }
                    return@Thread
                }
                val staging = File(cacheDir, "playlist-import-${UUID.randomUUID()}")
                check(staging.mkdir())
                directory = staging
                val target = File(staging, name)
                file = target
                val source = checkNotNull(contentResolver.openInputStream(uri))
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
                runOnUiThread { callback.success(target.absolutePath) }
            } catch (e: Exception) {
                file?.delete()
                directory?.delete()
                runOnUiThread { callback.error(errorCode, e.message, null) }
            }
        }.start()
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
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
                runOnUiThread { callback.success(saved) }
            } catch (e: Exception) {
                runOnUiThread { callback.error("cover_save_failed", e.message, null) }
            }
        }.start()
    }

    private fun readExifOrientation(uri: Uri): Int {
        return try {
            contentResolver.openInputStream(uri)?.use { stream ->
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
        contentResolver.openInputStream(uri)?.use { stream ->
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
        val decoded = contentResolver.openInputStream(uri)?.use { stream ->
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

    private fun permissionStatus(): String {
        if (ContextCompat.checkSelfPermission(this, audioPermission) == PackageManager.PERMISSION_GRANTED) return "granted"
        val requested = getPreferences(MODE_PRIVATE).getBoolean("audio_permission_requested", false)
        return if (requested && !shouldShowRequestPermissionRationale(audioPermission)) "permanentlyDenied" else "denied"
    }

    private fun notificationPermissionStatus(): String {
        if (Build.VERSION.SDK_INT < 33) return "granted"
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return "granted"
        val requested = getPreferences(MODE_PRIVATE).getBoolean("notif_permission_requested", false)
        return if (requested && !shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)) "permanentlyDenied" else "denied"
    }

    private fun requestAudioPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, audioPermission) == PackageManager.PERMISSION_GRANTED) {
            result.success("granted")
            return
        }
        if (pendingAudioResult != null) {
            result.error("permission_busy", "Audio permission request already in progress", null)
            return
        }
        pendingAudioResult = result
        getPreferences(MODE_PRIVATE).edit().putBoolean("audio_permission_requested", true).apply()
        requestPermissions(arrayOf(audioPermission), audioRequestCode)
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success("granted")
            return
        }
        if (pendingNotifResult != null) {
            result.error("permission_busy", "Notification permission request already in progress", null)
            return
        }
        pendingNotifResult = result
        getPreferences(MODE_PRIVATE).edit().putBoolean("notif_permission_requested", true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), notifRequestCode)
    }

    @Suppress("OVERRIDE_DEPRECATION")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        @Suppress("DEPRECATION")
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == audioRequestCode) {
            pendingAudioResult?.success(permissionStatus())
            pendingAudioResult = null
        } else if (requestCode == notifRequestCode) {
            pendingNotifResult?.success(notificationPermissionStatus())
            pendingNotifResult = null
        }
    }

    private val supportedAudioExtensions = setOf(
        "mp3", "flac", "m4a", "aac", "ogg", "opus", "wav", "aiff", "wv"
    )

    @Suppress("DEPRECATION")
    private fun queryAudioFiles(
        forceFull: Boolean = false,
        excludedFoldersSignature: String = ""
    ): Map<String, Any> {
        val seenPaths = LinkedHashSet<String>()
        val files = mutableListOf<Map<String, Any>>()
        val fullEntries = LinkedHashMap<Long, MediaStoreTrackEntry>()
        val completedVolumes = linkedMapOf<String, Boolean>()
        val primaryScope = Environment.getExternalStorageDirectory().absolutePath
        val hasPermission = {
            ContextCompat.checkSelfPermission(this, audioPermission) == PackageManager.PERMISSION_GRANTED
        }

        val idCol = MediaStore.Audio.Media._ID
        val dataCol = MediaStore.Audio.Media.DATA
        val projection = arrayOf(idCol, dataCol, MediaStore.Audio.Media.DATE_MODIFIED)
        val selection = "COALESCE(${MediaStore.Audio.Media.IS_RINGTONE}, 0) = 0 AND COALESCE(${MediaStore.Audio.Media.IS_ALARM}, 0) = 0 AND COALESCE(${MediaStore.Audio.Media.IS_NOTIFICATION}, 0) = 0"

        fun isMounted(scope: String): Boolean = try {
            val state = Environment.getExternalStorageState(File(scope))
            state == Environment.MEDIA_MOUNTED || state == Environment.MEDIA_MOUNTED_READ_ONLY
        } catch (_: Exception) {
            false
        }

        val perVolumeUris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val storage = getSystemService(StorageManager::class.java)
                MediaStore.getExternalVolumeNames(this).associateWith { name ->
                    if (name == MediaStore.VOLUME_EXTERNAL_PRIMARY) {
                        primaryScope
                    } else {
                        storage?.storageVolumes?.firstNotNullOfOrNull { volume ->
                            volume.uuid?.takeIf { it.equals(name, ignoreCase = true) }
                        }?.let { "/storage/$it" }
                    }
                }
            } catch (_: Exception) {
                emptyMap()
            }
        } else {
            emptyMap()
        }

        val currentVolumes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && perVolumeUris.isNotEmpty()) {
            try {
                val collected = linkedMapOf<String, MediaStoreVolumeState>()
                var allValid = true
                for (name in perVolumeUris.keys) {
                    val version = MediaStore.getVersion(this, name)
                    val generation = MediaStore.getGeneration(this, name)
                    if (version.isBlank() || generation <= 0L) {
                        allValid = false
                        break
                    }
                    collected[name] = MediaStoreVolumeState(
                        volumeName = name,
                        version = version,
                        generation = generation
                    )
                }
                if (allValid) collected else emptyMap()
            } catch (_: Exception) {
                emptyMap()
            }
        } else {
            emptyMap()
        }
        val currentGeneration = currentVolumes.values.maxOfOrNull { it.generation } ?: -1L

        val savedState = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            MediaStoreIncrementalScanner.loadState(this)
        } else {
            null
        }
        val scanDecision = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = Build.VERSION.SDK_INT,
            currentVolumes = currentVolumes,
            savedState = savedState,
            excludedSignature = excludedFoldersSignature,
            forceFull = forceFull
        )

        if (scanDecision.useIncremental &&
            savedState != null &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            perVolumeUris.isNotEmpty() &&
            perVolumeUris.values.none { it == null } &&
            currentVolumes.keys == perVolumeUris.keys
        ) {
            val currentIds = HashSet<Long>(savedState.entries.size + 64)
            val changedEntries = mutableListOf<MediaStoreTrackEntry>()
            val incCompletedVolumes = linkedMapOf<String, Boolean>()
            var incrementalOk = hasPermission()

            for ((name, scope) in perVolumeUris) {
                if (!incrementalOk || scope == null || !isMounted(scope)) {
                    incrementalOk = false
                    break
                }
                val curVol = currentVolumes[name]
                val savedVol = savedState.volumes[name]
                if (curVol == null || savedVol == null) {
                    incrementalOk = false
                    break
                }
                val volUri = MediaStore.Audio.Media.getContentUri(name)
                val idsOk = try {
                    contentResolver.query(volUri, arrayOf(idCol), selection, null, null)?.use { c ->
                        val col = c.getColumnIndexOrThrow(idCol)
                        var readRows = 0
                        while (c.moveToNext()) {
                            readRows++
                            currentIds += c.getLong(col)
                        }
                        readRows == c.count
                    } ?: false
                } catch (_: Exception) {
                    false
                }

                var deltaOk = true
                if (idsOk && curVol.generation > savedVol.generation) {
                    val deltaSelection = "$selection AND ${MediaStore.MediaColumns.GENERATION_MODIFIED} > ?"
                    val deltaArgs = arrayOf(savedVol.generation.toString())
                    deltaOk = try {
                        contentResolver.query(volUri, projection, deltaSelection, deltaArgs, null)?.use { c ->
                            val iCol = c.getColumnIndexOrThrow(idCol)
                            val pCol = c.getColumnIndexOrThrow(dataCol)
                            val mCol = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
                            while (c.moveToNext()) {
                                val id = c.getLong(iCol)
                                val path = c.getString(pCol)?.takeIf(String::isNotBlank) ?: continue
                                changedEntries += MediaStoreTrackEntry(
                                    id = id,
                                    path = path,
                                    fileModified = c.getLong(mCol)
                                )
                            }
                            true
                        } ?: false
                    } catch (_: Exception) {
                        false
                    }
                }

                val volCompleted = idsOk && deltaOk && isMounted(scope) && hasPermission()
                incCompletedVolumes[scope] = volCompleted
                if (!volCompleted) {
                    incrementalOk = false
                    break
                }
            }

            if (incrementalOk) {
                val reconciled = MediaStoreIncrementalScanner.reconcileIncrementalScan(
                    savedEntries = savedState.entries,
                    changedEntries = changedEntries,
                    currentMediaStoreIds = currentIds,
                    currentVolumes = currentVolumes,
                    savedVolumes = savedState.volumes
                )
                if (reconciled != null) {
                    val scanId = pendingScanStore.stage(
                        MediaStoreScanState(
                            schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
                            volumes = currentVolumes,
                            excludedSignature = excludedFoldersSignature,
                            entries = reconciled.entries
                        )
                    )
                    val volumePayload = incCompletedVolumes.map { (scope, completed) ->
                        mapOf("scope" to scope, "completed" to completed)
                    }
                    if (reconciled.mode == MediaStoreScanMode.INCREMENTAL_NOOP) {
                        return mapOf(
                            "files" to emptyList<Map<String, Any>>(),
                            "volumes" to volumePayload,
                            "permissionGranted" to true,
                            "incrementalNoop" to true,
                            "scanMode" to "incremental_noop",
                            "generation" to currentGeneration,
                            "scanId" to scanId,
                        )
                    }
                    val mergedFiles = reconciled.entries.values.map { entry ->
                        mapOf("path" to entry.path, "fileModified" to entry.fileModified)
                    }
                    return mapOf(
                        "files" to mergedFiles,
                        "volumes" to volumePayload,
                        "permissionGranted" to true,
                        "incrementalNoop" to false,
                        "scanMode" to "incremental_delta",
                        "changedCount" to reconciled.changedCount,
                        "deletedCount" to reconciled.deletedPaths.size,
                        "generation" to currentGeneration,
                        "scanId" to scanId,
                    )
                }
            }
        }

        fun queryVolume(uri: Uri, filter: String?, scope: String? = null): Boolean {
            if (!hasPermission()) return false
            return try {
                val cursor = contentResolver.query(
                    uri, projection, filter, null,
                    filter?.let { "${MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC" },
                ) ?: return false
                cursor.use {
                    val idColumn = it.getColumnIndexOrThrow(idCol)
                    val pathColumn = it.getColumnIndexOrThrow(dataCol)
                    val modifiedColumn = it.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_MODIFIED)
                    val expectedRows = it.count
                    var readRows = 0
                    var complete = true
                    while (it.moveToNext()) {
                        readRows++
                        val id = it.getLong(idColumn)
                        val path = it.getString(pathColumn)?.takeIf(String::isNotBlank)
                        if (path == null) {
                            complete = false
                        } else {
                            if (scope != null && !path.startsWith("$scope/")) complete = false
                            val modified = it.getLong(modifiedColumn)
                            if (seenPaths.add(path)) {
                                files += mapOf("path" to path, "fileModified" to modified)
                            }
                            fullEntries[id] = MediaStoreTrackEntry(
                                id = id,
                                path = path,
                                fileModified = modified
                            )
                        }
                    }
                    complete && readRows == expectedRows && hasPermission()
                }
            } catch (_: Exception) {
                false
            }
        }

        completedVolumes[primaryScope] = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            for ((name, scope) in perVolumeUris) {
                val mounted = scope != null && isMounted(scope)
                val completed = queryVolume(MediaStore.Audio.Media.getContentUri(name), selection, scope)
                if (scope != null) completedVolumes[scope] = mounted && completed && isMounted(scope)
            }
        }
        var usedFallback = false
        if (perVolumeUris.isEmpty() || completedVolumes.values.any { !it } || perVolumeUris.values.any { it == null }) {
            // Aggregate/fallback results can add files but cannot certify a physical volume.
            usedFallback = true
            val external = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
            if (!queryVolume(external, selection)) queryVolume(external, null)
        }

        if (files.isEmpty() && hasPermission()) {
            usedFallback = true
            completedVolumes.replaceAll { _, _ -> false }
            val fallbackDirs = listOf(
                android.os.Environment.getExternalStoragePublicDirectory(android.os.Environment.DIRECTORY_MUSIC),
                android.os.Environment.getExternalStoragePublicDirectory(android.os.Environment.DIRECTORY_DOWNLOADS),
                File("/storage/emulated/0/Music"),
                File("/storage/emulated/0/Download")
            ).distinctBy { it.absolutePath }

            for (dir in fallbackDirs) {
                if (!dir.exists() || !dir.isDirectory || !dir.canRead()) continue
                collectAudioFilesRecursively(dir, seenPaths, files, depth = 0)
            }
        }

        val permissionGranted = hasPermission()
        var stagedScanId: String? = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            if (permissionGranted &&
                !usedFallback &&
                completedVolumes.isNotEmpty() &&
                completedVolumes.values.all { it } &&
                currentVolumes.isNotEmpty() &&
                perVolumeUris.keys == currentVolumes.keys
            ) {
                stagedScanId = pendingScanStore.stage(
                    MediaStoreScanState(
                        schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
                        volumes = currentVolumes,
                        excludedSignature = excludedFoldersSignature,
                        entries = fullEntries
                    )
                )
            } else {
                pendingScanStore.clearAll()
                MediaStoreIncrementalScanner.clearState(this)
            }
        }
        val resultMap = mutableMapOf<String, Any>(
            "files" to files,
            "volumes" to completedVolumes.map { (scope, completed) ->
                mapOf("scope" to scope, "completed" to (completed && permissionGranted))
            },
            "permissionGranted" to permissionGranted,
            "incrementalNoop" to false,
            "scanMode" to "full",
            "generation" to currentGeneration,
        )
        if (stagedScanId != null) {
            resultMap["scanId"] = stagedScanId
        }
        return resultMap
    }

    private fun collectAudioFilesRecursively(
        dir: File,
        seenPaths: MutableSet<String>,
        out: MutableList<Map<String, Any>>,
        depth: Int
    ) {
        if (depth > 6) return
        val children = dir.listFiles() ?: return
        for (child in children) {
            if (child.name.startsWith(".")) continue
            if (child.isDirectory) {
                collectAudioFilesRecursively(child, seenPaths, out, depth + 1)
            } else if (child.isFile) {
                val ext = child.extension.lowercase()
                if (ext in supportedAudioExtensions && seenPaths.add(child.absolutePath)) {
                    out += mapOf(
                        "path" to child.absolutePath,
                        "fileModified" to (child.lastModified() / 1000L)
                    )
                }
            }
        }
    }
}
