package org.hohu.momentai

/** Only for rendered text. Never add synthetic transcript rows to v1 archives. */
internal object PortableGapText {
    private const val GAP = "bailian_transcription_gap"
    private const val REPAIR = "bailian_transcription_gap_filled"
    private const val PATCH = "gapTranscript"

    private fun Map<*, *>.sample(key: String): Long? = when (val n = get(key)) {
        is Long -> n
        is Int -> n.toLong()
        else -> null
    }

    private fun range(row: JsonMap): Pair<Long, Long>? {
        val data = row["payload"] as? Map<*, *> ?: return null
        val start = data.sample("fromSample") ?: return null
        val end = data.sample("toSample") ?: return null
        if (start < 0 || end <= start || row.sample("sampleOffset") != start) return null
        return start to end
    }

    private fun pieces(row: JsonMap, start: Long, end: Long): List<JsonMap>? {
        val data = row["payload"] as? Map<*, *> ?: return null
        if ((data["modelId"] as? String).isNullOrBlank()) return null
        val segments = data["segments"] as? List<*> ?: return null
        if (segments.isEmpty()) return null
        var cursor = start
        return segments.map {
            val part = it as? Map<*, *> ?: return null
            val first = part.sample("startSample") ?: return null
            val last = part.sample("endSample") ?: return null
            val text = (part["text"] as? String)?.trim() ?: return null
            if (first < cursor || last <= first || last > end || text.isEmpty()) return null
            cursor = last
            mapOf("kind" to "transcript", "type" to PATCH, "sampleOffset" to first, "displayText" to text)
        }
    }

    fun readingRows(timeline: List<JsonMap>, canonical: JsonMap = emptyMap()): List<JsonMap> {
        val tail = if (canonical.containsKey("localTranscriptionSegments")) {
            canonical.rows("localTranscriptionSegments").map {
                mapOf("kind" to "transcript", "sampleOffset" to it["startSample"], "displayText" to it["text"])
            }
        } else {
            emptyList()
        }
        if (tail.isEmpty() && timeline.none { it["type"] == REPAIR }) return timeline
        val pending = timeline.filter { it["type"] == GAP }.mapNotNull(::range).toSet()
        val fills = mutableMapOf<Pair<Long, Long>, List<JsonMap>>()
        for (item in timeline) {
            if (item["type"] != REPAIR) continue
            val key = range(item) ?: continue
            if (key !in pending || key in fills) continue
            fills[key] = pieces(item, key.first, key.second) ?: continue
        }
        return (
            timeline.filterNot {
                it["type"] == REPAIR || (it["type"] == GAP && range(it) in fills)
            } + tail + fills.values.flatten()
            ).sortedBy { it.num("sampleOffset") }
    }

    // Match continuousTextWithGapFills. An old full transcript can already
    // contain the repaired words, and surrounding text can have been rewritten.
    fun fullText(reading: List<JsonMap>, original: String): String {
        val rows = reading.filter { it["kind"] == "transcript" }
        if (original.isNotEmpty() && rows.none { it["type"] == PATCH }) return original
        val all = rows.joinToString("\n\n") { it["displayText"].toString() }
        if (original.isEmpty() || original == all) return all
        val base = rows.filter { it["type"] != PATCH }.joinToString("\n\n") { it["displayText"].toString() }
        if (original == base) return all
        val out = StringBuilder()
        val pending = mutableListOf<String>()
        var start = 0
        var cursor = 0
        fun insertBefore(index: Int) {
            if (pending.isEmpty()) return
            val between = original.substring(cursor, index)
            var after = 0
            val missing = pending.filter {
                val match = between.indexOf(it, after)
                if (match >= 0) after = match + it.length
                match < 0
            }
            pending.clear()
            if (missing.isEmpty()) return
            out.append(original, start, index)
            if (out.isNotEmpty() && !out.endsWith("\n\n")) out.append("\n\n")
            out.append(missing.joinToString("\n\n"))
            if (index < original.length) out.append("\n\n")
            start = index
        }
        for (row in rows) {
            val text = row.str("displayText").trim()
            if (row["type"] == PATCH) {
                pending.add(text)
                continue
            }
            val index = original.indexOf(text, cursor)
            if (index < 0 || (pending.isNotEmpty() && original.indexOf(text, index + 1) >= 0)) continue
            insertBefore(index)
            cursor = index + text.length
        }
        insertBefore(original.length)
        return out.append(original, start, original.length).toString()
    }
}
