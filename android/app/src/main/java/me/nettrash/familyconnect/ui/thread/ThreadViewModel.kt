/*
 * ThreadViewModel.kt
 * Family Connect (Android)
 *
 * A chain of replies on a screen of its own (docs/protocol.md, "Threads").
 *
 * WHY THE STORE AND NOT A LIST OF DTOs. The thread read answers whole
 * messages and they go through the same apply a page of history does, so
 * this screen observes the STORE — the root and every row that names it —
 * and is live for free: a reply arriving on the socket, a reaction, an
 * edit, the reader's own send from the composer below, all land in the
 * store and the list redraws. A list held from one fetch would be stale
 * the moment the family answered again.
 *
 * iOS counterpart: Views/ThreadView.swift
 */

package me.nettrash.familyconnect.ui.thread

import me.nettrash.familyconnect.ui.chat.Transcripts
import me.nettrash.familyconnect.data.repo.TranscriptRepository
import android.content.Context
import android.net.Uri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.db.ChatDao
import me.nettrash.familyconnect.data.db.ChatEntity
import me.nettrash.familyconnect.data.db.MemberDao
import me.nettrash.familyconnect.data.db.MessageDao
import me.nettrash.familyconnect.data.net.AttachmentApi
import me.nettrash.familyconnect.data.net.ConnectivityObserver
import me.nettrash.familyconnect.data.net.ws.ChatSocket
import me.nettrash.familyconnect.data.net.ws.SocketState
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.data.net.dto.ReplyToDto
import me.nettrash.familyconnect.util.resolvedDisplayName
import me.nettrash.familyconnect.util.MemberMention
import me.nettrash.familyconnect.util.GroupRules
import me.nettrash.familyconnect.util.goneAfterSeen
import me.nettrash.familyconnect.data.repo.ChatRepository
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.net.dto.MentionDto
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.repo.AttachmentRepository
import me.nettrash.familyconnect.data.repo.DocumentSaver
import me.nettrash.familyconnect.data.repo.GallerySaver
import me.nettrash.familyconnect.data.repo.MessageRepository
import me.nettrash.familyconnect.data.repo.SessionEpoch
import me.nettrash.familyconnect.data.settings.ReactionRecents
import me.nettrash.familyconnect.data.settings.SettingsRepository
import me.nettrash.familyconnect.ui.chat.AssistantConsent
import me.nettrash.familyconnect.ui.chat.AssistantLookups
import me.nettrash.familyconnect.ui.chat.ChatListItem
import me.nettrash.familyconnect.ui.chat.ChatViewModel
import me.nettrash.familyconnect.ui.chat.buildChatItems
import me.nettrash.familyconnect.util.AttachmentSaving
import me.nettrash.familyconnect.util.Clock
import me.nettrash.familyconnect.util.resolvedDisplayNames
import me.nettrash.familyconnect.data.repo.observeCurrentActiveMembers

@OptIn(ExperimentalCoroutinesApi::class)
@HiltViewModel
class ThreadViewModel @Inject constructor(
    @param:ApplicationContext private val appContext: Context,
    private val messageRepository: MessageRepository,
    private val messageDao: MessageDao,
    private val chatDao: ChatDao,
    memberDao: MemberDao,
    private val attachmentApi: AttachmentApi,
    private val attachments: AttachmentRepository,
    private val gallerySaver: GallerySaver,
    private val chatRepository: ChatRepository,
    private val familyRepository: FamilyRepository,
    private val settings: SettingsRepository,
    private val clock: Clock,
    transcriptRepository: TranscriptRepository,
    socket: ChatSocket,
    connectivity: ConnectivityObserver,
    /** Habits are written only for the session they were made in. */
    private val sessionEpoch: SessionEpoch = SessionEpoch(),
) : ViewModel() {

    data class State(
        /** The server read is still on its way; the store may already draw. */
        val loading: Boolean = true,
        /** The server read failed; what is cached is drawn and the gap is said. */
        val failed: Boolean = false,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    /**
     * One-shot, already-localised reports of an action that has just failed,
     * for the screen to toast — the chat's own channel (#209). No replay: a
     * replayed one would fire again after a rotation.
     */
    private val _transientMessages = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val transientMessages: SharedFlow<String> = _transientMessages

    /** The chat's offline banner, here too (#209). */
    val isOnline: StateFlow<Boolean> = connectivity.isOnline
    val socketState: StateFlow<SocketState> = socket.state

    /** (chatId, rootId), once [start] has named them. */
    private val target = MutableStateFlow<Pair<Long, Long>?>(null)
    private val chatId: Long get() = target.value?.first ?: 0L
    private val rootId: Long get() = target.value?.second ?: 0L

    val chat: StateFlow<ChatEntity?> = target.filterNotNull()
        .flatMapLatest { chatDao.observeById(it.first) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    /**
     * The chat this thread belongs to has left this device — a group left,
     * removed from or deleted, or a direct chat whose peer deleted their
     * account ([goneAfterSeen]). The screen leaves on it, as ChatScreen does.
     */
    val chatGone: StateFlow<Boolean> = chat.goneAfterSeen()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), false)

    val myUserId: StateFlow<Long?> = settings.state
        .map { it.myUserId }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    val blockedUserIds: StateFlow<Set<Long>> = settings.state
        .map { it.blockedUserIds }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptySet())

    val mapPreviewsEnabled: StateFlow<Boolean> = settings.state
        .map { it.mapPreviewsEnabled }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), true)

    val memberAvatars: StateFlow<Map<Long, Long>> = memberDao.observeMembers()
        .map { members -> members.associate { it.userId to it.avatarVersion } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyMap())

    val memberNames: StateFlow<Map<Long, String>> = memberDao.observeMembers()
        .map { it.resolvedDisplayNames(appContext) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyMap())

    /** Everybody a mention may name (docs/protocol.md, "Mentioning a member"). */
    val mentionRoster: StateFlow<List<MentionDto>> = memberDao.observeCurrentActiveMembers(settings)
        .map { members -> members.map { MentionDto(it.userId, it.resolvedDisplayName(appContext)) } }
        .stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    /**
     * Who a mention may name in THIS chat: [mentionRoster], narrowed to the
     * group's members in a group ([GroupRules.mentionRoster]) — the server
     * refuses anybody else there.
     */
    val nameableRoster: StateFlow<List<MentionDto>> =
        combine(mentionRoster, chat) { roster, chatEntity ->
            GroupRules.mentionRoster(roster, chatEntity?.kind, chatEntity?.memberIds.orEmpty())
        }.stateIn(viewModelScope, SharingStarted.Eagerly, emptyList())

    /** The assistant's reserved account: its replies are reported to the operator. */
    val assistantUserId: StateFlow<Long?> = settings.state
        .map { it.assistantUserId }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    /** The operator's published contact, for the report sheets. */
    val supportContact: StateFlow<String?> = settings.state
        .map { it.supportContact }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    // -- The chat's message menu, in the thread too (#209) --------------------

    /** Why a reply that failed for good was refused — the chat's "Message not sent" words. */
    val sendRefusals: StateFlow<Map<String, String>> = messageRepository.sendRefusals

    /** The reader's own reactions, for the full picker. */
    internal val recentReactions = settings.reactionRecents

    /** The reader's habits, for the capsule's extra reactions (#135). */
    internal val reactionUsage = settings.reactionUsage

    /** One more use of [emoji] — the chat's habit, kept from here too (#135). */
    internal fun recordReactionUse(owner: ReactionRecents.Scope, emoji: String) {
        val startedAt = sessionEpoch.current()
        viewModelScope.launch {
            sessionEpoch.whileCurrent(startedAt) { settings.recordReactionUse(owner, emoji) }
        }
    }

    internal fun recordRecentReaction(owner: ReactionRecents.Scope, emoji: String) {
        val startedAt = sessionEpoch.current()
        viewModelScope.launch {
            sessionEpoch.whileCurrent(startedAt) { settings.recordRecentReaction(owner, emoji) }
        }
    }

    /** A reply that failed to send: once more, as in the chat. */
    fun retry(clientMsgId: String) {
        viewModelScope.launch { messageRepository.retry(clientMsgId) }
    }

    /** A reply that failed to send: gone, as in the chat. */
    fun deleteFailed(clientMsgId: String) {
        viewModelScope.launch { messageRepository.deleteFailed(clientMsgId) }
    }

    /**
     * Rewrite one of the reader's own replies. [onSettled] hears whether it
     * landed: the dialog it came from stays open until then and keeps the
     * text when it did not.
     */
    fun edit(messageId: Long, body: String, onSettled: (Boolean) -> Unit) {
        viewModelScope.launch { onSettled(messageRepository.edit(chatId, messageId, body)) }
    }

    fun closePoll(messageServerId: Long) {
        viewModelScope.launch {
            if (!messageRepository.closePoll(chatId, messageServerId)) {
                _transientMessages.tryEmit(appContext.getString(R.string.e_close_poll_failed))
            }
        }
    }

    /** Block or unblock — the request first, never optimistic, as in the chat. */
    fun setBlocked(userId: Long, blocked: Boolean) {
        viewModelScope.launch {
            val result = if (blocked) familyRepository.block(userId) else familyRepository.unblock(userId)
            if (result !is ApiResult.Ok<*>) {
                _transientMessages.tryEmit(appContext.getString(R.string.e_block_failed))
            }
        }
    }

    /** Report a member, naming the message — the chat's path. */
    fun report(reportedUserId: Long, reason: String, messageId: Long?, onDone: () -> Unit) {
        viewModelScope.launch {
            if (familyRepository.report(reportedUserId, reason, messageId) is ApiResult.Ok<*>) {
                onDone()
            } else {
                _transientMessages.tryEmit(appContext.getString(R.string.e_report_failed))
            }
        }
    }

    /** Report an assistant reply, to the operator — the chat's path. */
    fun reportAssistant(messageId: Long, reason: String, note: String?, onDone: () -> Unit) {
        viewModelScope.launch {
            if (familyRepository.reportAssistant(messageId, reason, note) is ApiResult.Ok<*>) {
                onDone()
            } else {
                _transientMessages.tryEmit(appContext.getString(R.string.e_report_failed))
            }
        }
    }

    /** A tap on a name opens the one-to-one chat with that member. */
    fun openDirectChat(userId: Long, onOpened: (Long) -> Unit) {
        if (userId == myUserId.value) return
        if (mentionRoster.value.none { it.userId == userId }) return
        viewModelScope.launch {
            when (val result = chatRepository.createDirect(userId)) {
                is ApiResult.Ok -> onOpened(result.value.id)
                // Said, rather than a tap that does nothing (#209).
                else -> _transientMessages.tryEmit(appContext.getString(R.string.e_open_chat_failed))
            }
        }
    }

    /**
     * The chain, oldest first, as the rows the chat draws — built by the
     * chat's own item builder so runs, hidden rows, polls and the day
     * pills follow exactly the chat's rules; a chain that runs over
     * several days needs the pills as much as the chat does, because a
     * bubble carries only the time. Only the "N new messages" divider is
     * dropped: it is the chat's, decided at its open.
     */
    val items: StateFlow<List<ChatListItem>> = combine(
        target.filterNotNull().flatMapLatest { messageDao.observeThread(it.second) },
        chat,
        memberDao.observeMembers(),
        memberDao.observeCurrentActiveMembers(settings),
        settings.state,
    ) { rows, chat, members, active, settingsState ->
        buildChatItems(
            // The builder reads newest-first, the chat list's order; the
            // thread reads the other way, so both ends are reversed.
            messagesNewestFirst = rows.asReversed(),
            // Sender names wherever several people write (docs/protocol.md, "Groups").
            isFamilyChat = GroupRules.showsSenderNames(chat?.kind),
            myUserId = settingsState.myUserId ?: -1L,
            memberNames = members.resolvedDisplayNames(appContext),
            nowMillis = clock.now(),
            assistantUserId = settingsState.assistantUserId,
            assistantName = settingsState.assistantName,
            familyMemberCount = GroupRules.pollAudience(chat?.kind, chat?.memberIds.orEmpty(), active.size),
            blockedUserIds = settingsState.blockedUserIds,
        ).filterNot { it is ChatListItem.NewMessagesDivider }.asReversed()
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    fun start(chatId: Long, rootId: Long) {
        if (target.value == chatId to rootId) return
        target.value = chatId to rootId
        viewModelScope.launch { load(chatId, rootId) }
    }

    /**
     * Read the chain from the server again after a failed read (#209) —
     * before, "Couldn't load the thread." was a dead end.
     */
    fun retry() {
        val (chatId, rootId) = target.value ?: return
        if (_state.value.loading) return
        _state.value = State(loading = true, failed = false)
        viewModelScope.launch { load(chatId, rootId) }
    }

    private suspend fun load(chatId: Long, rootId: Long) {
        val completed = messageRepository.loadThread(chatId, rootId)
        _state.update { it.copy(loading = false, failed = !completed) }
    }

    /**
     * A reply to the ROOT, whatever the reader was looking at — the
     * iMessage rule, and the one that keeps the root's count honest
     * (protocol.md, "Answering from the thread").
     */
    fun send(body: String) {
        val quote = rootQuote() ?: return
        val trimmed = body.trim()
        if (trimmed.isEmpty()) return
        // The members named, resolved from the text as the chat's composer
        // does (docs/protocol.md, "Mentioning a member") — the family chat
        // and groups only, and in a group only its members.
        val mentions = if (GroupRules.offersMemberMentions(chat.value?.kind)) {
            MemberMention.resolve(trimmed, nameableRoster.value).takeIf { it.isNotEmpty() }
        } else {
            null
        }
        viewModelScope.launch {
            messageRepository.send(chatId, trimmed, quote, mentions)
        }
    }

    /** The root, as the quote every answer from this screen carries — or null until it is here. */
    private fun rootQuote(): ReplyToDto? {
        val root = items.value
            .filterIsInstance<ChatListItem.MessageItem>()
            .firstOrNull { it.entity.serverId == rootId }
            ?.entity ?: return null
        val serverId = root.serverId ?: return null
        return ReplyToDto(
            messageId = serverId,
            senderId = root.senderId,
            // Cut exactly as the server will, so the bubble and its ack
            // agree.
            excerpt = ReplyToDto.excerpt(root.body),
        )
    }

    /**
     * A sticker was tapped in this screen's panel: decide whether it may
     * go, and hand [go] the chat and the quote it answers — the ROOT, like
     * everything sent from here.
     *
     * The sticker itself is sent by StickerViewModel, as in the chat. What
     * is this model's is the question before it: in the member's own `ai`
     * chat a sticker is a photo to the assistant, so the consent question
     * is asked first, exactly as the chat's composer asks it
     * (docs/protocol.md, "Consenting to the assistant") — the same gate,
     * [AssistantConsent.stickerGate], and never a way around it.
     */
    fun beginStickerSend(go: (chatId: Long, replyTo: ReplyToDto) -> Unit) {
        val quote = rootQuote() ?: return
        val chatIdNow = chatId
        val chatKind = chat.value?.kind
        viewModelScope.launch {
            val settingsState = settings.state.first()
            when (
                AssistantConsent.stickerGate(
                    chatKind = chatKind,
                    hasAssistant = settingsState.assistantUserId != null,
                    processor = settingsState.assistantProcessor,
                    agreedAt = settingsState.assistantConsentAt,
                )
            ) {
                AssistantConsent.StickerGate.WITHHELD -> Unit
                AssistantConsent.StickerGate.ASK -> _assistantConsentAsked.value = true
                AssistantConsent.StickerGate.SEND -> go(chatIdNow, quote)
            }
        }
    }

    /**
     * "Show text" under the recordings in this chain — the chat's own rule
     * and dialog (docs/protocol.md, "Transcripts on request").
     */
    val transcripts = Transcripts(
        scope = viewModelScope,
        settings = settings,
        repository = transcriptRepository,
        agree = { familyRepository.setAssistantConsent(true) },
    )

    /** Whether the consent screen is up, because a sticker would have reached the model. */
    private val _assistantConsentAsked = MutableStateFlow(false)

    /** What the consent screen must say, or null while it is not up — the chat's own shape. */
    val assistantConsentAsk: StateFlow<ChatViewModel.AssistantConsentAsk?> =
        combine(_assistantConsentAsked, settings.state) { asked, settingsState ->
            val processor = settingsState.assistantProcessor
            if (!asked || processor.isNullOrBlank()) {
                null
            } else {
                ChatViewModel.AssistantConsentAsk(
                    processor = processor,
                    familyHistory = settingsState.familyAiHistory,
                    familyVision = settingsState.familyAiVision,
                    transcripts = settingsState.assistantTranscribe,
                    facts = settingsState.assistantFacts,
                    lookupProviders = AssistantLookups.providers(settingsState.assistantLookups),
                )
            }
        }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /**
     * Agree. The stamp is the server's. Nothing is sent afterwards: one tap
     * sends a sticker, and the tap that raised the question was answered
     * with the question — the next one goes.
     */
    fun agreeToTheAssistant(withLookups: Boolean = false) {
        viewModelScope.launch {
            _assistantConsentAsked.value = false
            familyRepository.agreeToAssistant(withLookups)
        }
    }

    /** "Not Now": the screen closes and nothing was sent. */
    fun dismissAssistantConsent() {
        _assistantConsentAsked.value = false
    }

    fun vote(messageServerId: Long, optionId: Long) {
        viewModelScope.launch { messageRepository.toggleVote(chatId, messageServerId, optionId) }
    }

    fun toggleReaction(messageServerId: Long, emoji: String) {
        viewModelScope.launch { messageRepository.toggleReaction(chatId, messageServerId, emoji) }
    }

    suspend fun attachmentStreamUrl(attachmentId: Long): Pair<String, Map<String, String>>? =
        attachmentApi.streamUrl(attachmentId)

    suspend fun localFile(attachment: AttachmentDto): File? = attachments.fileFor(attachment)

    /** True when this device needs the legacy storage permission to save. */
    val savingNeedsPermission: Boolean get() = gallerySaver.needsLegacyPermission

    /**
     * Download if needed, then copy into the phone's gallery as
     * [displayName] ([AttachmentSaving.fileName]). The outcome is for the
     * screen to say — a thread has no strip, and a save that says nothing
     * looks like a tap that did nothing (#138).
     */
    suspend fun saveToGallery(
        context: Context,
        attachment: AttachmentDto,
        displayName: String,
    ): AttachmentSaving.Outcome {
        val file = attachments.fileFor(attachment) ?: return AttachmentSaving.Outcome.NOT_DOWNLOADED
        val result = gallerySaver.save(
            context = context,
            file = file,
            mime = attachment.mime,
            displayName = displayName,
            isVideo = attachment.isVideo,
        )
        return when (result) {
            GallerySaver.Result.SAVED -> AttachmentSaving.Outcome.SAVED_TO_GALLERY
            GallerySaver.Result.NEEDS_PERMISSION -> AttachmentSaving.Outcome.NEEDS_PERMISSION
            GallerySaver.Result.FAILED -> AttachmentSaving.Outcome.FAILED
        }
    }

    /**
     * Save to… (#138): download if needed, then copy into the document the
     * person just made with the system's save screen — or take that empty
     * document away again when the bytes never came.
     */
    suspend fun saveToDocument(attachment: AttachmentDto, destination: Uri): AttachmentSaving.Outcome {
        val file = attachments.fileFor(attachment)
        if (file == null) {
            discardDocument(destination)
            return AttachmentSaving.Outcome.NOT_DOWNLOADED
        }
        return if (DocumentSaver.copy(appContext.contentResolver, file, destination)) {
            AttachmentSaving.Outcome.SAVED
        } else {
            AttachmentSaving.Outcome.FAILED
        }
    }

    /** A document the save screen made that nothing will be put in. */
    suspend fun discardDocument(destination: Uri) {
        DocumentSaver.discard(appContext.contentResolver, destination)
    }
}
