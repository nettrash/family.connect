/*
 * FamilyFactsTest.kt
 * Family Connect (Android)
 *
 * The rules of the family's own assistant this device decides
 * (docs/protocol.md, "The family's own assistant", #168): the text as the
 * server keeps and counts it, who is offered Add, Remove and Remove all,
 * which messages offer "Add to family facts", the cut a long message gets,
 * and what each refusal says. The same vectors as iOS's FamilyFactsTests
 * and `fc_text::facts`, so the clients agree on every one.
 */

package me.nettrash.familyconnect.util

import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.util.FamilyFacts.Action
import me.nettrash.familyconnect.util.FamilyFacts.AddedBy
import me.nettrash.familyconnect.util.FamilyFacts.Check
import me.nettrash.familyconnect.util.FamilyFacts.Failure
import org.junit.Test
import java.io.IOException

class FamilyFactsTest {

    // -- The text, as the server keeps it ----------------------------------------------

    @Test
    fun `line endings fold to one newline and both ends are trimmed`() {
        assertThat(FamilyFacts.normalize("  Mia\r\nis\rallergic\n  ")).isEqualTo("Mia\nis\nallergic")
        assertThat(FamilyFacts.normalize("\r\n\r\n")).isEmpty()
        // Inside the text, whitespace is kept as it was typed.
        assertThat(FamilyFacts.normalize("a  \t b")).isEqualTo("a  \t b")
    }

    @Test
    fun `trimming is Unicode White_Space, as Rust's trim`() {
        // NEL and the no-break spaces are White_Space; Kotlin's trim would
        // keep NEL and remove the information separators instead.
        assertThat(FamilyFacts.normalize("\u0085 Mia　 ")).isEqualTo("Mia")
        assertThat(FamilyFacts.normalize("\u001FMia")).isEqualTo("\u001FMia")
    }

    @Test
    fun `a character is a code point`() {
        assertThat(FamilyFacts.length("Mia")).isEqualTo(3)
        assertThat(FamilyFacts.length("😀😀")).isEqualTo(2)
        assertThat(FamilyFacts.length("👍🏽")).isEqualTo(2)
    }

    @Test
    fun `a fact is checked against its limit after trimming`() {
        val limit = FamilyFacts.MAX_FACT_CHARS
        assertThat(FamilyFacts.check("   ", limit)).isEqualTo(Check.Empty)
        assertThat(FamilyFacts.check(" Mia ", limit)).isEqualTo(Check.Fits(3))
        assertThat(FamilyFacts.check("a".repeat(limit), limit)).isEqualTo(Check.Fits(limit))
        assertThat(FamilyFacts.check("a".repeat(limit + 1), limit)).isEqualTo(Check.TooLong(limit + 1))
        // 500 emoji are 1000 UTF-16 units and still fit.
        assertThat(FamilyFacts.check("😀".repeat(limit), limit)).isEqualTo(Check.Fits(limit))
        // Whitespace at the ends does not count.
        assertThat(FamilyFacts.check("  " + "a".repeat(limit) + "\n", limit)).isEqualTo(Check.Fits(limit))
    }

    @Test
    fun `line breaks and tabs are allowed, other control characters are not`() {
        val limit = FamilyFacts.MAX_FACT_CHARS
        assertThat(FamilyFacts.check("a\nb\tc", limit)).isEqualTo(Check.Fits(5))
        assertThat(FamilyFacts.check("a\u0000b", limit)).isEqualTo(Check.ControlCharacter)
        assertThat(FamilyFacts.check("a\u001Bb", limit)).isEqualTo(Check.ControlCharacter)
        assertThat(FamilyFacts.check("a\u0085b", limit)).isEqualTo(Check.ControlCharacter)
        // A carriage return is folded into a newline, so it is no refusal.
        assertThat(FamilyFacts.check("a\rb", limit)).isEqualTo(Check.Fits(3))
        // At the ends, a control character that is also whitespace is trimmed.
        assertThat(FamilyFacts.check("\u000Bab\u000C", limit)).isEqualTo(Check.Fits(2))
    }

    @Test
    fun `a fact can be added only when it fits`() {
        assertThat(FamilyFacts.canAdd("Mia is allergic to peanuts.")).isTrue()
        assertThat(FamilyFacts.canAdd("  \n ")).isFalse()
        assertThat(FamilyFacts.canAdd("a".repeat(501))).isFalse()
        assertThat(FamilyFacts.canAdd("a\u0007")).isFalse()
    }

    @Test
    fun `instructions are saved when changed, and empty clears them`() {
        assertThat(FamilyFacts.canSaveInstructions("Be brief.", stored = "")).isTrue()
        assertThat(FamilyFacts.canSaveInstructions("  Be brief.\n", stored = "Be brief.")).isFalse()
        assertThat(FamilyFacts.canSaveInstructions("", stored = "Be brief.")).isTrue()
        assertThat(FamilyFacts.canSaveInstructions("  ", stored = "")).isFalse()
        assertThat(FamilyFacts.canSaveInstructions("a".repeat(2000), stored = "")).isTrue()
        assertThat(FamilyFacts.canSaveInstructions("a".repeat(2001), stored = "")).isFalse()
        assertThat(FamilyFacts.canSaveInstructions("a\u0000", stored = "")).isFalse()
    }

    // -- Who is offered what ---------------------------------------------------------

    @Test
    fun `add is the owner's, or everyone's when the family says so`() {
        assertThat(FamilyFacts.mayAdd(serverFacts = true, isOwner = true, editors = "owner")).isTrue()
        assertThat(FamilyFacts.mayAdd(serverFacts = true, isOwner = false, editors = "owner")).isFalse()
        assertThat(FamilyFacts.mayAdd(serverFacts = true, isOwner = false, editors = "members")).isTrue()
        // A value this client does not know is the owner alone.
        assertThat(FamilyFacts.mayAdd(serverFacts = true, isOwner = false, editors = "everyone")).isFalse()
        // Nobody adds where the server keeps no facts.
        assertThat(FamilyFacts.mayAdd(serverFacts = false, isOwner = true, editors = "members")).isFalse()
    }

    @Test
    fun `remove is the author's, and the owner's on every fact`() {
        assertThat(FamilyFacts.mayRemove(addedBy = 7, myUserId = 7, isOwner = false)).isTrue()
        assertThat(FamilyFacts.mayRemove(addedBy = 8, myUserId = 7, isOwner = false)).isFalse()
        assertThat(FamilyFacts.mayRemove(addedBy = 8, myUserId = 7, isOwner = true)).isTrue()
        assertThat(FamilyFacts.mayRemove(addedBy = 7, myUserId = null, isOwner = false)).isFalse()
    }

    @Test
    fun `remove all is the owner's, with something to remove`() {
        assertThat(FamilyFacts.mayRemoveAll(isOwner = true, count = 1)).isTrue()
        assertThat(FamilyFacts.mayRemoveAll(isOwner = true, count = 0)).isFalse()
        assertThat(FamilyFacts.mayRemoveAll(isOwner = false, count = 3)).isFalse()
    }

    @Test
    fun `the byline names you, a member, or a former member`() {
        val names = mapOf(8L to "Anna")
        assertThat(FamilyFacts.addedBy(7, myUserId = 7, names = names)).isEqualTo(AddedBy.You)
        assertThat(FamilyFacts.addedBy(8, myUserId = 7, names = names)).isEqualTo(AddedBy.Named("Anna"))
        assertThat(FamilyFacts.addedBy(9, myUserId = 7, names = names)).isEqualTo(AddedBy.FormerMember)
    }

    // -- A message, as a fact --------------------------------------------------------

    @Test
    fun `a message offers it only with words, for somebody who may add`() {
        assertThat(FamilyFacts.offersFromMessage("Dinner at 7", isMine = true, isRecording = false, isCall = false, mayAdd = true)).isTrue()
        assertThat(FamilyFacts.offersFromMessage("Dinner at 7", isMine = true, isRecording = false, isCall = false, mayAdd = false)).isFalse()
        // Only on the reader's own message (#262): somebody else's words are not theirs to hand on.
        assertThat(FamilyFacts.offersFromMessage("Dinner at 7", isMine = false, isRecording = false, isCall = false, mayAdd = true)).isFalse()
        // An uncaptioned photo, a voice message or a video message: no words.
        assertThat(FamilyFacts.offersFromMessage("  ", isMine = true, isRecording = false, isCall = false, mayAdd = true)).isFalse()
        assertThat(FamilyFacts.offersFromMessage("", isMine = true, isRecording = true, isCall = false, mayAdd = true)).isFalse()
        // A call's record carries a placeholder body, never words.
        assertThat(FamilyFacts.offersFromMessage("Call", isMine = true, isRecording = false, isCall = true, mayAdd = true)).isFalse()
    }

    @Test
    fun `a short message is taken whole, trimmed`() {
        assertThat(FamilyFacts.prefill("  Mia is 7.\r\n")).isEqualTo(FamilyFacts.Prefill("Mia is 7.", wasCut = false))
        val exactly = "a".repeat(500)
        assertThat(FamilyFacts.prefill(exactly)).isEqualTo(FamilyFacts.Prefill(exactly, wasCut = false))
    }

    @Test
    fun `a long message is cut to 500 characters and says so`() {
        val cut = FamilyFacts.prefill("a".repeat(600))
        assertThat(cut.wasCut).isTrue()
        assertThat(cut.text).isEqualTo("a".repeat(500))
        assertThat(FamilyFacts.canAdd(cut.text)).isTrue()
    }

    @Test
    fun `the cut never splits a character in two`() {
        // 499 letters, then a two-code-point emoji that would straddle 500.
        val cut = FamilyFacts.prefill("a".repeat(499) + "👍🏽" + "b".repeat(10))
        assertThat(cut.wasCut).isTrue()
        assertThat(cut.text).isEqualTo("a".repeat(499))
        // Whitespace where the cut fell is trimmed again.
        val spaced = FamilyFacts.prefill("a".repeat(499) + " " + "b".repeat(10))
        assertThat(spaced.text).isEqualTo("a".repeat(499))
    }

    // -- Refusals --------------------------------------------------------------------

    private fun refused(status: Int, code: String?) = ApiResult.HttpError(status, code, "server words")

    @Test
    fun `each refusal is said in words`() {
        assertThat(FamilyFacts.failure(refused(409, "facts_full"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_facts_full))
        assertThat(FamilyFacts.failure(refused(403, "facts_allowance_used"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_facts_allowance_used))
        assertThat(FamilyFacts.failure(refused(403, "facts_unavailable"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_facts_unavailable))
        assertThat(FamilyFacts.failure(refused(403, "not_fact_author"), Action.REMOVE))
            .isEqualTo(Failure.Message(R.string.e_not_fact_author))
        assertThat(FamilyFacts.failure(refused(400, "validation"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_fact_validation))
    }

    @Test
    fun `not the owner says what was refused`() {
        assertThat(FamilyFacts.failure(refused(403, "not_family_owner"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_facts_add_owner_only))
        assertThat(FamilyFacts.failure(refused(403, "not_family_owner"), Action.REMOVE_ALL))
            .isEqualTo(Failure.Message(R.string.e_facts_remove_all_owner_only))
    }

    @Test
    fun `consent and an already-removed fact are not errors to show`() {
        assertThat(FamilyFacts.failure(refused(403, "assistant_consent_required"), Action.ADD))
            .isEqualTo(Failure.ConsentRequired)
        assertThat(FamilyFacts.failure(refused(404, "fact_not_found"), Action.REMOVE))
            .isEqualTo(Failure.AlreadyGone)
    }

    @Test
    fun `an unanswered request is the network, whatever the action`() {
        val unreachable = Failure.Message(R.string.e_unreachable)
        assertThat(FamilyFacts.failure(ApiResult.NetworkError(IOException()), Action.LOAD)).isEqualTo(unreachable)
        assertThat(FamilyFacts.failure(refused(503, null), Action.ADD)).isEqualTo(unreachable)
        assertThat(FamilyFacts.failure(refused(429, null), Action.REMOVE)).isEqualTo(unreachable)
        // A server error carrying one of the codes is still the server's trouble.
        assertThat(FamilyFacts.failure(refused(500, "facts_full"), Action.ADD)).isEqualTo(unreachable)
    }

    @Test
    fun `anything else is a failed load or a refusal`() {
        assertThat(FamilyFacts.failure(refused(403, "not_in_family"), Action.LOAD))
            .isEqualTo(Failure.Message(R.string.e_facts_load_failed))
        assertThat(FamilyFacts.failure(refused(403, "something_new"), Action.ADD))
            .isEqualTo(Failure.Message(R.string.e_server_refused))
    }
}
