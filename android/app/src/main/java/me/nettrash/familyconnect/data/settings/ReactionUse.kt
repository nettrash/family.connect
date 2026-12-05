/*
 * ReactionUse.kt
 * Family Connect (Android)
 *
 * One emoji the reader has reacted with and how often (#135), and the text
 * the usage record is stored as.
 */

package me.nettrash.familyconnect.data.settings

/**
 * One entry of the usage record, which is kept most recent first. The rule
 * that maintains it is ui/chat/ReactionUsage.kt.
 *
 * A Long, because the shared rule counts in an unsigned 32-bit number
 * (web/text/src/emoji_search.rs, `Usage`) and its ceiling does not fit an Int.
 */
data class ReactionUse(val emoji: String, val count: Long) {
    companion object {
        /**
         * One entry per line, the count FIRST: `3 🔥`. An emoji can hold a
         * digit, `#` or `*` (the keycaps do), so nothing put AFTER it is a
         * safe separator; with the count in front, everything behind the
         * first space is the emoji, and no emoji holds a line break.
         */
        fun encode(usage: List<ReactionUse>): String =
            usage.joinToString("\n") { "${it.count} ${it.emoji}" }

        /**
         * Never throws: a line that is not `<count> <emoji>` is skipped, like
         * the block list's `toLongOrNull`. What the entries may BE is the
         * rule's business, not the codec's.
         */
        fun decode(stored: String?): List<ReactionUse> = stored.orEmpty().lineSequence()
            .mapNotNull { line ->
                val count = line.substringBefore(' ', "").toLongOrNull() ?: return@mapNotNull null
                ReactionUse(line.substringAfter(' '), count)
            }
            .toList()
    }
}
