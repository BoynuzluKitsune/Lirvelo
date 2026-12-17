package com.lirvelo.app

import com.lirvelo.app.widget.LirveloWidgetUpdater
import com.lirvelo.app.widget.WidgetProgressSignalTracker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LirveloWidgetUpdaterAndSignalTest {
    @Test
    fun updateMicroPillProgressGatesScreenOffAndEmptyWidgetIdsBeforeWriteProgress() {
        var writes = 0
        var partialUpdates = 0

        val screenOff = LirveloWidgetUpdater.updateMicroPillProgressIfEligible(
            isInteractive = false,
            activeMicroPillIds = intArrayOf(101),
            positionMs = 30_000L,
            durationMs = 120_000L,
            writeProgress = { _, _ -> writes++ },
            applyPartialUpdate = { _, _ -> partialUpdates++ }
        )
        assertFalse(screenOff)
        assertEquals(0, writes)
        assertEquals(0, partialUpdates)

        val noWidgets = LirveloWidgetUpdater.updateMicroPillProgressIfEligible(
            isInteractive = true,
            activeMicroPillIds = intArrayOf(),
            positionMs = 30_000L,
            durationMs = 120_000L,
            writeProgress = { _, _ -> writes++ },
            applyPartialUpdate = { _, _ -> partialUpdates++ }
        )
        assertFalse(noWidgets)
        assertEquals(0, writes)
        assertEquals(0, partialUpdates)

        var capturedPermille = -1
        val active = LirveloWidgetUpdater.updateMicroPillProgressIfEligible(
            isInteractive = true,
            activeMicroPillIds = intArrayOf(101, 102),
            positionMs = 60_000L,
            durationMs = 120_000L,
            writeProgress = { _, _ -> writes++ },
            applyPartialUpdate = { _, permille ->
                partialUpdates++
                capturedPermille = permille
            }
        )
        assertTrue(active)
        assertEquals(1, writes)
        assertEquals(1, partialUpdates)
        assertEquals(500, capturedPermille)
    }

    @Test
    fun widgetProgressSignalTrackerSuppressesNoWidgetScreenTransitionsAndRefreshesOnAttachOrScreenOn() {
        val tracker = WidgetProgressSignalTracker()
        tracker.seed(hasProgressWidget = false, isInteractive = true)

        // Screen off/on with zero progress widgets -> zero IPC.
        assertNull(tracker.evaluate(hasProgressWidget = false, isInteractive = false, requestRefresh = false))
        assertNull(tracker.evaluate(hasProgressWidget = false, isInteractive = true, requestRefresh = false))

        // Widget attaches while screen is interactive -> active + refreshNow = true.
        val attached = tracker.evaluate(hasProgressWidget = true, isInteractive = true, requestRefresh = true)
        assertNotNull(attached)
        assertEquals(true, attached!!["hasProgressWidget"])
        assertEquals(true, attached["isInteractive"])
        assertEquals(true, attached["refreshNow"])

        // Duplicate attach/interactive without refresh -> suppressed.
        assertNull(tracker.evaluate(hasProgressWidget = true, isInteractive = true, requestRefresh = false))

        // Screen turns off -> stops progress IPC.
        val screenOff = tracker.evaluate(hasProgressWidget = true, isInteractive = false, requestRefresh = false)
        assertNotNull(screenOff)
        assertEquals(true, screenOff!!["hasProgressWidget"])
        assertEquals(false, screenOff["isInteractive"])
        assertEquals(false, screenOff["refreshNow"])

        // Screen turns back on -> resumes + refreshNow = true.
        val screenOn = tracker.evaluate(hasProgressWidget = true, isInteractive = true, requestRefresh = true)
        assertNotNull(screenOn)
        assertEquals(true, screenOn!!["hasProgressWidget"])
        assertEquals(true, screenOn["isInteractive"])
        assertEquals(true, screenOn["refreshNow"])

        // Last progress widget removed -> stops progress IPC.
        val detached = tracker.evaluate(hasProgressWidget = false, isInteractive = true, requestRefresh = false)
        assertNotNull(detached)
        assertEquals(false, detached!!["hasProgressWidget"])
        assertEquals(false, detached["refreshNow"])
    }
}
