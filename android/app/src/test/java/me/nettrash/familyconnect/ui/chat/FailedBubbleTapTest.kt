/*
 * FailedBubbleTapTest.kt
 * Family Connect (Android)
 *
 * A message that never reached the server opens Retry/Delete from a tap
 * anywhere on its bubble (#209) — before, only the small error mark beside
 * the time did, and the bubble itself did nothing. A sent message's tap
 * still does nothing of the kind.
 */

package me.nettrash.familyconnect.ui.chat

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.google.common.truth.Truth.assertThat
import me.nettrash.familyconnect.data.db.MessageEntity
import me.nettrash.familyconnect.data.db.MessageStatus
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "en")
class FailedBubbleTapTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private fun message(status: MessageStatus, serverId: Long?) = ChatListItem.MessageItem(
        entity = MessageEntity(
            clientMsgId = "m1",
            serverId = serverId,
            chatId = 3,
            senderId = 7,
            body = "See you at six",
            createdAt = 1_700_000_000_000,
            status = status,
        ),
        showSenderName = false,
        senderName = null,
        showTimestamp = true,
    )

    private fun show(item: ChatListItem.MessageItem, onFailedTap: (String) -> Unit) {
        compose.setContent {
            CompositionLocalProvider(LocalPlaybackCoordinator provides PlaybackCoordinator()) {
                MessageBubble(
                    item = item,
                    chat = null,
                    isMine = true,
                    blockedUserIds = emptySet(),
                    revealedMessages = mutableSetOf(),
                    isStreaming = false,
                    answerFailure = null,
                    myUserId = 7,
                    memberNames = emptyMap(),
                    memberAvatars = emptyMap(),
                    linkPreviews = NoLinkPreviews,
                    previewsEnabled = false,
                    mapPreviewsEnabled = false,
                    onRequestPreview = {},
                    streamUrl = { null },
                    onFailedTap = onFailedTap,
                    onToggleReaction = { _, _ -> },
                    onVote = { _, _ -> },
                    onLongPress = { _, _ -> },
                    onPositioned = { _, _ -> },
                    onTapQuote = {},
                    onOpenAttachment = {},
                )
            }
        }
        compose.waitForIdle()
    }

    @Test
    fun aTapOnAFailedMessageOpensRetryOrDelete() {
        val taps = mutableListOf<String>()
        show(message(MessageStatus.FAILED, serverId = null)) { taps += it }

        compose.onNodeWithText("See you at six", useUnmergedTree = true).performClick()
        compose.waitForIdle()

        assertThat(taps).containsExactly("m1")
    }

    @Test
    fun aTapOnASentMessageDoesNot() {
        val taps = mutableListOf<String>()
        show(message(MessageStatus.SENT, serverId = 500)) { taps += it }

        compose.onNodeWithText("See you at six", useUnmergedTree = true).performClick()
        compose.waitForIdle()

        assertThat(taps).isEmpty()
    }
}
