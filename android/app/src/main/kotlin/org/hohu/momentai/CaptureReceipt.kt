package org.hohu.momentai

import android.util.AtomicFile
import java.io.File
import org.json.JSONObject
import org.json.JSONTokener

/** Durable native receipt, separate from canonical facts. Never inferred from UI time. */
class CaptureReceipt(directory: File, private val sessionId: String) {
    private val file = AtomicFile(File(directory, "capture_receipt.json"))
    private var saved = -1L

    fun save(received: Long, committed: Long, state: String, force: Boolean = false) {
        if (!force && received - saved < INTERVAL_SAMPLES) return
        val bytes = JSONObject(
            mapOf(
                "version" to 1,
                "sessionId" to sessionId,
                "receivedSamples" to received,
                "committedSamples" to committed,
                "state" to state,
                "maxUncheckpointedSamples" to MAX_UNCHECKPOINTED_SAMPLES,
                "updatedAt" to SessionStore.now()
            )
        ).toString().toByteArray()
        val stream = file.startWrite()
        try {
            stream.write(bytes)
            file.finishWrite(stream)
            saved = received
        } catch (
            failure: Exception
        ) {
            file.failWrite(stream)
            throw failure
        }
    }

    companion object {
        const val INTERVAL_SAMPLES = 3200L

        // At most one 1600-sample read can cross the 200 ms checkpoint interval.
        const val MAX_UNCHECKPOINTED_SAMPLES = 4800L
        private fun JSONObject.counter(key: String): Long {
            val value = get(key)
            require(value is Int || value is Long)
            return (value as Number).toLong()
        }

        fun read(directory: File): JSONObject? = runCatching {
            val text = AtomicFile(File(directory, "capture_receipt.json")).openRead().use { input ->
                require(input.channel.size() in 1..4096L)
                input.bufferedReader().readText()
            }
            val parser = JSONTokener(text)
            val json = parser.nextValue() as JSONObject
            require(parser.nextClean().code == 0)
            require(json.counter("version") == 1L && json.get("sessionId") == directory.name)
            val received = json.counter("receivedSamples")
            require(received in 0..9_007_199_254_740_991L)
            require(json.counter("committedSamples") in 0..received)
            require(json.counter("maxUncheckpointedSamples") == MAX_UNCHECKPOINTED_SAMPLES)
            require(
                json.optString("state") in setOf(
                    "preparing", "recording", "pausing", "paused", "resuming",
                    "interrupted", "finalizing", "completed", "completed_with_gaps"
                )
            )
            json
        }.getOrNull()
    }
}
