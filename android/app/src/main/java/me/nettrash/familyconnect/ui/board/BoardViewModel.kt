/*
 * BoardViewModel.kt
 * Family Connect (Android)
 *
 * The board screen's state: the notes themselves (straight from Room, so
 * the wall draws offline and updates the moment a frame lands), plus the
 * names needed to say who wrote what.
 *
 * Every mutation is fire-and-forget into the repository, which is where the
 * seq guard lives — the screen never writes to the cache itself.
 *
 * iOS counterpart: BoardView reads @Query directly and calls the
 * coordinator; SwiftUI needs no separate view model here.
 */

package me.nettrash.familyconnect.ui.board

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import me.nettrash.familyconnect.R
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.data.db.MemberDao
import me.nettrash.familyconnect.data.db.NoteEntity
import me.nettrash.familyconnect.data.repo.BackdropOutcome
import me.nettrash.familyconnect.data.repo.PaidFamilies
import me.nettrash.familyconnect.data.repo.BoardRepository
import me.nettrash.familyconnect.data.repo.ChatRepository
import me.nettrash.familyconnect.di.AppScope
import me.nettrash.familyconnect.data.repo.MediaPrep
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.AttachmentApi
import me.nettrash.familyconnect.data.net.ConnectivityObserver
import me.nettrash.familyconnect.data.net.ws.ChatSocket
import me.nettrash.familyconnect.data.net.ws.SocketState
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.CoroutineScope
import android.net.Uri
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.settings.SettingsRepository
import me.nettrash.familyconnect.ui.chat.AssistantConsent
import me.nettrash.familyconnect.ui.chat.ChatViewModel
import me.nettrash.familyconnect.util.BoardBadge
import me.nettrash.familyconnect.util.badgeMarks
import me.nettrash.familyconnect.util.marks
import me.nettrash.familyconnect.data.net.dto.MentionDto
import me.nettrash.familyconnect.data.net.dto.TaskLineRequest
import me.nettrash.familyconnect.util.MemberMention
import me.nettrash.familyconnect.util.resolvedDisplayName
import me.nettrash.familyconnect.util.resolvedDisplayNames
import javax.inject.Inject
import me.nettrash.familyconnect.data.settings.familyKey
import me.nettrash.familyconnect.data.settings.pathFamily
import me.nettrash.familyconnect.data.repo.observeCurrentActiveMembers

@HiltViewModel
class BoardViewModel @Inject constructor(
    /** For `getString` only — see the note on SettingsViewModel. */
    @param:ApplicationContext private val appContext: Context,
    private val boardRepository: BoardRepository,
    private val familyRepository: FamilyRepository,
    private val chatRepository: ChatRepository,
    memberDao: MemberDao,
    private val settings: SettingsRepository,
    private val attachmentApi: AttachmentApi,
    private val mediaPrep: MediaPrep,
    @param:AppScope private val appScope: CoroutineScope,
    socket: ChatSocket,
    connectivity: ConnectivityObserver,
) : ViewModel() {

    /** The chat's offline banner, over the wall too (#209). */
    val isOnline: StateFlow<Boolean> = connectivity.isOnline
    val socketState: StateFlow<SocketState> = socket.state

    /**
     * The last read of the wall failed (#209). With nothing cached that is
     * "Couldn't load the board", with Retry — never "The board is empty".
     */
    private val _loadFailed = MutableStateFlow(false)
    val loadFailed: StateFlow<Boolean> = _loadFailed

    /**
     * One-shot sentences for the screen to toast: a move or a name's chat
     * that did not happen (#209). Before, both failed without a word — a
     * note that slid back where it was, a name that did nothing.
     */
    private val _notices = MutableSharedFlow<Int>(extraBufferCapacity = 4)
    val notices: SharedFlow<Int> = _notices

    /** True while a picture is being prepared, uploaded and pinned. */
    private val _pinning = MutableStateFlow(false)
    val pinning: StateFlow<Boolean> = _pinning

    /**
     * What to say about a pin that failed — set when one did, cleared once
     * the screen has said so. Usually "couldn't pin"; for a PAID family past
     * its storage, that (docs/protocol.md, "Paid families"), since trying
     * again changes nothing.
     */
    private val _pinFailed = MutableStateFlow<Int?>(null)
    val pinFailed: StateFlow<Int?> = _pinFailed

    fun clearPinFailure() {
        _pinFailed.value = null
    }

    /**
     * Prepare, upload, pin — in that order, because the note may not exist
     * until the picture does: the server claims the upload inside the same
     * transaction that writes the note, and a note pointing at nothing is
     * the one state this must never produce (docs/protocol.md, "Board").
     *
     * The picture is downscaled first, by the same MediaPrep a message
     * uses: a wall tile is 220.dp, and shipping twelve megapixels to draw
     * it would cost the family's data for pixels nobody sees.
     *
     * APP scope, not viewModelScope: leaving the board must not cancel an
     * upload in flight, exactly as leaving a chat must not.
     *
     * The family is read ONCE, before anything else, and that one family is
     * both the upload's and the note's. The upload names its family and the
     * server claims it only for a note on that family's board (docs/protocol.md,
     * "Uploads name their family"); reading "the family shown" again for the
     * note meant a switch while the picture went up sent the note to the
     * other family's board, which answered `attachment_not_found` and lost
     * the pin. iOS captures the family key once for the same reason.
     */
    fun pinPhoto(uri: Uri, slot: Int) {
        if (_pinning.value) return
        _pinning.value = true
        appScope.launch {
            try {
                val family = settings.state.first().familyKey
                val prepared = runCatching { mediaPrep.preparePhoto(uri) }.getOrNull()
                if (prepared == null) {
                    _pinFailed.value = R.string.s_pin_photo_failed
                    return@launch
                }
                try {
                    val uploaded = attachmentApi.upload(
                        file = prepared.file,
                        mime = prepared.mime,
                        kind = prepared.kind,
                        width = prepared.width,
                        height = prepared.height,
                        durationMs = null,
                        // A note's picture only on that family's board
                        // (docs/protocol.md, "Uploads name their family").
                        familyId = settings.state.first().pathFamily(family),
                    )
                    val attachment = (uploaded as? ApiResult.Ok)?.value?.attachment
                    if (attachment == null) {
                        _pinFailed.value =
                            if ((uploaded as? ApiResult.HttpError)?.code == PaidFamilies.STORAGE_ALLOWANCE_USED) {
                                R.string.e_storage_allowance_used
                            } else {
                                R.string.s_pin_photo_failed
                            }
                        return@launch
                    }
                    // The preview the sticker draws, its own upload — the
                    // same second leg a photo message has.
                    prepared.previewJpeg?.let { jpeg ->
                        attachmentApi.uploadPreview(attachment.id, jpeg)
                    }
                    val pinned = boardRepository.addNote(
                        text = "",
                        color = NoteColors.palette[slot % NoteColors.palette.size],
                        size = NoteSizes.MEDIUM,
                        font = NoteFonts.PLAIN,
                        x = 0.12 + slot * 0.03,
                        y = 0.10 + slot * 0.06,
                        attachmentId = attachment.id,
                        // The family the upload was for, not whichever is
                        // shown now.
                        familyId = family,
                    )
                    if (!pinned) _pinFailed.value = R.string.s_pin_photo_failed
                } finally {
                    // Staged bytes have no further job once they are up.
                    val _ = runCatching { prepared.file.delete() }
                }
            } finally {
                _pinning.value = false
            }
        }
    }

    val notes: StateFlow<List<NoteEntity>> = boardRepository.observeNotes()
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    /** Whose notes hide their content as well as their author. */
    val blockedUserIds: StateFlow<Set<Long>> = settings.state.map { it.blockedUserIds }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptySet())

    val myUserId: StateFlow<Long?> = settings.state
        .map { it.myUserId }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    // The FULL roster, tombstones included: a note pinned by somebody
    // whose account is gone still has to say who wrote it. Their stored
    // name is the server's English placeholder, so this resolves the
    // translated one (docs/protocol.md, "Deleting an account").
    val memberNames: StateFlow<Map<Long, String>> = memberDao.observeMembers()
        .map { members -> members.resolvedDisplayNames(appContext) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyMap())

    /**
     * Everybody a name in a note may mean, and everybody a name in one may
     * OPEN — the same set, which is the point (docs/protocol.md, "Board":
     * a name is a door only where there is somebody to open it with). The
     * ACTIVE roster, so a member who has left or deleted their account is
     * neither offered nor a door, minus the reader themself and anyone
     * they have blocked — exactly what the chat's own composer offers.
     */
    val mentionRoster: StateFlow<List<MentionDto>> = combine(
        memberDao.observeCurrentActiveMembers(settings),
        settings.state,
    ) { members, state ->
        members
            .filter { it.userId != state.myUserId && it.userId !in state.blockedUserIds }
            .map { MentionDto(it.userId, it.resolvedDisplayName(appContext)) }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyList())

    /**
     * A tap on a name in an OPEN note opens the one-to-one chat with that
     * member (docs/protocol.md, "Board"). Guarded against the ids the
     * drawing already refuses to make doors of, because a roster that
     * changed while the note was open must not be a way past the rule.
     */
    fun openDirectChat(userId: Long, onOpened: (Long) -> Unit) {
        if (mentionRoster.value.none { it.userId == userId }) return
        viewModelScope.launch {
            when (val result = chatRepository.createDirect(userId)) {
                is ApiResult.Ok -> onOpened(result.value.id)
                else -> _notices.tryEmit(R.string.e_open_chat_failed)
            }
        }
    }

    /**
     * Opening the board catches up rather than re-reading: the family call
     * already knows the server's cursor, so a board nothing has happened on
     * costs one request instead of the whole wall.
     */
    fun refresh() {
        viewModelScope.launch {
            // One family for both halves: the cursor the read answered is
            // THAT family's, and catching another family's board up to it
            // after a switch mid-read would skip or re-read the wrong range.
            val family = settings.state.first().familyKey
            val read = familyRepository.refreshFamily(family).okOrNull()
            val caughtUp = boardRepository.catchUpBoard(read?.maxBoardSeq ?: 0L, family)
            _loadFailed.value = read == null || !caughtUp
        }
    }

    /**
     * Everything on the wall has been shown, so the badge's marks move up
     * to it (BoardBadge, docs/protocol.md, "Board"). Both marks together:
     * one from before an update and one from after would be neither rule.
     */
    fun markBoardSeen() {
        viewModelScope.launch {
            // The CURRENT family's board, against its own marks — read once,
            // so the notes and the marks are the same family's.
            val familyId = settings.state.first().familyKey
            val marks = BoardBadge.marksAfterShowing(
                boardRepository.observeNotes(familyId).first().marks(),
                settings.state.first().badgeMarks(familyId),
            )
            settings.setBoardSeenNoteId(familyId, marks.seenNoteId)
            settings.setBoardSeenContentSeq(familyId, marks.seenContentSeq)
        }
    }

    /*
     * Every write below hears whether it LANDED ([onSettled]), as a tick
     * already did (#209): the dialog it came from stays open until then, so
     * a refusal is said in it and the typed text is still there. Before,
     * the dialog closed at once and a write the server refused simply never
     * appeared.
     */

    fun addNote(
        text: String,
        color: String,
        size: String,
        font: String,
        x: Double,
        y: Double,
        onSettled: (Boolean) -> Unit = {},
    ) {
        viewModelScope.launch { onSettled(boardRepository.addNote(text, color, size, font, x, y)) }
    }

    /**
     * Pin a task list: a title and the lines it starts with — empty is
     * still a list (docs/protocol.md, "Board").
     */
    fun addList(
        title: String,
        color: String,
        size: String,
        font: String,
        x: Double,
        y: Double,
        items: List<TaskLineRequest>,
        onSettled: (Boolean) -> Unit = {},
    ) {
        viewModelScope.launch {
            onSettled(
                boardRepository.addNote(
                    text = title, color = color, size = size, font = font, x = x, y = y,
                    items = items,
                ),
            )
        }
    }

    /**
     * Ticking is the SHARED act, like moving and like answering: any
     * member may (docs/protocol.md, "Board").
     */
    fun tickTask(
        noteId: Long,
        itemId: Long,
        done: Boolean,
        /**
         * Whether it LANDED. The box is lit before the round trip, and a
         * tick the server refused has to go back to what the note says —
         * see the dialog, which holds the note as it was OPENED.
         */
        onSettled: (Boolean) -> Unit = {},
    ) {
        viewModelScope.launch { onSettled(boardRepository.tickTask(noteId, itemId, done)) }
    }

    /** Anyone in the family may move any note. */
    fun moveNote(id: Long, x: Double, y: Double) {
        viewModelScope.launch {
            // The note goes back where the server still has it; say why.
            if (!boardRepository.updateNote(id, x = x, y = y)) _notices.tryEmit(R.string.e_board_move_failed)
        }
    }

    /**
     * Author only, enforced server-side; the UI hides it for everyone else.
     * Size and font are author's fields like text and color — a move never
     * carries them (docs/protocol.md, "Board").
     */
    fun editNote(
        id: Long,
        text: String,
        color: String,
        size: String,
        font: String,
        /**
         * A task list's lines, when they changed — null on every other
         * kind and on a list whose lines stand as they were, so opening
         * one to read it is not an edit (docs/protocol.md, "Board").
         */
        items: List<TaskLineRequest>? = null,
        onSettled: (Boolean) -> Unit = {},
    ) {
        viewModelScope.launch {
            onSettled(
                boardRepository.updateNote(
                    id, text = text, color = color, size = size, font = font, items = items,
                ),
            )
        }
    }

    /**
     * Add an event: a title, a start, an optional end and place. The kind
     * rides with the start (docs/protocol.md, "Board").
     */
    fun addEvent(
        title: String,
        color: String,
        startsAt: String,
        endsAt: String?,
        place: String?,
        x: Double,
        y: Double,
        onSettled: (Boolean) -> Unit = {},
    ) {
        viewModelScope.launch {
            onSettled(
                boardRepository.addNote(
                    text = title,
                    color = color,
                    size = NoteSizes.MEDIUM,
                    font = NoteFonts.PLAIN,
                    x = x,
                    y = y,
                    startsAt = startsAt,
                    endsAt = endsAt,
                    place = place,
                ),
            )
        }
    }

    /** Answering is the SHARED act, like moving: any member may. */
    fun answerEvent(id: Long, answer: String?, onSettled: (Boolean) -> Unit = {}) {
        viewModelScope.launch { onSettled(boardRepository.answerNote(id, answer)) }
    }

    /**
     * The backdrop, with the consent question in front of it: the title is
     * the author's words going to the model, so it is asked about as a
     * `/draw` is (docs/protocol.md, "Consenting to the assistant").
     */
    private val backdrops = BackdropRequests(
        scope = viewModelScope,
        gate = {
            val settingsState = settings.state.first()
            AssistantConsent.backdropGate(
                processor = settingsState.assistantProcessor,
                agreedAt = settingsState.assistantConsentAt,
            )
        },
        draw = { noteId -> boardRepository.drawBackdrop(noteId) },
        agree = { familyRepository.setAssistantConsent(true) },
    )

    /**
     * Ask the assistant for an event's backdrop — the author's, and it
     * takes seconds, so the caller hears when it has landed, or why it
     * did not (docs/protocol.md, "Board"). An author who has not agreed to
     * the assistant is asked first, and the caller hears only once that
     * question is answered.
     */
    fun drawBackdrop(noteId: Long, onSettled: (BackdropOutcome) -> Unit = {}) {
        backdrops.request(noteId, onSettled)
    }

    /**
     * What the consent screen must say, or null while it is not up — the
     * chat's own screen and shape, raised by a backdrop.
     */
    val assistantConsentAsk: StateFlow<ChatViewModel.AssistantConsentAsk?> =
        combine(backdrops.asking, settings.state) { asking, settingsState ->
            val processor = settingsState.assistantProcessor
            if (!asking || processor.isNullOrBlank()) {
                null
            } else {
                ChatViewModel.AssistantConsentAsk(
                    processor = processor,
                    familyHistory = settingsState.familyAiHistory,
                    familyVision = settingsState.familyAiVision,
                    transcripts = settingsState.assistantTranscribe,
                    facts = settingsState.assistantFacts,
                )
            }
        }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    /** Agree — the stamp is the server's — and draw the backdrop that was waiting. */
    fun agreeToTheAssistant() = backdrops.agreed()

    /** "Not Now": the screen closes and nothing was sent. */
    fun dismissAssistantConsent() = backdrops.dismissed()

    /**
     * Whether this server can draw a backdrop at all (`assistant.images`)
     * and names who would draw it (`assistant.processor`), without which
     * there is no consent to ask and so nothing to offer.
     */
    val canDraw: StateFlow<Boolean> = settings.state
        .map { AssistantConsent.offersBackdrop(it.assistantImages, it.assistantProcessor) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), false)

    fun deleteNote(id: Long, onSettled: (Boolean) -> Unit = {}) {
        viewModelScope.launch { onSettled(boardRepository.deleteNote(id)) }
    }
}
