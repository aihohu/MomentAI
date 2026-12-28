package org.hohu.momentai

import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class UpdateBridgeTest {
    @get:Rule val temporary = TemporaryFolder()
    private val digest = "a".repeat(64)
    private val name = "16-$digest.apk"

    @Test fun unreadableSignaturesNeverPassOrImplyAMismatch() {
        assertThrows(IllegalStateException::class.java) { verifySigners(emptySet<String>(), emptySet()) }
        assertThrows(IllegalStateException::class.java) { verifySigners(setOf("a"), emptySet()) }
        assertThrows(IllegalStateException::class.java) { verifySigners(emptySet(), setOf("a")) }
    }

    @Test fun requiresExactlyTheCurrentSigners() {
        verifySigners(setOf("a", "b"), setOf("b", "a"))
        assertThrows(InvalidUpdateApk::class.java) { verifySigners(setOf("a"), setOf("b")) }
        assertThrows(InvalidUpdateApk::class.java) { verifySigners(setOf("a"), setOf("a", "b")) }
    }

    @Test fun resolvesAnAliasedAppRoot() {
        val cache = temporary.newFolder("cache")
        val alias = File(temporary.root, "alias")
        Files.createSymbolicLink(alias.toPath(), cache.toPath())
        val apk = File(temporary.newFolder("cache", "MomentAIUpdates"), name)
        apk.writeText("fixture")
        assertEquals(apk.canonicalFile, cachedUpdateApk(alias, 16, digest))
    }

    @Test fun rejectsRedirectedUpdateDirectory() {
        val cache = temporary.newFolder("cache")
        val other = temporary.newFolder("other")
        File(other, name).writeText("fixture")
        Files.createSymbolicLink(File(cache, "MomentAIUpdates").toPath(), other.toPath())
        assertThrows(IllegalArgumentException::class.java) { cachedUpdateApk(cache, 16, digest) }
    }

    @Test fun rejectsMissingAndLinkedFiles() {
        val cache = temporary.newFolder("cache")
        val apk = File(temporary.newFolder("cache", "MomentAIUpdates"), name)
        assertThrows(IllegalArgumentException::class.java) { cachedUpdateApk(cache, 16, digest) }
        Files.createSymbolicLink(apk.toPath(), temporary.newFile().toPath())
        assertThrows(IllegalArgumentException::class.java) { cachedUpdateApk(cache, 16, digest) }
    }
}
