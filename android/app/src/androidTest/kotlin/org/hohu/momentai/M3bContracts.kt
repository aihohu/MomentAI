package org.hohu.momentai

import android.app.Instrumentation
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class M3bContracts(private val instrumentation: Instrumentation, private val checks: MutableList<String>) {
    private val context get() = instrumentation.targetContext

    fun storage() {
        val root = File(context.cacheDir, "m3b-contract-${UUID.randomUUID()}").apply { mkdirs() }
        val schema = context.resources.openRawResource(R.raw.session_schema).bufferedReader().use {
            it.readText()
        }
        val jpeg = ByteArrayOutputStream().also { stream ->
            Bitmap.createBitmap(24, 24, Bitmap.Config.ARGB_8888).also {
                it.eraseColor(android.graphics.Color.GREEN)
                it.compress(Bitmap.CompressFormat.JPEG, 90, stream)
                it.recycle()
            }
        }.toByteArray()
        check(PhotoCaptureActivity.canonicalJpeg(jpeg + ByteArray(128)).contentEquals(jpeg))
        check(runCatching { PhotoCaptureActivity.canonicalJpeg(byteArrayOf(1, 2, 3)) }.isFailure)
        checks += "camera_jpeg_padding_normalized_and_incomplete_rejected"
        try {
            SessionStore(File(root, "session_mixed"), schema, "same sample").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(32000))
                store.event("anchor_probe")
                store.addCapture("image", elapsedNs = 1, epoch = "test")
                store.addCapture("bookmark", elapsedNs = 2, epoch = "test")
                store.commitPcm(ByteArray(32000))
                store.commitTranscript(
                    mapOf(
                        "segmentId" to "same_anchor",
                        "sessionId" to store.id,
                        "startSample" to 16000,
                        "endSample" to 32000,
                        "text" to "同一锚点公开文字",
                        "isFinal" to true
                    )
                )
                val timeline = store.timeline()
                check(timeline.size == 4 && timeline.all { it["sampleOffset"] == 16000L })
                io.flutter.plugin.common.StandardMessageCodec.INSTANCE.encodeMessage(timeline)
                checks += "mixed_transcript_and_photo_same_anchor_sort_and_encode"
            }
            SessionStore(
                File(root, "session_recovery"),
                schema,
                "M3b public fixture"
            ).use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(32000) { (it % 101).toByte() })
                val first = store.addCapture("bookmark", elapsedNs = 1, epoch = "test")
                val second = store.addCapture("bookmark", elapsedNs = 2, epoch = "test")
                val thought = store.addCapture("thought", "公开随想测试", 3, "test")
                check(
                    first["eventId"] != second["eventId"] &&
                        first["sampleOffset"] == second["sampleOffset"]
                )
                check(thought["text"] == "公开随想测试" && thought["sampleOffset"] == 16000L)
                check(runCatching { store.addCapture("thought", " ", 4, "test") }.isFailure)
                check(
                    runCatching {
                        store.addCapture("thought", "字".repeat(4001), 4, "test")
                    }.isFailure
                )
                checks += "annotations_distinct_and_bounded_at_committed_sample"
                io.flutter.plugin.common.StandardMessageCodec.INSTANCE.encodeMessage(
                    store.timeline()
                )
                val concurrent = java.util.concurrent.Executors.newFixedThreadPool(2)
                try {
                    val reads = concurrent.submit {
                        repeat(20) {
                            SessionStore(store.directory).use { reader ->
                                reader.timeline()
                                check(
                                    reader.db.rawQuery("PRAGMA journal_mode", null).use {
                                        it.moveToFirst()
                                        it.getString(0)
                                    } ==
                                        "wal"
                                )
                            }
                        }
                    }
                    val writes = concurrent.submit {
                        repeat(20) {
                            SessionStore(store.directory).use { writer ->
                                writer.event("m3b_concurrent_probe")
                            }
                        }
                    }
                    reads.get(20, TimeUnit.SECONDS)
                    writes.get(20, TimeUnit.SECONDS)
                } finally {
                    concurrent.shutdownNow()
                }
                checks += "concurrent_store_connections_keep_wal_and_timeline_codec"
                val image = store.addCapture("image", elapsedNs = 5, epoch = "test")
                val imageId = image["eventId"].toString()
                val committed = store.commitImage(imageId, jpeg)
                check(committed["captureState"] == "committed")
                check(store.commitImage(imageId, jpeg) == committed)
                check(runCatching { store.commitImage(imageId, jpeg + 0) }.isFailure)
                checks += "image_durable_commit_and_idempotence"
                val pending = store.addCapture("image", elapsedNs = 6, epoch = "test")
                File(pending["assetPath"].toString()).writeBytes(jpeg) // Crash after rename, before database commit.
                val partial = store.addCapture("image", elapsedNs = 7, epoch = "test")
                File(partial["assetPath"].toString() + ".part").writeBytes(jpeg.copyOf(20))
                val missing = store.addCapture("image", elapsedNs = 8, epoch = "test")
                store.setStatus("paused")
                store.event("user_pause_began", payload = mapOf("pause_id" to "pause_test"))
                store.addCapture("bookmark", elapsedNs = 9, epoch = "test")
                check(store.highWater() == 16000L)
                CaptureReceipt(store.directory, store.id).save(17000, 16000, "recording", true)
                File(store.directory, "audio/chunk_000001.pcm").writeBytes(ByteArray(1000))
                val outcome = SessionRecovery.recover(store)
                check(outcome["rpoKnown"] == true && outcome["rpoPass"] == true)
                check(outcome["rpoHasGap"] == true && outcome["rpoIsUpperBound"] == true)
                check(outcome["rpoMs"] == 363L && outcome["quarantinedFiles"] == 1)
                check(outcome["imageCommittedCount"] == 2 && outcome["imageFailedCount"] == 2)
                check(outcome["capturePendingCount"] == 0)
                check(File(partial["assetPath"].toString() + ".part.quarantine").isFile)
                check(
                    store.captureEvents().first {
                        it["eventId"] == missing["eventId"]
                    }["captureState"] ==
                        "failed"
                )
                check(store.timeline().any { it["type"] == "user_pause_ended" })
                check(
                    store.summary()["bookmarkCount"] == 3L && store.summary()["thoughtCount"] == 1L
                )
                checks += "recovery_reconciles_pending_images_and_closes_pause"
                val again = SessionRecovery.recover(store)
                check(again["rpoMs"] == outcome["rpoMs"] && store.summary()["recoveryCount"] == 1L)
                check(store.timeline().count { it["type"] == "session_recovered" } == 1)
                store.verifyChunks()
                checks += "recovery_idempotent_and_original_pcm_preserved"
                File(committed["assetPath"].toString()).writeBytes(ByteArray(jpeg.size))
                SessionRecovery.recover(store)
                check(
                    store.captureEvents().first { it["eventId"] == imageId }["captureState"] ==
                        "failed"
                )
                checks += "repeated_recovery_detects_later_image_corruption"
            }
            SessionStore(File(root, "session_legacy"), schema, "legacy").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(320))
                val receipt = File(store.directory, "capture_receipt.json")
                val evidence = CaptureReceipt(store.directory, store.id)
                check(SessionRecovery.preview(store)["rpoKnown"] == false)
                evidence.save(160, 160, "recording", true)
                val estimated = SessionRecovery.preview(store)
                check(estimated["rpoKnown"] == true && estimated["rpoHasGap"] == false)
                check(estimated["rpoMs"] == 300L && estimated["rpoPass"] == true)
                val valid = receipt.readText()
                for (invalid in listOf(
                    "{",
                    valid + "trailing",
                    valid.replace("session_legacy", "other"),
                    valid.replace("160", "160.5"),
                    valid.replace("160", "999999999999999999")
                )) {
                    receipt.writeText(invalid)
                    val preview = SessionRecovery.preview(store)
                    check(preview["rpoKnown"] == false && preview["rpoPass"] == false)
                    check(preview["rpoHasGap"] == false && preview["rpoIsUpperBound"] == false)
                }
                for (n in 1..2) {
                    val result = SessionRecovery.recover(store)
                    check(result["rpoKnown"] == false && result["rpoPass"] == false)
                    check(result["rpoHasGap"] == false && result["rpoIsUpperBound"] == false)
                }
                checks += "missing_receipt_never_claims_zero_loss"
            }
            SessionStore(File(root, "session_checkpoint"), schema, "checkpoint").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(320))
                CaptureReceipt(store.directory, store.id).save(160, 160, "recording", true)
                val report = SessionRecovery.recover(store)
                check(report["rpoKnown"] == true && report["rpoMs"] == 300L)
                check(report["rpoHasGap"] == false)
            }
            SessionStore(File(root, "session_interrupted"), schema, "interrupted").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(320))
                store.setStatus("completed_with_gaps", stopped = true)
            }
            SessionStore(File(root, "session_missing_receipt_orphan"), schema, "orphan").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(320))
                val orphan = File(store.directory, "audio/extra.pcm")
                orphan.writeBytes(ByteArray(322))
                val preview = SessionRecovery.preview(store)
                check(orphan.isFile && preview["rpoKnown"] == false && preview["rpoHasGap"] == true)
                check(preview["rpoPass"] == false && preview["rpoMs"] == 11L)
                repeat(2) {
                    val report = SessionRecovery.recover(store)
                    check(report["rpoKnown"] == false && report["rpoHasGap"] == true)
                    check(report["discardedSamples"] == 161L && report["rpoMs"] == 11L)
                }
                checks += "missing_receipt_preserves_orphan_audio_lower_bound"
            }
            SessionStore(File(root, "session_receipt_limit"), schema, "receipt").use { store ->
                store.setStatus("recording")
                val receipt = CaptureReceipt(store.directory, store.id)
                receipt.save(32000, 0, "paused", true)
                check(SessionRecovery.preview(store)["rpoPass"] == true)
                receipt.save(32001, 0, "paused", true)
                val report = SessionRecovery.recover(store)
                check(report["rpoKnown"] == true && report["rpoHasGap"] == true)
                check(report["rpoPass"] == false && report["rpoMs"] == 2001L)
                checks += "receipt_boundary_rounds_up_positive_fraction"
            }
            SessionStore(File(root, "session_stopping"), schema, "stopping").use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(320))
                val pending = store.addCapture("image", elapsedNs = 1, epoch = "stop")
                val saved = store.addCapture("image", elapsedNs = 2, epoch = "stop")
                store.commitImage(saved["eventId"].toString(), jpeg)
                store.finishPendingImages()
                store.failImage(saved["eventId"].toString(), "late cancellation")
                check(store.captureEvents().none { it["captureState"] == "pending" })
                check(
                    store.captureEvents().first {
                        it["eventId"] == saved["eventId"]
                    }["captureState"] ==
                        "committed"
                )
                check(
                    runCatching {
                        store.commitImage(pending["eventId"].toString(), jpeg)
                    }.isFailure
                )
                checks += "stop_settles_pending_photos_and_late_cancel_preserves_committed_image"
            }
            SessionStore(File(root, "session_corrupt"), schema, "corrupt").use { store ->
                store.setStatus("recording")
                val pcm = store.commitPcm(ByteArray(320))
                File(pcm["path"].toString()).writeBytes(byteArrayOf(1, 2))
                val report = SessionRecovery.recover(store)
                check(report["corruptChunks"] == 1 && report["rpoPass"] == false)
                check(report["rpoKnown"] == false && report["rpoHasGap"] == true)
                check(report["discardedSamples"] == 160L && report["rpoMs"] == 10L)
                check(SessionRecovery.recover(store)["rpoHasGap"] == true)
                check(File(pcm["path"].toString()).readBytes().contentEquals(byteArrayOf(1, 2)))
                check(store.highWater() == 0L && store.status() == "completed_with_gaps")
                check(store.chunks().isEmpty() && store.summary()["exportAvailable"] == false)
                check(store.number("SELECT COUNT(*) FROM chunks") == 1L)
                checks += "corrupt_first_block_retained_no_playable_audio"
            }
            val list = SessionStore.list(root).associateBy { it["sessionId"] }
            val unconfirmed = setOf("session_legacy", "session_checkpoint")
            val confirmed = setOf(
                "session_interrupted",
                "session_missing_receipt_orphan",
                "session_receipt_limit",
                "session_corrupt"
            )
            for (id in unconfirmed + confirmed) {
                SessionStore(SessionStore.resolve(root, File(root, id).path)).use { reopened ->
                    val facts = reopened.summary()
                    check(facts["hasConfirmedGaps"] == true && "recoveryGapUnconfirmed" !in facts)
                    val expected = if (id in unconfirmed) facts + ("recoveryGapUnconfirmed" to true) else facts
                    check(reopened.productSummary() == expected) { "Unexpected local recovery summary for $id" }
                    check(list.getValue(id) == expected) { "Unexpected recording list summary for $id" }
                }
            }
            checks += "reopened_and_listed_recovery_distinguish_evidence_without_changing_exports"
            verifyDamagedAudio(root, schema)
            verifyArchiveBounds(root, schema, jpeg)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun verifyDamagedAudio(root: File, schema: String) {
        val transfer = SessionArchive(context, root, File(root, "exports"), { 10_000_000_000 })
        for (fault in listOf("missing", "truncated", "checksum")) {
            val directory = File(root, "session_damaged_$fault")
            val audio = List(3) { i -> ByteArray(32000) { (i + 1).toByte() } }
            val files = SessionStore(directory, schema, fault).use { store ->
                store.setStatus("recording")
                val chunks = audio.map { File(store.commitPcm(it).str("path")) }
                store.addCapture("bookmark", elapsedNs = 20, epoch = "test")
                store.commitTranscript(
                    mapOf(
                        "sessionId" to store.id,
                        "segmentId" to "tail",
                        "startSample" to 32000L,
                        "endSample" to 48000L,
                        "text" to "outside"
                    )
                )
                when (fault) {
                    "missing" -> check(chunks[1].delete())
                    "truncated" -> chunks[1].writeBytes(audio[1].copyOf(200))
                    "checksum" -> chunks[1].writeBytes(ByteArray(32000))
                }
                val result = SessionRecovery.recover(store)
                check(result["lastCommittedSample"] == 16000L && result["corruptChunks"] == 1)
                check(result["discardedSamples"] == 32000L && result["rpoPass"] == false)
                check(result["state"] == "completed_with_gaps")
                chunks
            }
            SessionStore(directory).use { store ->
                store.verifyChunks()
                check(store.highWater() == 16000L && store.chunks().single().str("path") == files[0].path)
                check(store.chunks(16000L).isEmpty())
                check(store.number("SELECT COUNT(*) FROM chunks") == 3L)
                check(store.number("SELECT COUNT(*) FROM transcript_segments") == 1L)
                check(store.captureEvents().size == 1)
                check(store.timeline().none { it["segmentId"] == "tail" || it.num("sampleOffset") > 16000L })
                check(SessionRecovery.recover(store)["corruptChunks"] == 1)
                check(store.summary()["recoveryCount"] == 1L)
                store.commitTranscript(
                    mapOf(
                        "sessionId" to store.id,
                        "segmentId" to "prefix",
                        "startSample" to 0L,
                        "endSample" to 16000L,
                        "text" to "inside"
                    )
                )
            }
            val failure = runCatching { transfer.export(directory.path) }.exceptionOrNull()
            check(failure?.transferCode() == "transfer_audio_boundary")
            val wav = transfer.share(directory.name, "audio").readBytes()
            check(wav.copyOfRange(44, wav.size).contentEquals(audio[0]))
            check(files[0].readBytes().contentEquals(audio[0]) && files[2].readBytes().contentEquals(audio[2]))
            when (fault) {
                "missing" -> check(!files[1].exists())
                "truncated" -> check(files[1].readBytes().contentEquals(audio[1].copyOf(200)))
                "checksum" -> check(files[1].readBytes().contentEquals(ByteArray(32000)))
            }
            checks += "recovery_verified_prefix_$fault"
        }
    }

    private fun verifyArchiveBounds(root: File, schema: String, jpeg: ByteArray) {
        val exports = File(root, "bounded_exports")
        val transfer = SessionArchive(context, root, exports, { 10_000_000_000 })
        for (kind in listOf("bookmark", "thought", "image", "crossing", "gap", "fill", "boundary")) {
            val directory = File(root, "session_bound_$kind")
            SessionStore(directory, schema, kind).use { store ->
                store.setStatus("recording")
                store.commitPcm(ByteArray(32000))
                if (kind == "boundary") store.addCapture("bookmark", elapsedNs = 10, epoch = "test")
                val damaged = File(store.commitPcm(ByteArray(32000)).str("path"))
                store.event("audio_route_changed")
                when (kind) {
                    "bookmark", "thought", "image" -> {
                        val row = store.addCapture(kind, "note", 20, "test")
                        if (kind == "image") store.commitImage(row.str("eventId"), jpeg)
                    }
                    "crossing", "boundary" -> store.commitTranscript(
                        mapOf(
                            "sessionId" to store.id,
                            "segmentId" to "final",
                            "startSample" to 8000L,
                            "endSample" to if (kind == "boundary") 16000L else 16001L,
                            "text" to "test"
                        )
                    )
                    "gap" -> store.event(
                        "bailian_transcription_gap",
                        8000L,
                        mapOf("fromSample" to 8000L, "toSample" to 16001L)
                    )
                    "fill" -> store.event(
                        "bailian_transcription_gap_filled",
                        8000L,
                        mapOf(
                            "fromSample" to 8000L,
                            "toSample" to 16000L,
                            "modelId" to "test",
                            "segments" to listOf(mapOf("startSample" to 8000L, "endSample" to 16001L, "text" to "test"))
                        )
                    )
                }
                check(damaged.delete())
                check(SessionRecovery.recover(store)["lastCommittedSample"] == 16000L)
            }
            if (kind == "boundary") {
                val archive = File(transfer.export(directory.path).str("archivePath"))
                val preview = archive.inputStream().use { transfer.prepare(it, archive.name) }
                val copy = transfer.commit(preview.str("token"), true)
                SessionStore(File(copy.str("directory"))).use { store ->
                    val timeline = store.timeline()
                    check(store.highWater() == 16000L && timeline.none { it["type"] == "audio_route_changed" })
                    check(timeline.single { it["type"] == "bookmark" }.num("sampleOffset") == 16000L)
                    check(timeline.single { it["kind"] == "transcript" }.num("endSample") == 16000L)
                }
            } else {
                val database = File(directory, "session.sqlite")
                val before = StoredSessionZip.sha(database)
                val failure = runCatching { transfer.export(directory.path) }.exceptionOrNull()
                check(failure?.transferCode() == "transfer_audio_boundary") { "Expected boundary failure for $kind" }
                check(exports.listFiles().isNullOrEmpty() && StoredSessionZip.sha(database) == before)
                if (kind == "image") check(File(directory, "assets").listFiles()!!.single().readBytes().contentEquals(jpeg))
            }
            checks += "recovered_archive_$kind"
        }
    }

    fun capture(crash: Boolean = false, enduranceSeconds: Int = 0) {
        instrumentation.runOnMainSync {
            context.startActivity(
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }
        SystemClock.sleep(2000)
        val runtime = RecordingRuntime.get(context)
        try {
            call {
                runtime.start(
                    if (crash) {
                        "M3b 进程退出验收"
                    } else if (enduranceSeconds >=
                        1800
                    ) {
                        "M3b 长录音验收"
                    } else if (enduranceSeconds > 0) {
                        "M3b 锁屏短测"
                    } else {
                        "M3b 中断恢复短测"
                    },
                    it
                )
            }
            SystemClock.sleep(2300)
            val first = call { runtime.addCapture("bookmark", reply = it) } as Map<*, *>
            call { runtime.addCapture("thought", "M3b 公开测试随想", reply = it) }
            val rejected = runCatching { call { runtime.addCapture("thought", " ", reply = it) } }
            check(rejected.isFailure && runtime.latest["state"] == "recording")
            checks += "invalid_annotation_does_not_interrupt_microphone"
            if (crash) {
                SystemClock.sleep(1300)
                runtime.crashForRecoveryTest()
                SystemClock.sleep(10000)
                error("Crash injection did not terminate the process")
            }
            call { runtime.interruptForTest("M3b 模拟系统静音", it) }
            val interrupted = runtime.latest
            check(
                interrupted["state"] == "interrupted" &&
                    interrupted["capturedMs"] == interrupted["committedMs"]
            )
            SystemClock.sleep(650)
            check(runtime.latest["capturedMs"] == interrupted["capturedMs"])
            call { runtime.resume(it) }
            SystemClock.sleep(1400)
            call { runtime.setAvailableStorageForTest(0, it) }
            SystemClock.sleep(350)
            check(runtime.latest["state"] == "interrupted")
            check(runtime.latest["capturedMs"] == runtime.latest["committedMs"])
            call { runtime.setAvailableStorageForTest(null, it) }
            call { runtime.resume(it) }
            SystemClock.sleep(600)
            checks += "low_storage_guard_stops_input_and_preserves_tail"
            call { runtime.pause(it) }
            val paused = runtime.latest
            val mark = call { runtime.addCapture("bookmark", reply = it) } as Map<*, *>
            SystemClock.sleep(500)
            check(runtime.latest["capturedMs"] == paused["capturedMs"])
            check((mark["sampleOffset"] as Long) >= (first["sampleOffset"] as Long))
            call { runtime.resume(it) }
            if (enduranceSeconds > 0) {
                check(enduranceSeconds in 10..14400)
                shell("input keyevent KEYCODE_HOME")
                shell("input keyevent KEYCODE_SLEEP")
                val deadline = SystemClock.elapsedRealtime() + (enduranceSeconds + 120) * 1000L
                var reported = -1L
                while ((runtime.latest["capturedMs"] as Number).toLong() <
                    enduranceSeconds * 1000L
                ) {
                    check(runtime.latest["state"] == "recording") {
                        "Endurance capture interrupted"
                    }
                    check(SystemClock.elapsedRealtime() < deadline) {
                        "Endurance sample clock stalled"
                    }
                    SystemClock.sleep(1000)
                    val minute = (runtime.latest["capturedMs"] as Number).toLong() / 60000
                    if (minute != reported) {
                        reported = minute
                        instrumentation.sendStatus(
                            1,
                            Bundle().apply {
                                putString("stream", "M3b captured minutes: $minute\n")
                            }
                        )
                    }
                }
            } else {
                SystemClock.sleep(1200)
            }
            if (enduranceSeconds == 0) {
                val directory = File(runtime.latest["directory"].toString())
                SessionStore(directory).use { store ->
                    // Inject a real SQLite rollback *after* session_stopped was inserted.
                    store.db.execSQL(
                        """CREATE TRIGGER fail_final_commit BEFORE UPDATE OF status ON session
                            WHEN NEW.status IN ('completed','completed_with_gaps')
                            BEGIN SELECT RAISE(ABORT, 'stop rollback test'); END"""
                    )
                    try {
                        check(runCatching { call { runtime.stop(it) } }.isFailure)
                        check(runtime.active && runtime.latest["state"] == "interrupted")
                        check(store.status() == "interrupted")
                        check(store.timeline().none { it["type"] == "session_stopped" })
                    } finally {
                        store.db.execSQL("DROP TRIGGER fail_final_commit")
                    }
                }
                checks += "final_commit_failure_is_retryable"
            }
            val stopped = call { runtime.stop(it) } as Map<*, *>
            check(stopped["state"] == "completed_with_gaps")
            check(stopped["capturedMs"] == stopped["committedMs"])
            SessionStore(File(stopped["directory"].toString())).use { store ->
                store.verifyChunks()
                check(!runtime.active && store.status() == stopped["state"])
                check(store.timeline().count { it["type"] == "session_stopped" } == 1)
                check(store.timeline().any { it["type"] == "audio_interruption_began" })
                check(store.timeline().any { it["type"] == "audio_interruption_ended" })
                val receipt = CaptureReceipt.read(store.directory)!!
                check(receipt.getLong("receivedSamples") == store.highWater())
                check(
                    store.summary()["bookmarkCount"] == 2L && store.summary()["thoughtCount"] == 1L
                )
                if (enduranceSeconds > 0) {
                    val metrics = store.timeline().last {
                        it["type"] == "session_stopped"
                    }["payload"] as Map<*, *>
                    val off = (metrics["backgroundOrScreenOffSamples"] as Number).toLong()
                    if (enduranceSeconds >= 1800) check(off.toDouble() / store.highWater() >= 0.95)
                    check(store.highWater() >= enduranceSeconds * 16000L)
                    instrumentation.sendStatus(
                        1,
                        Bundle().apply {
                            putString(
                                "stream",
                                "M3b sample metrics: ${org.json.JSONObject(metrics)}\n"
                            )
                        }
                    )
                }
            }
            checks += "real_interrupt_resume_preserves_gap_and_all_received_samples"
            checks += "paused_annotations_keep_sample_clock"
        } finally {
            runCatching { call { runtime.setAvailableStorageForTest(null, it) } }
            if (runtime.active) runCatching { call { runtime.stop(it) } }
            if (enduranceSeconds > 0) shell("input keyevent KEYCODE_WAKEUP")
        }
    }

    private fun shell(command: String) {
        android.os.ParcelFileDescriptor.AutoCloseInputStream(
            instrumentation.uiAutomation.executeShellCommand(command)
        ).use {
            it.readBytes()
        }
    }

    private fun call(operation: (NativeReply) -> Unit): Any? {
        val latch = CountDownLatch(1)
        var result: Result<Any?>? = null
        instrumentation.runOnMainSync {
            operation {
                result = it
                latch.countDown()
            }
        }
        check(latch.await(20, TimeUnit.SECONDS)) { "Native callback timeout" }
        return result!!.getOrThrow()
    }
}
