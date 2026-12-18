/*
 * Refusals.kt
 * Family Connect (Android)
 *
 * What a refusal from the server says to the reader (#209).
 *
 * Never the server's own `message`. That is English, written for whoever
 * reads the server's code, and screens in German or Japanese showed it as
 * it came; the app's own sentence showed only when the server sent none.
 * The reader now gets the sentence for what they were doing, or for one of
 * the few answers that mean the same whatever they were doing. The
 * server's text goes to the log, with the status and code, so a bug report
 * still has it.
 *
 * A screen that knows a code of its own (`invalid_credentials` on sign-in,
 * `family_full` on joining) maps it first and hands the rest here.
 */

package me.nettrash.familyconnect.util

import android.content.Context
import android.util.Log
import androidx.annotation.StringRes
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.repo.PaidFamilies
import me.nettrash.familyconnect.ui.families.FamilyErrors

object Refusals {

    private const val TAG = "Refusals"

    /** docs/protocol.md, the error list. */
    const val NOT_FAMILY_OWNER = "not_family_owner"

    /**
     * The sentence for [result], when the action's own is [action]: a
     * server in trouble says so (trying again later is the advice either
     * way), a code that means the same everywhere says that, and anything
     * else is the action's sentence.
     */
    @StringRes
    fun res(result: ApiResult.HttpError, @StringRes action: Int): Int = when {
        result.status >= 500 -> R.string.e_server_problem
        result.code == PaidFamilies.SUBSCRIPTION_REQUIRED -> R.string.e_subscription_required
        result.code == PaidFamilies.STORAGE_ALLOWANCE_USED -> R.string.e_storage_allowance_used
        // Ownership handed over, or never held, since the screen was drawn.
        result.code == NOT_FAMILY_OWNER -> R.string.e_owner_only
        // `too_many_families` names its cap, which only its own screens
        // know; anywhere else it is the action's sentence.
        result.code == FamilyErrors.TOO_MANY_FAMILIES -> action
        else -> FamilyErrors.messageRes(result.code) ?: action
    }

    /** [res], read — and the server's own words to the log. */
    fun say(context: Context, result: ApiResult.HttpError, @StringRes action: Int): String {
        log(result)
        return context.getString(res(result, action))
    }

    /** The server's own words, for the log only. */
    fun log(result: ApiResult.HttpError) {
        Log.i(TAG, "refused: HTTP ${result.status} ${result.code ?: "-"}: ${result.message ?: "-"}")
    }
}
