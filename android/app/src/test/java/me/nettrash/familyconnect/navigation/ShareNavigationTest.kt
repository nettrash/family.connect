/*
 * ShareNavigationTest.kt
 * Family Connect (Android)
 *
 * The share picker's navigation gate — and the call screen's, and a push
 * tap's (#209) — is the CURRENT session status run through the same
 * status → route rule the boot destination uses — never the frozen boot
 * route itself, which goes stale the moment someone logs in or joins a
 * family after boot.
 */

package me.nettrash.familyconnect.navigation

import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.MainViewModel
import me.nettrash.familyconnect.data.repo.FamilyStatus
import org.junit.Test

class ShareNavigationTest {

    @Test
    fun `only a chat-capable current status navigates to the picked chat`() {
        assertThat(inFamilyUi(FamilyStatus.MEMBER)).isTrue()
        assertThat(inFamilyUi(FamilyStatus.OWNER)).isTrue()

        assertThat(inFamilyUi(FamilyStatus.NO_SERVER)).isFalse()
        assertThat(inFamilyUi(FamilyStatus.NO_TOKEN)).isFalse()
        assertThat(inFamilyUi(FamilyStatus.NONE)).isFalse()
        assertThat(inFamilyUi(FamilyStatus.PENDING)).isFalse()
    }

    /** No emission yet (the live flow is still null) must not navigate. */
    @Test
    fun `an unknown status does not navigate`() {
        assertThat(inFamilyUi(null)).isFalse()
    }

    /**
     * A push tap waits for the first status, is followed in a family, and
     * is dropped anywhere else — by the session NOW, so a tap after an
     * in-session sign-in, join or approval opens what it names (#209).
     */
    @Test
    fun aPushTapIsGatedOnTheCurrentStatus() {
        assertThat(pendingRouteGate(null)).isEqualTo(PendingRouteGate.WAIT)
        assertThat(pendingRouteGate(FamilyStatus.MEMBER)).isEqualTo(PendingRouteGate.FOLLOW)
        assertThat(pendingRouteGate(FamilyStatus.OWNER)).isEqualTo(PendingRouteGate.FOLLOW)
        assertThat(pendingRouteGate(FamilyStatus.NO_SERVER)).isEqualTo(PendingRouteGate.DROP)
        assertThat(pendingRouteGate(FamilyStatus.NO_TOKEN)).isEqualTo(PendingRouteGate.DROP)
        assertThat(pendingRouteGate(FamilyStatus.NONE)).isEqualTo(PendingRouteGate.DROP)
        assertThat(pendingRouteGate(FamilyStatus.PENDING)).isEqualTo(PendingRouteGate.DROP)
    }

    /**
     * A shared item waits while the video recorder is open (#79, S4: "a
     * notification tap or shared item waits until it closes"): the sheet is
     * a window of its own that would rise over the recorder, and a pick
     * would change the chat under a clip in REVIEW. The import itself goes on
     * — the read grants are transient — and the sheet comes when it closes.
     */
    @Test
    fun aShareWaitsWhileTheVideoRecorderIsOpen() {
        val choose = MainViewModel.ShareFlow.ChooseChat(itemCount = 1, hasText = false)
        assertThat(shownShareFlow(choose, recorderOpen = true)).isNull()
        assertThat(shownShareFlow(MainViewModel.ShareFlow.Preparing, recorderOpen = true)).isNull()
        assertThat(shownShareFlow(choose, recorderOpen = false)).isEqualTo(choose)
        assertThat(shownShareFlow(MainViewModel.ShareFlow.Preparing, recorderOpen = false))
            .isEqualTo(MainViewModel.ShareFlow.Preparing)
        assertThat(shownShareFlow(null, recorderOpen = false)).isNull()
    }

    /**
     * #258 (a15): with two panes a chat opened from outside the list is
     * selected in the pane — except over a call, whose screen unwinding to
     * the list would pop while the call goes on. A phone always pushes.
     */
    @Test
    fun aChatOpensInThePaneOnlyWithTwoPanesAndNoCallScreen() {
        assertThat(opensInPane(twoPane = true, callScreenInStack = false)).isTrue()
        assertThat(opensInPane(twoPane = true, callScreenInStack = true)).isFalse()
        assertThat(opensInPane(twoPane = false, callScreenInStack = false)).isFalse()
        assertThat(opensInPane(twoPane = false, callScreenInStack = true)).isFalse()
    }
}
