/*
 * FamilyFacts.kt
 * Family Connect (Android)
 *
 * The rules of the family's own assistant that this device decides
 * (docs/protocol.md, "The family's own assistant", #168): the owner's
 * instructions, and the facts the family saves for its assistant to know.
 *
 * Nothing is trained. The server keeps the facts, and with each question it
 * sends the five closest to that question as background. What this device
 * decides is only who is OFFERED what, how long a text may be, and what each
 * refusal says:
 *
 * - the facts screen exists where the server keeps facts (`assistant.facts`),
 *   and every member may READ the list;
 * - ADD is the owner's, or every member's while the family's
 *   `ai_facts_editors` is "members" ([mayAdd]);
 * - REMOVE is whoever added the fact, whatever that setting now says, and
 *   the owner on every fact ([mayRemove]); REMOVE ALL is the owner's
 *   ([mayRemoveAll]);
 * - a fact is at most 500 characters and the instructions 2,000, both
 *   counted as the server counts them ([check]).
 *
 * The server enforces every one of these; this copy is there so nobody is
 * offered a button that can only be refused. It mirrors iOS's FamilyFacts
 * and `fc_text::facts` (web, Linux), and the server's text rules exactly
 * where "the same" has more than one answer between Rust and the JVM —
 * whitespace is Unicode `White_Space`, a control character is Cc, and a
 * character is a code point ([GreetingPlaces] says why each).
 *
 * Kept free of Compose and Android so a plain JUnit test pins it.
 */

package me.nettrash.familyconnect.util

import androidx.annotation.StringRes
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.repo.MessageBody

object FamilyFacts {

    /** The longest fact, in characters once trimmed — the server's `AssistantFact::MAX_CHARS`. */
    const val MAX_FACT_CHARS = 500

    /** The longest instructions — the server's `MAX_AI_INSTRUCTIONS_CHARS`. */
    const val MAX_INSTRUCTIONS_CHARS = 2000

    /** `ai_facts_editors` when every member may add. */
    const val EVERY_MEMBER = "members"

    /** `ai_facts_editors` when only the owner may — the default. */
    const val OWNER_ONLY = "owner"

    // -- The text, as the server keeps it ---------------------------------------

    /**
     * The text as the server will keep it: every line ending made one "\n",
     * and both ends trimmed of Unicode `White_Space` (the server's
     * `normalized`).
     */
    fun normalize(raw: String): String {
        val folded = raw.replace("\r\n", "\n").replace('\r', '\n')
        var start = 0
        var end = folded.length
        while (start < end) {
            val cp = folded.codePointAt(start)
            if (!GreetingPlaces.isWhiteSpace(cp)) break
            start += Character.charCount(cp)
        }
        while (end > start) {
            val cp = folded.codePointBefore(end)
            if (!GreetingPlaces.isWhiteSpace(cp)) break
            end -= Character.charCount(cp)
        }
        return folded.substring(start, end)
    }

    /** The length the server counts: code points, as Rust counts `chars()`. */
    fun length(text: String): Int = text.codePointCount(0, text.length)

    /** A control character the server refuses: any but a line break or a tab. */
    private fun isRefused(codePoint: Int): Boolean =
        GreetingPlaces.isControl(codePoint) && codePoint != '\n'.code && codePoint != '\t'.code

    /** What a typed text would be, measured against a limit. */
    sealed interface Check {
        /** Nothing but whitespace. A fact cannot be empty; instructions can, and empty CLEARS them. */
        data object Empty : Check

        data class Fits(val count: Int) : Check

        /**
         * Over the limit, by the server's count. Refused in words beside the
         * field and never cut as it is typed: a pasted paragraph quietly
         * made shorter is a different paragraph.
         */
        data class TooLong(val count: Int) : Check

        /** A control character nobody types, from a paste. Refused in words, as the server would. */
        data object ControlCharacter : Check
    }

    fun check(raw: String, limit: Int): Check {
        val text = normalize(raw)
        if (text.codePoints().anyMatch(::isRefused)) return Check.ControlCharacter
        val count = length(text)
        return when {
            count == 0 -> Check.Empty
            count > limit -> Check.TooLong(count)
            else -> Check.Fits(count)
        }
    }

    /** Whether a fact as typed can be sent. */
    fun canAdd(raw: String): Boolean = check(raw, MAX_FACT_CHARS) is Check.Fits

    /**
     * Whether the instructions as typed can be saved over what the server
     * holds: different from it, and not refused. Empty may be saved — it
     * clears them.
     */
    fun canSaveInstructions(draft: String, stored: String): Boolean =
        when (check(draft, MAX_INSTRUCTIONS_CHARS)) {
            is Check.TooLong, Check.ControlCharacter -> false
            Check.Empty, is Check.Fits -> normalize(draft) != stored
        }

    // -- Who is offered what ---------------------------------------------------------

    /**
     * Add: the server keeps facts, and the caller is the owner or the family
     * lets every member add. Anything but "members" is the owner alone — the
     * narrower answer, so a value this client does not know never offers an
     * Add the server refuses.
     */
    fun mayAdd(serverFacts: Boolean, isOwner: Boolean, editors: String): Boolean =
        serverFacts && (isOwner || editors == EVERY_MEMBER)

    /** Remove one: the owner, any fact; anybody else, the facts they added. */
    fun mayRemove(addedBy: Long, myUserId: Long?, isOwner: Boolean): Boolean =
        isOwner || (myUserId != null && addedBy == myUserId)

    /** Remove all: the owner, and only when there is something to remove. */
    fun mayRemoveAll(isOwner: Boolean, count: Int): Boolean = isOwner && count > 0

    /** Who added a fact, for the line under it. */
    sealed interface AddedBy {
        data object You : AddedBy

        data class Named(val name: String) : AddedBy

        /**
         * A fact outlives its author leaving the family, so a name the
         * roster no longer has is said as such rather than as "Someone",
         * which could be anybody.
         */
        data object FormerMember : AddedBy
    }

    fun addedBy(addedBy: Long, myUserId: Long?, names: Map<Long, String>): AddedBy = when {
        addedBy == myUserId -> AddedBy.You
        names[addedBy] != null -> AddedBy.Named(names.getValue(addedBy))
        else -> AddedBy.FormerMember
    }

    // -- A message, as a fact --------------------------------------------------------

    /**
     * Does a message's menu offer "Add to family facts"? For somebody who
     * may add, on their OWN message (#262) — somebody else's words, maybe
     * from a chat the rest of the family cannot see, are not theirs to hand
     * to the family and its assistant, and a fact about anyone can still be
     * typed on Family Facts — and for a message with words in it: never a
     * recording, whose words are not its body, and never a call's record,
     * whose body is a placeholder.
     */
    fun offersFromMessage(
        body: String,
        isMine: Boolean,
        isRecording: Boolean,
        isCall: Boolean,
        mayAdd: Boolean,
    ): Boolean = mayAdd && isMine && !isRecording && !isCall && normalize(body).isNotEmpty()

    /** A message's text, ready for the Add field. */
    data class Prefill(
        val text: String,
        /**
         * The message was longer than a fact holds. The dialog SAYS so: the
         * text is cut where the person can see it, never quietly.
         */
        val wasCut: Boolean,
    )

    /**
     * The text as the server will keep it, cut to the most a fact holds — at
     * a grapheme boundary, so an emoji or an accented letter is never split
     * into a broken one — and trimmed again where the cut fell.
     */
    fun prefill(body: String): Prefill {
        val text = normalize(body)
        val cut = MessageBody.cutToFit(text, MAX_FACT_CHARS) ?: return Prefill(text, wasCut = false)
        return Prefill(normalize(cut), wasCut = true)
    }

    // -- Refusals --------------------------------------------------------------------

    enum class Action { LOAD, ADD, REMOVE, REMOVE_ALL }

    /** What a failed request becomes on screen. */
    sealed interface Failure {
        /**
         * `assistant_consent_required`: a fact is the adder's words going to
         * the model, so it needs their consent, as asking does. The dialog
         * asks the question the app already asks, and adds again on a yes.
         */
        data object ConsentRequired : Failure

        /** `fact_not_found`: somebody removed it already. Not an error to show — the list is read again. */
        data object AlreadyGone : Failure

        data class Message(@param:StringRes val text: Int) : Failure
    }

    /** Sorted from a failed answer. Only the protocol's code decides a refusal. */
    fun failure(result: ApiResult<*>, action: Action): Failure {
        if (result.isTransient) return Failure.Message(R.string.e_unreachable)
        val code = (result as? ApiResult.HttpError)?.code
        return when (code) {
            "assistant_consent_required" -> Failure.ConsentRequired
            "fact_not_found" -> Failure.AlreadyGone
            "facts_full" -> Failure.Message(R.string.e_facts_full)
            "facts_allowance_used" -> Failure.Message(R.string.e_facts_allowance_used)
            "facts_unavailable" -> Failure.Message(R.string.e_facts_unavailable)
            "not_fact_author" -> Failure.Message(R.string.e_not_fact_author)
            "not_family_owner" -> Failure.Message(
                if (action == Action.REMOVE_ALL) R.string.e_facts_remove_all_owner_only else R.string.e_facts_add_owner_only,
            )
            "validation" -> Failure.Message(R.string.e_fact_validation)
            else -> Failure.Message(
                if (action == Action.LOAD) R.string.e_facts_load_failed else R.string.e_server_refused,
            )
        }
    }
}
