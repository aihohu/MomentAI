package org.hohu.momentai

import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/** Only files created in our private share cache are eligible for cleanup.
 * Files saved to a destination by the receiving app belong to that app. */
internal class SessionExportCache(directory: File) {
    private val root = directory.canonicalFile
    private val uuid = "[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}"
    private val batchDirectory = Regex("batch_$uuid")
    private val originalDirectory = Regex("""(session_[a-zA-Z0-9_-]+)_original_$uuid""")

    // An imported ID can itself end in "_original". Its exported archive
    // directory has session.json, whereas an original share holds only audio.
    fun originalOwner(job: File): String? {
        val owner = originalDirectory.matchEntire(job.name)?.groupValues?.get(1) ?: return null
        if (job.parentFile != root || !job.isDirectory || job != job.canonicalFile) return null
        val content = checkNotNull(job.listFiles())
        if (content.isEmpty()) return owner
        val file = content.singleOrNull() ?: return null
        return owner.takeIf { file.isFile && file.extension.lowercase() in setOf("mp3", "m4a", "wav") }
    }

    fun shareText(text: String, sessionIds: List<String>): File {
        require(text.isNotEmpty())
        check(root.isDirectory || root.mkdirs())
        val batch = if (sessionIds.isEmpty()) null else File(root, "batch_" + UUID.randomUUID())
        if (batch != null) check(batch.mkdir())
        val file = if (batch != null) File(batch, "MomentAI.txt") else File.createTempFile("MomentAI-", ".txt", root)
        try {
            if (batch != null) {
                // Commit ownership before writing any content. A receiver gets
                // a URI only for the text file, never the private ownership list.
                FileOutputStream(File(batch, "sources")).use {
                    it.write(sessionIds.distinct().joinToString("\n").toByteArray())
                    it.fd.sync()
                }
            }
            file.writeText(text)
            return file
        } catch (failure: Exception) {
            if (batch != null) batch.deleteRecursively() else file.delete()
            throw failure
        }
    }

    fun removeFor(id: String) {
        if (!root.exists()) return
        // Match full generated names: deleting session_a must never remove
        // exports of session_a_copy, or an unrelated chat's anonymous text.
        val session = Regex.escape(id)
        val individual = Regex("""${session}_$uuid[.](?:txt|md|wav|momentai)(?:[.]part)?""")
        val bundle = Regex("""(?:${session}_$uuid|[.]${session}_$uuid[.]part)""")
        for (entry in checkNotNull(root.listFiles())) {
            val original = originalOwner(entry)
            when {
                original != null -> if (original == id) check(entry.deleteRecursively())
                entry.isFile && individual.matches(entry.name) -> check(entry.delete())
                entry.isDirectory && bundle.matches(entry.name) -> {
                    check(entry.canonicalFile == entry && entry.deleteRecursively())
                }
                entry.isDirectory && batchDirectory.matches(entry.name) -> {
                    val owners = File(entry, "sources")
                    if (!owners.isFile) continue
                    check(entry.canonicalFile == entry && owners.canonicalFile == owners)
                    if (owners.useLines { lines -> lines.any { it == id } }) {
                        // Leave ownership intact on failure so a retry can still find this batch.
                        val text = File(entry, "MomentAI.txt")
                        check(!text.exists() || text.delete())
                        check(owners.delete() && entry.delete())
                    }
                }
            }
        }
    }
}
