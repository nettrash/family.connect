/*
 * ReactionUsage.kt
 * Family Connect (Android)
 *
 * The reader's own habits in the quick reaction capsule (#135): the emoji
 * they used last and the ones they use most.
 */

package me.nettrash.familyconnect.ui.chat

import me.nettrash.familyconnect.data.settings.ReactionUse
import me.nettrash.familyconnect.util.reactionEmojiKey

/**
 * Android's implementation of the shared rule: `usage_with` and
 * `quick_extras` in web/text/src/emoji_search.rs, `capsule_emojis` in
 * web/text/src/emoji.rs. Every client gives the same answers; the vectors
 * are the `capsule` and `reaction_usage` sections of chat-vectors.json.
 */
internal object ReactionUsage {
    /**
     * How many emoji the usage record keeps. More than the capsule can ever
     * show, so an emoji that was used a lot is still counted after a run of
     * others.
     */
    const val LIMIT = 32

    /** How many "most used" emoji the capsule adds after the last used one. */
    const val QUICK_FREQUENT = 3

    /** The shared rule's ceiling (a u32 there): a count stops here, it never wraps. */
    const val MAX_COUNT = 4_294_967_295L

    private val quickKeys = QUICK_REACTIONS.map(::reactionEmojiKey).toSet()

    /**
     * What the capsule could ADD: an emoji in the catalogue that is not one
     * of [QUICK_REACTIONS], which are offered anyway. In the catalogue's
     * exact bytes, whichever variant was given.
     */
    private fun countable(emoji: String): String? =
        ReactionSearch.known(emoji)?.takeIf { reactionEmojiKey(it) !in quickKeys }

    /**
     * The usage record after [picked] was used once more: most recent first,
     * each emoji once with its count.
     *
     * Anything else in the stored list is dropped, and a pick the capsule
     * could not add changes nothing — so `picked = ""` only cleans. A
     * repeated entry keeps its first (most recent) count.
     */
    fun with(usage: List<ReactionUse>, picked: String): List<ReactionUse> {
        val pick = countable(picked)
        val seen = mutableSetOf<String>()
        val cleaned = mutableListOf<ReactionUse>()
        var before = 0L
        for (use in usage) {
            val emoji = countable(use.emoji) ?: continue
            if (use.count < 1 || !seen.add(emoji)) continue
            val count = use.count.coerceAtMost(MAX_COUNT)
            if (emoji == pick) before = count else cleaned.add(ReactionUse(emoji, count))
        }
        if (pick != null) cleaned.add(0, ReactionUse(pick, (before + 1).coerceAtMost(MAX_COUNT)))
        return cleaned.take(LIMIT)
    }

    /**
     * What the capsule adds to [QUICK_REACTIONS]: the emoji used last, then
     * up to [QUICK_FREQUENT] others, the most used first. Between two used
     * equally often, the one used more recently comes first.
     */
    fun quickExtras(usage: List<ReactionUse>): List<String> {
        val cleaned = with(usage, "")
        val last = cleaned.firstOrNull() ?: return emptyList()
        // sortedByDescending is stable, so the stored order (most recent
        // first) settles a tie.
        return listOf(last.emoji) +
            cleaned.drop(1).sortedByDescending { it.count }.take(QUICK_FREQUENT).map { it.emoji }
    }

    /**
     * The capsule's items: the quick set, then the reader's habits
     * ([quickExtras]), then their current reaction when it is none of those
     * — so their own reaction is always on show and can be tapped off. The
     * quick set never shifts.
     */
    fun capsule(mine: String?, extras: List<String>): List<String> {
        val emojis = QUICK_REACTIONS.toMutableList()
        for (extra in extras) if (extra !in emojis) emojis.add(extra)
        if (mine != null && mine !in emojis) emojis.add(mine)
        return emojis
    }
}
