package org.hohu.momentai

import android.icu.text.BreakIterator
import java.util.Locale

/** Match Flutter's visible-character limit, including emoji and combining marks. */
internal object RecordingTitle {
    fun valid(title: String): Boolean = title.isNotBlank() && prefix(title, 120).length == title.length

    fun prefix(title: String, limit: Int): String {
        if (title.length <= limit) return title
        val characters = BreakIterator.getCharacterInstance(Locale.ROOT)
        characters.setText(title)
        repeat(limit) {
            if (characters.next() == BreakIterator.DONE) return title
        }
        return title.substring(0, characters.current())
    }
}
