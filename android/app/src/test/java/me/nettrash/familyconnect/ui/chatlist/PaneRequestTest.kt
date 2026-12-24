/*
 * PaneRequestTest.kt
 * Family Connect (Android)
 *
 * #258 (a15): on a tablet a chat opened from outside the list — a
 * notification, a share, a call-back, a name on the Board — is selected in
 * the right-hand pane. The request is done with only once the CURRENT
 * family's list holds the chat: a push from another family switches the
 * family first, and until the pane sees the switch its list is the old one.
 */

package me.nettrash.familyconnect.ui.chatlist

import com.google.common.truth.Truth.assertThat
import org.junit.Test

class PaneRequestTest {

    @Test
    fun aChatInTheListShownIsDoneWith() {
        assertThat(PaneRequest.isShown(12, listOf(10, 11, 12))).isTrue()
    }

    @Test
    fun aChatOfAFamilyNotShownYetWaitsForTheSwitch() {
        assertThat(PaneRequest.isShown(42, listOf(10, 11, 12))).isFalse()
    }

    @Test
    fun aListNotReadYetHoldsNothing() {
        assertThat(PaneRequest.isShown(12, null)).isFalse()
        assertThat(PaneRequest.isShown(12, emptyList())).isFalse()
    }
}
