/*
 * ThreadScrollTest.kt
 * Family Connect (Android)
 *
 * A thread follows a new reply down only when the reader is at the bottom,
 * or when the reply is their own (#209) — it used to pull the reader down
 * on every reply, from wherever they were reading.
 */

package me.nettrash.familyconnect.ui.thread

import com.google.common.truth.Truth.assertThat
import org.junit.Test

class ThreadScrollTest {

    @Test
    fun myOwnReplyAlwaysFollows() {
        assertThat(
            threadFollowsNewest(isMine = true, lastVisibleIndex = 2, previousNewestIndex = 9, newestIndex = 10),
        ).isTrue()
    }

    @Test
    fun somebodyElsesReplyFollowsOnlyAtTheBottom() {
        // The previous newest (row 9) is in view: at the bottom.
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = 9, previousNewestIndex = 9, newestIndex = 10),
        ).isTrue()
        // Already laid out with the new row in view: still at the bottom.
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = 10, previousNewestIndex = 9, newestIndex = 10),
        ).isTrue()
        // Reading further up: stay there.
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = 4, previousNewestIndex = 9, newestIndex = 10),
        ).isFalse()
    }

    @Test
    fun theOpeningFollows() {
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = null, previousNewestIndex = -1, newestIndex = 3),
        ).isTrue()
    }

    @Test
    fun withThePreviousNewestGoneTheRowBeforeTheNewOneDecides() {
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = 6, previousNewestIndex = -1, newestIndex = 7),
        ).isTrue()
        assertThat(
            threadFollowsNewest(isMine = false, lastVisibleIndex = 2, previousNewestIndex = -1, newestIndex = 7),
        ).isFalse()
    }
}
