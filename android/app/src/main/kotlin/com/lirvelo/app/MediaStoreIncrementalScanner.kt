package com.lirvelo.app

import android.content.Context
import java.io.File
import java.util.UUID

data class MediaStoreTrackEntry(
    val id: Long,
    val path: String,
    val fileModified: Long
)

data class MediaStoreVolumeState(
    val volumeName: String,
    val version: String,
    val generation: Long
)

data class MediaStoreScanState(
    val schemaVersion: Int,
    val volumes: Map<String, MediaStoreVolumeState>,
    val excludedSignature: String,
    val entries: Map<Long, MediaStoreTrackEntry>
)

enum class MediaStoreScanMode {
    FULL,
    INCREMENTAL_DELTA,
    INCREMENTAL_NOOP
}

data class MediaStoreScanDecision(
    val useIncremental: Boolean,
    val fallbackReason: String? = null
)

data class MediaStoreIncrementalResult(
    val mode: MediaStoreScanMode,
    val entries: LinkedHashMap<Long, MediaStoreTrackEntry>,
    val changedCount: Int,
    val deletedPaths: List<String>,
    val volumes: Map<String, MediaStoreVolumeState>,
    val fallbackReason: String? = null
)

class PendingScanCommitStore {
    private var activeScanId: String? = null
    private var pendingState: MediaStoreScanState? = null

    @Synchronized
    fun stage(
        state: MediaStoreScanState,
        scanId: String = UUID.randomUUID().toString()
    ): String {
        activeScanId = scanId
        pendingState = state
        return scanId
    }

    @Synchronized
    fun commit(scanId: String?): MediaStoreScanState? {
        if (scanId.isNullOrBlank() || scanId != activeScanId) return null
        val state = pendingState
        activeScanId = null
        pendingState = null
        return state
    }

    @Synchronized
    fun discard(scanId: String?): Boolean {
        if (scanId.isNullOrBlank() || scanId != activeScanId) return false
        activeScanId = null
        pendingState = null
        return true
    }

    @Synchronized
    fun clearAll() {
        activeScanId = null
        pendingState = null
    }
}

object MediaStoreIncrementalScanner {
    const val CURRENT_SCHEMA_VERSION = 2
    private const val PREFS_NAME = "lirvelo_mediastore_scan_v1"
    private const val KEY_SCHEMA_VERSION = "schema_version"
    private const val KEY_VOLUMES = "volumes_v2"
    private const val KEY_EXCLUDED_SIG = "excluded_signature"
    private const val SNAPSHOT_FILE_NAME = "mediastore_entries_v1.tsv"

    fun decideScanMode(
        sdkInt: Int,
        currentVolumes: Map<String, MediaStoreVolumeState>,
        savedState: MediaStoreScanState?,
        excludedSignature: String,
        forceFull: Boolean
    ): MediaStoreScanDecision {
        if (sdkInt < 30) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "sdk_below_30")
        }
        if (forceFull) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "force_full")
        }
        if (savedState == null) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "no_saved_state")
        }
        if (savedState.schemaVersion != CURRENT_SCHEMA_VERSION) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "schema_mismatch")
        }
        if (savedState.excludedSignature != excludedSignature) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "excluded_changed")
        }
        if (currentVolumes.isEmpty() || savedState.volumes.isEmpty()) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "no_volumes")
        }
        if (currentVolumes.keys != savedState.volumes.keys) {
            return MediaStoreScanDecision(useIncremental = false, fallbackReason = "volumes_changed")
        }
        for ((volName, curVol) in currentVolumes) {
            val savedVol = savedState.volumes[volName]
            if (curVol.version.isBlank() ||
                savedVol == null ||
                savedVol.version.isBlank() ||
                curVol.version != savedVol.version
            ) {
                return MediaStoreScanDecision(useIncremental = false, fallbackReason = "version_changed")
            }
            if (curVol.generation <= 0L || savedVol.generation <= 0L) {
                return MediaStoreScanDecision(useIncremental = false, fallbackReason = "invalid_generation")
            }
            if (curVol.generation < savedVol.generation) {
                return MediaStoreScanDecision(useIncremental = false, fallbackReason = "generation_reset")
            }
        }
        return MediaStoreScanDecision(useIncremental = true)
    }

    /**
     * Reconciles [savedEntries] with [changedEntries] (queried via `GENERATION_MODIFIED > savedVolumeGeneration`)
     * and [currentMediaStoreIds] (lightweight `_ID`-only query for deleted-file detection).
     * Returns `null` if [currentMediaStoreIds] contains an ID missing from both [savedEntries] and
     * [changedEntries] (ID drift requiring a clean full-scan fallback).
     */
    fun reconcileIncrementalScan(
        savedEntries: Map<Long, MediaStoreTrackEntry>,
        changedEntries: List<MediaStoreTrackEntry>,
        currentMediaStoreIds: Set<Long>,
        currentVolumes: Map<String, MediaStoreVolumeState>,
        savedVolumes: Map<String, MediaStoreVolumeState>
    ): MediaStoreIncrementalResult? {
        val deletedPaths = mutableListOf<String>()
        val merged = LinkedHashMap<Long, MediaStoreTrackEntry>(savedEntries.size + changedEntries.size)

        for ((id, entry) in savedEntries) {
            if (id in currentMediaStoreIds) {
                merged[id] = entry
            } else {
                deletedPaths += entry.path
            }
        }

        var changedCount = 0
        for (entry in changedEntries) {
            if (entry.id in currentMediaStoreIds) {
                merged[entry.id] = entry
                changedCount++
            }
        }

        for (id in currentMediaStoreIds) {
            if (id !in merged) {
                return null
            }
        }

        val anyGenerationChanged = currentVolumes.any { (name, cur) ->
            savedVolumes[name]?.generation != cur.generation
        }
        val isNoop = changedCount == 0 && deletedPaths.isEmpty() && !anyGenerationChanged
        return MediaStoreIncrementalResult(
            mode = if (isNoop) MediaStoreScanMode.INCREMENTAL_NOOP else MediaStoreScanMode.INCREMENTAL_DELTA,
            entries = merged,
            changedCount = changedCount,
            deletedPaths = deletedPaths,
            volumes = currentVolumes
        )
    }

    fun encodeVolumes(volumes: Map<String, MediaStoreVolumeState>): String {
        val sb = StringBuilder(volumes.size * 48)
        for (vol in volumes.values) {
            val safeName = vol.volumeName.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
            val safeVersion = vol.version.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
            sb.append(safeName)
                .append('\t')
                .append(vol.generation)
                .append('\t')
                .append(safeVersion)
                .append('\n')
        }
        return sb.toString()
    }

    fun decodeVolumes(raw: String): LinkedHashMap<String, MediaStoreVolumeState>? {
        if (raw.isBlank()) return null
        val volumes = LinkedHashMap<String, MediaStoreVolumeState>()
        for (line in raw.lineSequence()) {
            if (line.isEmpty()) continue
            val firstTab = line.indexOf('\t')
            if (firstTab <= 0) return null
            val secondTab = line.indexOf('\t', firstTab + 1)
            if (secondTab <= firstTab + 1) return null
            val name = line.substring(0, firstTab)
            val generation = line.substring(firstTab + 1, secondTab).toLongOrNull() ?: return null
            val version = line.substring(secondTab + 1)
            if (name.isBlank() || version.isBlank() || generation <= 0L) return null
            volumes[name] = MediaStoreVolumeState(
                volumeName = name,
                version = version,
                generation = generation
            )
        }
        return if (volumes.isEmpty()) null else volumes
    }

    fun encodeSnapshot(entries: Map<Long, MediaStoreTrackEntry>): String {
        val sb = StringBuilder(entries.size * 64)
        for (entry in entries.values) {
            val safePath = entry.path.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
            sb.append(entry.id)
                .append('\t')
                .append(entry.fileModified)
                .append('\t')
                .append(safePath)
                .append('\n')
        }
        return sb.toString()
    }

    fun decodeSnapshot(raw: String): LinkedHashMap<Long, MediaStoreTrackEntry>? {
        if (raw.isEmpty()) return LinkedHashMap()
        val entries = LinkedHashMap<Long, MediaStoreTrackEntry>()
        for (line in raw.lineSequence()) {
            if (line.isEmpty()) continue
            val firstTab = line.indexOf('\t')
            if (firstTab <= 0) return null
            val secondTab = line.indexOf('\t', firstTab + 1)
            if (secondTab <= firstTab + 1) return null
            val id = line.substring(0, firstTab).toLongOrNull() ?: return null
            val modified = line.substring(firstTab + 1, secondTab).toLongOrNull() ?: return null
            val path = line.substring(secondTab + 1)
            if (path.isBlank()) return null
            entries[id] = MediaStoreTrackEntry(id = id, path = path, fileModified = modified)
        }
        return entries
    }

    fun loadState(context: Context): MediaStoreScanState? {
        return try {
            val appCtx = context.applicationContext
            val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val schema = prefs.getInt(KEY_SCHEMA_VERSION, -1)
            if (schema != CURRENT_SCHEMA_VERSION) return null
            val rawVolumes = prefs.getString(KEY_VOLUMES, null) ?: return null
            val volumes = decodeVolumes(rawVolumes) ?: return null
            val excludedSig = prefs.getString(KEY_EXCLUDED_SIG, null) ?: return null
            val file = File(appCtx.noBackupFilesDir, SNAPSHOT_FILE_NAME)
            if (!file.isFile) return null
            val entries = decodeSnapshot(file.readText(Charsets.UTF_8)) ?: return null
            MediaStoreScanState(
                schemaVersion = schema,
                volumes = volumes,
                excludedSignature = excludedSig,
                entries = entries
            )
        } catch (_: Exception) {
            null
        }
    }

    fun saveState(context: Context, state: MediaStoreScanState) {
        try {
            val appCtx = context.applicationContext
            val dir = appCtx.noBackupFilesDir
            if (!dir.exists()) dir.mkdirs()
            val target = File(dir, SNAPSHOT_FILE_NAME)
            val tmp = File(dir, "$SNAPSHOT_FILE_NAME.tmp")
            tmp.writeText(encodeSnapshot(state.entries), Charsets.UTF_8)
            if (target.exists()) target.delete()
            if (!tmp.renameTo(target)) {
                tmp.copyTo(target, overwrite = true)
                tmp.delete()
            }
            appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putInt(KEY_SCHEMA_VERSION, state.schemaVersion)
                .putString(KEY_VOLUMES, encodeVolumes(state.volumes))
                .putString(KEY_EXCLUDED_SIG, state.excludedSignature)
                .apply()
        } catch (_: Exception) {
            // Non-fatal: next scan falls back to full scan.
        }
    }

    fun clearState(context: Context) {
        try {
            val appCtx = context.applicationContext
            appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit().clear().apply()
            val target = File(appCtx.noBackupFilesDir, SNAPSHOT_FILE_NAME)
            if (target.exists()) target.delete()
        } catch (_: Exception) {
        }
    }
}
