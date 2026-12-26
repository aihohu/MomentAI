package org.hohu.momentai

import org.junit.Assert.assertEquals
import org.junit.Test

class PortableGapTextTest {
    private val gap = mapOf("fromSample" to 16000L, "toSample" to 16053L)
    private fun caption(start: Long, text: String): JsonMap = mapOf(
        "kind" to "transcript",
        "sampleOffset" to start,
        "displayText" to text
    )
    private fun event(payload: JsonMap, filled: Boolean = true): JsonMap = mapOf(
        "kind" to "event",
        "sampleOffset" to 16000L,
        "type" to if (filled) "bailian_transcription_gap_filled" else "bailian_transcription_gap",
        "payload" to payload
    )
    private fun fill(end: Long = 16050L) = event(
        gap + mapOf(
            "modelId" to "fixture",
            "segments" to listOf(mapOf("startSample" to 16010L, "endSample" to end, "text" to "补齐。"))
        )
    )
    private val rows = listOf(caption(0, "原文一。"), event(gap, false), fill(), fill(), caption(16053, "原文二。"))
    private val repairedParagraphs = "原文一。\n\n补齐。\n\n原文二。"

    @Test fun mergesBySampleWithoutDuplicatingOriginalEvents() {
        val reading = PortableGapText.readingRows(rows)
        assertEquals(listOf(0L, 16010L, 16053L), reading.map { it.num("sampleOffset") })
        assertEquals(repairedParagraphs, PortableGapText.fullText(reading, ""))
        assertEquals(5, rows.size)
    }

    @Test fun retainsContinuousRefinementAndDoesNotReinsertAfterImport() {
        val reading = PortableGapText.readingRows(rows)
        val continuous = "原文一。原文二。"
        val repairedContinuous = "原文一。补齐。原文二。"
        assertEquals(repairedParagraphs, PortableGapText.fullText(reading, continuous))
        assertEquals(repairedParagraphs, PortableGapText.fullText(reading, repairedParagraphs))
        assertEquals(repairedContinuous, PortableGapText.fullText(reading, repairedContinuous))
    }

    @Test fun invalidOrOrphanFillCannotHideAnotherGap() {
        val original = event(gap, false)
        val longer = event(gap + ("toSample" to 16054L), false)
        assertEquals(listOf(original), PortableGapText.readingRows(listOf(original, fill(16054))))
        assertEquals(listOf(longer), PortableGapText.readingRows(listOf(longer, fill())))
    }

    @Test fun mixedTailKeepsItsOwnAnchorsEvenWhenWordsRepeat() {
        val tail = mapOf("startSample" to 16053L, "endSample" to 16100L, "text" to "原文一。")
        val canonical = mapOf("localFromSample" to 16053L, "localTranscriptionSegments" to listOf(tail))
        val reading = PortableGapText.readingRows(rows.dropLast(1), canonical)
        assertEquals(listOf(0L, 16010L, 16053L), reading.map { it.num("sampleOffset") })
        val expected = "原文一。\n\n补齐。\n\n原文一。"
        val repeated = "原文一。\n\n原文一。"
        assertEquals(expected, PortableGapText.fullText(reading, repeated))
        assertEquals(expected, PortableGapText.fullText(reading, expected))
    }
}
