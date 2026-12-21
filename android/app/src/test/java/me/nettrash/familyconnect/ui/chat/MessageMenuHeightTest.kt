/*
 * MessageMenuHeightTest.kt
 * Family Connect (Android)
 *
 * The long-press menu stays on the screen (#241, #137 a23). A phone on its
 * side with twice-size text leaves no room for a long menu. Before, the
 * menu stuck to the top edge and its last rows were drawn off the screen,
 * out of reach. Now it gets the larger of the two spaces the reaction
 * capsule leaves, never covers the capsule, and scrolls inside that space.
 *
 * The REAL popup, composed as the chat composes it (see
 * AttachmentSavingMenuTest): the reader's own message with words, two
 * photos and a file, which has nearly every row there is.
 */

package me.nettrash.familyconnect.ui.chat

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import me.nettrash.familyconnect.data.db.MessageEntity
import me.nettrash.familyconnect.data.db.MessageStatus
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.data.net.dto.AttachmentsCodec
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "en")
class MessageMenuHeightTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val photo = AttachmentDto(id = 1, kind = AttachmentDto.KIND_PHOTO, mime = "image/jpeg", size = 9, width = 4, height = 3)
    private val file = AttachmentDto(id = 4, kind = AttachmentDto.KIND_FILE, mime = "application/pdf", size = 9, name = "Invoice.pdf")

    private var shared = 0

    private fun show(anchor: Rect) {
        val item = ChatListItem.MessageItem(
            entity = MessageEntity(
                clientMsgId = "m1",
                serverId = 500,
                chatId = 3,
                senderId = ME,
                body = "Dinner at six, the menu is attached",
                createdAt = 1_700_000_000_000,
                status = MessageStatus.SENT,
                attachmentsJson = AttachmentsCodec.encode(listOf(photo, photo.copy(id = 2), file)),
            ),
            showSenderName = false,
            senderName = null,
            showTimestamp = false,
        )
        compose.setContent {
            CompositionLocalProvider(LocalPlaybackCoordinator provides PlaybackCoordinator()) {
                ReactionPickerPopup(
                    target = ReactionPickerTarget(item, anchor),
                    transcripts = null,
                    myUserId = ME,
                    reactionExtras = emptyList(),
                    onPick = {},
                    onMore = {},
                    onReply = {},
                    onEdit = {},
                    onClosePoll = {},
                    onCopy = {},
                    onShare = { shared++ },
                    onAttachmentAction = { _, _ -> },
                    onReport = {},
                    onToggleBlock = {},
                    blockedUserIds = emptySet(),
                    assistantUserId = null,
                    isAiChat = false,
                    onDismiss = {},
                    chatKind = "direct",
                )
            }
        }
        compose.waitForIdle()
    }

    private val menu = SemanticsMatcher.keyIsDefined(SemanticsProperties.VerticalScrollAxisRange)
    private val capsule = SemanticsMatcher.keyIsDefined(SemanticsProperties.HorizontalScrollAxisRange)

    private fun bounds(matcher: SemanticsMatcher): Rect = compose.onNode(matcher).fetchSemanticsNode().boundsInWindow

    private fun windowHeight(): Int = compose.activity.window.decorView.height

    /** The panel is inside the window, clear of the capsule, and its last row can be reached. */
    private fun everyRowCanBeReached() {
        val panel = bounds(menu)
        val reactions = bounds(capsule)
        assertWithMessage("the menu's top").that(panel.top).isAtLeast(0f)
        assertWithMessage("the menu's bottom").that(panel.bottom).isAtMost(windowHeight().toFloat())
        assertWithMessage("the menu covers the capsule: $panel over $reactions")
            .that(panel.overlaps(reactions))
            .isFalse()
        // Taller than its space, so it scrolls: without the scroll, these
        // rows would have run off the screen.
        val range = compose.onNode(menu).fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange]
        assertThat(range.maxValue()).isGreaterThan(0f)

        compose.onNodeWithText("Share").performScrollTo().assertIsDisplayed().performClick()
        compose.waitForIdle()
        assertThat(shared).isEqualTo(1)
    }

    @Test
    @Config(qualifiers = "en-w568dp-h320dp-land", fontScale = 2.0f)
    fun onItsSideWithLargeText_aMessageNearTheTop() {
        show(Rect(40f, 40f, 300f, 90f))
        everyRowCanBeReached()
    }

    @Test
    @Config(qualifiers = "en-w568dp-h320dp-land", fontScale = 2.0f)
    fun onItsSideWithLargeText_aMessageNearTheBottom() {
        show(Rect(40f, 230f, 300f, 280f))
        everyRowCanBeReached()
    }

    @Test
    @Config(qualifiers = "en-w411dp-h891dp")
    fun aMenuThatFitsDoesNotScroll() {
        show(Rect(40f, 300f, 300f, 360f))
        val range = compose.onNode(menu).fetchSemanticsNode().config[SemanticsProperties.VerticalScrollAxisRange]
        assertThat(range.maxValue()).isEqualTo(0f)
        assertThat(bounds(menu).overlaps(bounds(capsule))).isFalse()
    }

    private companion object {
        const val ME = 7L
    }
}
