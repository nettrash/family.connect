/*
 * Fakes.kt
 * Family Connect (Android) — test fixtures
 *
 * Hand-rolled fakes for every seam the production code exposes as an
 * interface. No mocking library: the fakes are tiny, the behavior under
 * test is interaction *order* (frames, acks, retries), and recorded
 * lists read better in assertions than verify() DSLs.
 */

package me.nettrash.familyconnect.testutil

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import me.nettrash.familyconnect.data.db.LocalDataWiper
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.AuthApi
import me.nettrash.familyconnect.data.net.AttachmentApi
import me.nettrash.familyconnect.data.net.AvatarApi
import me.nettrash.familyconnect.data.net.ChatApi
import me.nettrash.familyconnect.data.net.ConnectivityObserver
import me.nettrash.familyconnect.data.net.FamilyApi
import me.nettrash.familyconnect.data.net.dto.AssistantFactResponse
import me.nettrash.familyconnect.data.net.dto.AssistantFactsResponse
import me.nettrash.familyconnect.data.net.dto.ApproveResponse
import me.nettrash.familyconnect.data.net.dto.AssistantDto
import me.nettrash.familyconnect.data.net.dto.AssistantConsentResponse
import me.nettrash.familyconnect.data.net.dto.AssistantLookupConsentResponse
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.data.net.dto.AttachmentResponse
import me.nettrash.familyconnect.data.net.dto.AuthResponse
import me.nettrash.familyconnect.data.net.dto.AvatarResponse
import me.nettrash.familyconnect.data.net.dto.BirthdayDto
import me.nettrash.familyconnect.data.net.dto.BirthdayResponse
import me.nettrash.familyconnect.data.net.dto.ChatResponse
import me.nettrash.familyconnect.data.net.dto.ChatsResponse
import me.nettrash.familyconnect.data.net.dto.DeviceResponse
import me.nettrash.familyconnect.data.net.dto.MessagePollStateDto
import me.nettrash.familyconnect.data.net.dto.MentionDto
import me.nettrash.familyconnect.data.net.dto.TaskItemDto
import me.nettrash.familyconnect.data.net.dto.TaskLineRequest
import me.nettrash.familyconnect.data.net.dto.NewPollDto
import me.nettrash.familyconnect.data.net.dto.PollDto
import me.nettrash.familyconnect.data.net.dto.PollOptionDto
import me.nettrash.familyconnect.data.net.dto.PollsCatchUpResponse
import me.nettrash.familyconnect.data.net.dto.FamilyMineResponse
import me.nettrash.familyconnect.data.net.dto.FamilyResponse
import me.nettrash.familyconnect.data.net.dto.AssistantReportResponse
import me.nettrash.familyconnect.data.net.dto.ReportResponse
import me.nettrash.familyconnect.data.net.dto.ReportsResponse
import me.nettrash.familyconnect.data.net.dto.FamilyStatsDto
import me.nettrash.familyconnect.data.net.dto.JoinRequestsResponse
import me.nettrash.familyconnect.data.net.dto.JoinResponse
import me.nettrash.familyconnect.data.net.dto.InvitationsResponse
import me.nettrash.familyconnect.data.net.dto.InvitationResponse
import me.nettrash.familyconnect.data.net.dto.MemberBirthdayResponse
import me.nettrash.familyconnect.data.net.dto.MemberDto
import me.nettrash.familyconnect.data.net.dto.MeResponse
import me.nettrash.familyconnect.data.net.dto.MessageDto
import me.nettrash.familyconnect.data.net.dto.MessageReactionStateDto
import me.nettrash.familyconnect.data.net.dto.MessageResponse
import me.nettrash.familyconnect.data.net.dto.IceServersResponse
import me.nettrash.familyconnect.data.net.dto.MessagesResponse
import me.nettrash.familyconnect.data.net.BoardApi
import me.nettrash.familyconnect.data.net.PackApi
import me.nettrash.familyconnect.data.net.dto.PackChangesResponse
import me.nettrash.familyconnect.data.net.dto.PackItemDto
import me.nettrash.familyconnect.data.net.dto.PackItemResponse
import me.nettrash.familyconnect.data.net.dto.PackResponse
import me.nettrash.familyconnect.data.net.dto.BoardChangesResponse
import me.nettrash.familyconnect.data.net.dto.BoardResponse
import me.nettrash.familyconnect.data.net.dto.CreateNoteRequest
import me.nettrash.familyconnect.data.net.dto.NoteDto
import me.nettrash.familyconnect.data.net.dto.RsvpDto
import me.nettrash.familyconnect.data.net.dto.NoteResponse
import me.nettrash.familyconnect.data.net.dto.PatchNoteRequest
import me.nettrash.familyconnect.data.net.dto.ReactionDto
import me.nettrash.familyconnect.data.net.dto.ReactionsCatchUpResponse
import me.nettrash.familyconnect.data.net.dto.ReplyToDto
import me.nettrash.familyconnect.data.net.dto.RotateInviteCodeResponse
import me.nettrash.familyconnect.data.net.dto.UserDto
import me.nettrash.familyconnect.data.net.ws.ChatSocket
import kotlinx.coroutines.CoroutineScope
import me.nettrash.familyconnect.data.db.ChatDao
import me.nettrash.familyconnect.data.db.MessageDao
import me.nettrash.familyconnect.data.push.UnreadNotifications
import me.nettrash.familyconnect.data.repo.ChatRepository
import me.nettrash.familyconnect.data.repo.PosterCache
import org.robolectric.RuntimeEnvironment
import me.nettrash.familyconnect.data.net.ws.ClientFrame
import me.nettrash.familyconnect.data.net.ws.ServerFrame
import me.nettrash.familyconnect.data.net.ws.SocketState
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.settings.SettingsRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.data.settings.TokenStore
import java.io.File
import java.util.Collections

class FakeTokenStore(initial: String? = null) : TokenStore {
    var token: String? = initial
        private set

    override fun load(): String? = token

    override fun save(token: String) {
        this.token = token
    }

    override fun clear() {
        token = null
    }
}

class FakeSettingsRepository(initial: SettingsState = SettingsState()) : SettingsRepository {
    private val _state = MutableStateFlow(initial)
    override val state: Flow<SettingsState> = _state
    override val reactionRecents = kotlinx.coroutines.flow.flowOf(
        me.nettrash.familyconnect.data.settings.ReactionRecents(),
    )

    override suspend fun recordRecentReaction(
        scope: me.nettrash.familyconnect.data.settings.ReactionRecents.Scope,
        emoji: String,
    ) = Unit

    override val reactionUsage = kotlinx.coroutines.flow.flowOf(
        emptyList<me.nettrash.familyconnect.data.settings.ReactionUse>(),
    )

    override suspend fun recordReactionUse(
        scope: me.nettrash.familyconnect.data.settings.ReactionRecents.Scope,
        emoji: String,
    ) = Unit

    val current: SettingsState get() = _state.value

    override suspend fun setServerUrl(url: String) {
        _state.value = _state.value.copy(serverUrl = url)
    }

    override suspend fun setFamilyStatus(status: FamilyStatus) {
        _state.value = _state.value.copy(familyStatus = status)
    }

    /** Every write, in order — so a test can prove the EMPTY set was sent. */
    val blockedWrites = mutableListOf<Set<Long>>()

    override suspend fun setMaxFamilyMembers(limit: Int?) {
        _state.value = _state.value.copy(maxFamilyMembers = limit)
    }

    override suspend fun setSupportContact(contact: String?) {
        _state.value = _state.value.copy(supportContact = contact)
    }

    override suspend fun updateParkedRecordings(
        transform: (List<me.nettrash.familyconnect.data.repo.ParkedRecording>) ->
        List<me.nettrash.familyconnect.data.repo.ParkedRecording>,
    ) {
        _state.value = _state.value.copy(parkedRecordings = transform(_state.value.parkedRecordings))
    }

    override suspend fun setRoundPreviewTaught() {
        _state.value = _state.value.copy(roundPreviewTaught = true)
    }

    override suspend fun setBlockedUserIds(ids: Collection<Long>) {
        val next = ids.toSet()
        blockedWrites += next
        _state.value = _state.value.copy(blockedUserIds = next)
    }

    override suspend fun setProfile(
        userId: Long,
        username: String,
        displayName: String,
        avatarVersion: Long,
    ) {
        _state.value = _state.value.copy(
            myUserId = userId,
            myUsername = username,
            myDisplayName = displayName,
            myAvatarVersion = avatarVersion,
        )
    }

    override suspend fun setMyAvatarVersion(version: Long) {
        _state.value = _state.value.copy(myAvatarVersion = version)
    }

    override suspend fun setFamilyName(name: String?) {
        _state.value = _state.value.copy(familyName = name)
    }

    override suspend fun setPushToken(token: String?) {
        _state.value = _state.value.copy(pushToken = token)
    }

    override suspend fun setPushDeviceId(deviceId: Long?) {
        _state.value = _state.value.copy(pushDeviceId = deviceId)
    }

    override suspend fun setPushLanguage(language: String?) {
        _state.value = _state.value.copy(pushLanguage = language)
    }

    override suspend fun setLinkPreviewsEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(linkPreviewsEnabled = enabled)
    }

    override suspend fun setBoardCursor(familyId: Long, seq: Long) {
        _state.value = _state.value.copy(boardCursors = _state.value.boardCursors + (familyId to seq))
    }

    override suspend fun setFamilies(
        families: List<me.nettrash.familyconnect.data.net.dto.FamilyDto>,
        pendingJoinRequests: List<me.nettrash.familyconnect.data.net.dto.PendingJoinRequestDto>,
        invitations: List<me.nettrash.familyconnect.data.net.dto.InvitationDto>,
        memberFamiliesEnabled: Boolean,
        maxFamiliesPerAccount: Int,
        multiFamilyServer: Boolean,
    ) {
        _state.value = _state.value.copy(
            families = families,
            pendingJoinRequests = pendingJoinRequests,
            invitations = invitations,
            memberFamiliesEnabled = memberFamiliesEnabled,
            maxFamiliesPerAccount = maxFamiliesPerAccount,
            multiFamilyServer = multiFamilyServer,
        )
    }

    override suspend fun setCurrentFamilyId(familyId: Long?) {
        _state.value = _state.value.copy(currentFamilyId = familyId)
    }

    override suspend fun setInvitations(invitations: List<me.nettrash.familyconnect.data.net.dto.InvitationDto>) {
        _state.value = _state.value.copy(invitations = invitations)
    }

    /** Every family forgotten, in order. */
    val forgottenFamilies = mutableListOf<Long>()

    override suspend fun forgetFamily(familyId: Long) {
        forgottenFamilies += familyId
        val s = _state.value
        _state.value = s.copy(
            families = s.families.filter { it.id != familyId },
            boardCursors = s.boardCursors - familyId,
            packCursors = s.packCursors - familyId,
            boardSeenNoteIds = s.boardSeenNoteIds - familyId,
            boardSeenContentSeqs = s.boardSeenContentSeqs - familyId,
        )
    }

    /** Every claim, in order — the fake holds no single values from before to move. */
    val legacyClaims = mutableListOf<Long>()

    override suspend fun claimLegacyFamilyState(homeFamilyId: Long) {
        legacyClaims += homeFamilyId
    }

    override suspend fun setBoardSeenNoteId(familyId: Long, noteId: Long) {
        // Never backwards, matching the real store.
        if (noteId > (_state.value.boardSeenNoteIds[familyId] ?: 0L)) {
            _state.value = _state.value.copy(boardSeenNoteIds = _state.value.boardSeenNoteIds + (familyId to noteId))
        }
    }

    override suspend fun setBoardSeenContentSeq(familyId: Long, seq: Long) {
        if (seq > (_state.value.boardSeenContentSeqs[familyId] ?: 0L)) {
            _state.value = _state.value.copy(
                boardSeenContentSeqs = _state.value.boardSeenContentSeqs + (familyId to seq),
            )
        }
    }

    override suspend fun setPackCursor(familyId: Long, seq: Long) {
        _state.value = _state.value.copy(packCursors = _state.value.packCursors + (familyId to seq))
    }

    override suspend fun setPackLimits(maxItems: Int?, maxItemBytes: Long?) {
        _state.value = _state.value.copy(
            packMaxItems = maxItems ?: 0,
            packMaxItemBytes = maxItemBytes ?: 0L,
        )
    }

    override suspend fun setRoundVideoLimits(maxMs: Long?, maxBytes: Long?) {
        val limits = me.nettrash.familyconnect.data.repo.RoundVideoLimits.of(maxMs, maxBytes)
        _state.value = _state.value.copy(
            roundVideoMaxMs = limits?.maxMs ?: 0L,
            roundVideoMaxBytes = limits?.maxBytes ?: 0L,
        )
    }

    override suspend fun setPackRecents(itemIds: List<Long>) {
        _state.value = _state.value.copy(packRecents = itemIds)
    }

    override suspend fun setMapPreviewsEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(mapPreviewsEnabled = enabled)
    }

    override suspend fun setAssistant(
        userId: Long?,
        displayName: String?,
        vision: Boolean,
        images: Boolean,
        processor: String?,
        transcribe: Boolean,
        transcribeMaxBytes: Long?,
        lookups: List<String>?,
        facts: Boolean,
    ) {
        _state.value = _state.value.copy(
            assistantFacts = userId != null && facts,
            assistantLookups = if (userId != null) {
                lookups.orEmpty().map { it.trim() }.filter { it.isNotEmpty() }
            } else {
                emptyList()
            },
            assistantUserId = userId,
            assistantName = displayName,
            // Cleared with the assistant, like the real one: an absent
            // assistant has no capabilities to remember.
            assistantVision = userId != null && vision,
            assistantImages = userId != null && images,
            assistantProcessor = if (userId != null) processor?.ifBlank { null } else null,
            assistantTranscribe = userId != null && transcribe,
            assistantTranscribeMaxBytes = if (userId != null && transcribe) {
                transcribeMaxBytes ?: AssistantDto.DEFAULT_TRANSCRIBE_MAX_BYTES
            } else {
                0L
            },
        )
    }

    override suspend fun setAssistantConsentAt(at: String?) {
        _state.value = _state.value.copy(assistantConsentAt = at?.ifBlank { null })
    }

    override suspend fun setAssistantLookupConsentAt(at: String?) {
        _state.value = _state.value.copy(assistantLookupConsentAt = at?.ifBlank { null })
    }

    override suspend fun setFamilyAiVision(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiVision = enabled)
    }

    override suspend fun setFamilyAiHistory(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiHistory = enabled)
    }

    override suspend fun setFamilyAiHistoryPhotos(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiHistoryPhotos = enabled)
    }

    override suspend fun setFamilyAiGreeting(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiGreeting = enabled)
    }

    override suspend fun setFamilyAiTranscripts(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiTranscripts = enabled)
    }

    override suspend fun setFamilyAiLookups(enabled: Boolean) {
        _state.value = _state.value.copy(familyAiLookups = enabled)
    }

    override suspend fun setFamilyAiFacts(enabled: Boolean, editors: String) {
        _state.value = _state.value.copy(familyAiFacts = enabled, familyAiFactsEditors = editors)
    }

    override suspend fun setGreetingsEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(greetingsEnabled = enabled)
    }

    override suspend fun setCallsEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(callsEnabled = enabled)
    }

    override suspend fun setVideoCallsEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(videoCallsEnabled = enabled)
    }

    override suspend fun setFamilyRegistrationEnabled(enabled: Boolean) {
        _state.value = _state.value.copy(familyRegistrationEnabled = enabled)
    }

    override suspend fun setFamilylessAccountTtlDays(days: Int) {
        _state.value = _state.value.copy(familylessAccountTtlDays = days)
    }

    override suspend fun setSubscriptions(enabled: Boolean, active: Boolean) {
        _state.value = _state.value.copy(subscriptionsEnabled = enabled, subscriptionActive = active)
    }

    override suspend fun resetKeepingServerUrl() {
        // Mirrors production: server URL AND the device-scoped FCM token
        // survive; the account-scoped device id does not.
        _state.value = SettingsState(
            serverUrl = _state.value.serverUrl,
            pushToken = _state.value.pushToken,
        )
    }
}

class RecordingWiper : LocalDataWiper {
    var wipeCount = 0
        private set

    override suspend fun wipeAll() {
        wipeCount += 1
    }
}

class FakeChatSocket : ChatSocket {
    private val _frames = MutableSharedFlow<ServerFrame>(
        extraBufferCapacity = 64,
        onBufferOverflow = BufferOverflow.DROP_OLDEST,
    )
    override val frames: SharedFlow<ServerFrame> = _frames

    private val _state = MutableStateFlow(SocketState.Disconnected)
    override val state: StateFlow<SocketState> = _state

    private val _sessionExpired = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    override val sessionExpired: SharedFlow<Unit> = _sessionExpired

    /** What a 4401 close (or a 401 upgrade) looks like to a collector. */
    fun expireSession() {
        _sessionExpired.tryEmit(Unit)
        _state.value = SocketState.Disconnected
    }

    val sent = mutableListOf<ClientFrame>()

    /** When false, trySend reports failure even while Open. */
    var sendSucceeds = true

    override var connectionSerial: Long = 0L
        private set

    override fun connect(wsUrl: String, token: String) {
        if (_state.value != SocketState.Open) connectionSerial += 1
        _state.value = SocketState.Open
    }

    override fun close(code: Int, reason: String) {
        _state.value = SocketState.Disconnected
    }

    override fun trySend(frame: ClientFrame): Boolean {
        if (_state.value != SocketState.Open || !sendSucceeds) return false
        sent += frame
        return true
    }

    fun setOpen(open: Boolean) {
        // A new connection each time it opens, as the real socket counts.
        if (open && _state.value != SocketState.Open) connectionSerial += 1
        _state.value = if (open) SocketState.Open else SocketState.Disconnected
    }

    fun emit(frame: ServerFrame) {
        check(_frames.tryEmit(frame)) { "frame buffer full" }
    }
}

class FakeConnectivityObserver(online: Boolean = true) : ConnectivityObserver {
    override val isOnline = MutableStateFlow(online)
    override val onAvailable = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
}

/** Scripted AuthApi — assign the result fields per test. */
class FakeAuthApi : AuthApi {
    var registerResult: ApiResult<AuthResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var loginResult: ApiResult<AuthResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var meResult: ApiResult<MeResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var probeResult: ApiResult<MeResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var deviceResult: ApiResult<DeviceResponse> = ApiResult.Ok(DeviceResponse(deviceId = 1))
    var deleteDeviceResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    var registerCalls = 0
    var loginCalls = 0
    var meCalls = 0
    var deviceCalls = 0
    var logoutCalls = 0

    /** Every push_token handed to POST /devices, in call order. */
    val deviceRegistrations = mutableListOf<String?>()
    /** The `language` each POST /devices carried, in order (#82). */
    val deviceLanguages = mutableListOf<String?>()

    /** Every id handed to DELETE /devices/{id}, in call order. */
    val deletedDeviceIds = mutableListOf<Long>()

    override suspend fun register(
        username: String,
        displayName: String,
        password: String,
    ): ApiResult<AuthResponse> {
        registerCalls += 1
        return registerResult
    }

    override suspend fun login(username: String, password: String): ApiResult<AuthResponse> {
        loginCalls += 1
        return loginResult
    }

    /** Every password handed to POST /me/delete, in call order. */
    val accountDeletions = mutableListOf<String>()
    var deleteAccountResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    /** Every answer handed to POST /me/assistant-consent, in call order. */
    val assistantConsentAnswers = mutableListOf<Boolean>()
    var assistantConsentResult: ApiResult<AssistantConsentResponse> =
        ApiResult.Ok(AssistantConsentResponse(assistantConsentAt = "2026-09-19T19:34:43Z"))

    override suspend fun setAssistantConsent(
        granted: Boolean,
    ): ApiResult<AssistantConsentResponse> {
        assistantConsentAnswers += granted
        consentCalls += "assistant:$granted"
        return assistantConsentResult
    }

    /** Every answer handed to POST /me/assistant-lookup-consent, in call order. */
    val lookupConsentAnswers = mutableListOf<Boolean>()

    /** Both consent endpoints, interleaved in call order — "assistant:true", "lookups:true". */
    val consentCalls = mutableListOf<String>()
    var lookupConsentResult: ApiResult<AssistantLookupConsentResponse> =
        ApiResult.Ok(AssistantLookupConsentResponse(assistantLookupConsentAt = "2026-10-03T09:00:00Z"))

    override suspend fun setAssistantLookupConsent(
        granted: Boolean,
    ): ApiResult<AssistantLookupConsentResponse> {
        lookupConsentAnswers += granted
        consentCalls += "lookups:$granted"
        return lookupConsentResult
    }

    override suspend fun deleteAccount(password: String): ApiResult<Unit> {
        accountDeletions += password
        return deleteAccountResult
    }

    /** Every password change this fake saw: (current, new). */
    val passwordChanges = mutableListOf<Pair<String, String>>()
    var changePasswordHandler: (String, String) -> ApiResult<Unit> = { _, _ -> ApiResult.Ok(Unit) }

    override suspend fun changePassword(current: String, new: String): ApiResult<Unit> {
        passwordChanges += current to new
        return changePasswordHandler(current, new)
    }

    /** Every birthday PUT this fake saw: (month, day). */
    val birthdaysSet = mutableListOf<Pair<Int, Int>>()
    var birthdaysCleared = 0

    /** Whose user the PUT answers with — the roster mirror keys off it. */
    var birthdayUserId = 7L
    var setBirthdayHandler: (Int, Int) -> ApiResult<BirthdayResponse>? = { _, _ -> null }

    override suspend fun setMyBirthday(month: Int, day: Int): ApiResult<BirthdayResponse> {
        birthdaysSet += month to day
        return setBirthdayHandler(month, day) ?: ApiResult.Ok(
            BirthdayResponse(
                userDto(birthdayUserId).copy(birthday = BirthdayDto(month = month, day = day)),
            ),
        )
    }

    override suspend fun clearMyBirthday(): ApiResult<Unit> {
        birthdaysCleared += 1
        return ApiResult.Ok(Unit)
    }

    override suspend fun logout(): ApiResult<Unit> {
        logoutCalls += 1
        return ApiResult.Ok(Unit)
    }

    override suspend fun me(): ApiResult<MeResponse> {
        meCalls += 1
        return meResult
    }

    override suspend fun probe(candidateServerUrl: String): ApiResult<MeResponse> = probeResult

    override suspend fun registerDevice(pushToken: String?, language: String?): ApiResult<DeviceResponse> {
        deviceCalls += 1
        deviceRegistrations += pushToken
        deviceLanguages += language
        return deviceResult
    }

    override suspend fun deleteDevice(deviceId: Long): ApiResult<Unit> {
        deletedDeviceIds += deviceId
        return deleteDeviceResult
    }
}

/** Scripted ChatApi. `postMessageHandler` lets tests vary per call. */
class FakeChatApi : ChatApi {
    var chatsResult: ApiResult<ChatsResponse> = ApiResult.Ok(ChatsResponse(emptyList()))
    var createDirectResult: ApiResult<ChatResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    // Suspend-typed, like the reaction handlers below: a test needs to be
    // able to write to the store from inside a page, which is what a live
    // `message` frame landing mid-catch-up does.
    var messagesHandler: suspend (chatId: Long, beforeId: Long?, afterId: Long?, limit: Int) -> ApiResult<MessagesResponse> =
        { _, _, _, _ -> ApiResult.Ok(MessagesResponse(emptyList())) }
    var postMessageHandler: (chatId: Long, clientMsgId: String, body: String) -> ApiResult<MessageResponse> =
        { _, _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }

    // Suspend-typed so a test can park the REST call on a gate and
    // observe the optimistic state mid-flight.
    var putReactionHandler: suspend (chatId: Long, messageId: Long, emoji: String) -> ApiResult<MessageReactionStateDto> =
        { _, _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }
    var deleteReactionHandler: suspend (chatId: Long, messageId: Long) -> ApiResult<MessageReactionStateDto> =
        { _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }
    var reactionsHandler: (chatId: Long, afterSeq: Long, limit: Int) -> ApiResult<ReactionsCatchUpResponse> =
        { _, _, _ -> ApiResult.Ok(ReactionsCatchUpResponse(emptyList())) }

    // Suspend-typed like the reaction handlers above, so a test can park
    // a vote on a gate and look at the optimistic state mid-flight.
    var putVoteHandler: suspend (chatId: Long, messageId: Long, optionId: Long) -> ApiResult<MessagePollStateDto> =
        { _, _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }
    var deleteVoteHandler: suspend (chatId: Long, messageId: Long) -> ApiResult<MessagePollStateDto> =
        { _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }
    var closePollHandler: suspend (chatId: Long, messageId: Long) -> ApiResult<MessagePollStateDto> =
        { _, _ -> ApiResult.NetworkError(IllegalStateException("unscripted")) }
    var pollsHandler: (chatId: Long, afterSeq: Long, limit: Int) -> ApiResult<PollsCatchUpResponse> =
        { _, _, _ -> ApiResult.Ok(PollsCatchUpResponse(emptyList())) }

    val putVotes = mutableListOf<Triple<Long, Long, Long>>()
    val deletedVotes = mutableListOf<Pair<Long, Long>>()
    val closedPolls = mutableListOf<Pair<Long, Long>>()
    var pollsCalls = 0

    val postedMessages = mutableListOf<Triple<Long, String, String>>()
    val postedReads = mutableListOf<Pair<Long, Long>>()
    val putReactions = mutableListOf<Triple<Long, Long, String>>()
    val deletedReactions = mutableListOf<Pair<Long, Long>>()
    var messagesCalls = 0
    var reactionsCalls = 0

    /**
     * Parks `GET /chats` until a test releases it, so what lands DURING
     * the await can be observed (a live message racing a chat-list
     * refresh). Null — the default — answers immediately.
     */
    var chatsGate: CompletableDeferred<Unit>? = null

    override suspend fun chats(): ApiResult<ChatsResponse> {
        chatsGate?.await()
        return chatsResult
    }

    override suspend fun createDirect(userId: Long): ApiResult<ChatResponse> = createDirectResult

    override suspend fun messages(
        chatId: Long,
        beforeId: Long?,
        afterId: Long?,
        limit: Int,
    ): ApiResult<MessagesResponse> {
        messagesCalls += 1
        return messagesHandler(chatId, beforeId, afterId, limit)
    }

    /** Every reply target a REST send carried, in order. */
    val postedReplyTargets = mutableListOf<Long?>()

    /** Every attachment-id ARRAY a REST send carried, in order (null = none). */
    val postedAttachmentIds = mutableListOf<List<Long>?>()

    /** Every poll a REST send carried, in order (null for an ordinary message). */
    val postedPolls = mutableListOf<NewPollDto?>()

    /** Every mention list a REST send carried, in order (null = names nobody). */
    val postedMentions = mutableListOf<List<MentionDto>?>()

    /** Every `sticker` flag a REST send carried, in order (null = an ordinary message). */
    val postedStickerFlags = mutableListOf<Boolean?>()

    /** Every send's `round` flag, in order — null when the key was omitted (#79). */
    val postedRoundFlags = mutableListOf<Boolean?>()

    /** Every send's `animation` flag, in order — null when the key was omitted (#96). */
    val postedAnimationFlags = mutableListOf<Boolean?>()

    override suspend fun postMessage(
        chatId: Long,
        clientMsgId: String,
        body: String,
        replyToMessageId: Long?,
        attachmentIds: List<Long>?,
        poll: NewPollDto?,
        mentions: List<MentionDto>?,
        sticker: Boolean?,
        round: Boolean?,
        animation: Boolean?,
    ): ApiResult<MessageResponse> {
        postedStickerFlags += sticker
        postedRoundFlags += round
        postedAnimationFlags += animation
        postedMessages += Triple(chatId, clientMsgId, body)
        postedReplyTargets += replyToMessageId
        postedAttachmentIds += attachmentIds
        postedPolls += poll
        postedMentions += mentions
        return postMessageHandler(chatId, clientMsgId, body)
    }

    /** Scriptable: a read that the server never took must not advance the marker. */
    var postReadResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    override suspend fun postRead(chatId: Long, lastReadMessageId: Long): ApiResult<Unit> {
        postedReads += chatId to lastReadMessageId
        return postReadResult
    }

    /** Every (messageId, body) an edit was attempted with, in order. */
    val edits = mutableListOf<Pair<Long, String>>()
    var editHandler: (Long, String) -> ApiResult<MessageResponse> = { id, body ->
        ApiResult.Ok(MessageResponse(messageDto(id = id, body = body, editSeq = 1)))
    }

    override suspend fun editMessage(
        chatId: Long,
        messageId: Long,
        body: String,
    ): ApiResult<MessageResponse> {
        edits += messageId to body
        return editHandler(messageId, body)
    }

    /** Pages the edit catch-up will serve, oldest first. */
    var editPages: MutableList<List<MessageDto>> = mutableListOf()

    override suspend fun getEdits(
        chatId: Long,
        afterSeq: Long,
        limit: Int,
    ): ApiResult<MessagesResponse> =
        ApiResult.Ok(MessagesResponse(if (editPages.isEmpty()) emptyList() else editPages.removeAt(0)))

    override suspend fun putReaction(
        chatId: Long,
        messageId: Long,
        emoji: String,
    ): ApiResult<MessageReactionStateDto> {
        putReactions += Triple(chatId, messageId, emoji)
        return putReactionHandler(chatId, messageId, emoji)
    }

    override suspend fun deleteReaction(
        chatId: Long,
        messageId: Long,
    ): ApiResult<MessageReactionStateDto> {
        deletedReactions += chatId to messageId
        return deleteReactionHandler(chatId, messageId)
    }

    override suspend fun getReactions(
        chatId: Long,
        afterSeq: Long,
        limit: Int,
    ): ApiResult<ReactionsCatchUpResponse> {
        reactionsCalls += 1
        return reactionsHandler(chatId, afterSeq, limit)
    }

    override suspend fun putVote(
        chatId: Long,
        messageId: Long,
        optionId: Long,
    ): ApiResult<MessagePollStateDto> {
        putVotes += Triple(chatId, messageId, optionId)
        return putVoteHandler(chatId, messageId, optionId)
    }

    override suspend fun deleteVote(
        chatId: Long,
        messageId: Long,
    ): ApiResult<MessagePollStateDto> {
        deletedVotes += chatId to messageId
        return deleteVoteHandler(chatId, messageId)
    }

    override suspend fun closePoll(
        chatId: Long,
        messageId: Long,
    ): ApiResult<MessagePollStateDto> {
        closedPolls += chatId to messageId
        return closePollHandler(chatId, messageId)
    }

    /** What `GET /calls/ice` answers; counted so a test can prove it is asked per call. */
    var iceServersResult: ApiResult<IceServersResponse> = ApiResult.Ok(IceServersResponse())
    var iceServersCalls = 0

    override suspend fun iceServers(): ApiResult<IceServersResponse> {
        iceServersCalls += 1
        return iceServersResult
    }

    override suspend fun getPolls(
        chatId: Long,
        afterSeq: Long,
        limit: Int,
    ): ApiResult<PollsCatchUpResponse> {
        pollsCalls += 1
        return pollsHandler(chatId, afterSeq, limit)
    }

    /** What `GET /chats/{id}/polls/open` answers; the open-polls screen's read. */
    var openPollsResult: ApiResult<MessagesResponse> = ApiResult.Ok(MessagesResponse(emptyList()))

    /** Every open-polls read, in order, so a test can assert it re-reads. */
    val openPollsCalls = mutableListOf<Long>()

    override suspend fun getOpenPolls(chatId: Long, limit: Int): ApiResult<MessagesResponse> {
        openPollsCalls += chatId
        return openPollsResult
    }

    /** What `GET /chats/{id}/messages/{mid}/thread` answers, per (messageId, afterId, limit). */
    var threadHandler: (messageId: Long, afterId: Long?, limit: Int) -> ApiResult<MessagesResponse> =
        { _, _, _ -> ApiResult.Ok(MessagesResponse(emptyList())) }

    /** Every thread read, in order: (messageId, afterId). */
    val threadCalls = mutableListOf<Pair<Long, Long?>>()

    override suspend fun getThread(
        chatId: Long,
        messageId: Long,
        afterId: Long?,
        limit: Int,
    ): ApiResult<MessagesResponse> {
        threadCalls += messageId to afterId
        return threadHandler(messageId, afterId, limit)
    }
}

class FakeFamilyApi : FamilyApi {
    var mineResult: ApiResult<FamilyMineResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var createResult: ApiResult<FamilyResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var joinResult: ApiResult<JoinResponse> = ApiResult.NetworkError(IllegalStateException("unscripted"))
    var joinRequestsResult: ApiResult<JoinRequestsResponse> = ApiResult.Ok(JoinRequestsResponse(emptyList()))

    override suspend fun create(name: String): ApiResult<FamilyResponse> = createResult
    override suspend fun join(inviteCode: String): ApiResult<JoinResponse> = joinResult
    /** Runs while `GET /families/mine` is "in flight" — for what happens meanwhile. */
    var onMine: (() -> Unit)? = null

    /** Per family: what `GET /families/{id}` answers; anything unscripted answers [mineResult]. */
    val familyResults = mutableMapOf<Long?, ApiResult<FamilyMineResponse>>()

    /** Every family read, in order — null is the home family's `mine`. */
    val familiesRead = mutableListOf<Long?>()

    /** Every family-level call: (method, the family its path named). */
    val familyCalls = mutableListOf<Pair<String, Long?>>()

    override suspend fun family(familyId: Long?): ApiResult<FamilyMineResponse> {
        familiesRead += familyId
        onMine?.invoke()
        return familyResults[familyId] ?: mineResult
    }

    var statsResult: ApiResult<FamilyStatsDto> =
        ApiResult.NetworkError(IllegalStateException("unscripted"))

    /** How many times the statistics were fetched — they are never cached. */
    var statsCalls = 0

    override suspend fun stats(familyId: Long?): ApiResult<FamilyStatsDto> {
        statsCalls += 1
        familyCalls += "stats" to familyId
        return statsResult
    }
    override suspend fun rotateInviteCode(familyId: Long?): ApiResult<RotateInviteCodeResponse> =
        ApiResult.Ok(RotateInviteCodeResponse("NEWCODE1"))

    override suspend fun setJoinPolicy(familyId: Long?, policy: String): ApiResult<FamilyResponse> = createResult

    /** Every language PATCH, in order — null is the explicit clear. */
    val languagesSet = mutableListOf<String?>()

    /** Every ai_history PATCH, in order. */
    val aiHistorySet = mutableListOf<Boolean>()

    /** Every ai_vision PATCH, in order. */
    val aiVisionSet = mutableListOf<Boolean>()

    override suspend fun setLanguage(familyId: Long?, tag: String?): ApiResult<FamilyResponse> {
        languagesSet += tag
        familyCalls += "setLanguage" to familyId
        return createResult
    }

    override suspend fun setAiHistory(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiHistorySet += enabled
        return createResult
    }

    override suspend fun setAiVision(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiVisionSet += enabled
        return createResult
    }

    /** Every ai_history_photos PATCH, in order. */
    val aiHistoryPhotosSet = mutableListOf<Boolean>()

    override suspend fun setAiHistoryPhotos(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiHistoryPhotosSet += enabled
        return createResult
    }

    /** Every ai_greeting PATCH, in order. */
    val aiGreetingSet = mutableListOf<Boolean>()

    override suspend fun setAiGreeting(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiGreetingSet += enabled
        return createResult
    }

    /** Every ai_faces PATCH, in order. */
    val aiFacesSet = mutableListOf<Boolean>()

    override suspend fun setAiFaces(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiFacesSet += enabled
        return createResult
    }

    /** Every ai_transcripts PATCH, in order. */
    val aiTranscriptsSet = mutableListOf<Boolean>()

    override suspend fun setAiTranscripts(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiTranscriptsSet += enabled
        return createResult
    }

    /** Every ai_lookups PATCH, in order. */
    val aiLookupsSet = mutableListOf<Boolean>()

    override suspend fun setAiLookups(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiLookupsSet += enabled
        return createResult
    }

    /** Every greeting_places PATCH, in order. */
    val greetingPlacesSet = mutableListOf<List<String>>()

    override suspend fun setGreetingPlaces(familyId: Long?, places: List<String>): ApiResult<FamilyResponse> {
        greetingPlacesSet += places
        return createResult
    }

    /** Every ai_instructions PATCH, in order. */
    val aiInstructionsSet = mutableListOf<String>()

    override suspend fun setAiInstructions(familyId: Long?, text: String): ApiResult<FamilyResponse> {
        aiInstructionsSet += text
        familyCalls += "setAiInstructions" to familyId
        return createResult
    }

    /** Every ai_facts PATCH, in order. */
    val aiFactsSet = mutableListOf<Boolean>()

    override suspend fun setAiFacts(familyId: Long?, enabled: Boolean): ApiResult<FamilyResponse> {
        aiFactsSet += enabled
        return createResult
    }

    /** Every ai_facts_editors PATCH, in order. */
    val aiFactsEditorsSet = mutableListOf<String>()

    override suspend fun setAiFactsEditors(familyId: Long?, editors: String): ApiResult<FamilyResponse> {
        aiFactsEditorsSet += editors
        return createResult
    }

    /** What `GET …/assistant/facts` answers. */
    var factsResult: ApiResult<AssistantFactsResponse> = ApiResult.Ok(AssistantFactsResponse(emptyList()))

    /** How many times the facts were read — they are never cached. */
    var factsReads = 0

    override suspend fun assistantFacts(familyId: Long?): ApiResult<AssistantFactsResponse> {
        factsReads += 1
        familyCalls += "assistantFacts" to familyId
        return factsResult
    }

    /** Every text `POST …/assistant/facts` was sent, in order. */
    val factsAdded = mutableListOf<String>()

    /** What adding answers; scripted per call from the front, then [addFactResult]. */
    val addFactResults = ArrayDeque<ApiResult<AssistantFactResponse>>()
    var addFactResult: ApiResult<AssistantFactResponse> =
        ApiResult.NetworkError(IllegalStateException("unscripted addAssistantFact"))

    override suspend fun addAssistantFact(familyId: Long?, text: String): ApiResult<AssistantFactResponse> {
        factsAdded += text
        familyCalls += "addAssistantFact" to familyId
        return addFactResults.removeFirstOrNull() ?: addFactResult
    }

    /** Every fact id removed one at a time, in order. */
    val factsRemoved = mutableListOf<Long>()
    var removeFactResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    override suspend fun removeAssistantFact(familyId: Long?, factId: Long): ApiResult<Unit> {
        factsRemoved += factId
        return removeFactResult
    }

    /** How many times every fact was removed at once. */
    var removeAllFactsCalls = 0
    var removeAllFactsResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    override suspend fun removeAllAssistantFacts(familyId: Long?): ApiResult<Unit> {
        removeAllFactsCalls += 1
        return removeAllFactsResult
    }
    override suspend fun joinRequests(familyId: Long?): ApiResult<JoinRequestsResponse> = joinRequestsResult

    var approveResult: ApiResult<ApproveResponse> =
        ApiResult.NetworkError(IllegalStateException("unscripted"))

    override suspend fun approve(familyId: Long?, requestId: Long): ApiResult<ApproveResponse> = approveResult

    override suspend fun reject(familyId: Long?, requestId: Long): ApiResult<Unit> = ApiResult.Ok(Unit)
    /** Who `leave()` reports as the successor; null = nobody inherited. */
    var leaveSuccessorId: Long? = null
    var leaveResult: ApiResult<Long?>? = null

    override suspend fun leave(familyId: Long?): ApiResult<Long?> {
        familyCalls += "leave" to familyId
        return leaveResult ?: ApiResult.Ok(leaveSuccessorId)
    }

    override suspend fun removeMember(familyId: Long?, userId: Long): ApiResult<Unit> {
        familyCalls += "removeMember" to familyId
        return ApiResult.Ok(Unit)
    }

    /** Every cap this fake was told to set, in order; null = cleared. */
    val memberCaps = mutableListOf<Int?>()
    var setMemberCapResult: ApiResult<FamilyResponse>? = null

    override suspend fun setMemberCap(familyId: Long?, cap: Int?): ApiResult<FamilyResponse> {
        memberCaps += cap
        return setMemberCapResult
            ?: ApiResult.NetworkError(IllegalStateException("unscripted setMemberCap"))
    }

    /** Every block/unblock this fake saw: (userId, blocked). */
    val blocks = mutableListOf<Pair<Long, Boolean>>()
    var blockResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    override suspend fun blockMember(userId: Long): ApiResult<Unit> {
        blocks += userId to true
        return blockResult
    }

    override suspend fun unblockMember(userId: Long): ApiResult<Unit> {
        blocks += userId to false
        return blockResult
    }

    /** Every report raised through this fake. */
    val reportsRaised = mutableListOf<Triple<Long, String, Long?>>()
    var reportResult: ApiResult<ReportResponse>? = null
    var reportsResult: ApiResult<ReportsResponse> = ApiResult.Ok(ReportsResponse(emptyList()))
    val resolvedReports = mutableListOf<Long>()

    override suspend fun report(
        familyId: Long?,
        reportedUserId: Long,
        reason: String,
        messageId: Long?,
    ): ApiResult<ReportResponse> {
        reportsRaised += Triple(reportedUserId, reason, messageId)
        return reportResult
            ?: ApiResult.NetworkError(IllegalStateException("unscripted report"))
    }

    /** What was reported about the ASSISTANT: message id, reason, note. */
    val assistantReportsRaised = mutableListOf<Triple<Long, String, String?>>()
    var assistantReportResult: ApiResult<AssistantReportResponse>? = null

    override suspend fun reportAssistant(
        messageId: Long,
        reason: String,
        note: String?,
    ): ApiResult<AssistantReportResponse> {
        assistantReportsRaised += Triple(messageId, reason, note)
        return assistantReportResult
            ?: ApiResult.NetworkError(IllegalStateException("unscripted assistant report"))
    }

    override suspend fun reports(familyId: Long?): ApiResult<ReportsResponse> = reportsResult

    override suspend fun resolveReport(familyId: Long?, reportId: Long): ApiResult<Unit> {
        resolvedReports += reportId
        return ApiResult.Ok(Unit)
    }

    /** Every reset this fake saw: (userId, newPassword). */
    val passwordResets = mutableListOf<Pair<Long, String>>()
    var resetPasswordResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    override suspend fun resetMemberPassword(
        familyId: Long?,
        userId: Long,
        newPassword: String,
    ): ApiResult<Unit> {
        passwordResets += userId to newPassword
        familyCalls += "resetMemberPassword" to familyId
        return resetPasswordResult
    }

    /** Every owner-set birthday: (userId, month, day). */
    val memberBirthdaysSet = mutableListOf<Triple<Long, Int, Int>>()
    val memberBirthdaysCleared = mutableListOf<Long>()

    /**
     * What the PUT answers with. Defaults to echoing back what was sent,
     * which is what the real server does — a test that wants to prove the
     * RESPONSE is what lands locally overrides it.
     */
    var memberBirthdayHandler: (Long, Int, Int) -> ApiResult<MemberBirthdayResponse>? =
        { _, _, _ -> null }

    override suspend fun setMemberBirthday(
        familyId: Long?,
        userId: Long,
        month: Int,
        day: Int,
    ): ApiResult<MemberBirthdayResponse> {
        memberBirthdaysSet += Triple(userId, month, day)
        return memberBirthdayHandler(userId, month, day) ?: ApiResult.Ok(
            MemberBirthdayResponse(
                memberDto(userId).copy(birthday = BirthdayDto(month = month, day = day)),
            ),
        )
    }

    override suspend fun clearMemberBirthday(familyId: Long?, userId: Long): ApiResult<Unit> {
        memberBirthdaysCleared += userId
        return ApiResult.Ok(Unit)
    }

    var inviteResult: ApiResult<InvitationResponse>? = null
    var invitationsResult: ApiResult<InvitationsResponse> = ApiResult.Ok(InvitationsResponse(emptyList()))
    var acceptResult: ApiResult<FamilyResponse> = ApiResult.NetworkError(IllegalStateException("unscripted accept"))
    var declineResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    /** Every invitation sent: (family path, user). */
    val invitesSent = mutableListOf<Pair<Long?, Long>>()
    val invitationsWithdrawn = mutableListOf<Pair<Long?, Long>>()
    val invitationsAccepted = mutableListOf<Long>()
    val invitationsDeclined = mutableListOf<Long>()

    override suspend fun invite(familyId: Long?, userId: Long): ApiResult<InvitationResponse> {
        invitesSent += familyId to userId
        return inviteResult ?: ApiResult.NetworkError(IllegalStateException("unscripted invite"))
    }

    override suspend fun invitations(familyId: Long?): ApiResult<InvitationsResponse> {
        familyCalls += "invitations" to familyId
        return invitationsResult
    }

    override suspend fun withdrawInvitation(familyId: Long?, invitationId: Long): ApiResult<Unit> {
        invitationsWithdrawn += familyId to invitationId
        return ApiResult.Ok(Unit)
    }

    override suspend fun acceptInvitation(invitationId: Long): ApiResult<FamilyResponse> {
        invitationsAccepted += invitationId
        return acceptResult
    }

    override suspend fun declineInvitation(invitationId: Long): ApiResult<Unit> {
        invitationsDeclined += invitationId
        return declineResult
    }
}

class FakeAvatarApi : AvatarApi {
    /** Every (userId, version) asked for, in order — the dedup assertions read this. */
    val fetches = mutableListOf<Pair<Long, Long>>()
    val uploads = mutableListOf<ByteArray>()
    var deletes = 0

    var uploadResult: ApiResult<AvatarResponse> = ApiResult.Ok(AvatarResponse(userDto(1).copy(avatarVersion = 1)))
    var deleteResult: ApiResult<Unit> = ApiResult.Ok(Unit)

    /** Scripted per call so a test can 404 one user and serve another. */
    var onFetch: (Long, Long) -> ApiResult<ByteArray> = { _, _ -> ApiResult.Ok(ByteArray(8)) }

    /**
     * Set to hold every fetch open until the test completes it — the way
     * to have a request still in flight when something else happens
     * (the caller is cancelled, the session ends).
     */
    var gate: CompletableDeferred<Unit>? = null

    override suspend fun upload(jpeg: ByteArray): ApiResult<AvatarResponse> {
        uploads += jpeg
        return uploadResult
    }

    override suspend fun delete(): ApiResult<Unit> {
        deletes++
        return deleteResult
    }

    override suspend fun fetch(userId: Long, version: Long): ApiResult<ByteArray> {
        fetches += userId to version
        gate?.await()
        return onFetch(userId, version)
    }
}

/** Scripted BoardApi — assign the result fields per test. */
class FakeBoardApi : BoardApi {
    var board: BoardResponse = BoardResponse(emptyList(), 0)
    /** Pages the catch-up will serve, oldest first. */
    var changePages: MutableList<List<NoteDto>> = mutableListOf()
    /** Every create, as the request the wire would carry — like [patched]. */
    val created = mutableListOf<CreateNoteRequest>()
    val patched = mutableListOf<Pair<Long, PatchNoteRequest>>()
    val deleted = mutableListOf<Long>()

    var createResult: ((NoteDto) -> ApiResult<NoteResponse>)? = null
    var nextSeq = 1L
    /** The ids this fake hands out for new task lines, as a server does. */
    var nextItemId = 100L
    /** Every tick, as (note, item, state). */
    val ticked = mutableListOf<Triple<Long, Long, Boolean>>()

    /** The family each board call's path named, in order: (call, family). */
    val familyCalls = mutableListOf<Pair<String, Long?>>()

    /** Set: every read of the wall — full or catch-up — answers this instead. */
    var readFailure: ApiResult.NetworkError? = null
    /** Set: every move or edit answers this instead. */
    var patchFailure: ApiResult<NoteResponse>? = null
    /** Set: every delete answers this instead. */
    var deleteFailure: ApiResult<Unit>? = null

    override suspend fun getBoard(familyId: Long?): ApiResult<BoardResponse> {
        familyCalls += "getBoard" to familyId
        readFailure?.let { return it }
        return ApiResult.Ok(boards[familyId] ?: board)
    }

    /** Per family: what a full read answers; anything unscripted answers [board]. */
    val boards = mutableMapOf<Long?, BoardResponse>()

    override suspend fun getBoardChanges(
        familyId: Long?,
        afterSeq: Long,
        limit: Int,
    ): ApiResult<BoardChangesResponse> =
        readFailure ?: ApiResult.Ok(
            BoardChangesResponse(if (changePages.isEmpty()) emptyList() else changePages.removeAt(0)),
        )

    override suspend fun createNote(
        familyId: Long?,
        text: String,
        color: String,
        size: String,
        font: String,
        x: Double,
        y: Double,
        attachmentId: Long?,
        startsAt: String?,
        endsAt: String?,
        place: String?,
        mentions: List<MentionDto>,
        items: List<TaskLineRequest>?,
    ): ApiResult<NoteResponse> {
        familyCalls += "createNote" to familyId
        val kind = when {
            startsAt != null -> "event"
            attachmentId != null -> "photo"
            items != null -> "tasks"
            else -> null
        }
        created += CreateNoteRequest(
            text, color, size, x, y, font,
            kind = kind,
            attachmentId = attachmentId,
            startsAt = startsAt,
            endsAt = endsAt,
            place = place,
            // Absent when nobody is named, as the wire has it: the
            // client sends names only when there are some.
            mentions = mentions.takeIf { it.isNotEmpty() },
            // An empty list IS a list, so it is not dropped here.
            items = items,
        )
        val note = noteDto(
            id = nextSeq, text = text, color = color, size = size, font = font,
            x = x, y = y, boardSeq = nextSeq,
            kind = kind,
            attachment = attachmentId?.let { FakeAttachmentApi.attachment(id = it) },
            startsAt = startsAt,
            endsAt = endsAt,
            place = place,
            rsvps = if (kind == "event") emptyList() else null,
            mentions = mentions.takeIf { it.isNotEmpty() },
            // The ids are the SERVER's, which this fake plays too.
            items = items?.map { line ->
                TaskItemDto(id = line.id ?: (nextItemId++), text = line.text)
            },
        )
        nextSeq++
        return createResult?.invoke(note) ?: ApiResult.Ok(NoteResponse(note))
    }

    override suspend fun patchNote(
        familyId: Long?,
        id: Long,
        text: String?,
        color: String?,
        size: String?,
        font: String?,
        x: Double?,
        y: Double?,
        mentions: List<MentionDto>?,
        items: List<TaskLineRequest>?,
    ): ApiResult<NoteResponse> {
        patched += id to PatchNoteRequest(
            text, color, size, x, y, font, mentions = mentions, items = items,
        )
        patchFailure?.let { return it }
        val note = noteDto(
            id = id,
            text = text ?: "note $id",
            color = color ?: "yellow",
            size = size ?: "medium",
            x = x ?: 0.0,
            y = y ?: 0.0,
            boardSeq = nextSeq++,
            mentions = mentions,
            items = items?.map { line ->
                TaskItemDto(id = line.id ?: (nextItemId++), text = line.text)
            },
        )
        return ApiResult.Ok(NoteResponse(note))
    }

    /** Every answer this fake was asked to record, in order (null = retract). */
    val answers = mutableListOf<Pair<Long, String?>>()

    override suspend fun answerNote(familyId: Long?, id: Long, answer: String?): ApiResult<NoteResponse> {
        answers += id to answer
        nextSeq++
        return ApiResult.Ok(
            NoteResponse(
                noteDto(
                    id = id, boardSeq = nextSeq, kind = "event",
                    startsAt = "2026-12-24T17:00:00Z",
                    rsvps = answer?.let { listOf(RsvpDto(userId = 7, answer = it)) } ?: emptyList(),
                ),
            ),
        )
    }

    /** Every backdrop asked for, and the picture this fake draws. */
    val backdrops = mutableListOf<Long>()

    /** What the server answers instead of a picture, when set — a refusal, a 500. */
    var backdropFailure: ApiResult<NoteResponse>? = null

    override suspend fun drawBackdrop(familyId: Long?, noteId: Long): ApiResult<NoteResponse> {
        backdrops += noteId
        backdropFailure?.let { return it }
        return ApiResult.Ok(
            NoteResponse(
                noteDto(
                    id = noteId,
                    boardSeq = nextSeq++,
                    kind = "event",
                    startsAt = "2026-12-24T16:00:00Z",
                    attachment = FakeAttachmentApi.attachment(id = 900 + noteId),
                ),
            ),
        )
    }

    override suspend fun tickTask(
        familyId: Long?,
        noteId: Long,
        itemId: Long,
        done: Boolean,
    ): ApiResult<NoteResponse> {
        ticked += Triple(noteId, itemId, done)
        return ApiResult.Ok(
            NoteResponse(
                noteDto(
                    id = noteId,
                    boardSeq = nextSeq++,
                    kind = "tasks",
                    items = listOf(
                        TaskItemDto(id = itemId, text = "Milk", done = done, doneBy = 7L),
                    ),
                ),
            ),
        )
    }

    override suspend fun deleteNote(familyId: Long?, id: Long): ApiResult<Unit> {
        deleted += id
        return deleteFailure ?: ApiResult.Ok(Unit)
    }
}

// -- DTO builders ----------------------------------------------------------

fun noteDto(
    id: Long,
    authorId: Long = 7L,
    text: String = "note $id",
    color: String = "yellow",
    /** Null models a server from before the field existed, not a tombstone. */
    size: String? = "medium",
    x: Double = 0.2,
    y: Double = 0.3,
    boardSeq: Long,
    /**
     * Defaults to the board seq — what a CREATE carries. Pass an older one
     * for a note that has since been dragged, and null for a server that
     * predates the field.
     */
    contentSeq: Long? = boardSeq,
    deleted: Boolean? = null,
    font: String? = null,
    kind: String? = null,
    attachment: AttachmentDto? = null,
    startsAt: String? = null,
    endsAt: String? = null,
    place: String? = null,
    rsvps: List<RsvpDto>? = null,
    /** The members the text names (docs/protocol.md, "Board"). */
    mentions: List<MentionDto>? = null,
    /** The things to do: `[]` on an empty list, null on any other kind. */
    items: List<TaskItemDto>? = null,
) = NoteDto(
    id = id,
    authorId = if (deleted == true) null else authorId,
    text = if (deleted == true) null else text,
    color = if (deleted == true) null else color,
    size = if (deleted == true) null else size,
    x = if (deleted == true) null else x,
    y = if (deleted == true) null else y,
    createdAt = if (deleted == true) null else "2026-08-22T12:00:00Z",
    updatedAt = if (deleted == true) null else "2026-08-22T12:00:00Z",
    boardSeq = boardSeq,
    contentSeq = if (deleted == true) null else contentSeq,
    font = if (deleted == true) null else font,
    kind = if (deleted == true) null else kind,
    attachment = if (deleted == true) null else attachment,
    startsAt = if (deleted == true) null else startsAt,
    endsAt = if (deleted == true) null else endsAt,
    place = if (deleted == true) null else place,
    rsvps = if (deleted == true) null else rsvps,
    mentions = if (deleted == true) null else mentions,
    items = if (deleted == true) null else items,
    deleted = deleted,
)

/** A tombstone: id and seq only, which is all the server sends. */
fun noteTombstone(id: Long, boardSeq: Long) = noteDto(id = id, boardSeq = boardSeq, deleted = true)

fun memberDto(id: Long, name: String = "user$id", role: String = "member") = MemberDto(
    id = id,
    username = name,
    displayName = name.replaceFirstChar { it.uppercase() },
    role = role,
)

fun userDto(id: Long, name: String = "user$id") = UserDto(
    id = id,
    username = name,
    displayName = name.replaceFirstChar { it.uppercase() },
    createdAt = "2026-08-01T10:00:00Z",
)

fun messageDto(
    id: Long,
    chatId: Long = 42L,
    senderId: Long = 9L,
    clientMsgId: String = "srv-$id",
    body: String = "msg $id",
    createdAt: String = "2026-08-19T17:03:12Z",
    reactions: List<ReactionDto>? = null,
    reactionSeq: Long? = null,
    replyTo: ReplyToDto? = null,
    editSeq: Long? = null,
    editedAt: String? = null,
    poll: PollDto? = null,
    /**
     * The attachments the message carries, in the sender's order. Sent as
     * BOTH the plural array and the legacy singular, exactly as the
     * server does — the two are never present without each other, and a
     * fixture that sent only one of them would let a plural-only or
     * singular-only read pass by accident.
     */
    attachments: List<AttachmentDto>? = null,
) = MessageDto(
    id = id,
    chatId = chatId,
    senderId = senderId,
    clientMsgId = clientMsgId,
    body = body,
    createdAt = createdAt,
    reactions = reactions,
    reactionSeq = reactionSeq,
    replyTo = replyTo,
    editSeq = editSeq,
    editedAt = editedAt,
    poll = poll,
    attachment = attachments?.firstOrNull(),
    attachments = attachments,
)

/**
 * Scripted PackApi — the sticker pack's four endpoints, with the server's
 * own two habits built in: an add takes the next seq, and a removal is
 * idempotent.
 */
class FakePackApi : PackApi {
    /** The family each pack call's path named, in order: (call, family). */
    val familyCalls = mutableListOf<Pair<String, Long?>>()

    var pack: PackResponse = PackResponse(emptyList(), 0)
    /** What `getPack` answers; defaults to [pack]. */
    var packResult: (() -> ApiResult<PackResponse>)? = null
    /** Pages the catch-up will serve, oldest first. */
    var changePages: MutableList<List<PackItemDto>> = mutableListOf()
    /** Every `after_seq` the change feed was asked from, in order. */
    val changeRequests = mutableListOf<Long>()
    var fullReads = 0

    /** Every claim, as (attachment id, label). */
    val added = mutableListOf<Pair<Long, String?>>()
    val removed = mutableListOf<Long>()
    var nextId = 5L
    var nextSeq = 12L

    /**
     * What an add answers; null = a fresh `201` item for the claimed
     * attachment. Suspending, so a test can do what the server does BEFORE
     * it answers — deliver the `pack_item` frame.
     */
    var addResult: (suspend (Long, String?) -> ApiResult<PackItemResponse>)? = null
    var removeResult: (Long) -> ApiResult<Unit> = { ApiResult.Ok(Unit) }

    override suspend fun getPack(familyId: Long?): ApiResult<PackResponse> {
        fullReads += 1
        familyCalls += "getPack" to familyId
        return packResult?.invoke() ?: ApiResult.Ok(pack)
    }

    override suspend fun getPackChanges(familyId: Long?, afterSeq: Long, limit: Int): ApiResult<PackChangesResponse> {
        familyCalls += "getPackChanges" to familyId
        changeRequests += afterSeq
        return ApiResult.Ok(
            PackChangesResponse(if (changePages.isEmpty()) emptyList() else changePages.removeAt(0)),
        )
    }

    override suspend fun addItem(familyId: Long?, attachmentId: Long, label: String?): ApiResult<PackItemResponse> {
        familyCalls += "addItem" to familyId
        added += attachmentId to label
        addResult?.let { return it(attachmentId, label) }
        return ApiResult.Ok(
            PackItemResponse(
                packItemDto(id = nextId++, packSeq = nextSeq++, attachmentId = attachmentId, label = label),
            ),
        )
    }

    override suspend fun removeItem(familyId: Long?, id: Long): ApiResult<Unit> {
        familyCalls += "removeItem" to familyId
        removed += id
        return removeResult(id)
    }
}

/** A live pack item as the wire carries one. */
fun packItemDto(
    id: Long,
    packSeq: Long,
    addedBy: Long = 7L,
    attachmentId: Long = 70L + id,
    mime: String = "image/webp",
    size: Long = 2048,
    label: String? = null,
) = PackItemDto(
    id = id,
    addedBy = addedBy,
    attachment = AttachmentDto(
        id = attachmentId,
        kind = AttachmentDto.KIND_PHOTO,
        mime = mime,
        size = size,
        width = 512,
        height = 512,
    ),
    createdAt = "2026-09-13T10:00:00Z",
    packSeq = packSeq,
    label = label,
)

/** `{"id": 5, "deleted": true, "pack_seq": 14}` — nothing else. */
fun packTombstone(id: Long, packSeq: Long) = PackItemDto(id = id, packSeq = packSeq, deleted = true)

/**
 * A `photo` attachment as the server reports one.
 *
 * `has_preview` defaults to FALSE because the case this fixture exists
 * for is the assistant's own generated picture: the server generates no
 * preview for it, "here as everywhere", so clients draw it from its full
 * bytes (docs/protocol.md, "Pictures").
 */
fun photoAttachment(
    id: Long,
    mime: String = "image/png",
    size: Long = 4096,
    hasPreview: Boolean = false,
) = AttachmentDto(
    id = id,
    kind = AttachmentDto.KIND_PHOTO,
    mime = mime,
    size = size,
    width = 1024,
    height = 1024,
    hasPreview = hasPreview,
)

fun reactionState(
    messageId: Long,
    reactionSeq: Long,
    reactions: List<ReactionDto> = emptyList(),
) = MessageReactionStateDto(
    messageId = messageId,
    reactionSeq = reactionSeq,
    reactions = reactions,
)

/**
 * A poll as the wire carries it: options in creation order, each with the
 * FULL list of user ids that hold it.
 *
 * `("Pizza" to listOf(7L))` reads as the thing being asserted, where a
 * PollOptionDto per option reads as scaffolding.
 */
fun pollDto(
    pollSeq: Long,
    vararg options: Pair<String, List<Long>>,
    closed: Boolean = false,
    firstOptionId: Long = 5L,
) = PollDto(
    pollSeq = pollSeq,
    closed = closed,
    options = options.mapIndexed { index, (text, votes) ->
        PollOptionDto(id = firstOptionId + index, text = text, votes = votes)
    },
)

fun pollState(messageId: Long, poll: PollDto) =
    MessagePollStateDto(messageId = messageId, poll = poll)

/**
 * The send path's one line into the attachment cache (issue #54), with
 * neither a Context nor a disk behind it. Records what the sender kept
 * and what it said about each poster's upload, in order.
 */
class FakePosterCache : PosterCache {

    /** (attachment id, byte count) per poster the sender kept. */
    val seeded = mutableListOf<Pair<Long, Int>>()

    /** (attachment id, whether the server got it) per video sent. */
    val noted = mutableListOf<Pair<Long, Boolean>>()

    override suspend fun seedPoster(attachmentId: Long, jpeg: ByteArray) {
        seeded += attachmentId to jpeg.size
    }

    override suspend fun notePosterUpload(attachmentId: Long, landed: Boolean) {
        noted += attachmentId to landed
    }

    /** The attachment ids whose ORIGINAL bytes the sender kept (a sticker's, an animation's). */
    val originals = mutableListOf<Long>()

    override suspend fun seedOriginal(attachmentId: Long, source: File) {
        originals += attachmentId
    }
}

/**
 * Scriptable AttachmentApi. Records what was uploaded, in order, so the
 * send-order invariant (bytes, then preview, then the message) can be
 * asserted without a server.
 */
class FakeAttachmentApi : AttachmentApi {

    /** What `upload` answers with; a failure by default would hide bugs. */
    var uploadHandler: (File, String, String) -> ApiResult<AttachmentResponse> = { _, _, _ ->
        ApiResult.Ok(AttachmentResponse(attachment(id = 34)))
    }
    var previewHandler: (Long, ByteArray) -> ApiResult<Unit> = { _, _ -> ApiResult.Ok(Unit) }

    /**
     * Every call this fake saw, in order: "upload", "preview", "download".
     * Synchronized, as [downloads] is: the repository downloads on
     * Dispatchers.IO, two at once for an album.
     */
    val calls: MutableList<String> = Collections.synchronizedList(mutableListOf())
    val uploadedFiles = mutableListOf<File>()
    val uploadedMetadata = mutableListOf<Triple<String, Int?, Int?>>()
    /** Every name a file upload carried, in order. */
    val uploadedNames = mutableListOf<String?>()
    /** Every waveform an upload carried, in order (#79). */
    val uploadedWaveforms = mutableListOf<String?>()
    val uploadedPreviews = mutableListOf<Pair<Long, Int>>()

    /** The `family_id` each upload named, in order (null: left off). */
    val uploadedFamilies = mutableListOf<Long?>()

    override suspend fun upload(
        file: File,
        mime: String,
        kind: String,
        width: Int?,
        height: Int?,
        durationMs: Int?,
        name: String?,
        waveform: String?,
        familyId: Long?,
    ): ApiResult<AttachmentResponse> {
        calls += "upload"
        uploadedFamilies += familyId
        uploadedFiles += file
        uploadedMetadata += Triple(kind, width, height)
        uploadedNames += name
        uploadedWaveforms += waveform
        return uploadHandler(file, mime, kind)
    }

    /** Every location this fake was asked to send, in order. */
    val uploadedLocations = mutableListOf<Triple<Double, Double, Int?>>()
    var locationHandler: (Double, Double) -> ApiResult<AttachmentResponse> = { lat, lon ->
        ApiResult.Ok(
            AttachmentResponse(
                attachment(id = 61).copy(
                    kind = AttachmentDto.KIND_LOCATION,
                    mime = "application/vnd.family-connect.location",
                    size = 0,
                    latitude = lat,
                    longitude = lon,
                ),
            ),
        )
    }

    override suspend fun uploadLocation(
        latitude: Double,
        longitude: Double,
        accuracyM: Int?,
        name: String?,
        familyId: Long?,
    ): ApiResult<AttachmentResponse> {
        calls += "uploadLocation"
        uploadedFamilies += familyId
        uploadedLocations += Triple(latitude, longitude, accuracyM)
        uploadedNames += name
        return locationHandler(latitude, longitude)
    }

    override suspend fun uploadPreview(attachmentId: Long, jpeg: ByteArray): ApiResult<Unit> {
        calls += "preview"
        uploadedPreviews += attachmentId to jpeg.size
        return previewHandler(attachmentId, jpeg)
    }

    /**
     * Every download this fake was asked for, as (attachmentId, preview).
     *
     * The preview half is the point: a video's poster and its bytes are
     * two different requests, and what a test about posters needs to know
     * is how many times the poster was asked for.
     *
     * Synchronized: the repository downloads on Dispatchers.IO, and an
     * album's photos at the same time — two `+=` on a plain list lost one
     * (AttachmentPreviewGateTest saw `[(46, true)]` for 45 and 46).
     */
    val downloads: MutableList<Pair<Long, Boolean>> = Collections.synchronizedList(mutableListOf())

    /**
     * What `download` answers, and — on success — what it writes.
     *
     * A 404 by default, which is what the server says for an attachment
     * with no preview; it also means every test that predates this seam
     * behaves exactly as it did. A handler that answers [ApiResult.Ok]
     * must write the destination file itself, because the real client
     * does (`ApiClient.rawDownloadToFile`) and the repository decodes
     * whatever is there.
     */
    var downloadHandler: (Long, Boolean, File) -> ApiResult<Unit> = { _, _, _ ->
        ApiResult.HttpError(404, "attachment_not_found", "no")
    }

    override suspend fun download(
        attachmentId: Long,
        preview: Boolean,
        destination: File,
    ): ApiResult<Unit> {
        calls += "download"
        downloads += attachmentId to preview
        return downloadHandler(attachmentId, preview, destination)
    }

    override suspend fun streamUrl(attachmentId: Long): Pair<String, Map<String, String>>? =
        "https://home.example/api/v1/attachments/$attachmentId" to
            mapOf("Authorization" to "Bearer test")

    companion object {
        fun attachment(
            id: Long = 34,
            kind: String = "photo",
            hasPreview: Boolean = false,
            name: String? = null,
        ) = AttachmentDto(
            id = id,
            kind = kind,
            mime = when (kind) {
                "video" -> "video/mp4"
                "file" -> "application/pdf"
                else -> "image/jpeg"
            },
            size = 4096,
            // A file has no shape and no preview to reserve one from.
            width = if (kind == "file") null else 1600,
            height = if (kind == "file") null else 1200,
            durationMs = if (kind == "video") 8400 else null,
            hasPreview = hasPreview,
            name = name ?: if (kind == "file") "receipts.pdf" else null,
        )
    }
}

/**
 * A ChatRepository wired to a real UnreadNotifications.
 *
 * The badge's clearing is not a seam that can be faked away here: the
 * repository CONSTRUCTING the sweeper is what starts it (see
 * ChatRepository's constructor doc), and the sweeper's own dependency is
 * the same DAO the repository writes through. So the tests build the real
 * one — Robolectric gives it a real NotificationManager, which the
 * clearing tests then read the tray back off.
 *
 * A factory rather than a default argument on the production constructor:
 * Hilt injects that parameter and nothing in the app should be able to
 * forget it.
 */
fun testChatRepository(
    chatApi: ChatApi,
    chatDao: ChatDao,
    messageDao: MessageDao,
    socket: ChatSocket,
    scope: CoroutineScope,
    settings: SettingsRepository = FakeSettingsRepository(),
    chatDrafts: me.nettrash.familyconnect.data.repo.ChatDrafts = me.nettrash.familyconnect.data.repo.ChatDrafts { },
): ChatRepository = ChatRepository(
    RuntimeEnvironment.getApplication(),
    chatApi,
    chatDao,
    messageDao,
    socket,
    UnreadNotifications(RuntimeEnvironment.getApplication(), chatDao, scope),
    settings,
    scope,
    chatDrafts,
)

/**
 * The transcript endpoint, scripted: [answers] are handed out in order
 * (then [fallback]), and every call is recorded so a test can prove a held
 * text asked nothing.
 */
class FakeTranscriptApi : me.nettrash.familyconnect.data.net.TranscriptApi {
    data class Call(val chatId: Long, val messageId: Long, val attachmentId: Long)

    val calls = mutableListOf<Call>()
    val answers = ArrayDeque<ApiResult<me.nettrash.familyconnect.data.net.dto.TranscriptResponse>>()
    var fallback: ApiResult<me.nettrash.familyconnect.data.net.dto.TranscriptResponse> =
        ApiResult.NetworkError(IllegalStateException("unscripted"))

    override suspend fun transcribeStored(
        chatId: Long,
        messageId: Long,
        attachmentId: Long,
    ): ApiResult<me.nettrash.familyconnect.data.net.dto.TranscriptResponse> {
        calls += Call(chatId, messageId, attachmentId)
        return answers.removeFirstOrNull() ?: fallback
    }

    /** One supplied-sound request: where, and the size of the sound sent. */
    data class Supplied(val chatId: Long, val messageId: Long, val attachmentId: Long, val soundBytes: Long)

    val supplied = mutableListOf<Supplied>()
    val suppliedAnswers = ArrayDeque<ApiResult<me.nettrash.familyconnect.data.net.dto.TranscriptResponse>>()

    override suspend fun transcribeSupplied(
        chatId: Long,
        messageId: Long,
        attachmentId: Long,
        sound: java.io.File,
    ): ApiResult<me.nettrash.familyconnect.data.net.dto.TranscriptResponse> {
        supplied += Supplied(chatId, messageId, attachmentId, sound.length())
        return suppliedAnswers.removeFirstOrNull() ?: fallback
    }
}

/**
 * The sound a transcript request supplies, scripted: [next] is what the
 * next ask comes to (a Ready file is made in [dir] when [readyBytes] is set).
 */
class FakeTranscriptSound : me.nettrash.familyconnect.data.repo.TranscriptSoundSource {
    val asked = mutableListOf<Pair<Long, Long>>()
    var next: me.nettrash.familyconnect.data.repo.TranscriptSoundPlan.Result =
        me.nettrash.familyconnect.data.repo.TranscriptSoundPlan.Result.Unreadable

    override suspend fun soundFor(
        attachment: me.nettrash.familyconnect.data.net.dto.AttachmentDto,
        maxBytes: Long,
    ): me.nettrash.familyconnect.data.repo.TranscriptSoundPlan.Result {
        asked += attachment.id to maxBytes
        return next
    }
}

/**
 * The microphone, scripted (#79). [elapsed] is the recorder's own clock —
 * what the counter shows and what a stopped recording measures — and [end]
 * is the recorder ending a recording by itself: the cap, a failure, another
 * app, another chat starting one. Each kept recording is a real file in
 * [dir] whose first bytes are an M4A header, so MediaPrep's magic check
 * takes it for the voice note it is.
 */
class FakeVoiceRecorder(private val dir: java.io.File) :
    me.nettrash.familyconnect.data.repo.VoiceRecorder {

    var elapsed: Long = 0
    var startResult = true

    /** The peak [maxAmplitude] reports: loud enough to count as heard unless a test says otherwise. */
    var amplitude: Int = 2_000
    var starts = 0
        private set
    var stops = 0
        private set
    var cancels = 0
        private set
    var owner: me.nettrash.familyconnect.data.repo.VoiceRecorder.Listener? = null
        private set

    /** Every file a recording left, in order — so a test can see which survived. */
    val files = mutableListOf<java.io.File>()

    override var isRecording: Boolean = false
        private set

    override val elapsedMs: Long get() = if (isRecording) elapsed else 0

    override fun start(owner: me.nettrash.familyconnect.data.repo.VoiceRecorder.Listener): Boolean {
        if (!startResult) return false
        starts++
        this.owner = owner
        isRecording = true
        elapsed = 0
        return true
    }

    /** A stop that keeps nothing — under the recorder's floor, a recording that never got audio. */
    var keepsNothing = false

    /** The waveform each kept recording carries (#79): what the real recorder makes of the meter's reads. */
    var waveform: String? = null

    override fun stop(): me.nettrash.familyconnect.data.repo.VoiceRecorder.Recording? {
        if (!isRecording) return null
        stops++
        isRecording = false
        owner = null
        if (keepsNothing) return null
        return me.nettrash.familyconnect.data.repo.VoiceRecorder.Recording(newFile(), elapsed, waveform)
    }

    override fun cancel() {
        if (!isRecording) return
        cancels++
        isRecording = false
        owner = null
    }

    override fun maxAmplitude(): Int = if (isRecording) amplitude else 0

    /** The recorder ends it by itself; [keep] false is a recording that left nothing usable. */
    fun end(ending: me.nettrash.familyconnect.data.repo.VoiceRecorder.Ending, keep: Boolean = true) {
        val told = owner ?: return
        val kept = if (keep) {
            stop()
        } else {
            cancel()
            null
        }
        told.onEnded(ending, kept)
    }

    private fun newFile(): java.io.File {
        dir.mkdirs()
        val file = java.io.File.createTempFile("voice-", ".m4a", dir)
        file.writeBytes(M4A_HEAD + ByteArray(4096) { 5 })
        files += file
        return file
    }

    companion object {
        /** `....ftypM4A ` — the ISO base media header the server's magic check reads. */
        val M4A_HEAD: ByteArray = byteArrayOf(0, 0, 0, 0x20) + "ftypM4A ".toByteArray(Charsets.US_ASCII)
    }
}

/**
 * The five group endpoints (#107; docs/protocol.md, "Groups"), scripted.
 * Every call is recorded, and each answer defaults to a transport failure
 * so a test that forgets to script one sees it fail rather than succeed.
 */
class FakeGroupApi : me.nettrash.familyconnect.data.net.GroupApi {
    private val unscripted = ApiResult.NetworkError(IllegalStateException("unscripted"))

    var createResult: ApiResult<ChatResponse> = unscripted
    var renameResult: ApiResult<ChatResponse> = unscripted
    var addMembersResult: ApiResult<ChatResponse> = unscripted
    var removeMemberResult: ApiResult<me.nettrash.familyconnect.data.net.dto.ChatDto?> = unscripted
    var deleteResult: ApiResult<Unit> = unscripted

    val created = mutableListOf<Pair<String, List<Long>>>()
    val renamed = mutableListOf<Pair<Long, String>>()
    val added = mutableListOf<Pair<Long, List<Long>>>()
    val removed = mutableListOf<Pair<Long, Long>>()
    val deleted = mutableListOf<Long>()

    /** The family each create named (null: the home family). */
    val createdInFamilies = mutableListOf<Long?>()

    override suspend fun create(title: String, memberIds: List<Long>, familyId: Long?): ApiResult<ChatResponse> {
        created += title to memberIds
        createdInFamilies += familyId
        return createResult
    }

    override suspend fun rename(chatId: Long, title: String): ApiResult<ChatResponse> {
        renamed += chatId to title
        return renameResult
    }

    override suspend fun addMembers(chatId: Long, userIds: List<Long>): ApiResult<ChatResponse> {
        added += chatId to userIds
        return addMembersResult
    }

    override suspend fun removeMember(
        chatId: Long,
        userId: Long,
    ): ApiResult<me.nettrash.familyconnect.data.net.dto.ChatDto?> {
        removed += chatId to userId
        return removeMemberResult
    }

    override suspend fun delete(chatId: Long): ApiResult<Unit> {
        deleted += chatId
        return deleteResult
    }
}
