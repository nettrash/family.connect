/*
 * ChatItems.kt
 * Family Connect (Android)
 *
 * Pure mapping from the DAO's newest-first message list to what the
 * reverseLayout LazyColumn renders. Kept free of Compose and Android so
 * ChatViewModelTest can pin the grouping rules directly:
 *
 *   - DateSeparator after the last (oldest) message of each day — in
 *     reverseLayout that draws the pill *above* the day's first bubble.
 *   - NewMessagesDivider directly after (= visually above) the oldest
 *     message the reader has not seen, when the screen opened anchored
 *     there. Its id and count come from OpenAnchor, captured ONCE at
 *     open — this builder never derives them, because the count is
 *     zeroed the instant the reader reaches the bottom and a derived
 *     divider would vanish mid-read. Inserted BELOW the day pill in
 *     list order so the two read top-down as [date][N new][bubble].
 *   - showSenderName: family chat only, not my own messages, and only
 *     on the first message of a same-sender run (previous OLDER item
 *     differs in sender or day).
 *   - showTimestamp: on the last message of a same-sender same-minute
 *     run — consecutive rapid-fire messages share one timestamp.
 *   - isRunStart/isRunEnd: position within a same-sender same-day run;
 *     in reverseLayout the OLDER neighbor renders above, so isRunStart
 *     is the visually-top bubble of the run and isRunEnd the bottom one.
 *     Drives the bubble corner tightening in ChatScreen.
 *   - reactionChips: the row's reactionsJson aggregated into
 *     (emoji, count, includesMe) chips in first-seen order.
 *   - poll: the row's pollJson resolved into options with their share of
 *     the vote and the people behind it (buildPollView).
 *   - buildReactionDetails: the same raw reactions resolved to display
 *     names for the who-reacted popup (chip long-press).
 *
 * iOS counterpart: ios/FamilyConnect/UI/Chat/ChatItems.swift
 */

package me.nettrash.familyconnect.ui.chat

import me.nettrash.familyconnect.data.db.MessageEntity
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.data.net.dto.PollCodec
import me.nettrash.familyconnect.ui.components.AttachmentAlbum
import me.nettrash.familyconnect.data.net.dto.PollDto
import me.nettrash.familyconnect.util.PollVoteState
import me.nettrash.familyconnect.data.net.dto.ReactionDto
import me.nettrash.familyconnect.data.net.dto.ReactionsCodec
import me.nettrash.familyconnect.util.TimeFormat
import java.time.ZoneId

/**
 * The quick-set the long-press sheet offers. Client UI only — the
 * protocol accepts any emoji ≤ 32 bytes, so other clients' choices
 * outside this list still render as chips.
 */
val QUICK_REACTIONS = listOf("❤️", "👍", "👎", "😂", "😮", "😢")

/**
 * The reaction a bubble double-tap toggles (the Tapback-heart idiom).
 * Kept inside the quick set so the capsule shows it selected. Same
 * value on iOS.
 */
const val DOUBLE_TAP_REACTION = "❤️"

/** One aggregated reaction chip under a bubble. */
data class ReactionChip(
    val emoji: String,
    val count: Int,
    /** My reaction is in this group — the chip highlights, tap removes. */
    val includesMe: Boolean,
)

/**
 * Aggregate raw per-user reactions into ordered chips: one per emoji in
 * FIRST-SEEN order (stable while people pile onto existing emojis).
 */
fun buildReactionChips(reactions: List<ReactionDto>, myUserId: Long): List<ReactionChip> {
    if (reactions.isEmpty()) return emptyList()
    val byEmoji = LinkedHashMap<String, Pair<Int, Boolean>>()
    for (reaction in reactions) {
        val (count, mine) = byEmoji[reaction.emoji] ?: (0 to false)
        byEmoji[reaction.emoji] = (count + 1) to (mine || reaction.userId == myUserId)
    }
    return byEmoji.map { (emoji, aggregate) ->
        ReactionChip(emoji = emoji, count = aggregate.first, includesMe = aggregate.second)
    }
}

/** One emoji's reactors, resolved to display names, for the who-reacted popup. */
data class ReactionDetail(
    val emoji: String,
    /** Reaction order, except my own entry renders as "You" and leads. */
    val names: List<String>,
    /**
     * Who each of [names] is, in the same order: the row's avatar is keyed
     * by this, never by a name. Two people who have left the family are
     * both "Someone", and two members may share a name (#258, a16).
     */
    val userIds: List<Long>,
)

/**
 * Resolve raw per-user reactions into per-emoji name lists for the
 * who-reacted popup (chip long-press). Emojis appear in FIRST-SEEN order
 * — the same order buildReactionChips renders the chips — and within an
 * emoji names keep reaction order, except my own entry, which shows as
 * "You" and moves to the front. A user id the roster does not know —
 * somebody who has left — falls back to "Someone", as the bubble's sender
 * name, quotes and typing do (#258, a16).
 */
fun buildReactionDetails(
    reactions: List<ReactionDto>,
    names: Map<Long, String>,
    myUserId: Long,
    /**
     * Display text for my own entry and for a user id the roster does not
     * know. Passed in rather than resourced here because this file stays
     * Compose- and Android-free (see the header); the English defaults
     * keep the pure tests pinning the ordering rules unchanged.
     */
    youLabel: String = "You",
    memberFallback: (Long) -> String = { "Someone" },
    /**
     * Everybody the reader has blocked. A chip keeps its COUNT and drops
     * the blocked reactor from this list: integers are not presence, and a
     * count that changed when you blocked somebody would tell you they had
     * reacted (docs/protocol.md, "Blocking a member"). So this filters and
     * [buildReactionChips] deliberately does not.
     */
    blockedUserIds: Set<Long> = emptySet(),
): List<ReactionDetail> {
    if (reactions.isEmpty()) return emptyList()
    val othersByEmoji = LinkedHashMap<String, MutableList<Long>>()
    val mine = HashSet<String>()
    for (reaction in reactions) {
        val others = othersByEmoji.getOrPut(reaction.emoji) { mutableListOf() }
        if (reaction.userId == myUserId) {
            mine += reaction.emoji
        } else if (!BlockedMessageRule.isHidden(reaction.userId, myUserId, blockedUserIds)) {
            others += reaction.userId
        }
    }
    return othersByEmoji.map { (emoji, others) ->
        val otherNames = others.map { names[it] ?: memberFallback(it) }
        ReactionDetail(
            emoji = emoji,
            names = if (emoji in mine) listOf(youLabel) + otherNames else otherNames,
            userIds = if (emoji in mine) listOf(myUserId) + others else others,
        )
    }
}

/** One person who voted, as an option row draws them. */
data class PollVoter(
    val userId: Long,
    /** Their display name — the initials on the avatar come from it. */
    val name: String,
)

/** One option of a poll, resolved for drawing. */
data class PollOptionView(
    val id: Long,
    val text: String,
    val count: Int,
    /**
     * Share of all votes cast, 0..1 — the width of the bar. Of the TOTAL
     * rather than of the leader, so two options at 50% draw half each
     * and a poll nobody has answered draws no bar at all.
     */
    val fraction: Float,
    /** I hold this option — the row is marked, and tapping it clears. */
    val isMine: Boolean,
    /** Who chose it, in vote order, except mine, which leads. */
    val voters: List<PollVoter>,
)

/**
 * A poll as a bubble draws it (docs/protocol.md, "Polls").
 *
 * The QUESTION is not here: it is the message body, which the bubble
 * already renders.
 */
data class PollView(
    val options: List<PollOptionView>,
    override val closed: Boolean,
    /** People who have voted, each counted once — a vote is one option. */
    val votedCount: Int,
    /** Live members of the family, for the "3 of 5 voted" footer; 0 = unknown. */
    val familySize: Int,
    /** Whether I have voted at all. */
    val hasVoted: Boolean,
) : PollVoteState {
    /**
     * Everyone who chose anything, under the name the shared badge rule asks
     * for (`util/OpenPollsBadge.kt`). Declaring the interface here rather
     * than counting by hand in the chat's view model is what keeps the
     * toolbar badge and the open-polls screen agreeing about what "still to
     * answer" means — and keeps both agreeing with iOS, where the same rule
     * is a protocol conformance.
     */
    override val voterIds: List<Long> get() = options.flatMap { option -> option.voters.map { it.userId } }
}

/**
 * Resolve a stored poll into what a bubble draws.
 *
 * Names come from the same roster map the sender line uses, so a deleted
 * account's vote is still attributed (its name is already the client's
 * own translation of the placeholder — see MemberNames), and an unknown
 * id falls back to "Member <id>" exactly as a bubble's sender does.
 */
fun buildPollView(
    poll: PollDto,
    myUserId: Long,
    names: Map<Long, String>,
    familySize: Int = 0,
    /** Whose face and name a blocked reader may not draw. */
    blockedUserIds: Set<Long> = emptySet(),
): PollView {
    val total = poll.totalVotes
    return PollView(
        options = poll.options.map { option ->
            val mine = option.votes.any { it == myUserId }
            // Mine first: on a busy option it is the one face the reader
            // is looking for, and it must not fall off the end of the row.
            val ordered = if (mine) {
                listOf(myUserId) + option.votes.filterNot { it == myUserId }
            } else {
                option.votes
            }
            PollOptionView(
                id = option.id,
                text = option.text,
                // The tally and the bar are computed from the WHOLE vote
                // list, blocked voters included, and the "N of M voted"
                // footer below likewise: a poll keeps its tallies and its
                // bars and drops only the blocked voter's face and name.
                count = option.votes.size,
                fraction = if (total > 0) option.votes.size.toFloat() / total else 0f,
                isMine = mine,
                voters = BlockedMessageRule
                    .drawableVoters(ordered, myUserId, blockedUserIds)
                    .map { PollVoter(it, names[it] ?: "Member $it") },
            )
        },
        closed = poll.closed,
        votedCount = poll.voters.size,
        familySize = familySize,
        hasVoted = poll.optionHeldBy(myUserId) != null,
    )
}

sealed interface ChatListItem {
    /** Stable LazyColumn key. */
    val key: String

    data class MessageItem(
        val entity: MessageEntity,
        /**
         * Its sender is blocked, so the row draws the placeholder and the
         * timestamp and nothing else (docs/protocol.md, "Blocking a
         * member").
         *
         * A FLAG rather than an omission: the row stays in the list. The
         * server delivers a blocked member's messages unfiltered on
         * purpose, and a client that dropped them would break history
         * paging and freeze its own read marker at the id before the
         * hidden one — which then leaps forward the moment a third member
         * posts, a perfect repeatable oracle for the blocked person
         * watching the other end.
         */
        val isHiddenByBlock: Boolean = false,
        /**
         * The QUOTED message's author is blocked. Independent of both
         * [isHiddenByBlock] and [isParentHidden]: a reply by an unblocked
         * member to a blocked one, whose own parent is a third person, is
         * the ordinary shape that needs all three answered separately.
         */
        val isReplyHidden: Boolean = false,
        /** The quote's own parent, one level down, has a blocked author. */
        val isParentHidden: Boolean = false,
        val showSenderName: Boolean,
        val senderName: String?,
        val showTimestamp: Boolean,
        val reactionChips: List<ReactionChip> = emptyList(),
        /**
         * The poll on this message, resolved for drawing, or null when
         * the message is not one. Absent is the ONLY thing null means —
         * a poll dies with its message.
         */
        val poll: PollView? = null,
        /** Visually-top bubble of a same-sender same-day run. Defaults model a run of one. */
        val isRunStart: Boolean = true,
        /** Visually-bottom bubble of a same-sender same-day run. */
        val isRunEnd: Boolean = true,
        /**
         * What the QUOTED message is when it is a kind of message with no
         * words of its own and this list holds it: a video message (#79,
         * S5.7), an animation (#96) or a sticker. Its quote then names it —
         * "Video message", "GIF", "Sticker" — where the server's excerpt, its
         * empty body, would leave a blank line. Null when the quoted message
         * is none of these or is not loaded: the quote says what it always said.
         */
        val quotedMedia: QuotedMedia? = null,
    ) : ChatListItem {
        override val key: String get() = entity.clientMsgId

        /** The QUOTED message is a video message this list holds (#79, S5.7). */
        val quotesRound: Boolean get() = quotedMedia == QuotedMedia.VIDEO_MESSAGE

        /** My current reaction, if any (one per user per message). */
        val myReaction: String? get() = reactionChips.firstOrNull { it.includesMe }?.emoji
    }

    data class DateSeparator(
        val label: TimeFormat.DayLabel,
        override val key: String,
    ) : ChatListItem

    /**
     * "N new messages", above the oldest message the reader has not
     * seen. At most one per thread, and only for a chat that opened
     * anchored.
     *
     * [count] is the chat's unread count as it stood AT OPEN. It does
     * not tick down as the reader reads: the divider is a mark of where
     * they started, and a number that melted while they scrolled would
     * be a different statement.
     */
    data class NewMessagesDivider(
        val count: Int,
        override val key: String,
    ) : ChatListItem
}

fun buildChatItems(
    messagesNewestFirst: List<MessageEntity>,
    isFamilyChat: Boolean,
    myUserId: Long,
    memberNames: Map<Long, String>,
    nowMillis: Long,
    zone: ZoneId = ZoneId.systemDefault(),
    /**
     * The assistant, from `GET /families/mine`. Its reserved account is in
     * no roster on purpose (it belongs to no family), so without this its
     * answers in the family chat would draw a bubble with no name above it.
     */
    assistantUserId: Long? = null,
    assistantName: String? = null,
    /**
     * Live members of the family, for a poll's "3 of 5 voted" footer.
     * 0 means the roster has not answered yet, and the footer then says
     * only how many votes there are rather than inventing a denominator.
     */
    familyMemberCount: Int = 0,
    /**
     * The oldest unread message, when this chat opened anchored at it —
     * OpenAnchor.Message.serverId, captured once. Null (the default) is
     * every other case: nothing unread, an anchor that gave up, or a
     * chat still deciding.
     */
    firstUnreadServerId: Long? = null,
    /** What the divider says. Ignored while [firstUnreadServerId] is null. */
    newMessageCount: Int = 0,
    /**
     * Everybody the reader has blocked. Defaulted so every existing call
     * site and test compiles untouched.
     */
    blockedUserIds: Set<Long> = emptySet(),
): List<ChatListItem> {
    val items = ArrayList<ChatListItem>(messagesNewestFirst.size + 8)
    // The video messages this page holds, by server id, for the quotes that
    // name one (#79, S5.7). Usually empty, so usually free.
    val quotable = HashMap<Long, QuotedMedia>()
    messagesNewestFirst.forEach { message ->
        val serverId = message.serverId ?: return@forEach
        quotedMediaOf(message)?.let { quotable[serverId] = it }
    }
    // Each row's day and its HH:mm, worked out ONCE. The run rules below
    // compare every row with both of its neighbours, so asking TimeFormat
    // inside them converted every timestamp three or four times over — on
    // each Room emission, for the whole window. The same comparisons over
    // the same values; only the repetition is gone.
    val days = Array(messagesNewestFirst.size) { TimeFormat.toLocalDate(messagesNewestFirst[it].createdAt, zone) }
    val minutes = Array(messagesNewestFirst.size) { TimeFormat.bubbleTime(messagesNewestFirst[it].createdAt, zone) }
    messagesNewestFirst.forEachIndexed { index, message ->
        val newer = messagesNewestFirst.getOrNull(index - 1)
        val older = messagesNewestFirst.getOrNull(index + 1)

        val startsRun = older == null ||
            older.senderId != message.senderId ||
            days[index + 1] != days[index]
        val endsRun = newer == null ||
            newer.senderId != message.senderId ||
            days[index - 1] != days[index]
        val endsMinuteRun = newer == null ||
            newer.senderId != message.senderId ||
            minutes[index - 1] != minutes[index]

        // The run boundaries above are computed over the UNFILTERED
        // sequence, and deliberately: run GROUPING is unchanged by hiding,
        // so a hidden bubble still counts as its sender's run and the next
        // visible message from somebody else still gets its caption.
        // Filtering hidden rows out before this point would silently merge
        // two runs and drop that caption.
        val hidden = BlockedMessageRule.isHidden(message.senderId, myUserId, blockedUserIds)

        items += ChatListItem.MessageItem(
            entity = message,
            isHiddenByBlock = hidden,
            isReplyHidden = BlockedMessageRule.isQuoteHidden(
                message.replySenderId, myUserId, blockedUserIds,
            ),
            isParentHidden = BlockedMessageRule.isQuoteHidden(
                message.replyParentSenderId, myUserId, blockedUserIds,
            ),
            quotedMedia = message.replyToMessageId?.let { quotable[it] },
            // A hidden row draws no name and no avatar. The flag above is
            // what the bubble reads; this keeps the two from disagreeing
            // if some other surface reads `showSenderName` alone.
            showSenderName = !hidden && isFamilyChat && message.senderId != myUserId && startsRun,
            senderName = if (message.senderId == assistantUserId) {
                assistantName
            } else {
                memberNames[message.senderId]
            },
            showTimestamp = endsMinuteRun,
            reactionChips = buildReactionChips(
                reactions = ReactionsCodec.decode(message.reactionsJson),
                myUserId = myUserId,
            ),
            poll = PollCodec.decode(message.pollJson)?.let { poll ->
                buildPollView(
                    poll = poll,
                    myUserId = myUserId,
                    names = memberNames,
                    familySize = familyMemberCount,
                    blockedUserIds = blockedUserIds,
                )
            },
            isRunStart = startsRun,
            isRunEnd = endsRun,
        )

        // Directly after the row in list order = directly above it on
        // screen. Before the day pill, so a first-unread that opens a
        // day reads [date][N new][bubble] rather than the other way up.
        if (firstUnreadServerId != null &&
            message.serverId == firstUnreadServerId &&
            newMessageCount > 0
        ) {
            items += ChatListItem.NewMessagesDivider(
                count = newMessageCount,
                key = "unread-$firstUnreadServerId",
            )
        }

        val dayEnds = older == null || days[index + 1] != days[index]
        if (dayEnds) {
            val label = TimeFormat.dateSeparator(message.createdAt, nowMillis, zone)
            items += ChatListItem.DateSeparator(
                label = label,
                // TimeFormat.dayKey is this same day's ISO text.
                key = "sep-${days[index]}-${message.clientMsgId}",
            )
        }
    }
    return items
}

/**
 * True when a message is nothing but photos and/or videos — no caption, no
 * quote, no poll, no call, nothing still arriving — and the bubble
 * therefore draws it BARE: no balloon, the way an emoji-only body draws.
 *
 * The balloon exists to give TEXT a surface. A photo brings its own, and a
 * photo inside a tinted balloon is a frame around a picture — which is why
 * every mainstream messenger draws a lone photo bare. Every one of them
 * also keeps the balloon for voice notes, documents and places, and so does
 * this rule: a file, audio or location row is words and controls, which
 * need the surface (and its wash and hairline are cut FOR a balloon — on
 * the chat background they vanish). A caption, a quote or a row beside the
 * photo keeps the balloon for the same reason: the words in it need the
 * surface, and a photo hanging half out of a balloon is the look everyone
 * moved away from. Same rule on iOS and macOS
 * (`MessagePresentation.isMediaOnly`), pinned by mirrored vectors.
 */
fun isMediaOnly(entity: MessageEntity, isStreaming: Boolean = false): Boolean {
    if (isStreaming || entity.body.isNotEmpty()) return false
    if (entity.replyToMessageId != null || entity.pollJson != null || entity.call != null) return false
    val attachments = entity.attachmentList
    return attachments.isNotEmpty() && AttachmentAlbum.rows(attachments).isEmpty()
}

/**
 * The picture of a message sent as a STICKER, or null when the message is
 * not one (docs/protocol.md, "Sticker pack").
 *
 * The chat kind of sticker — a small picture sent as its own message — and
 * nothing to do with a board note, which this codebase also calls one.
 *
 * Decided from the ATTACHMENT's own `sticker` flag, which the server stamps
 * at send time and every read carries from then on. A message cached by a
 * build from before the field has no flag and draws exactly as it always
 * did: a photo, in the bare media treatment above.
 *
 * THE TEST, the same on every client: the message has exactly ONE
 * attachment, that attachment is `kind=photo`, and it carries
 * `sticker: true`. Nothing else is asked — not the body, which the server
 * refuses beside the flag on the send and on an edit alike, so that a
 * client which looked at it could only ever disagree with one that did not.
 */
fun stickerOf(entity: MessageEntity): AttachmentDto? =
    entity.attachmentList.singleOrNull()?.takeIf { it.isSticker }

/**
 * The video of a message sent as a VIDEO MESSAGE, drawn as a circle, or null
 * when the message is not one (#79, S5.1; docs/protocol.md, "Video
 * messages").
 *
 * THE TEST, the same on every client: exactly ONE attachment, `kind=video`,
 * carrying `round: true`, and NO BODY — [ComposerSlot.isRound], which the
 * shared vectors pin (fc_text::record::is_round; protocol.md, "How it is
 * drawn": "a body (which the server refuses anyway)"). Anything else — two
 * attachments, the flag on a photo, words beside it — draws as the ordinary
 * message it otherwise is, and a row cached before the field existed is the
 * square video it always was. Unlike the sticker's test, the body IS asked:
 * the protocol says so for this one, and the body is compared exactly, so
 * no port's idea of whitespace can make two clients disagree.
 */
fun roundOf(entity: MessageEntity): AttachmentDto? {
    val only = entity.attachmentList.singleOrNull() ?: return null
    val flags = ComposerSlot.AttachmentFlags(kind = only.kind, round = only.round == true)
    return only.takeIf { ComposerSlot.isRound(entity.body, listOf(flags)) }
}

/**
 * The video of a message sent as an ANIMATION, drawn as a picture that moves,
 * or null when the message is not one (#96; docs/protocol.md, "Animations" →
 * "How it is drawn").
 *
 * THE TEST, the sticker's and the video message's: exactly ONE attachment,
 * `kind=video`, carrying `animation: true`. The body is not asked — an
 * animation may carry a caption. Anything else is the ordinary message it
 * otherwise is, and a row cached before the field existed is the video it
 * always was until the resync repair reads it again.
 */
fun animationOf(entity: MessageEntity): AttachmentDto? =
    entity.attachmentList.singleOrNull()?.takeIf { it.isAnimation }

/** A message with no words of its own that a quote names instead (#79, #96). */
enum class QuotedMedia { VIDEO_MESSAGE, GIF, STICKER }

/** What a quote of [entity] names when its excerpt is empty, or null for an ordinary message. */
fun quotedMediaOf(entity: MessageEntity): QuotedMedia? = when {
    roundOf(entity) != null -> QuotedMedia.VIDEO_MESSAGE
    animationOf(entity) != null -> QuotedMedia.GIF
    stickerOf(entity) != null -> QuotedMedia.STICKER
    else -> null
}

/**
 * Whether "Edit" is offered on a message: the reader's own, once the server
 * has it — and NEVER A STICKER OR A VIDEO MESSAGE.
 *
 * Said outright rather than left to follow from a sticker having no words:
 * `PATCH` on a sticker message is `validation` (docs/protocol.md, "Sending
 * one" — "a client offers no Edit on a sticker"), because the edit path
 * would let its author put words on a message drawn with no bubble to hold
 * them, and never take them off again. A video message is refused the same
 * way and for the same reason (#79, S5.4; protocol.md, "Video messages").
 */
fun canEditMessage(entity: MessageEntity, myUserId: Long?): Boolean {
    if (stickerOf(entity) != null || roundOf(entity) != null) return false
    // A voice message with no words has no text to edit (#79, the approved
    // design's menu): Edit would only bolt a caption onto a recording.
    if (voiceOf(entity) != null && entity.body.isEmpty()) return false
    return entity.serverId != null && entity.senderId == myUserId
}

/**
 * The recording of a VOICE MESSAGE — a message whose one attachment is audio
 * (a voice note, or a sound file sent the same way) — or null (#79).
 */
fun voiceOf(entity: MessageEntity): AttachmentDto? = entity.attachmentList.singleOrNull()?.takeIf { it.isAudio }

/**
 * What the long-press menu offers on a RECORDING — a voice message or a video
 * message (#79, the approved design): only what does something for it. Its
 * reactions, Reply, Show text, Playback speed (voice), Save, Open full screen
 * (video), and Safety's Report — and NO Copy, Edit, Share or text selection,
 * in the order iOS, Windows and the web draw them. A voice note that carries
 * words is not a voice message here: it keeps the ordinary menu.
 * Every other message's menu is as it was.
 */
object RecordingMenu {
    enum class Kind { VOICE, VIDEO }

    /**
     * A voice message is ONE audio attachment and NO WORDS — the rule iOS,
     * the Mac, Windows and the web share (`MessagePresentation.isVoiceMessage`,
     * `MessageMenu.Recording`, `Message::voice_note`). A voice note sent with
     * a caption is a message with words, and keeps the ordinary menu.
     */
    fun kindOf(entity: MessageEntity): Kind? = when {
        roundOf(entity) != null -> Kind.VIDEO
        entity.body.isEmpty() && voiceOf(entity) != null -> Kind.VOICE
        else -> null
    }

    /** Copy is for words: a recording without any has none. */
    fun offersCopy(entity: MessageEntity): Boolean = entity.body.isNotEmpty()

    /** Playback speed is the voice message's alone. */
    fun offersSpeed(kind: Kind?): Boolean = kind == Kind.VOICE

    /**
     * Share is not on a voice message's menu (the approved design, and
     * iOS's): Save to… puts the recording itself where the person wants it.
     * A video message has it (#138) — its full-screen viewer always did —
     * and so does every other message.
     */
    fun offersShare(kind: Kind?): Boolean = kind != Kind.VOICE
}

/**
 * Whether a lone photo/video tile draws its hairline.
 *
 * ONE sentence covers all three surfaces: a media tile draws a hairline
 * only where its own pixels are not already the edge — over a balloon, or
 * before the picture has landed.
 *
 * The hairline was cut for a balloon ("so a pale photo does not melt into
 * a pale balloon"), and on a BARE message there is no balloon to melt
 * into: what is left is a frame around a picture, which is the thing the
 * bare treatment exists to remove. But a tile with no picture yet is not a
 * picture — it is a reserved rectangle holding a 14%→6% wash, and against
 * the chat background its lower corners stop existing. So the stroke stays
 * exactly as long as nothing else is drawing an edge.
 *
 * NOT the album's rule. A pile's cards keep their border always, because
 * there it separates photo from PHOTO: at the overlap the front card's top
 * edge is the one line between two shots of the same scene, and before
 * bytes the two washes stack to within 0.002 alpha of each other. Same
 * rule on iOS and macOS (`MessagePresentation.drawsHairline`), pinned by
 * mirrored vectors.
 */
fun drawsHairline(onBalloon: Boolean, hasImage: Boolean): Boolean = onBalloon || !hasImage

/**
 * Whether [messageId] names a video message in [items] — for the reply
 * banner, which says "Video message" where a circle's empty excerpt would
 * leave a blank line (#79, S5.7). False when the message is not loaded.
 */
fun quotesRound(items: List<ChatListItem>, messageId: Long): Boolean =
    quotedMedia(items, messageId) == QuotedMedia.VIDEO_MESSAGE

/**
 * What [messageId] is in [items] when a quote of it should name it — a video
 * message, an animation or a sticker (#79, #96) — for the reply banner. Null
 * when it is an ordinary message or is not loaded.
 */
fun quotedMedia(items: List<ChatListItem>, messageId: Long): QuotedMedia? = items.firstNotNullOfOrNull { item ->
    (item as? ChatListItem.MessageItem)?.entity?.takeIf { it.serverId == messageId }?.let(::quotedMediaOf)
}

/**
 * [next], with every item that is EQUAL to the item [previous] held under
 * the same key replaced by that previous instance — and [previous] itself
 * when nothing at all changed.
 *
 * Why identity matters: the rows the list draws are unstable to Compose
 * (they carry lists), and an unstable argument is compared by INSTANCE. The
 * builder makes a brand-new item for every row on every emission, so one
 * reaction landing — or one message of a catch-up page — used to recompose
 * every bubble on screen, each of them redoing its own work, while the
 * thread was trying to scroll. Handing the unchanged rows back as the very
 * objects the list already drew lets each of them skip; only the rows that
 * actually differ (by data-class equality, the whole row) recompose.
 *
 * Pure, and changes nothing about WHAT is drawn: an item is only ever
 * swapped for one equal to it.
 */
fun reuseUnchangedItems(previous: List<ChatListItem>, next: List<ChatListItem>): List<ChatListItem> {
    if (previous.isEmpty() || next.isEmpty()) return next
    val byKey = HashMap<String, ChatListItem>(previous.size * 2)
    for (item in previous) byKey[item.key] = item
    var unchanged = previous.size == next.size
    val out = ArrayList<ChatListItem>(next.size)
    next.forEachIndexed { index, item ->
        val held = byKey[item.key]
        val kept = if (held != null && held == item) held else item
        if (unchanged && kept !== previous[index]) unchanged = false
        out += kept
    }
    return if (unchanged) previous else out
}
