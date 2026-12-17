package com.lirvelo.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MediaStoreIncrementalScannerTest {
    @Test
    fun decideScanModeFallsBackToFullOnApiBelow30ForceFullOrStateMismatch() {
        val saved = MediaStoreScanState(
            schemaVersion = MediaStoreIncrementalScanner.CURRENT_SCHEMA_VERSION,
            generation = 120L,
            excludedSignature = "/storage/emulated/0/Alarms",
            entries = mapOf(1L to MediaStoreTrackEntry(1L, "/storage/emulated/0/Music/a.flac", 100L))
        )

        val below30 = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 29,
            currentGeneration = 125L,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(below30.useIncremental)
        assertEquals("sdk_below_30", below30.fallbackReason)

        val forced = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentGeneration = 125L,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = true
        )
        assertFalse(forced.useIncremental)
        assertEquals("force_full", forced.fallbackReason)

        val excludedChanged = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentGeneration = 125L,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Podcasts",
            forceFull = false
        )
        assertFalse(excludedChanged.useIncremental)
        assertEquals("excluded_changed", excludedChanged.fallbackReason)

        val genReset = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentGeneration = 50L,
            savedState = saved,
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(genReset.useIncremental)
        assertEquals("generation_reset", genReset.fallbackReason)

        val schemaMismatch = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentGeneration = 125L,
            savedState = saved.copy(schemaVersion = 99),
            excludedSignature = "/storage/emulated/0/Alarms",
            forceFull = false
        )
        assertFalse(schemaMismatch.useIncremental)
        assertEquals("schema_mismatch", schemaMismatch.fallbackReason)

        val eligible = MediaStoreIncrementalScanner.decideScanMode(
            sdkInt = 34,
            currentGeneration = 125L,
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

        // 1. Unchanged generation + identical IDs -> INCREMENTAL_NOOP
        val noop = MediaStoreIncrementalScanner.reconcileIncrementalScan(
            savedEntries = saved,
            changedEntries = emptyList(),
            currentMediaStoreIds = setOf(1L, 2L, 3L),
            currentGeneration = 500L,
            savedGeneration = 500L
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
            currentGeneration = 505L,
            savedGeneration = 500L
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
            currentGeneration = 505L,
            savedGeneration = 500L
        )
        assertNull(drift)
    }

    @Test
    fun snapshotEncodingRoundTripsAndRejectsCorruptInput() {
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
    }
}
