/*
 * CallScreenBackTest.kt
 * Family Connect (Android)
 *
 * Back on the call screen (#209): while there is a call it leaves the app
 * and the call goes on, as in the Phone app — it never closes the screen
 * over a call whose microphone is open. Once the call has ended, Back
 * closes the screen as before.
 */

package me.nettrash.familyconnect.ui.call

import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.calls.CallEnding
import me.nettrash.familyconnect.calls.CallState
import org.junit.Test

class CallScreenBackTest {

    @Test
    fun backLeavesTheAppWhileThereIsACall() {
        assertThat(backLeavesTheApp(CallState.Outgoing("c", chatId = 1, peerUserId = 2))).isTrue()
        assertThat(backLeavesTheApp(CallState.Incoming("c", chatId = 1, peerUserId = 2))).isTrue()
        assertThat(backLeavesTheApp(CallState.Connecting("c", chatId = 1, peerUserId = 2))).isTrue()
        assertThat(
            backLeavesTheApp(CallState.Active("c", chatId = 1, peerUserId = 2, video = true, sinceMillis = 0)),
        ).isTrue()
    }

    @Test
    fun backClosesTheScreenOnceTheCallIsOver() {
        val ended = CallState.Ended(callId = "c", chatId = 1, peerUserId = 2, reason = CallEnding.HANGUP)
        assertThat(backLeavesTheApp(ended)).isFalse()
        assertThat(backLeavesTheApp(CallState.Idle)).isFalse()
    }
}
