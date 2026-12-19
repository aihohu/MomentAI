package org.hohu.momentai

import java.io.File

internal data class AudioChunkRow(val index: Long, val path: String, val samples: Long, val bytes: Long, val sha256: String)

internal data class AudioPrefix(val samples: Long, val count: Int, val damaged: Boolean)

/** Stop at the first invalid block. Read errors propagate rather than turning
 * a transient storage failure into a shorter recovered recording. */
internal fun verifyAudioPrefix(
    directory: File,
    expectedSamples: Long,
    expectedCount: Long,
    rows: Sequence<AudioChunkRow>,
    hasRetainedTail: () -> Boolean
): AudioPrefix {
    val audio = File(directory, "audio")
    val canonicalAudio = audio.canonicalFile
    var count = 0
    var samples = 0L
    for (row in rows) {
        if (count.toLong() == expectedCount) {
            return AudioPrefix(samples, count, samples != expectedSamples || !hasRetainedTail())
        }
        val file = File(directory, row.path)
        if (row.index != count.toLong() || file.parentFile != audio ||
            file.canonicalFile != File(canonicalAudio, file.name) || !file.isFile ||
            row.bytes !in 2L..16L * 1024 * 1024 || row.bytes % 2 != 0L || file.length() != row.bytes ||
            row.samples != row.bytes / 2 || row.samples > expectedSamples - samples
        ) {
            return AudioPrefix(samples, count, true)
        }
        val bytes = file.readBytes()
        if (bytes.size.toLong() != row.bytes || SessionStore.sha256(bytes) != row.sha256) {
            return AudioPrefix(samples, count, true)
        }
        samples += row.samples
        count++
    }
    return AudioPrefix(samples, count, count.toLong() != expectedCount || samples != expectedSamples)
}
