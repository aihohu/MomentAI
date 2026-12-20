package org.hohu.momentai

import java.io.File
import java.io.RandomAccessFile
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StoredSessionZipTest {
    @get:Rule val temporary = TemporaryFolder()

    private val paths = StoredSessionZip.requiredPaths.sorted()
    private val minimum = paths.map { it to 0L }
    private fun reject(action: () -> Unit) {
        val failure = runCatching(action).exceptionOrNull()
        assertEquals("transfer_too_large", failure?.transferCode())
    }

    @Test fun archiveSizeIncludesBothUtf8HeadersAndEndRecord() {
        val overhead = 22L + paths.sumOf { 76L + 2 * it.toByteArray().size }
        assertEquals(overhead, StoredSessionZip.projectedSize(minimum))
        val audioLimit = 2_147_483_648L - overhead
        fun estimate(audio: Long) = StoredSessionZip.projectedSize(
            paths.map { it to if (it == "audio/session.wav") audio else 0L }
        )
        assertEquals(2_147_483_647L, estimate(audioLimit - 1))
        assertEquals(2_147_483_648L, estimate(audioLimit))
        reject { estimate(audioLimit + 1) }
        reject { estimate(Long.MAX_VALUE) }
        val oversized = temporary.newFile()
        RandomAccessFile(oversized, "rw").use { it.setLength(2_147_483_649L) }
        reject { StoredSessionZip(oversized).close() }
    }

    @Test fun checksCountsDirectorySizeAndNameBytesAtBothEdges() {
        val many = minimum + List(9995) { "images/i_$it.jpg" to 1L }
        StoredSessionZip.projectedSize(many.dropLast(1))
        StoredSessionZip.projectedSize(many)
        reject { StoredSessionZip.projectedSize(many + ("images/extra.jpg" to 1L)) }
        StoredSessionZip.checkDirectoryLimits(5, 4_194_303)
        StoredSessionZip.checkDirectoryLimits(5, 4_194_304)
        reject { StoredSessionZip.checkDirectoryLimits(5, 4_194_305) }
        fun estimate(n: Int) = StoredSessionZip.projectedSize(
            minimum + ("images/" + "é".repeat(114) + "x".repeat(n) + ".jpg" to 1L)
        )
        assertEquals(estimate(0) + 2, estimate(1))
        reject { estimate(2) }
    }

    @Test fun enforcesManifestAndNonAudioLimitsBeforeCreatingTheArchive() {
        for ((path, limit) in listOf(
            "manifest.json" to 2_097_152L,
            "session.md" to 20_971_520L,
            "images/i.jpg" to 20_971_520L
        )) {
            StoredSessionZip.checkEntrySize(path, limit - 1)
            StoredSessionZip.checkEntrySize(path, limit)
            reject { StoredSessionZip.checkEntrySize(path, limit + 1) }
        }
        val root = temporary.newFolder()
        val target = File(root, "output.part")
        RandomAccessFile(File(root, "manifest.json"), "rw").use { it.setLength(2_097_153L) }
        reject { StoredSessionZip.write(root, paths, target) }
        assertFalse(target.exists())
    }

    @Test fun verifiesActualArchiveBytesAndCleansUpOnDigestMismatch() {
        val root = temporary.newFolder()
        val names = paths + "images/é.jpg"
        for (path in names) {
            File(root, path).apply {
                parentFile!!.mkdirs()
                writeText(path)
            }
        }
        val expected = names.associateWith { StoredSessionZip.artifact(root, it) }
        val target = File(root, "output.part")
        File(root, "session.md").writeText("different!")
        val failure = runCatching { StoredSessionZip.write(root, names, target, expected) }.exceptionOrNull()
        assertEquals("transfer_invalid", failure?.transferCode())
        assertFalse(target.exists())
        File(root, "session.md").writeText("session.md")
        StoredSessionZip.write(root, names, target, expected)
        assertEquals(
            StoredSessionZip.projectedSize(names.map { it to File(root, it).length() }),
            target.length()
        )
        StoredSessionZip(target).use { zip ->
            val out = temporary.newFolder()
            assertEquals(expected, zip.extract(out))
            assertTrue(names.all { File(out, it).readText() == it })
        }
    }
}
