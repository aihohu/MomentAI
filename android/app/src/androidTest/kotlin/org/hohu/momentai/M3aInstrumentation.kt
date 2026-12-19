package org.hohu.momentai

import android.app.Activity
import android.app.Instrumentation
import android.content.BroadcastReceiver
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Dependency-free device contract suite; all storage fixtures live in cache. */
class M3aInstrumentation : Instrumentation() {
    private var capture = false
    private var m3b = false
    private var m3c = false
    private var crash = false
    private var enduranceSeconds = 0
    private val checks = mutableListOf<String>()

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        capture = arguments?.getString("capture") == "true"
        m3b = arguments?.getString("m3b") == "true"
        m3c = arguments?.getString("m3c") == "true"
        crash = arguments?.getString("crash") == "true"
        enduranceSeconds = arguments?.getString("enduranceSeconds")?.toIntOrNull() ?: 0
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            storageContracts()
            if (m3c) M3cContracts(this, checks).run()
            if (capture) captureContract()
            if (m3b || crash || enduranceSeconds > 0) {
                val suite = M3bContracts(this, checks)
                suite.storage()
                if (capture || crash || enduranceSeconds > 0) suite.capture(crash, enduranceSeconds)
            }
            result.putString("checks", checks.joinToString(","))
            result.putInt("passed", checks.size)
            result.putString("stream", "Android capture contracts passed: ${checks.size}\n")
            finish(Activity.RESULT_OK, result)
        } catch (failure: Throwable) {
            result.putString("stream", failure.stackTraceToString())
            result.putString("error", failure.message)
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun storageContracts() {
        val root = File(targetContext.cacheDir, "m3a-contract-${UUID.randomUUID()}").apply {
            mkdirs()
        }
        val directory = File(root, "session_contract")
        val schema = targetContext.resources.openRawResource(
            R.raw.session_schema
        ).bufferedReader().use {
            it.readText()
        }
        val first = ByteArray(32000) { (it % 127).toByte() }
        val tail = ByteArray(642) { (it % 61).toByte() }
        try {
            val failed = File(root, "session_failed")
            check(runCatching { SessionStore(failed, "NOT SQL", "failed") }.isFailure)
            check(!failed.exists())
            checks += "failed_initialization_leaves_no_broken_session"
            SessionStore(directory, schema, "M3a contract").use { store ->
                store.setStatus("recording")
                store.event("session_started")
                val a = store.commitPcm(first)
                val b = store.commitPcm(tail)
                check(a["startSample"] == 0L && a["endSample"] == 16000L)
                check(b["startSample"] == 16000L && b["endSample"] == 16321L)
                check(File(a["path"].toString()).readBytes().contentEquals(first))
                check(File(b["path"].toString()).readBytes().contentEquals(tail))
                store.verifyChunks()
                checks += "pcm_durable_contiguous_tail"
                check(store.chunks(16000).size == 1 && store.chunks(16321).isEmpty())
                checks += "chunk_high_water_filter"
                val transcript = mapOf(
                    "segmentId" to "segment_1",
                    "sessionId" to store.id,
                    "startSample" to 12,
                    "endSample" to 16001,
                    "text" to "公开验收语句",
                    "isFinal" to true
                )
                store.commitTranscript(transcript)
                store.commitTranscript(transcript)
                check(store.timeline().count { it["kind"] == "transcript" } == 1)
                check(
                    runCatching {
                        store.commitTranscript(transcript + ("endSample" to 20000))
                    }.isFailure
                )
                check(
                    runCatching {
                        store.commitTranscript(transcript + ("sessionId" to "other"))
                    }.isFailure
                )
                checks += "transcript_idempotence_and_audio_bounds"
                store.transaction {
                    store.setStatus("paused")
                    store.event("user_pause_began")
                }
                val before = store.highWater()
                store.transaction {
                    store.setStatus("recording")
                    store.event("user_pause_ended")
                }
                check(before == store.highWater())
                checks += "pause_does_not_add_samples"
                store.event(
                    "asr_probe",
                    payload = mapOf("items" to listOf(mapOf("value" to 1), null))
                )
                val payload = store.timeline().first {
                    it["type"] == "asr_probe"
                }["payload"] as Map<*, *>
                check((payload["items"] as List<*>).size == 2)
                checks += "nested_event_payload_is_codec_safe"
                val oldFile = File(directory, "audio/chunk_000000.pcm")
                val oldBytes = oldFile.readBytes()
                oldFile.writeBytes(ByteArray(oldBytes.size))
                check(runCatching { store.verifyChunks() }.isFailure)
                oldFile.writeBytes(oldBytes)
                checks += "corruption_detected"
                val collision = File(directory, "audio/chunk_000002.pcm").apply {
                    writeText("orphan")
                }
                check(runCatching { store.commitPcm(tail) }.isFailure)
                check(collision.readText() == "orphan" && store.highWater() == before)
                collision.delete()
                checks += "refuses_audio_overwrite"
                check(
                    runCatching {
                        store.transaction {
                            store.setStatus("paused")
                            error("rollback")
                        }
                    }.isFailure
                )
                check(store.status() == "recording")
                checks += "transaction_rollback"
                store.transaction {
                    store.event("session_stopped")
                    store.setStatus("completed", true)
                }
                check(runCatching { store.setStatus("recording") }.isFailure)
                checks += "terminal_state_is_final"
            }
            SessionStore(directory).use {
                check(it.highWater() == 16321L && it.status() == "completed")
                check(it.summary()["transcriptCount"] == 1L)
                it.verifyChunks()
                checks += "reopen_preserves_audio_and_text"
            }
            check(
                runCatching {
                    SessionStore.resolve(root, File(root, "../outside").path)
                }.isFailure
            )
            checks += "path_escape_rejected"
        } finally {
            root.deleteRecursively()
        }
    }

    private fun captureContract() {
        startActivitySync(
            Intent(targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        SystemClock.sleep(2500)
        val runtime = RecordingRuntime.get(targetContext)
        verifySingleRecordingWithoutTranscription(runtime)
        val localStart = call { runtime.start("M3a 自动验收", it) } as Map<*, *>
        check(localStart["recordingOnly"] == false && localStart["bailianRealtime"] == false)
        SystemClock.sleep(3100)
        val paused = call { runtime.pause(it) } as Map<*, *>
        check(paused["state"] == "paused")
        val sampleTime = (paused["capturedMs"] as Number).toLong()
        check(sampleTime >= 2000)
        SystemClock.sleep(1200)
        val still = call { runtime.snapshot(it) } as Map<*, *>
        check(still["capturedMs"] == paused["capturedMs"])
        check(still["committedMs"] == still["capturedMs"])
        call { runtime.resume(it) }
        val consumer = runtime.events
        runOnMainSync { runtime.events = { error("Simulated failed transcript consumer") } }
        SystemClock.sleep(2200)
        runOnMainSync { runtime.events = consumer }
        val stopped = call { runtime.stop(it) } as Map<*, *>
        check(stopped["state"] == "completed")
        check(stopped["capturedMs"] == stopped["committedMs"])
        check((stopped["capturedMs"] as Number).toLong() > sampleTime + 1000)
        SessionStore(File(stopped["directory"].toString())).use {
            it.verifyChunks()
            check(it.timeline().any { row -> row["type"] == "user_pause_began" })
            check(it.timeline().any { row -> row["type"] == "user_pause_ended" })
            check(it.timeline().any { row -> row["type"] == "session_stopped" })
        }
        checks += "real_microphone_pause_resume_safe_stop"
        checks += "consumer_failure_does_not_stop_capture"
        verifyCloudMicrophoneFrames(runtime)
        val playbackContext = PlaybackReceiverContext(targetContext)
        val player = CommittedAudioPlayer(playbackContext)
        try {
            call { player.play(stopped["directory"].toString(), 0, "test", "timeline", it) }
            SystemClock.sleep(700)
            check((player.latest["positionSample"] as Number).toLong() > 0)
            val pause = call { player.pause(it) } as Map<*, *>
            check(pause["state"] == "paused")
            val seek = call { player.seek(16000, it) } as Map<*, *>
            check(seek["positionSample"] == 16000L && seek["state"] == "paused")
            call { player.resume(it) }
            SystemClock.sleep(700)
            check((player.latest["positionSample"] as Number).toLong() > 16000)
            runOnMainSync {
                checkNotNull(playbackContext.receiver).onReceive(
                    targetContext,
                    Intent(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                )
            }
            call { player.soundSettings(it) } // Drain the serialized pause command.
            check(player.latest["state"] == "paused")
            val disconnectedPosition = player.latest["positionSample"]
            SystemClock.sleep(300)
            check(player.latest["positionSample"] == disconnectedPosition)
            call { player.resume(it) }
            check(player.latest["state"] == "playing")
            checks += "headphone_disconnect_pauses_until_explicit_resume"
            call { player.stop(it) }
            check(player.latest["state"] == "idle")
            checks += "real_playback_pause_seek_resume"
        } finally {
            runOnMainSync { player.close() }
        }
    }

    // AudioRecord can start before the input route delivers its first PCM.
    // Require actual progress within the same deadline as the native watchdog.
    private fun awaitAudio(runtime: RecordingRuntime, priorMs: Long = 0L) {
        val started = SystemClock.elapsedRealtime()
        do {
            SystemClock.sleep(50)
            val snapshot = call { runtime.snapshot(it) } as Map<*, *>
            val state = snapshot["state"]
            check(state == "recording") { "Capture stopped before audio arrived: $state" }
            if ((snapshot["capturedMs"] as Number).toLong() > priorMs) {
                android.util.Log.i("M3aTiming", "Audio progress after ${SystemClock.elapsedRealtime() - started}ms")
                return
            }
        } while (SystemClock.elapsedRealtime() - started < 3000)
        error("No new PCM within the 3-second capture deadline")
    }

    private fun verifySingleRecordingWithoutTranscription(runtime: RecordingRuntime) {
        val frames = java.util.concurrent.atomic.AtomicInteger()
        val previousPCM = runtime.pcmEvents
        runOnMainSync { runtime.pcmEvents = { frames.incrementAndGet() } }
        try {
            // The opt-out must win even if a caller accidentally also requests cloud audio.
            val started = call { runtime.start("本次先录音", it, bailian = true, recordingOnly = true) } as Map<*, *>
            check(started["recordingOnly"] == true && started["bailianRealtime"] == false)
            SystemClock.sleep(1300)
            val paused = call { runtime.pause(it) } as Map<*, *>
            val pausedSample = (paused["lastCommittedSample"] as Number).toLong()
            check(pausedSample > 0 && paused["recordingOnly"] == true)
            call { runtime.resume(it) }
            awaitAudio(runtime, (paused["capturedMs"] as Number).toLong())
            val stopped = call { runtime.stop(it) } as Map<*, *>
            check((stopped["lastCommittedSample"] as Number).toLong() > pausedSample)
            check(stopped["state"] == "completed" && stopped["recordingOnly"] == true)
            check(frames.get() == 0)
            SessionStore(File(stopped["directory"].toString())).use { store ->
                store.verifyChunks()
                val start = store.timeline().single { it["type"] == "session_started" }
                check((start["payload"] as Map<*, *>)["recordingOnly"] == true)
                check(store.timeline().none { it["kind"] == "transcript" })
                check(store.summary()["isAudioImport"] == false)
            }
            checks += "record_only_scoped_saved_pcm_pause_resume_no_cloud"
        } finally {
            runOnMainSync { runtime.pcmEvents = previousPCM }
        }
    }

    private fun verifyCloudMicrophoneFrames(runtime: RecordingRuntime) {
        val previousPCM = runtime.pcmEvents
        val previousEvents = runtime.events
        val frames = java.util.concurrent.CopyOnWriteArrayList<Map<String, Any?>>()
        try {
            runOnMainSync {
                runtime.events = null // Isolated consumer; never open a network connection.
                runtime.pcmEvents = { frames.add(it) }
            }
            call { runtime.start("On-device PCM control", it) }
            awaitAudio(runtime)
            call { runtime.stop(it) }
            check(frames.isEmpty())
            call { runtime.start("Streaming PCM contract", it, bailian = true) }
            SystemClock.sleep(1500)
            val paused = call { runtime.pause(it) } as Map<*, *>
            val before = frames.size
            check(before > 0)
            SystemClock.sleep(400)
            check(frames.size == before)
            call { runtime.resume(it) }
            awaitAudio(runtime, (paused["capturedMs"] as Number).toLong())
            // Detach recognition while native audio continues to be saved.
            runOnMainSync { runtime.pcmEvents = null }
            SystemClock.sleep(600)
            val stopped = call { runtime.stop(it) } as Map<*, *>
            val pcm = java.io.ByteArrayOutputStream()
            frames.forEach { frame ->
                check(frame["sessionId"] == stopped["sessionId"])
                check((frame["startSample"] as Number).toLong() == pcm.size() / 2L)
                pcm.write(frame["pcm"] as ByteArray)
            }
            check(frames.size > before)
            check(stopped["bailianRealtime"] == true)
            check((stopped["capturedMs"] as Number).toLong() > (paused["capturedMs"] as Number).toLong())
            SessionStore(File(stopped["directory"].toString())).use { store ->
                store.verifyChunks()
                val saved = java.io.ByteArrayOutputStream()
                store.chunks(0).forEach { chunk -> saved.write(File(chunk["path"].toString()).readBytes()) }
                check(saved.size() > pcm.size())
                check(saved.toByteArray().copyOf(pcm.size()).contentEquals(pcm.toByteArray()))
            }
            val player = CommittedAudioPlayer(PlaybackReceiverContext(targetContext))
            try {
                val tail = pcm.size() / 2L
                call { player.play(stopped["directory"].toString(), tail, "cloud-test", "timeline", it) }
                val deadline = SystemClock.elapsedRealtime() + 5000
                while (player.latest["state"] == "playing" && SystemClock.elapsedRealtime() < deadline) {
                    SystemClock.sleep(30)
                }
                check(player.latest["state"] == "completed") { "Offline tail playback: ${player.latest}" }
                check(player.latest["positionSample"] == stopped["lastCommittedSample"])
                call { player.stop(it) }
            } finally {
                runOnMainSync { player.close() }
            }
            checks += "cloud_pcm_scoped_pause_gate_and_exact_native_samples"
            checks += "offline_audio_tail_saved_and_playable"
        } finally {
            runOnMainSync {
                runtime.pcmEvents = previousPCM
                runtime.events = previousEvents
            }
        }
    }

    private fun call(operation: (NativeReply) -> Unit): Any? {
        val latch = CountDownLatch(1)
        var value: Result<Any?>? = null
        runOnMainSync {
            operation { result ->
                value = result
                latch.countDown()
            }
        }
        check(latch.await(15, TimeUnit.SECONDS)) { "Native operation timed out." }
        return value!!.getOrThrow()
    }
}

/** Capture the registered system receiver without broadcasting a protected intent. */
private class PlaybackReceiverContext(base: Context) : ContextWrapper(base) {
    var receiver: BroadcastReceiver? = null

    override fun registerReceiver(
        receiver: BroadcastReceiver?,
        filter: IntentFilter,
        broadcastPermission: String?,
        scheduler: Handler?
    ): Intent? {
        this.receiver = receiver
        return super.registerReceiver(receiver, filter, broadcastPermission, scheduler)
    }

    override fun registerReceiver(
        receiver: BroadcastReceiver?,
        filter: IntentFilter,
        broadcastPermission: String?,
        scheduler: Handler?,
        flags: Int
    ): Intent? {
        this.receiver = receiver
        return super.registerReceiver(receiver, filter, broadcastPermission, scheduler, flags)
    }
}
