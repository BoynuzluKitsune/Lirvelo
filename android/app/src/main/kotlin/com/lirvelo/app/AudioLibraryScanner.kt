package com.lirvelo.app

import android.app.Activity
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

internal class AudioLibraryScanner(private val activity: Activity, private val audioPermission: String) {
    private companion object { val io = java.util.concurrent.Executors.newSingleThreadExecutor() }
    private val pendingScanStore = PendingScanCommitStore()
    private val supportedAudioExtensions = setOf(
        "mp3", "flac", "m4a", "aac", "ogg", "opus", "wav", "aiff", "wv"
    )

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "queryAudio" -> {
                val scanTiming = call.argument<Boolean>("scanTiming") == true
                val forceFull = call.argument<Boolean>("forceFull") == true
                val excludedSig = call.argument<String>("excludedFoldersSignature") ?: ""
                io.execute {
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
                        activity.runOnUiThread { result.success(timedSnapshot) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("query_failed", e.message, null) }
                    }
                }
            }
            "commitScan" -> {
                val scanId = call.argument<String>("scanId")
                val toCommit = pendingScanStore.commit(scanId)
                if (toCommit != null) {
                    io.execute {
                        val saved = MediaStoreIncrementalScanner.saveState(activity, toCommit)
                        activity.runOnUiThread { result.success(saved) }
                    }
                } else {
                    result.success(false)
                }
            }
            "discardScan" -> {
                val scanId = call.argument<String>("scanId")
                result.success(pendingScanStore.discard(scanId))
            }
            else -> return false
        }
        return true
    }

    fun clear() {
        pendingScanStore.clearAll()
    }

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
            ContextCompat.checkSelfPermission(activity, audioPermission) == PackageManager.PERMISSION_GRANTED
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
                val storage = activity.getSystemService(StorageManager::class.java)
                MediaStore.getExternalVolumeNames(activity).associateWith { name ->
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
                    val version = MediaStore.getVersion(activity, name)
                    val generation = MediaStore.getGeneration(activity, name)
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
            MediaStoreIncrementalScanner.loadState(activity)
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
                    activity.contentResolver.query(volUri, arrayOf(idCol), selection, null, null)?.use { c ->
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
                        activity.contentResolver.query(volUri, projection, deltaSelection, deltaArgs, null)?.use { c ->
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
                        )
                    }
                    val scanId = pendingScanStore.stage(
                        MediaStoreScanState(
                            schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
                            volumes = currentVolumes,
                            excludedSignature = excludedFoldersSignature,
                            entries = reconciled.entries
                        )
                    )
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
                val cursor = activity.contentResolver.query(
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
                // Keep the last committed snapshot until a valid replacement exists.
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
