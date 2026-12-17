package com.lirvelo.app

import com.lirvelo.app.widget.LirveloMicroPillWidget
import io.flutter.plugin.common.MethodChannel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class MainActivityLifecycleAndWidgetAsyncTest {
    private class RecordingResult : MethodChannel.Result {
        var successCount = 0
        var errorCount = 0
        var notImplementedCount = 0
        var lastErrorCode: String? = null

        override fun success(result: Any?) {
            successCount++
        }

        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
            errorCount++
            lastErrorCode = errorCode
        }

        override fun notImplemented() {
            notImplementedCount++
        }
    }

    @Test
    fun failAndClearPendingResultCompletesOnceAndIsIdempotent() {
        var audio: MethodChannel.Result? = RecordingResult()
        var notif: MethodChannel.Result? = RecordingResult()
        var cover: MethodChannel.Result? = RecordingResult()
        var playlist: MethodChannel.Result? = RecordingResult()

        val audioRef = audio as RecordingResult
        val notifRef = notif as RecordingResult
        val coverRef = cover as RecordingResult
        val playlistRef = playlist as RecordingResult

        fun runCleanup() {
            MainActivityChannelOwnership.failAndClearPendingResult(audio) { audio = null }
            MainActivityChannelOwnership.failAndClearPendingResult(notif) { notif = null }
            MainActivityChannelOwnership.failAndClearPendingResult(cover) { cover = null }
            MainActivityChannelOwnership.failAndClearPendingResult(playlist) { playlist = null }
        }

        runCleanup()
        // Second cleanup (e.g. cleanUpFlutterEngine followed by onDestroy) must not double-reply.
        runCleanup()

        assertNull(audio)
        assertNull(notif)
        assertNull(cover)
        assertNull(playlist)

        for (r in listOf(audioRef, notifRef, coverRef, playlistRef)) {
            assertEquals(1, r.errorCount)
            assertEquals("activity_destroyed", r.lastErrorCode)
            assertEquals(0, r.successCount)
        }
    }

    @Test
    fun channelOwnershipPreventsOldActivityFromClearingNewerHandler() {
        val ownership = MainActivityChannelOwnership()
        val oldOwner = Any()
        val newOwner = Any()

        ownership.attach(oldOwner)
        ownership.attach(newOwner)

        var oldCleared = false
        assertFalse(ownership.detachIfOwned(oldOwner) { oldCleared = true })
        assertFalse(oldCleared)

        var newCleared = false
        assertTrue(ownership.detachIfOwned(newOwner) { newCleared = true })
        assertTrue(newCleared)

        // Repeated detach is a no-op.
        assertFalse(ownership.detachIfOwned(newOwner) {})
    }

    @Test
    fun widgetDispatchUpdateAsyncRunsOffCallerThreadAndFinishesPendingEvenOnErrorOrNull() {
        val provider = LirveloMicroPillWidget()
        val bgExecutor = Executors.newSingleThreadExecutor()
        try {
            val callerThread = Thread.currentThread().id
            var workerThread = -1L
            val latch = CountDownLatch(1)
            var finishedCount = 0

            provider.dispatchUpdateAsync(
                pending = null,
                finishPending = {
                    finishedCount++
                    latch.countDown()
                },
                executor = bgExecutor
            ) {
                workerThread = Thread.currentThread().id
            }

            assertTrue(latch.await(5, TimeUnit.SECONDS))
            assertTrue(workerThread != -1L && workerThread != callerThread)
            assertEquals(1, finishedCount)

            // Also finishes when work() throws, and does not crash when finishPending is null (null goAsync()).
            val errorLatch = CountDownLatch(1)
            var errorFinishedCount = 0
            provider.dispatchUpdateAsync(
                pending = null,
                finishPending = {
                    errorFinishedCount++
                    errorLatch.countDown()
                },
                executor = bgExecutor
            ) {
                throw IllegalStateException("simulated widget error")
            }
            assertTrue(errorLatch.await(5, TimeUnit.SECONDS))
            assertEquals(1, errorFinishedCount)

            val nullLatch = CountDownLatch(1)
            provider.dispatchUpdateAsync(
                pending = null,
                finishPending = null,
                executor = bgExecutor
            ) {
                nullLatch.countDown()
            }
            assertTrue(nullLatch.await(5, TimeUnit.SECONDS))
        } finally {
            bgExecutor.shutdownNow()
        }
    }
}
