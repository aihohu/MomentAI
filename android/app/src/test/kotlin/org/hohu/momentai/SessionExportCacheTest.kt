package org.hohu.momentai

import java.io.File
import java.util.UUID
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class SessionExportCacheTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun deletesOnlyOwnedArchivesAndBatchesIncludingAfterRestart() {
        val root = temporary.newFolder()
        val cache = SessionExportCache(root)
        val a = "session_a"
        val b = "session_a_copy"
        fun artifacts(id: String): List<File> {
            val name = id + "_" + UUID.randomUUID()
            val bundle = File(root, name).apply { mkdir() }
            File(bundle, "session.json").writeText("metadata")
            val original = File(root, id + "_original_" + UUID.randomUUID()).apply { mkdir() }
            File(original, "audio.mp3").writeText("audio")
            return listOf(bundle, original, File(root, ".$name.part").apply { mkdir() }) +
                listOf("momentai", "txt", "md", "wav", "wav.part", "momentai.part").map {
                    File(root, "$name.$it").apply { writeText("data") }
                }
        }
        val remove = artifacts(a) + cache.shareText("A+B", listOf(a, b)) + cache.shareText("A", listOf(a))
        val keep = artifacts(b) + artifacts("session_a_original") + cache.shareText("B", listOf(b)) +
            cache.shareText("chat", emptyList()) + File(root, "MomentAI-123.txt").apply { writeText("legacy") }
        repeat(2) { SessionExportCache(root).removeFor(a) }
        assertFalse(remove.any(File::exists))
        assertTrue(keep.all(File::exists))
    }

    @Test fun reportsCleanupFailureAndRetainsBatchOwnershipForRetry() {
        val root = temporary.newFolder()
        val cache = SessionExportCache(root)
        val batch = cache.shareText("A+B", listOf("session_a", "session_b"))
        check(batch.delete() && batch.mkdir())
        val blocker = File(batch, "blocker").apply { writeText("occupied") }
        assertTrue(runCatching { cache.removeFor("session_a") }.isFailure)
        assertTrue(File(batch.parentFile, "sources").exists())
        check(blocker.delete())
        cache.removeFor("session_a")
        assertFalse(batch.parentFile!!.exists())
    }
}
