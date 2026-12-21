/*
 * MessageTalkBackTest.kt
 * Family Connect (Android)
 *
 * What TalkBack is offered on a message (#241, #137 a12). A sighted tap on
 * a message does nothing, so TalkBack's double-tap used to do nothing too:
 * it now opens the message's menu, named "Message actions", as the long
 * press does. Reply and the double-tap heart are actions of their own. A
 * hidden row offers its reveal and nothing that would read it out or act
 * on it. A reaction chip says whether it is the reader's own and what its
 * tap does, since the two differ on exactly that.
 */

package me.nettrash.familyconnect.ui.chat

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateSetOf
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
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
class MessageTalkBackTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val menus = mutableListOf<String>()
    private val replies = mutableListOf<String>()
    private val toggles = mutableListOf<Pair<Long, String>>()
    private val revealed = mutableStateSetOf<String>()

    private fun message(
        body: String = "See you at six",
        serverId: Long? = 500,
        status: MessageStatus = MessageStatus.SENT,
        senderId: Long = ME,
        hidden: Boolean = false,
        chips: List<ReactionChip> = emptyList(),
    ) = ChatListItem.MessageItem(
        entity = MessageEntity(
            clientMsgId = "m1",
            serverId = serverId,
            chatId = 3,
            senderId = senderId,
            body = body,
            createdAt = 1_700_000_000_000,
            status = status,
        ),
        isHiddenByBlock = hidden,
        showSenderName = false,
        senderName = null,
        showTimestamp = true,
        reactionChips = chips,
    )

    private fun show(item: ChatListItem.MessageItem) {
        compose.setContent {
            CompositionLocalProvider(LocalPlaybackCoordinator provides PlaybackCoordinator()) {
                MessageBubble(
                    item = item,
                    chat = null,
                    isMine = item.entity.senderId == ME,
                    blockedUserIds = emptySet(),
                    revealedMessages = revealed,
                    isStreaming = false,
                    answerFailure = null,
                    myUserId = ME,
                    memberNames = emptyMap(),
                    memberAvatars = emptyMap(),
                    linkPreviews = NoLinkPreviews,
                    previewsEnabled = false,
                    mapPreviewsEnabled = false,
                    onRequestPreview = {},
                    streamUrl = { null },
                    onFailedTap = {},
                    onToggleReaction = { id, emoji -> toggles += id to emoji },
                    onVote = { _, _ -> },
                    onLongPress = { pressed, _ -> menus += pressed.key },
                    onPositioned = { _, _ -> },
                    onTapQuote = {},
                    onOpenAttachment = {},
                    onReply = { replied -> replies += replied.key },
                )
            }
        }
        compose.waitForIdle()
    }

    private fun node(text: String): SemanticsNode = compose.onNodeWithText(text).fetchSemanticsNode()

    private fun SemanticsNode.customActionLabels(): List<String> =
        config.getOrNull(SemanticsActions.CustomActions).orEmpty().map { it.label }

    private fun SemanticsNode.runCustomAction(label: String) {
        val action = config[SemanticsActions.CustomActions].single { it.label == label }
        compose.runOnIdle { action.action() }
        compose.waitForIdle()
    }

    @Test
    fun aDoubleTapOpensTheMenuThatTheLongPressOpens() {
        show(message())
        val bubble = node("See you at six")
        assertThat(bubble.config[SemanticsActions.OnClick].label).isEqualTo("Message actions")
        assertThat(bubble.config[SemanticsActions.OnLongClick].label).isEqualTo("Message actions")

        compose.onNodeWithText("See you at six").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertThat(menus).containsExactly("m1")
    }

    @Test
    fun aSightedTapStillDoesNothing() {
        show(message())
        compose.onNodeWithText("See you at six").performClick()
        compose.waitForIdle()
        assertThat(menus).isEmpty()
        assertThat(toggles).isEmpty()
    }

    @Test
    fun replyAndTheHeartAreActionsOfTheirOwn_beforeTheLinks() {
        show(message(body = "Tickets at https://example.com/tickets"))
        val bubble = node("Tickets at https://example.com/tickets")
        val labels = bubble.customActionLabels()
        assertThat(labels).hasSize(3)
        assertThat(labels.take(2)).containsExactly("Reply", "React with ❤️").inOrder()

        bubble.runCustomAction("Reply")
        assertThat(replies).containsExactly("m1")
        bubble.runCustomAction("React with ❤️")
        assertThat(toggles).containsExactly(500L to "❤️")
    }

    @Test
    fun aHeartThatIsAlreadyMineIsRemoved() {
        show(message(chips = listOf(ReactionChip("❤️", 1, includesMe = true))))
        val bubble = node("See you at six")
        assertThat(bubble.customActionLabels()).containsExactly("Reply", "Remove reaction").inOrder()
    }

    @Test
    fun aHiddenRowOffersItsRevealAndNothingThatReadsItOut() {
        show(message(body = "Tickets at https://example.com/tickets", senderId = 9, hidden = true))
        val bubble = node("Hidden — blocked member")
        assertThat(bubble.config[SemanticsActions.OnClick].label).isEqualTo("Reveal")
        assertThat(bubble.customActionLabels()).isEmpty()

        compose.onNodeWithText("Hidden — blocked member").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertThat(revealed).containsExactly("m1")
        assertThat(menus).isEmpty()
        // Revealed, it is an ordinary message again.
        assertThat(node("Tickets at https://example.com/tickets").customActionLabels())
            .contains("Reply")
    }

    @Test
    fun aMessageStillBeingSentHasNoMenuToOffer() {
        show(message(serverId = null, status = MessageStatus.SENDING))
        val bubble = node("See you at six")
        assertThat(bubble.config.getOrNull(SemanticsActions.OnClick)).isNull()
        assertThat(bubble.config.getOrNull(SemanticsActions.OnLongClick)).isNull()
        assertThat(bubble.customActionLabels()).isEmpty()
    }

    @Test
    fun aChipSaysWhetherItIsMineAndWhatItsTapDoes() {
        show(
            message(
                chips = listOf(
                    ReactionChip("❤️", 2, includesMe = true),
                    ReactionChip("👍", 1, includesMe = false),
                ),
            ),
        )
        val mine = node("❤️")
        assertThat(mine.config[SemanticsProperties.Selected]).isTrue()
        assertThat(mine.config[SemanticsProperties.StateDescription]).isEqualTo("Your reaction")
        assertThat(mine.config[SemanticsActions.OnClick].label).isEqualTo("See who reacted")
        assertThat(mine.config[SemanticsActions.OnLongClick].label).isEqualTo("See who reacted")

        val theirs = node("👍")
        assertThat(theirs.config[SemanticsProperties.Selected]).isFalse()
        assertThat(theirs.config.getOrNull(SemanticsProperties.StateDescription)).isNull()
        assertThat(theirs.config[SemanticsActions.OnClick].label).isEqualTo("React with 👍")

        compose.onNodeWithText("👍").performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
        assertThat(toggles).containsExactly(500L to "👍")
    }

    private companion object {
        const val ME = 7L
    }
}
