/*
 * FamilyFactsViewModel.kt
 * Family Connect (Android)
 *
 * The facts the family saved for its assistant to know (docs/protocol.md,
 * "The family's own assistant", #168): the list, adding one — from the
 * Family facts screen or from a message's menu — and taking one out.
 *
 * Facts take no frame and no sequence, so nothing here is stored: the list
 * is read again every time the screen opens, and after every change.
 *
 * Adding asks for the assistant consent first when this member has not
 * given it: a fact is their words, going to the model, exactly as a
 * question is. The server's `assistant_consent_required` is the backstop
 * for a consent withdrawn on another device.
 *
 * iOS counterpart: ios/FamilyConnect/Views/FamilyFactsView.swift
 */

package me.nettrash.familyconnect.ui.facts

import android.content.Context
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.dto.AssistantFactDto
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.settings.SettingsRepository
import me.nettrash.familyconnect.ui.chat.AssistantConsent
import me.nettrash.familyconnect.ui.chat.ChatViewModel
import me.nettrash.familyconnect.util.FamilyFacts
import javax.inject.Inject

@HiltViewModel
class FamilyFactsViewModel @Inject constructor(
    /** For `getString` only — the application context outlives every screen (FamilyAdminViewModel says why). */
    @param:ApplicationContext private val appContext: Context,
    private val familyRepository: FamilyRepository,
    private val settings: SettingsRepository,
) : ViewModel() {

    data class UiState(
        val facts: List<AssistantFactDto> = emptyList(),
        /** The first read has answered, one way or the other. */
        val loaded: Boolean = false,
        /** A remove is in flight. */
        val busy: Boolean = false,
        /** A one-line answer to something that could not be done. */
        val notice: String? = null,
        /**
         * The last read got no list (#209). Nothing is then said to be
         * empty — "No facts yet" under "Couldn't load" contradicted itself —
         * and Retry is offered.
         */
        val loadFailed: Boolean = false,
    ) {
        /** "No facts yet": only when a read answered with none. */
        val showsEmpty: Boolean get() = loaded && !loadFailed && facts.isEmpty()
    }

    /** Who may do what here, from the mirrored settings. */
    data class Rules(
        val serverFacts: Boolean = false,
        val isOwner: Boolean = false,
        val myUserId: Long? = null,
        /** The owner's "Use the family's facts". Off, the screen says the facts are kept but unused. */
        val factsOn: Boolean = false,
        val editors: String = FamilyFacts.OWNER_ONLY,
    ) {
        val mayAdd: Boolean get() = FamilyFacts.mayAdd(serverFacts, isOwner, editors)

        fun mayRemove(fact: AssistantFactDto): Boolean = FamilyFacts.mayRemove(fact.addedBy, myUserId, isOwner)

        fun mayRemoveAll(count: Int): Boolean = FamilyFacts.mayRemoveAll(isOwner, count)
    }

    /** The Add dialog, while it is open. */
    data class AddState(
        val saving: Boolean = false,
        /** Why the last Add did not happen, beside the field. */
        val error: String? = null,
        /** The fact was added: the dialog closes. */
        val added: Boolean = false,
    )

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    val rules: StateFlow<Rules> = settings.state.map {
        Rules(
            serverFacts = it.assistantFacts,
            isOwner = it.familyStatus == FamilyStatus.OWNER,
            myUserId = it.myUserId,
            factsOn = it.familyAiFacts,
            editors = it.familyAiFactsEditors,
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, Rules())

    /**
     * Everybody this device has seen, for the line under each fact — those
     * who left included, since a fact outlives its author's membership.
     */
    val names: StateFlow<Map<Long, String>> = familyRepository.observeMembers()
        .map { members -> members.associate { it.userId to it.displayName } }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), emptyMap())

    private val _adding = MutableStateFlow(AddState())
    val adding: StateFlow<AddState> = _adding.asStateFlow()

    /** The words waiting for the consent question's answer; null while it is not up. */
    private val waiting = MutableStateFlow<String?>(null)

    /** What the consent screen says, or null while it is not up. */
    val consentAsk: StateFlow<ChatViewModel.AssistantConsentAsk?> =
        combine(waiting, settings.state) { words, s ->
            val processor = s.assistantProcessor
            if (words == null || processor.isNullOrBlank()) {
                null
            } else {
                ChatViewModel.AssistantConsentAsk(
                    processor = processor,
                    familyHistory = s.familyAiHistory,
                    familyVision = s.familyAiVision,
                    transcripts = s.assistantTranscribe,
                    facts = s.assistantFacts,
                )
            }
        }.stateIn(viewModelScope, SharingStarted.Eagerly, null)

    // -- Reading and removing ---------------------------------------------------------

    /** Read the list again — on every opening, and after every change. */
    fun load() {
        viewModelScope.launch { reload() }
    }

    private suspend fun reload() {
        val result = familyRepository.assistantFacts()
        _state.update { s ->
            when (result) {
                is ApiResult.Ok -> s.copy(
                    facts = result.value.facts,
                    loaded = true,
                    loadFailed = false,
                    // A failed read said so; this one answered.
                    notice = s.notice.takeUnless { it == loadFailure },
                )
                else -> s.copy(
                    loaded = true,
                    loadFailed = true,
                    notice = noticeFor(result, FamilyFacts.Action.LOAD) ?: s.notice,
                )
            }
        }
    }

    private val loadFailure: String get() = appContext.getString(R.string.e_facts_load_failed)

    /** Retry after a failed read: the spinner, then the list or the failure again. */
    fun retry() {
        _state.update { it.copy(loaded = false) }
        load()
    }

    fun remove(fact: AssistantFactDto) {
        viewModelScope.launch {
            _state.update { it.copy(busy = true, notice = null) }
            val result = familyRepository.removeAssistantFact(fact.id)
            _state.update { s ->
                when (result) {
                    is ApiResult.Ok -> s.copy(busy = false, facts = s.facts.filterNot { it.id == fact.id })
                    // Already gone is not an error: the read below shows it gone.
                    else -> s.copy(busy = false, notice = noticeFor(result, FamilyFacts.Action.REMOVE))
                }
            }
            reload()
        }
    }

    fun removeAll() {
        viewModelScope.launch {
            _state.update { it.copy(busy = true, notice = null) }
            val result = familyRepository.removeAllAssistantFacts()
            _state.update { s ->
                when (result) {
                    is ApiResult.Ok -> s.copy(busy = false, facts = emptyList())
                    else -> s.copy(busy = false, notice = noticeFor(result, FamilyFacts.Action.REMOVE_ALL))
                }
            }
            reload()
        }
    }

    /** The sentence for a failed answer, or null where there is nothing to say. */
    private fun noticeFor(result: ApiResult<*>, action: FamilyFacts.Action): String? =
        when (val failure = FamilyFacts.failure(result, action)) {
            is FamilyFacts.Failure.Message -> appContext.getString(failure.text)
            FamilyFacts.Failure.AlreadyGone, FamilyFacts.Failure.ConsentRequired -> null
        }

    // -- Adding -----------------------------------------------------------------------

    /** The Add dialog opens: nothing left over from the last one. */
    fun startAdding() {
        _adding.value = AddState()
        waiting.value = null
    }

    /**
     * Add [text] — asked about first when this member has not agreed to the
     * assistant, as the composer asks before a message to it.
     */
    fun add(text: String) {
        if (!FamilyFacts.canAdd(text) || _adding.value.saving) return
        val words = FamilyFacts.normalize(text)
        viewModelScope.launch {
            val s = settings.state.first()
            if (AssistantConsent.isAvailable(s.assistantProcessor) && s.assistantConsentAt.isNullOrBlank()) {
                waiting.value = words
                return@launch
            }
            send(words)
        }
    }

    private suspend fun send(words: String) {
        _adding.update { it.copy(saving = true, error = null) }
        val result = familyRepository.addAssistantFact(words)
        if (result is ApiResult.Ok) {
            _adding.value = AddState(added = true)
            // Read again behind it where a list is on screen: somebody else
            // may have added or removed one meanwhile. From a message's menu
            // there is no list, and nothing to read.
            if (_state.value.loaded) reload()
            return
        }
        when (val failure = FamilyFacts.failure(result, FamilyFacts.Action.ADD)) {
            FamilyFacts.Failure.ConsentRequired -> {
                // Withdrawn on another device: this one stops believing it,
                // and asks again where it can name who the words go to.
                settings.setAssistantConsentAt(null)
                if (AssistantConsent.isAvailable(settings.state.first().assistantProcessor)) {
                    _adding.update { it.copy(saving = false) }
                    waiting.value = words
                } else {
                    _adding.update { it.copy(saving = false, error = appContext.getString(R.string.e_server_refused)) }
                }
            }
            FamilyFacts.Failure.AlreadyGone ->
                _adding.update { it.copy(saving = false, error = appContext.getString(R.string.e_server_refused)) }
            is FamilyFacts.Failure.Message ->
                _adding.update { it.copy(saving = false, error = appContext.getString(failure.text)) }
        }
    }

    /** "I Agree": the stamp is the server's, then the fact that was waiting is added. */
    fun agreeToTheAssistant() {
        val words = waiting.value ?: return
        waiting.value = null
        viewModelScope.launch {
            _adding.update { it.copy(saving = true, error = null) }
            if (familyRepository.setAssistantConsent(true)) {
                send(words)
            } else {
                _adding.update { it.copy(saving = false, error = appContext.getString(R.string.e_unreachable)) }
            }
        }
    }

    /** "Not now" leaves the fact as it was written, and sends nothing. */
    fun dismissConsent() {
        waiting.value = null
    }
}
