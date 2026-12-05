/*
 * ReactionUsageTest.kt
 * Family Connect (Android)
 *
 * The capsule's habits rule (#135) against the shared vectors: a subset of
 * the `capsule` and `reaction_usage` sections of chat-vectors.json, which
 * web/text/src/emoji_search.rs and emoji.rs generate.
 */

package me.nettrash.familyconnect.ui.chat

import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.data.settings.ReactionUse
import me.nettrash.familyconnect.util.reactionEmojiKey
import org.junit.Test

class ReactionUsageTest {
    private fun usage(vararg pairs: Pair<String, Long>) = pairs.map { ReactionUse(it.first, it.second) }

    private val max = 4_294_967_295L
    private val byCount = usage("🚀" to 1, "🎉" to 2, "🔥" to 9, "🤖" to 4, "🌈" to 3)
    private val tied = usage("🚀" to 1, "🎉" to 2, "🔥" to 2, "🤖" to 2, "🌈" to 2)
    private val quickFirst = usage("👍" to 50, "🚀" to 1)

    // The stored junk: a bare U+2600, an unknown, a quick emoji, a zero and a
    // second entry for the same emoji in its catalogue spelling.
    private val dirty = usage("☀" to 3, "x" to 9, "👍" to 4, "🚀" to 0, "☀️" to 7)

    @Test
    fun aPickIsCountedAndMovesToTheFront() {
        assertThat(ReactionUsage.with(emptyList(), "")).isEmpty()
        assertThat(ReactionUsage.with(emptyList(), "🔥")).isEqualTo(usage("🔥" to 1))
        assertThat(ReactionUsage.with(usage("🔥" to 1), "🔥")).isEqualTo(usage("🔥" to 2))
        assertThat(ReactionUsage.with(usage("🔥" to 1), "🚀")).isEqualTo(usage("🚀" to 1, "🔥" to 1))
        assertThat(ReactionUsage.with(byCount, "🔥"))
            .isEqualTo(usage("🔥" to 10, "🚀" to 1, "🎉" to 2, "🤖" to 4, "🌈" to 3))
        assertThat(ReactionUsage.with(byCount, "🚀"))
            .isEqualTo(usage("🚀" to 2, "🎉" to 2, "🔥" to 9, "🤖" to 4, "🌈" to 3))
    }

    @Test
    fun aVariantIsStoredInTheCataloguesExactBytes() {
        assertThat(ReactionUsage.with(emptyList(), "☀")).isEqualTo(usage("☀️" to 1))
        assertThat(ReactionUsage.with(usage("🔥" to 1), "☀"))
            .isEqualTo(usage("☀️" to 1, "🔥" to 1))
    }

    @Test
    fun theQuickSetAndUnknownTextAreNeverCounted() {
        // "❤" is the quick heart without its U+FE0F: still the quick heart.
        for (picked in listOf("👍", "❤", "❤️", "not emoji", "")) {
            assertThat(ReactionUsage.with(emptyList(), picked)).isEmpty()
            assertThat(ReactionUsage.with(byCount, picked)).isEqualTo(byCount)
        }
        assertThat(ReactionUsage.with(quickFirst, "")).isEqualTo(usage("🚀" to 1))
        assertThat(ReactionUsage.with(quickFirst, "👍")).isEqualTo(usage("🚀" to 1))
        assertThat(ReactionUsage.with(quickFirst, "🔥")).isEqualTo(usage("🔥" to 1, "🚀" to 1))
        assertThat(ReactionUsage.with(quickFirst, "🚀")).isEqualTo(usage("🚀" to 2))
    }

    @Test
    fun storedJunkIsDroppedAndARepeatedEntryKeepsItsFirstCount() {
        assertThat(ReactionUsage.with(dirty, "")).isEqualTo(usage("☀️" to 3))
        assertThat(ReactionUsage.with(dirty, "👍")).isEqualTo(usage("☀️" to 3))
        assertThat(ReactionUsage.with(dirty, "☀")).isEqualTo(usage("☀️" to 4))
        assertThat(ReactionUsage.with(dirty, "🚀")).isEqualTo(usage("🚀" to 1, "☀️" to 3))
        assertThat(ReactionUsage.quickExtras(dirty)).containsExactly("☀️")
        // Not in the shared vectors, whose counts cannot be negative.
        assertThat(ReactionUsage.with(usage("🔥" to -1), "")).isEmpty()
    }

    @Test
    fun aCountStopsAtTheSharedCeilingAndNeverWraps() {
        assertThat(ReactionUsage.MAX_COUNT).isEqualTo(max)
        assertThat(ReactionUsage.with(usage("🔥" to max), "")).isEqualTo(usage("🔥" to max))
        assertThat(ReactionUsage.with(usage("🔥" to max), "🔥")).isEqualTo(usage("🔥" to max))
        assertThat(ReactionUsage.with(usage("🔥" to max), "🚀")).isEqualTo(usage("🚀" to 1, "🔥" to max))
        assertThat(ReactionUsage.with(usage("🔥" to max - 1), "🔥")).isEqualTo(usage("🔥" to max))
        // A stored number past the ceiling, which only a damaged file holds.
        assertThat(ReactionUsage.with(usage("🔥" to Long.MAX_VALUE), "🔥")).isEqualTo(usage("🔥" to max))
    }

    @Test
    fun theRecordKeepsThirtyTwoAndDropsTheOldest() {
        val quick = QUICK_REACTIONS.map(::reactionEmojiKey)
        val many = EMOJI_CATALOG.flatMap { it.emoji }.distinct()
            .filter { reactionEmojiKey(it) !in quick }
            .take(ReactionUsage.LIMIT + 1)
            .map { ReactionUse(it, 2) }
        assertThat(many).hasSize(33)
        assertThat(ReactionUsage.with(many, "")).isEqualTo(many.take(32))

        val picked = many.last().emoji
        val result = ReactionUsage.with(many, picked)
        assertThat(result).hasSize(32)
        assertThat(result[0]).isEqualTo(ReactionUse(picked, 3))
        assertThat(result[1]).isEqualTo(many[0])
        assertThat(result).doesNotContain(many[31])
    }

    @Test
    fun theCapsuleAddsTheLastUsedThenTheThreeMostUsed() {
        assertThat(ReactionUsage.quickExtras(emptyList())).isEmpty()
        assertThat(ReactionUsage.quickExtras(usage("🔥" to 1))).containsExactly("🔥")
        // Last used first whatever its count, then by count.
        assertThat(ReactionUsage.quickExtras(byCount)).containsExactly("🚀", "🔥", "🤖", "🌈").inOrder()
        // A tie goes to the one used more recently.
        assertThat(ReactionUsage.quickExtras(tied)).containsExactly("🚀", "🎉", "🔥", "🤖").inOrder()
        // Never the quick set.
        assertThat(ReactionUsage.quickExtras(quickFirst)).containsExactly("🚀")
        assertThat(ReactionUsage.quickExtras(usage("🔥" to max))).containsExactly("🔥")
    }

    @Test
    fun theCapsuleIsTheQuickSetThenMyHabitsThenMyReaction() {
        val quick = listOf("❤️", "👍", "👎", "😂", "😮", "😢")
        assertThat(QUICK_REACTIONS).isEqualTo(quick)
        val cases = listOf(
            Triple(null, emptyList(), quick),
            Triple("❤️", emptyList(), quick),
            Triple("🤖", emptyList(), quick + "🤖"),
            Triple(null, listOf("🔥", "🎉"), quick + listOf("🔥", "🎉")),
            Triple("❤️", listOf("🔥", "🎉"), quick + listOf("🔥", "🎉")),
            // Mine is neither: still last. Mine is a habit: not twice.
            Triple("🤖", listOf("🔥", "🎉"), quick + listOf("🔥", "🎉", "🤖")),
            Triple("🎉", listOf("🔥", "🎉"), quick + listOf("🔥", "🎉")),
            // A habit that is already in the quick set is not offered twice.
            Triple(null, listOf("👍", "🔥"), quick + "🔥"),
            Triple("🎉", listOf("👍", "🔥"), quick + listOf("🔥", "🎉")),
        )
        for ((mine, extras, emojis) in cases) {
            assertThat(ReactionUsage.capsule(mine, extras)).containsExactlyElementsIn(emojis).inOrder()
        }
        // A bare U+2764 is not the quick heart: it is its own reaction, so
        // it gets its own slot to be tapped off from.
        assertThat(ReactionUsage.capsule("❤", emptyList()).last()).isEqualTo("❤")
    }

    @Test
    fun theStoredTextRoundTripsEveryCatalogueEmoji() {
        val all = EMOJI_CATALOG.flatMap { it.emoji }.distinct()
            .mapIndexed { index, emoji -> ReactionUse(emoji, index + 1L) } + ReactionUse("🔥", max)
        assertThat(all.size).isGreaterThan(700)
        assertThat(ReactionUse.decode(ReactionUse.encode(all))).isEqualTo(all)
        // No catalogue emoji holds a digit or a space today. The keycaps do,
        // and a ZWJ sequence could be given any spelling: the text must not
        // depend on what the catalogue happens to list.
        val awkward = listOf(ReactionUse("1️⃣", 12), ReactionUse("#️⃣", 1), ReactionUse("3 4", 5))
        assertThat(ReactionUse.decode(ReactionUse.encode(awkward))).isEqualTo(awkward)
        assertThat(ReactionUse.decode(null)).isEmpty()
        assertThat(ReactionUse.decode("")).isEmpty()
        assertThat(ReactionUse.encode(emptyList())).isEmpty()
    }
}
