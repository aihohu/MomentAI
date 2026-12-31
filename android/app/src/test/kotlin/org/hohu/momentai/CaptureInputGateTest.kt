package org.hohu.momentai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class CaptureInputGateTest {
    @Test fun cutoffBelongsOnlyToTheInitialLiveFinalizingEvent() {
        val snapshot = mapOf("state" to "finalizing", "lastCommittedSample" to 9036500L)
        val event = snapshot.withCaptureStop(1700000000000000L)
        assertEquals(1700000000000000L, event["captureStoppedAtUs"])
        assertFalse(snapshot.containsKey("captureStoppedAtUs"))
        assertEquals(snapshot, snapshot.withCaptureStop(null))
        for (state in listOf("paused", "interrupted", "completed", "completed_with_gaps")) {
            val other = mapOf("state" to state)
            assertEquals(other, other.withCaptureStop(1700000000000000L))
        }
    }

    @Test fun stopRejectsReadsStillInProgressAndPreventsMoreReads() {
        val gate = CaptureInputGate()
        assertEquals(3264, gate.read { 3264 })
        assertNull(
            gate.read {
                gate.closing = true
                3264
            }
        )
        assertNull(gate.read { error("Read after stop") })
    }

    @Test fun invalidReadsRemainObservableEvenWhenStopRacesTheRead() {
        for (badCount in listOf(-3, 7)) {
            val gate = CaptureInputGate()
            val result = gate.read {
                gate.closing = true
                badCount
            }
            assertEquals(badCount, result)
        }
    }

    @Test fun laterRecordingAndResumedReadsAreIndependentOfOldStop() {
        val previous = CaptureInputGate()
        val next = CaptureInputGate()
        previous.closing = true
        assertEquals(2048, next.read { 2048 })
        previous.closing = false
        assertEquals(2048, previous.read { 2048 })
    }
}
