package org.hohu.momentai

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AudioPrefixTest {
    @get:Rule val temporary = TemporaryFolder()

    @Test fun brokenBlockEndsPlaybackEvenWhenLaterAudioIsIntact() {
        for (fault in listOf("missing", "truncated", "checksum", "index", "sampleCount")) {
            val directory = temporary.newFolder()
            val audio = File(directory, "audio").apply { mkdir() }
            val rows = List(3) { i ->
                val pcm = ByteArray(32000) { i.toByte() }
                File(audio, "$i.pcm").writeBytes(pcm)
                AudioChunkRow(i.toLong(), "audio/$i.pcm", 16000, 32000, SessionStore.sha256(pcm))
            }.toMutableList()
            val bad = File(audio, "1.pcm")
            when (fault) {
                "missing" -> check(bad.delete())
                "truncated" -> bad.writeBytes(ByteArray(50))
                "checksum" -> bad.writeBytes(ByteArray(32000))
                "index" -> rows.removeAt(1)
                "sampleCount" -> rows[1] = rows[1].copy(samples = 1L)
            }
            val prefix = verifyAudioPrefix(directory, 48000, 3, rows.asSequence()) { false }
            assertEquals(fault, AudioPrefix(16000, 1, true), prefix)
            assertEquals(AudioPrefix(16000, 1, false), verifyAudioPrefix(directory, 16000, 1, rows.asSequence()) { true })
            assertEquals(AudioPrefix(16000, 1, true), verifyAudioPrefix(directory, 16000, 1, rows.asSequence()) { false })
            assertEquals(32000L, File(audio, "2.pcm").length())
        }
    }

    @Test fun recoverySealCannotHideSubsequentCorruptionInRemainingAudio() {
        val directory = temporary.newFolder()
        val row = AudioChunkRow(0, "audio/0.pcm", 320, 640, "unavailable")
        val prefix = verifyAudioPrefix(directory, 320, 1, sequenceOf(row)) { true }
        assertEquals(AudioPrefix(0, 0, true), prefix)
    }
}
