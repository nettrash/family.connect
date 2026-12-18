/*
 * RefusalsTest.kt
 * Family Connect (Android)
 *
 * A refusal is said in the app's own words, never the server's English
 * (#209): the action's sentence, or a reason that reads the same whatever
 * the reader was doing.
 */

package me.nettrash.familyconnect.util

import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.ApiResult
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
class RefusalsTest {

    private val action = R.string.e_leave_failed

    private fun res(status: Int, code: String?) =
        Refusals.res(ApiResult.HttpError(status, code, "the server's English"), action)

    @Test
    fun anythingUnknownIsTheActionsSentence() {
        assertThat(res(400, "validation")).isEqualTo(action)
        assertThat(res(409, null)).isEqualTo(action)
        assertThat(res(404, "something_new")).isEqualTo(action)
        // Its cap is known only to its own screens.
        assertThat(res(409, "too_many_families")).isEqualTo(action)
    }

    @Test
    fun knownReasonsReadTheSameEverywhere() {
        assertThat(res(500, null)).isEqualTo(R.string.e_server_problem)
        assertThat(res(503, "validation")).isEqualTo(R.string.e_server_problem)
        assertThat(res(403, "not_family_owner")).isEqualTo(R.string.e_owner_only)
        assertThat(res(402, "subscription_required")).isEqualTo(R.string.e_subscription_required)
        assertThat(res(413, "storage_allowance_used")).isEqualTo(R.string.e_storage_allowance_used)
        assertThat(res(409, "member_in_other_families")).isEqualTo(R.string.e_member_in_other_families)
    }

    @Test
    @Config(qualifiers = "de")
    fun theSentenceIsTranslatedAndTheServersTextIsNot() {
        val said = Refusals.say(
            RuntimeEnvironment.getApplication(),
            ApiResult.HttpError(400, "validation", "the server's English"),
            action,
        )
        assertThat(said).isEqualTo("Verlassen hat gerade nicht geklappt. Bitte erneut versuchen.")
    }
}
