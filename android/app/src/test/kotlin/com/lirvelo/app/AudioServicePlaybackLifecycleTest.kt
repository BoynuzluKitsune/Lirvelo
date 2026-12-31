package com.lirvelo.app

import com.ryanheise.audioservice.AudioProcessingState
import com.ryanheise.audioservice.AudioServicePlaybackLifecycle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AudioServicePlaybackLifecycleTest {
    @Test
    fun resetAfterStopClearsStalePlayingAndAllowsFreshRestart() {
        val lifecycle = AudioServicePlaybackLifecycle()

        val start = lifecycle.onSetState(AudioProcessingState.ready, true, true)
        assertTrue(start.enterPlaying)
        assertFalse(start.exitPlaying)
        assertFalse(start.stopService)
        assertFalse(start.updateNotification)
        assertTrue(lifecycle.isPlaying)
        lifecycle.markNotificationCreated()
        assertTrue(lifecycle.isNotificationCreated)

        lifecycle.reset()
        assertFalse(lifecycle.isPlaying)
        assertEquals(AudioProcessingState.idle, lifecycle.processingState)
        assertFalse(lifecycle.isNotificationCreated)

        // Repeated stop/reset is idempotent.
        lifecycle.reset()
        assertFalse(lifecycle.isPlaying)
        assertEquals(AudioProcessingState.idle, lifecycle.processingState)
        assertFalse(lifecycle.isNotificationCreated)

        // Restarting after stop must enter playing state again.
        val restart = lifecycle.onSetState(AudioProcessingState.ready, true, false)
        assertTrue(restart.enterPlaying)
        assertFalse(restart.stopService)
        assertTrue(lifecycle.isPlaying)
    }

    @Test
    fun idleTransitionStopsServiceAndNeverEntersPlaying() {
        val lifecycle = AudioServicePlaybackLifecycle()
        lifecycle.onSetState(AudioProcessingState.ready, true, false)

        val toIdle = lifecycle.onSetState(AudioProcessingState.idle, true, true)
        assertFalse(toIdle.enterPlaying)
        assertFalse(toIdle.exitPlaying)
        assertTrue(toIdle.stopService)
        assertFalse(toIdle.updateNotification)
        assertFalse(lifecycle.isPlaying)
        assertEquals(AudioProcessingState.idle, lifecycle.processingState)
    }

    @Test
    fun pauseResumeAndNotificationControlUpdatesAreConsistent() {
        val lifecycle = AudioServicePlaybackLifecycle()

        val start = lifecycle.onSetState(AudioProcessingState.ready, true, true)
        assertTrue(start.enterPlaying)
        assertFalse(start.updateNotification)

        val controlUpdateWhilePlaying = lifecycle.onSetState(AudioProcessingState.ready, true, true)
        assertFalse(controlUpdateWhilePlaying.enterPlaying)
        assertFalse(controlUpdateWhilePlaying.exitPlaying)
        assertTrue(controlUpdateWhilePlaying.updateNotification)

        val pause = lifecycle.onSetState(AudioProcessingState.ready, false, false)
        assertFalse(pause.enterPlaying)
        assertTrue(pause.exitPlaying)
        assertFalse(pause.stopService)
        assertFalse(lifecycle.isPlaying)

        val resume = lifecycle.onSetState(AudioProcessingState.ready, true, false)
        assertTrue(resume.enterPlaying)
        assertFalse(resume.exitPlaying)
        assertTrue(lifecycle.isPlaying)
    }
}
