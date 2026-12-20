package com.lirvelo.app

import android.content.Intent
import org.junit.Assert.*
import org.junit.Test

class ExternalAudioTest {
    private fun parse(raw: String?, mime: String? = "audio/mpeg", action: String? = Intent.ACTION_VIEW,
                      info: AudioDocument? = AudioDocument("A song.mp3", "audio/mpeg")) =
        ExternalAudioRequest.parse(action, raw, mime,
            { if (it.startsWith("/storage/")) it else null }, { info })

    @Test fun coldThenWarmRequestsAreConsumedOnce() {
        val inbox = AudioInbox()
        inbox.offer(parse("content://provider/123")!!)
        val cold = inbox.take()!!
        assertEquals("content://provider/123", cold["source"])
        assertEquals("A song.mp3", cold["name"])
        assertNull(inbox.take())
        inbox.offer(parse("file:///storage/music/A%20song.mp3")!!)
        assertEquals("/storage/music/A song.mp3", inbox.take()!!["source"])
        assertNull(inbox.take())
    }

    @Test fun mediaStoreMatchHintIsOptional() {
        val source = "content://media/external/audio/media/5"
        val info = AudioDocument("song.flac", "audio/flac", "/storage/music/song.flac")
        assertEquals(info.mediaPath, parse(source, null, info = info)!!["mediaPath"])
        assertNull(parse(source, info = null))
        assertNull(parse(source, info = AudioDocument("song.mp3", "text/plain")))
        assertNull(parse(source, info = AudioDocument("fake.exe", "audio/mpeg")))
    }

    @Test fun rejectsUntrustedInputs() {
        for (uri in listOf(null, "http://a/a.mp3", "https://a/a.mp3", "content:///a", "content://a/%ZZ",
            "content://a/%00", "content://a/manifest.m3u8", "content://a/video.mpd", "file://remote/storage/a.mp3", "file:///data/a.mp3",
            "file:///storage/../a.mp3", "file:///storage/song.txt", "not a uri")) {
            assertNull(uri, parse(uri))
        }
        assertNull(parse("content://provider/a", "video/mp4"))
        assertNull(parse("content://provider/a", action = Intent.ACTION_SEND))
    }
}
