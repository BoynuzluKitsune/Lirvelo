package com.lirvelo.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaStoreIncrementalScannerTest {
    @Test
    fun failedWriteDiscardsPartialSnapshot() {
        var committed = "previous"
        var staging = ""
        val saved = MediaStoreIncrementalScanner.commitSnapshot(
            write = {
                staging = "partial"
                throw java.io.IOException("disk full")
            },
            finish = { committed = staging },
            rollback = { staging = "" }
        )
        assertFalse(saved)
        assertEquals("previous", committed)
        assertEquals("", staging)
    }

    private val primaryVol = MediaStoreVolumeState(
        volumeName = "external_primary",
        version = "v100",
        generation = 120L
    )

    @Test
    fun decideScanModeFallsBackToFullOnApiBelow30ForceFullVersionOrVolumeChange() {
        val savedVolumes = mapOf("external_primary" to primaryVol)
        val saved = MediaStoreScanState(
            schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
            volumes = savedVolumes,
            excludedSignature = "/storage/emulated/0/Alarms",
            entries = mapOf(1L to MediaStoreTrackEntry(1L, "/storage/emulated/0/Music/a.flac", 100L))
        )
        val currentSame = mapOf(
            "external_primary" to primaryVol.copy(generation = 125L)
        )

        val below30 = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 29,
            currentVolumes = currentSame,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(below30.useIncremental)
        assertEquals("sdk_below_30", below30.fallbackReason)

        val forced = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = currentSame,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = true
        )
        assertFalse(forced.useIncremental)
        assertEquals("force_full", forced.fallbackReason)

        val excludedChanged = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = currentSame,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Podcasts",
            forceFull = false
        )
        assertFalse(excludedChanged.useIncremental)
        assertEquals("excluded_changed", excludedChanged.fallbackReason)

        val genReset = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = mapOf("external_primary" to primaryVol.copy(generation = 50L)),
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(genReset.useIncremental)
        assertEquals("generation_reset", genReset.fallbackReason)

        val versionChanged = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = mapOf("external_primary" to primaryVol.copy(version = "v101", generation = 125L)),
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(versionChanged.useIncremental)
        assertEquals("version_changed", versionChanged.fallbackReason)

        val volumesChanged = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = mapOf(
                "external_primary" to primaryVol.copy(generation = 125L),
                "1234-5678" to MediaStoreVolumeState("1234-5678", "sd1", 10L)
            ),
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(volumesChanged.useIncremental)
        assertEquals("volumes_changed", volumesChanged.fallbackReason)

        val schemaMismatch = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = currentSame,
            savedState = saved.copy(schemaVersion = 1),
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(schemaMismatch.useIncremental)
        assertEquals("schema_mismatch", schemaMismatch.fallbackReason)

        val eligible = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentVolumes = currentSame,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertTrue(eligible.useIncremental)
        assertNull(eligible.fallbackReason)
    }

    @Test
    fun reconcileIncrementalScanDetectsNoopDeltaDeletedFilesAndIdDrift() {
        val saved = mapOf(
            1L to MediaStoreTrackEntry(1L, "/storage/emulated/0/Music/1.flac", 100L),
            2L to MediaStoreTrackEntry(2L, "/storage/emulated/0/Music/2.flac", 200L),
            3L to MediaStoreTrackEntry(3L, "/storage/emulated/0/Music/deleted.flac", 300L)
        )
        val savedVols = mapOf("external_primary" to MediaStoreVolumeState("external_primary", "v1", 500L))
        val deltaVols = mapOf("external_primary" to MediaStoreVolumeState("external_primary", "v1", 505L))

        // 1. Unchanged generation + identical IDs -> INCREMENTAL_NOOP
        val noop = MediaStoreIncrementalScanner.reconcileIncrementalScan(
            savedEntries = saved,
            changedEntries = emptyList(),
            currentMediaStoreIds = setOf(1L, 2L, 3L),
            currentVolumes = savedVols,
            savedVolumes = savedVols
        )
        assertNotNull(noop)
        assertEquals(MediaStoreScanMode.INCREMENTAL_NOOP, noop!!.mode)
        assertTrue(noop.deletedPaths.isEmpty())
        assertEquals(0, noop.changedCount)

        // 2. Track #3 deleted, track #2 updated, track #4 added -> INCREMENTAL_DELTA
        val delta = MediaStoreIncrementalScanner.reconcileIncrementalScan(
            savedEntries = saved,
            changedEntries = listOf(
                MediaStoreTrackEntry(2L, "/storage/emulated/0/Music/2.flac", 250L),
                MediaStoreTrackEntry(4L, "/storage/emulated/0/Music/4.flac", 400L)
            ),
            currentMediaStoreIds = setOf(1L, 2L, 4L),
            currentVolumes = deltaVols,
            savedVolumes = savedVols
        )
        assertNotNull(delta)
        assertEquals(MediaStoreScanMode.INCREMENTAL_DELTA, delta!!.mode)
        assertEquals(listOf("/storage/emulated/0/Music/deleted.flac"), delta.deletedPaths)
        assertEquals(2, delta.changedCount)
        assertEquals(setOf(1L, 2L, 4L), delta.entries.keys)
        assertEquals(250L, delta.entries[2L]!!.fileModified)

        // 3. ID drift (ID #99 in MediaStore not in saved or changed) -> null (fallback to full scan)
        val drift = MediaStoreIncrementalScanner.reconcileIncrementalScan(
            savedEntries = saved,
            changedEntries = emptyList(),
            currentMediaStoreIds = setOf(1L, 2L, 99L),
            currentVolumes = deltaVols,
            savedVolumes = savedVols
        )
        assertNull(drift)
    }

    @Test
    fun snapshotAndVolumeEncodingRoundTripsAndRejectsCorruptInput() {
        val entries = linkedMapOf(
            10L to MediaStoreTrackEntry(10L, "/storage/emulated/0/Music/Şarkı 1.flac", 111L),
            20L to MediaStoreTrackEntry(20L, "/storage/emulated/0/Music/Track 2.mp3", 222L)
        )
        val encoded = MediaStoreIncrementalScanner.encodeSnapshot(entries)
        val decoded = MediaStoreIncrementalScanner.decodeSnapshot(encoded)
        assertNotNull(decoded)
        assertEquals(entries, decoded)

        assertNull(MediaStoreIncrementalScanner.decodeSnapshot("corrupt_line_without_tabs"))
        assertNull(MediaStoreIncrementalScanner.decodeSnapshot("not_a_number\t100\t/a.flac"))

        val volumes = linkedMapOf(
            "external_primary" to MediaStoreVolumeState("external_primary", "v42", 777L),
            "ABCD-1234" to MediaStoreVolumeState("ABCD-1234", "v9", 88L)
        )
        val encodedVols = MediaStoreIncrementalScanner.encodeVolumes(volumes)
        val decodedVols = MediaStoreIncrementalScanner.decodeVolumes(encodedVols)
        assertNotNull(decodedVols)
        assertEquals(volumes, decodedVols)

        assertNull(MediaStoreIncrementalScanner.decodeVolumes(""))
        assertNull(MediaStoreIncrementalScanner.decodeVolumes("external_primary\tnot_long\tv1"))
        assertNull(MediaStoreIncrementalScanner.decodeVolumes("external_primary\t0\tv1"))
    }

    @Test
    fun pendingScanCommitStoreCommitsOnceIgnoresStaleIdsAndDiscardsCleanly() {
        val store = PendingScanCommitStore()
        val state1 = MediaStoreScanState(
            schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
            volumes = mapOf("external_primary" to primaryVol),
            excludedSignature = "",
            entries = emptyMap()
        )
        val state2 = state1.copy(excludedSignature = "/Alarms")

        val id1 = store.stage(state1, scanId = "scan-1")
        val id2 = store.stage(state2, scanId = "scan-2")

        // Stale scan-1 is ignored by both commit and discard.
        assertFalse(store.discard(id1))
        assertNull(store.commit(id1))
        assertNull(store.commit(null))
        assertNull(store.commit("unknown"))

        // Valid scan-2 commits once, then subsequent commit/discard returns null/false.
        val committed = store.commit(id2)
        assertNotNull(committed)
        assertEquals("/Alarms", committed!!.excludedSignature)
        assertNull(store.commit(id2))
        assertFalse(store.discard(id2))

        // Discard drops staged state so commit cannot succeed afterward.
        val id3 = store.stage(state1, scanId = "scan-3")
        assertTrue(store.discard(id3))
        assertNull(store.commit(id3))
    }
}
