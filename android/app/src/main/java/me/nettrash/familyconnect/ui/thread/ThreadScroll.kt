/*
 * ThreadScroll.kt
 * Family Connect (Android)
 *
 * When a thread follows its newest reply down (#209), pinned without a
 * view. The chat's rule (ChatScreen, "Follow new messages explicitly"),
 * for a list that reads the other way: the thread is oldest-first, so
 * its newest reply is the LAST row, not row 0.
 */

package me.nettrash.familyconnect.ui.thread

/**
 * Whether a new newest reply scrolls the thread to it.
 *
 * - The reader's own reply always does: they have just sent it.
 * - Before anything is laid out ([lastVisibleIndex] null) it does: that
 *   is the screen opening.
 * - Anybody else's does only while the reader is at the bottom — the row
 *   that was newest before it ([previousNewestIndex]) is still in view. A
 *   reader further up is never pulled down: before #209 every reply did.
 * - When that row is gone from the list, at the bottom means the last
 *   row before the new one ([newestIndex] − 1) is in view.
 */
internal fun threadFollowsNewest(
    isMine: Boolean,
    lastVisibleIndex: Int?,
    previousNewestIndex: Int,
    newestIndex: Int,
): Boolean = when {
    isMine -> true
    lastVisibleIndex == null -> true
    previousNewestIndex >= 0 -> lastVisibleIndex >= previousNewestIndex
    else -> lastVisibleIndex >= newestIndex - 1
}
