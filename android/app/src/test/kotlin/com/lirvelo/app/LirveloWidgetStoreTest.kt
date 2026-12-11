package com.lirvelo.app

import com.lirvelo.app.widget.LirveloWidgetStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LirveloWidgetStoreTest {
    @Test
    fun upNextRoundTripHandlesSpecialCharactersAndCapping() {
        val input = listOf(
            mapOf("index" to 0, "title" to "Şarkı \"1\" \\ Test", "artist" to "İsmail & Co"),
            mapOf("index" to 1, "title" to "紅蓮華 (Live)", "artist" to "LiSA"),
            mapOf("index" to 2, "title" to "Track 3", "artist" to ""),
            mapOf("index" to 3, "title" to "Should Be Capped", "artist" to "Artist 4")
        )

        val encoded = LirveloWidgetStore.encodeUpNext(input)
        val parsed = LirveloWidgetStore.parseUpNext(encoded)

        assertEquals(3, parsed.size)
        assertEquals(0, parsed[0].queueIndex)
        assertEquals("Şarkı \"1\" \\ Test", parsed[0].title)
        assertEquals("İsmail & Co", parsed[0].artist)
        assertEquals("紅蓮華 (Live)", parsed[1].title)
        assertEquals("LiSA", parsed[1].artist)
        assertEquals("", parsed[2].artist)
    }

    @Test
    fun parseUpNextHandlesMissingFieldsEmptyStringsAndMalformedJson() {
        assertTrue(LirveloWidgetStore.parseUpNext("").isEmpty())
        assertTrue(LirveloWidgetStore.parseUpNext("{not_json").isEmpty())

        val json = """
            [
              {"index": -1, "title": "Negative Index", "artist": "A"},
              {"index": 4, "title": "   ", "artist": "Blank Title"},
              {"index": 7, "title": "Valid Title"},
              {"title": "Missing Index"}
            ]
        """.trimIndent()
        val parsed = LirveloWidgetStore.parseUpNext(json)

        assertEquals(1, parsed.size)
        assertEquals(7, parsed[0].queueIndex)
        assertEquals("Valid Title", parsed[0].title)
        assertEquals("", parsed[0].artist)
    }

    @Test
    fun playlistsRoundTripHandlesMissingAndSpecialCharacters() {
        val input = listOf(
            mapOf("id" to 10, "name" to "Gece \"Mix\" \\ 2026", "trackCount" to -5, "coverPath" to "/data/covers/10.jpg"),
            mapOf("id" to 0, "name" to "Invalid Zero Id", "trackCount" to 3),
            mapOf("id" to 20, "name" to "Çalma\u0000Listesi", "trackCount" to 12, "coverPath" to "bad\u0000path.jpg")
        )

        val encoded = LirveloWidgetStore.encodePlaylists(input)
        val parsed = LirveloWidgetStore.parsePlaylists(encoded)

        assertEquals(2, parsed.size)
        assertEquals(10, parsed[0].id)
        assertEquals("Gece \"Mix\" \\ 2026", parsed[0].name)
        assertEquals(0, parsed[0].trackCount)
        assertEquals("/data/covers/10.jpg", parsed[0].coverPath)

        assertEquals(20, parsed[1].id)
        assertEquals("Çalma Listesi", parsed[1].name)
        assertEquals(12, parsed[1].trackCount)
        assertNull(parsed[1].coverPath)
    }

    @Test
    fun parsePlaylistsRecoversFromMalformedJsonAndMissingFields() {
        assertTrue(LirveloWidgetStore.parsePlaylists("corrupt").isEmpty())
        val parsed = LirveloWidgetStore.parsePlaylists("""[{"id": 5, "name": "Favorites"}]""")
        assertEquals(1, parsed.size)
        assertEquals(5, parsed[0].id)
        assertEquals("Favorites", parsed[0].name)
        assertEquals(0, parsed[0].trackCount)
        assertNull(parsed[0].coverPath)
    }

    @Test
    fun cleanTextCleanPathAndDefaultSnapshotFingerprintWork() {
        assertEquals("Fallback", LirveloWidgetStore.cleanText("   ", "Fallback"))
        assertEquals("a b", LirveloWidgetStore.cleanText(" a\u0000b ", "Fallback"))
        assertEquals(200, LirveloWidgetStore.cleanText("x".repeat(300), "Fallback").length)

        assertNull(LirveloWidgetStore.cleanPath(null))
        assertNull(LirveloWidgetStore.cleanPath("   "))
        assertNull(LirveloWidgetStore.cleanPath("/tmp/a\u0000b.jpg"))
        assertNotNull(LirveloWidgetStore.cleanPath("/data/user/0/com.lirvelo.app/files/covers/1.jpg"))

        val fp = LirveloWidgetStore.defaultSnapshot().fingerprint()
        assertTrue(fp.contains("Lirvelo|Tap to play"))
    }

    @Test
    fun computeProgressPermilleHandlesEdgeCasesAndClamping() {
        assertEquals(0, LirveloWidgetStore.computeProgressPermille(50_000L, 0L))
        assertEquals(0, LirveloWidgetStore.computeProgressPermille(50_000L, -100L))
        assertEquals(0, LirveloWidgetStore.computeProgressPermille(-5_000L, 180_000L))
        assertEquals(500, LirveloWidgetStore.computeProgressPermille(90_000L, 180_000L))
        assertEquals(1000, LirveloWidgetStore.computeProgressPermille(180_000L, 180_000L))
        assertEquals(1000, LirveloWidgetStore.computeProgressPermille(250_000L, 180_000L))
    }

    @Test
    fun snapshotFingerprintIsInvariantAcrossPositionChanges() {
        val base = LirveloWidgetStore.defaultSnapshot().copy(
            trackId = 42L,
            title = "Track",
            artist = "Artist",
            isPlaying = true,
            positionMs = 1_000L,
            durationMs = 200_000L
        )
        val later = base.copy(positionMs = 123_456L, durationMs = 200_000L)
        assertEquals(base.fingerprint(), later.fingerprint())
    }
}
