/*
 * SettingsRepository.kt
 * Family Connect (Android)
 *
 * Small, non-secret app state persisted in Preferences DataStore: the
 * server URL, the reconciled family status, and a denormalized profile
 * snapshot (my user id / username / display name / family name) so the
 * UI can render instantly without a network round-trip.
 *
 * The session *token* deliberately does not live here — it's a secret
 * and goes through TokenStore (Keystore-wrapped) instead.
 *
 * Split into interface + DataStore-backed impl so unit tests can swap in
 * an in-memory fake without touching disk.
 *
 * iOS counterpart: ios/FamilyConnect/Data/Settings/SettingsStore.swift
 */

package me.nettrash.familyconnect.data.settings

import me.nettrash.familyconnect.data.net.dto.AssistantDto
import me.nettrash.familyconnect.data.net.dto.FamilyDto
import me.nettrash.familyconnect.data.net.dto.InvitationDto
import me.nettrash.familyconnect.data.net.dto.PendingJoinRequestDto
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import kotlinx.coroutines.flow.Flow
import java.io.IOException
import me.nettrash.familyconnect.util.reactionEmojiKey
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.ParkedRecording
import me.nettrash.familyconnect.data.repo.RoundVideoLimits
import me.nettrash.familyconnect.ui.chat.ReactionUsage
import javax.inject.Inject
import javax.inject.Singleton

/**
 * One immutable snapshot of everything in the store. `familyStatus`
 * only ever persists NONE / PENDING / MEMBER / OWNER — the derived
 * NO_SERVER / NO_TOKEN states are computed by SessionRepository from
 * `serverUrl` and TokenStore.
 */
data class SettingsState(
    val serverUrl: String? = null,
    val familyStatus: FamilyStatus = FamilyStatus.NONE,
    val myUserId: Long? = null,
    val myUsername: String? = null,
    val myDisplayName: String? = null,
    val familyName: String? = null,
    /**
     * Every family this account is in, from `GET /me` — home family first,
     * then in the order they were joined, each with its own `role`
     * (docs/protocol.md, "Several families"). On a server that predates
     * several families, the one family `/me` names. Empty means no family:
     * the gate.
     *
     * [familyStatus] and [familyName] above are the CURRENT family's, kept
     * beside it so every screen that read "the family" before still reads
     * the one the app is showing.
     */
    val families: List<FamilyDto> = emptyList(),
    /**
     * The family the app is SHOWING, persisted per account on this device.
     * Null before there is one. Always one of [families] once the session
     * has reconciled: a family that disappears falls back to the first.
     */
    val currentFamilyId: Long? = null,
    /** Every live join request — a row of its own in the switcher. */
    val pendingJoinRequests: List<PendingJoinRequestDto> = emptyList(),
    /** Invitations TO this account, oldest first — the chat list's banner. */
    val invitations: List<InvitationDto> = emptyList(),
    /** Whether a member may start ANOTHER family here (`member_families_enabled`). */
    val memberFamiliesEnabled: Boolean = false,
    /** The most families one account may be in; 0 on a server that predates the field. */
    val maxFamiliesPerAccount: Int = 0,
    /**
     * Whether this server speaks several families — its `/me` carried
     * `families`. Only then are family ids put into request paths; a server
     * from before answers the forms without one, about the home family.
     */
    val multiFamilyServer: Boolean = false,
    /**
     * Everybody this account has blocked. Account-scoped and cleared with
     * the session, then restored wholesale from the next `GET /me` — a
     * block is server state, not a device preference.
     *
     * Deliberately NOT a column on `members`: `upsertRoster` writes whole
     * rows and would reset the flag on every refresh, `wipeAll()` fires
     * when the caller leaves a family (and a block is a pair, not a
     * membership), and a blocked id may name somebody with no roster row
     * at all — somebody who left, was deleted, or shares no family.
     */
    val blockedUserIds: Set<Long> = emptySet(),
    /**
     * The operator's ceiling on a family's size. Null on a server too old
     * to report it, and the cap control then hides rather than inventing a
     * bound to draw.
     */
    val maxFamilyMembers: Int? = null,
    /**
     * The operator's published contact, absent when unset. Shown on the
     * report screen: it is the honest escalation path for the case this
     * feature is weakest at — a report ABOUT the owner never reaches the
     * owner (docs/protocol.md, "Reporting a member").
     *
     * Free text, at most 256 characters. Drawn VERBATIM and never
     * linkified: an operator may write an address, a URL or a sentence,
     * and three apps guessing differently about which it is would be worse
     * than three apps showing the same text.
     */
    val supportContact: String? = null,
    /** My own profile-picture version; 0 = no picture. */
    val myAvatarVersion: Long = 0,
    /** Last FCM registration token seen — device-scoped, survives logout. */
    val pushToken: String? = null,
    /** `device_id` from POST /devices — account-scoped, cleared on logout. */
    val pushDeviceId: Long? = null,
    /** The language POST /devices last confirmed (#82) — a new one re-POSTs. */
    val pushLanguage: String? = null,
    /**
     * Whether a message's first web link gets a preview card. On by
     * default, but switchable because building one means THIS device
     * requests the linked page — the only routine traffic the app sends
     * anywhere but the family's own server.
     */
    val linkPreviewsEnabled: Boolean = true,
    /**
     * Highest board_seq applied on this device, PER FAMILY (docs/protocol.md,
     * "Several families": "a board cursor and a pack cursor PER FAMILY");
     * absent = nothing yet. Read through [boardCursor].
     */
    val boardCursors: Map<Long, Long> = emptyMap(),
    /**
     * Highest note id this device has actually SHOWN the user, for the
     * board badge.
     *
     * Deliberately not [boardCursor]. That is a SYNC cursor and advances
     * whenever a change is applied — including a background resync — so
     * using it here would clear the badge for someone who never opened the
     * board. This one moves only when the board is on screen.
     *
     * Per family, like the cursors: board seqs and note ids are server-wide,
     * so a mark taken on one family's board would hide another's news.
     */
    val boardSeenNoteIds: Map<Long, Long> = emptyMap(),
    /**
     * Highest `content_seq` this device has actually SHOWN — what the board
     * badge counts (docs/protocol.md, "Board").
     *
     * [boardSeenNoteId] above is kept beside it, and still used, for notes
     * that carry no content seq: rows cached before the column existed and
     * notes from a server that predates the field. BoardBadge holds the
     * rule; these two are only where the numbers live. Per family.
     */
    val boardSeenContentSeqs: Map<Long, Long> = emptyMap(),
    /**
     * Highest pack_seq applied on this device, per family; absent = nothing
     * yet. The sticker pack's own sync cursor, the board's twin
     * (docs/protocol.md, "Sticker pack"). Read through [packCursor].
     */
    val packCursors: Map<Long, Long> = emptyMap(),
    /**
     * The pack's two ceilings, from `GET /families/mine`. **0 means the
     * server has no packs** (or has not said yet): the field is always
     * present on a server that has them, so its absence is the whole of the
     * capability check — no sticker button, no pack management.
     *
     * Stored rather than held in memory so the sticker button is there on
     * a launch with no network, which is exactly when a cached pack is
     * worth having.
     */
    val packMaxItems: Int = 0,
    val packMaxItemBytes: Long = 0,
    /**
     * Video messages' limits from `GET /families/mine` (#79): the longest a
     * clip may be and the most bytes it may take. **0 means the server has
     * no video messages** (or has not said yet) — the keys are always
     * present on a server that has them, so their absence is the whole
     * capability check: no video button, no menu item, never `round`.
     * Stored for the same reason as the pack's: the door is there on a
     * launch with no network.
     */
    val roundVideoMaxMs: Long = 0,
    val roundVideoMaxBytes: Long = 0,
    /**
     * The pack items this DEVICE sent most recently, newest first — what
     * the sticker panel puts at the top. Never on the wire and never
     * synced: it says something about a person's habits and nothing about
     * the family's pack (docs/protocol.md, "Sticker pack").
     */
    val packRecents: List<Long> = emptyList(),
    /**
     * The assistant's reserved account id, or null when the server has no
     * assistant configured.
     *
     * Null means BOTH "there is nobody to name" and "do not offer the
     * mention": a composer that offered `@ai` against a server without an
     * assistant would offer an affordance that silently does nothing
     * (docs/protocol.md, "Mentioning the assistant in the family chat").
     */
    /**
     * Whether a shared location draws a map. On by default; switchable
     * because drawing one asks GOOGLE for tiles — the same trade the link
     * previews make with the linked site, and the second of the only two
     * things this app fetches from anywhere but the family's own server.
     */
    val mapPreviewsEnabled: Boolean = true,
    val assistantUserId: Long? = null,
    /** What to call it — server-configured, not compiled in here. */
    val assistantName: String? = null,
    /**
     * Whether this SERVER has a deployment that can look at a picture
     * (`assistant.vision`, docs/protocol.md, "Pictures").
     *
     * One of the two locks the composer reads. It says nothing about
     * whether this FAMILY allows it — that is [familyAiVision] — and a
     * client needs both before it offers a picture to the assistant.
     * False on a server that has no such deployment, which is the
     * default and is a server where this cannot happen at all.
     */
    val assistantVision: Boolean = false,
    /**
     * Whether this server can MAKE a picture (`assistant.images`). The
     * whole of the `/draw` capability check — generation has no family
     * switch, because what leaves is strictly smaller than a text
     * question: the words after the token and nothing else. Since #56 it
     * also means the assistant may draw unasked; nothing here changes for
     * that (docs/protocol.md, "Drawing without being told to").
     */
    val assistantImages: Boolean = false,
    /**
     * WHO ANSWERS, as the server named them (`assistant.processor`,
     * docs/protocol.md, "Consenting to the assistant"). Held because the
     * consent screen says it VERBATIM and may be drawn before any call
     * has been made on this launch.
     *
     * Null means this client offers no assistant at all: a screen that
     * cannot say where the words go cannot ask the question.
     */
    val assistantProcessor: String? = null,
    /**
     * Whether this server can turn a recording into text on request
     * (`assistant.transcribe`, docs/protocol.md, "Transcripts on request").
     * Without it "Show text" is not offered anywhere. Cleared with the
     * assistant, like the two capabilities above.
     */
    val assistantTranscribe: Boolean = false,
    /**
     * The largest stored recording the server will transcribe
     * (`assistant.transcribe_max_bytes`); 0 while [assistantTranscribe] is
     * false. A recording over it is not offered "Show text" from the
     * stored copy.
     */
    val assistantTranscribeMaxBytes: Long = 0L,
    /**
     * When this member agreed that their words may go to the model
     * (`GET /me` → `assistant_consent_at`), or null until they have.
     *
     * The SERVER's answer and not this device's: the server is what calls
     * the model, so a client that forgot to ask is still refused; a
     * reinstall must not quietly re-ask and re-send; and somebody who
     * agreed on their phone has agreed, not agreed-on-that-phone.
     */
    val assistantConsentAt: String? = null,
    /**
     * The providers the assistant may look things up in, as the server
     * named them (`assistant.lookups`, docs/protocol.md, "Looking things
     * up"), in the server's order. EMPTY when this server has no source —
     * and then no lookup line, switch or consent is offered anywhere.
     * Cleared with the assistant, like the capabilities above.
     */
    val assistantLookups: List<String> = emptyList(),
    /**
     * When this member agreed that the assistant may send a query it wrote
     * from their words to [assistantLookups] (`GET /me` →
     * `assistant_lookup_consent_at`), or null until they have. The
     * SERVER's answer, for [assistantConsentAt]'s reasons, and never
     * inferred from it.
     */
    val assistantLookupConsentAt: String? = null,
    /**
     * Whether this server keeps facts for the family's assistant
     * (`assistant.facts`, docs/protocol.md, "The family's own assistant").
     * Without it no facts screen, switch or "Add to family facts" is
     * offered. Cleared with the assistant, like the capabilities above.
     */
    val assistantFacts: Boolean = false,
    /**
     * Whether the family's OWNER has allowed a photograph a member points
     * the assistant at to be shown to the model (`Family.ai_vision`) — in
     * their own assistant chat, and since #56 on an `@ai` message in the
     * family chat or on the message it replies to.
     *
     * FALSE by default — the deliberate opposite of `ai_history` — and
     * false for every family that existed before it. Kept here beside
     * the assistant's capabilities because the composer has to answer
     * "may I offer this?" without a round trip, and account-scoped so it
     * goes with the session: another server's family is another answer.
     */
    val familyAiVision: Boolean = false,
    /**
     * Whether a mention of the assistant in the family chat carries the
     * recent history of that chat (`Family.ai_history`). TRUE by default,
     * as on the wire; here only so the family composer can tell that the
     * third switch below is inert — without a transcript no photo from
     * it can travel (docs/protocol.md, "Recent photos from the family
     * chat").
     */
    val familyAiHistory: Boolean = true,
    /**
     * The family's THIRD switch (`Family.ai_history_photos`): whether an
     * `@ai` mention may also be shown the chat's most recent photographs
     * — pictures nobody pointed the assistant at. FALSE by default and
     * for every family that predates it; only ever true while
     * [familyAiVision] is, because the server refuses the other state.
     * Kept here for [familyAiVision]'s reason: the composer's strip has
     * to say "up to N recent photos" without a round trip.
     */
    val familyAiHistoryPhotos: Boolean = false,
    /**
     * Whether the assistant may greet this family unprompted once a day
     * (docs/protocol.md, "The daily greeting"). False for every family that
     * predates it, and bound to none of the three switches above.
     */
    val familyAiGreeting: Boolean = false,
    /**
     * The owner's transcripts switch (`Family.ai_transcripts`): whether a
     * member may ask for the text of OTHER members' recordings in the
     * family chat (docs/protocol.md, "Transcripts on request"). FALSE by
     * default and bound to no other switch. Mirrored so a bubble can
     * decide whether to offer "Show text" without a round trip.
     */
    val familyAiTranscripts: Boolean = false,
    /**
     * The owner's lookups switch (`Family.ai_lookups`): whether the
     * assistant may look things up for this family (docs/protocol.md,
     * "Looking things up"). FALSE by default and bound to no other switch.
     */
    val familyAiLookups: Boolean = false,
    /**
     * The owner's facts switch (`Family.ai_facts`): whether the family's
     * facts go to the assistant. FALSE by default. Mirrored so the facts
     * screen can say they are kept but unused without a round trip.
     */
    val familyAiFacts: Boolean = false,
    /**
     * Who may add a fact (`Family.ai_facts_editors`): `"owner"` or
     * `"members"`. Mirrored so a message's menu can decide whether to offer
     * "Add to family facts" without a round trip.
     */
    val familyAiFactsEditors: String = "owner",
    /**
     * Whether the SERVER posts daily greetings at all (`GET /me` →
     * greetings_enabled). Account-scoped like the assistant's own
     * capabilities: a different server may post none. False disables the
     * family's switch and says why, rather than leaving an owner to wonder
     * why their mornings are quiet — that half is their operator's.
     */
    val greetingsEnabled: Boolean = false,
    /**
     * Whether the server signals voice calls (`GET /me` → calls_enabled).
     * Account-scoped like the assistant: a different server may have them
     * off. False hides the call button rather than letting somebody
     * discover `calls_disabled` at the moment they want to talk.
     */
    val callsEnabled: Boolean = false,
    /**
     * Whether it also allows VIDEO calls (`GET /me` → video_calls_enabled,
     * docs/protocol.md, "Video"). Gates the video-call button alone —
     * false on an old server, which then correctly offers voice only.
     */
    val videoCallsEnabled: Boolean = false,
    /**
     * Whether this server takes NEW families (docs/protocol.md, "Starting
     * a family"). The family gate swaps "Create a family" for directions
     * to run one's own server when this is false; true until a `/me`
     * says otherwise, which is also the answer on an older server.
     */
    val familyRegistrationEnabled: Boolean = true,
    /**
     * Days an account may go without a family before this server removes
     * it; 0 when it never does (docs/protocol.md, "Accounts without a
     * family"). The family gate says so under its two doors.
     */
    val familylessAccountTtlDays: Int = 0,
    /**
     * Whether a NEW family on this server needs its owner's App Store
     * subscription (`GET /me` → subscriptions_enabled, docs/protocol.md,
     * "Paid families"). False until a `/me` says otherwise, which is also
     * the answer on an older server — and with it false nothing changes.
     */
    val subscriptionsEnabled: Boolean = false,
    /**
     * Whether the caller holds an ACTIVE subscription (`subscription.active`
     * on `GET /me`). Only with it may this app offer "Create a family" and
     * "New family…" on a server that charges: the app sells nothing, it
     * only reads what was bought elsewhere.
     */
    val subscriptionActive: Boolean = false,
    /**
     * The voice messages that were not sent, waiting in their chats' "Voice
     * message not sent" rows (#79, docs/audio-video-messages-2026-10-04.md,
     * S2.8). The INDEX only — the bytes live in `filesDir`, and
     * ParkedRecordings is the one thing that reads or writes either. Kept here
     * so it survives the app being closed, and account-scoped, so it goes at
     * sign-out with everything else: nothing one account recorded may
     * surface in the next.
     */
    val parkedRecordings: List<ParkedRecording> = emptyList(),
    /**
     * The video recorder's PREVIEW has said "Only you can see this until you
     * start recording." on this device (#79, S3.4, S7.5): once per DEVICE,
     * so it survives a sign-out like the preview switches.
     */
    val roundPreviewTaught: Boolean = false,
)

/** The family the app is showing, as `/me` described it; null without one. */
val SettingsState.currentFamily: FamilyDto?
    get() = families.firstOrNull { it.id == currentFamilyId }

/**
 * The key this device files family-level data under: the current family, or
 * 0 before there is one — which is also where rows cached before several
 * families sit until they are claimed.
 */
val SettingsState.familyKey: Long
    get() = currentFamilyId ?: 0L

/**
 * The key to file data about [familyId] under. Once `/me` has named the
 * families it is the family's own id; before that — an install that has not
 * read `/me` since several families — everything is "the one family", filed
 * under [familyKey] for the first `/me` to claim for the home family.
 */
fun SettingsState.localFamilyKey(familyId: Long?): Long =
    if (families.isEmpty()) familyKey else familyId ?: familyKey

/** The board cursor of one family; 0 = nothing applied yet. */
fun SettingsState.boardCursor(familyId: Long): Long = boardCursors[familyId] ?: 0L

/** The pack cursor of one family; 0 = nothing applied yet. */
fun SettingsState.packCursor(familyId: Long): Long = packCursors[familyId] ?: 0L

/**
 * The family to name in a request PATH: the id on a server that speaks
 * several families, null — the form without one, the home family — on a
 * server from before, which knows no other form (docs/protocol.md,
 * "Several families": "Apps from before this section").
 */
fun SettingsState.pathFamily(familyId: Long): Long? = familyId.takeIf { multiFamilyServer && it > 0L }

/**
 * The owner's switches of [family] into the single values the composer and
 * the bubbles read — the CURRENT family's (docs/protocol.md, "Several
 * families": everything family-level is the current family's). Each a
 * complete state-set, `false` included.
 */
suspend fun SettingsRepository.mirrorFamilySwitches(family: FamilyDto) {
    setFamilyAiHistory(family.aiHistory)
    setFamilyAiVision(family.aiVision)
    setFamilyAiHistoryPhotos(family.aiHistoryPhotos)
    setFamilyAiGreeting(family.aiGreeting)
    setFamilyAiTranscripts(family.aiTranscripts)
    setFamilyAiLookups(family.aiLookups)
    setFamilyAiFacts(family.aiFacts, family.aiFactsEditors)
}

interface SettingsRepository {
    val state: Flow<SettingsState>
    val reactionRecents: Flow<ReactionRecents>

    suspend fun recordRecentReaction(scope: ReactionRecents.Scope, emoji: String)

    /**
     * What the reader reacts with, for the quick capsule (#135): most recent
     * first, each emoji with how often. For the same server and account as
     * [reactionRecents], and cleared with it.
     */
    val reactionUsage: Flow<List<ReactionUse>>

    /** Count one more use of [emoji], if [scope] is still who is signed in. */
    suspend fun recordReactionUse(scope: ReactionRecents.Scope, emoji: String)

    suspend fun setServerUrl(url: String)
    suspend fun setFamilyStatus(status: FamilyStatus)
    suspend fun setProfile(userId: Long, username: String, displayName: String, avatarVersion: Long)

    /**
     * Separate from setProfile because the avatar endpoints answer with
     * the new version alone — rewriting the name fields from a stale
     * cached copy would be the only way to lose a rename.
     */
    suspend fun setMyAvatarVersion(version: Long)
    suspend fun setFamilyName(name: String?)
    suspend fun setPushToken(token: String?)
    suspend fun setPushDeviceId(deviceId: Long?)
    suspend fun setPushLanguage(language: String?)
    suspend fun setLinkPreviewsEnabled(enabled: Boolean)

    /**
     * The board catch-up cursor of [familyId]: the highest board_seq this
     * device has APPLIED there. Local-only and account-scoped, so it is wiped
     * with the session — and one per family, because a family's board must
     * never be caught up from another's cursor.
     */
    suspend fun setBoardCursor(familyId: Long, seq: Long)

    /**
     * REPLACE the family list and what rides beside it on `GET /me`
     * (docs/protocol.md, "Several families"). The current family, the status
     * and the mirrored switches are the session's to reconcile afterwards —
     * this only stores.
     */
    suspend fun setFamilies(
        families: List<FamilyDto>,
        pendingJoinRequests: List<PendingJoinRequestDto>,
        invitations: List<InvitationDto>,
        memberFamiliesEnabled: Boolean,
        maxFamiliesPerAccount: Int,
        multiFamilyServer: Boolean,
    )

    /** Which family the app shows; null without one. */
    suspend fun setCurrentFamilyId(familyId: Long?)

    /** REPLACE the invitations to this account (a frame, an accept, a decline). */
    suspend fun setInvitations(invitations: List<InvitationDto>)

    /**
     * This account is out of [familyId]: it leaves the list, and its cursors
     * and badge marks go with it — a rejoin starts from a full read.
     */
    suspend fun forgetFamily(familyId: Long)

    /**
     * Move what this device kept for "the family" before several families —
     * the board and pack cursors and the badge marks, stored as single values
     * — under the HOME family, the only one an app from before saw. A no-op
     * once done.
     */
    suspend fun claimLegacyFamilyState(homeFamilyId: Long)

    /**
     * Session teardown: wipe everything EXCEPT the server URL (protocol:
     * "the client wipes local state, keeping the server URL") and the FCM
     * push token — the token identifies the *device*, not the account, so
     * the next login can re-register /devices immediately instead of
     * waiting for Firebase to deliver the token again. The device *id* is
     * account-scoped and is dropped with everything else.
     */
    suspend fun setBoardSeenNoteId(familyId: Long, noteId: Long)

    /** The badge's real mark. Monotonic, like the one above. */
    suspend fun setBoardSeenContentSeq(familyId: Long, seq: Long)

    /**
     * The sticker pack's catch-up cursor of [familyId]: the highest pack_seq
     * this device has APPLIED there. Account- and family-scoped like the
     * board's, and dropped with the family when this member leaves it,
     * because pack seqs are server-wide and another family's pack must never
     * be caught up from this one's mark.
     */
    suspend fun setPackCursor(familyId: Long, seq: Long)

    /**
     * Record what `GET /families/mine` said the pack's ceilings are. Null
     * for either means the server predates packs, and is stored as 0 — a
     * complete state-set, so a server rolled back to an older build takes
     * the sticker button away again.
     */
    suspend fun setPackLimits(maxItems: Int?, maxItemBytes: Long?)

    /**
     * Record what `GET /families/mine` said video messages' limits are. Null
     * for either means the server predates them, stored as 0 — a complete
     * state-set, so a server rolled back takes the video entry away again.
     */
    suspend fun setRoundVideoLimits(maxMs: Long?, maxBytes: Long?)

    /** REPLACE the recently-sent list (newest first). Device-local. */
    suspend fun setPackRecents(itemIds: List<Long>)

    /**
     * Record (or clear) the assistant the server just reported. Account-
     * scoped, so it goes with the session on logout — a different server
     * may have no assistant, or a differently named one.
     */
    suspend fun setMapPreviewsEnabled(enabled: Boolean)

    suspend fun setAssistant(
        userId: Long?,
        displayName: String?,
        vision: Boolean = false,
        images: Boolean = false,
        processor: String? = null,
        /** `assistant.transcribe`: whether recordings can be turned into text here. */
        transcribe: Boolean = false,
        /** `assistant.transcribe_max_bytes`, present only while [transcribe] is. */
        transcribeMaxBytes: Long? = null,
        /** `assistant.lookups`: the providers named; empty or null when there are none. */
        lookups: List<String>? = null,
        /** `assistant.facts`: whether this server keeps facts for the family's assistant. */
        facts: Boolean = false,
    )

    /**
     * Record what `GET /me` — or this member's own answer — said about
     * the assistant question (docs/protocol.md, "Consenting to the
     * assistant"). Unconditional, null included: a withdrawal from
     * another device has to reach this one.
     */
    suspend fun setAssistantConsentAt(at: String?)

    /**
     * Record what `GET /me` — or this member's own answer — said about the
     * lookup question (docs/protocol.md, "Consenting to the assistant",
     * amended 2026-10-03). Unconditional, null included, for
     * [setAssistantConsentAt]'s reason.
     */
    suspend fun setAssistantLookupConsentAt(at: String?)

    /**
     * Record the family's own picture switch, from `GET /families/mine`
     * or from the owner's own PATCH.
     *
     * Unconditional, `false` included: it is a complete state-set like
     * the block list, not a delta. An owner turning it OFF must reach
     * every device, and a guard skipping the false case would leave the
     * composer offering a picture the server would never show.
     */
    suspend fun setFamilyAiVision(enabled: Boolean)

    /** Record the family's history switch, by the same rule. */
    suspend fun setFamilyAiHistory(enabled: Boolean)

    /**
     * Record the family's third switch, by the same rule — `false`
     * included, and especially: the server turns this off whenever
     * `ai_vision` goes off, whether or not this device asked.
     */
    suspend fun setFamilyAiHistoryPhotos(enabled: Boolean)

    /**
     * Record the family's fourth switch — the daily greeting. Bound to none
     * of the others, so unlike the third it can never be turned off by a
     * write this device did not make.
     */
    suspend fun setFamilyAiGreeting(enabled: Boolean)

    /**
     * Record the family's transcripts switch (`ai_transcripts`), from
     * `GET /families/mine`, `GET /me` or the owner's own PATCH.
     * Unconditional, `false` included: an owner turning it off must reach
     * every device, or a bubble would go on offering "Show text" on other
     * members' recordings the server will refuse.
     */
    suspend fun setFamilyAiTranscripts(enabled: Boolean)

    /**
     * Record the family's lookups switch (`ai_lookups`), from
     * `GET /families/mine` or the owner's own PATCH. Unconditional, `false`
     * included.
     */
    suspend fun setFamilyAiLookups(enabled: Boolean)

    /**
     * Record the family's facts switch and who may add facts
     * (`ai_facts`, `ai_facts_editors`), from `GET /families/mine`, `GET /me`
     * or the owner's own PATCH. Unconditional, like the switches above: an
     * owner narrowing who may add must reach every device, or a message's
     * menu would go on offering an Add the server refuses.
     */
    suspend fun setFamilyAiFacts(enabled: Boolean, editors: String)

    /** Record what `GET /me` said about daily greetings on this server. */
    suspend fun setGreetingsEnabled(enabled: Boolean)

    /** Record what `GET /me` said about voice calls on this server. */
    suspend fun setCallsEnabled(enabled: Boolean)

    /** Record what `GET /me` said about VIDEO calls on this server. */
    suspend fun setVideoCallsEnabled(enabled: Boolean)

    /** Record what `GET /me` said about this server taking new families. */
    suspend fun setFamilyRegistrationEnabled(enabled: Boolean)

    /** Record what `GET /me` said about the grace an account without a family gets. */
    suspend fun setFamilylessAccountTtlDays(days: Int)

    /**
     * Record what `GET /me` said about paid families: whether this server
     * charges for new ones, and whether the caller's subscription is active.
     */
    suspend fun setSubscriptions(enabled: Boolean, active: Boolean)

    /**
     * REPLACE the caller's block list with what the server just said.
     *
     * A complete state-set and never a delta, so the empty set is a real
     * value that MUST be written: `blocked_user_ids` is "the one read in
     * this protocol where absence is not allowed to mean 'leave what you
     * hold alone'" (docs/protocol.md, `GET /me`). A guard skipping the
     * empty case is exactly the bug the protocol names — the last unblock
     * would never reach a second device.
     *
     * That is the OPPOSITE of the rule the roster follows, where an absent
     * field never wipes a stored one. Do not copy that idiom here.
     */
    suspend fun setBlockedUserIds(ids: Collection<Long>)

    /** Record what `GET /me` said the operator's family-size ceiling is. */
    suspend fun setMaxFamilyMembers(limit: Int?)

    /** Record the operator's published support contact, or clear it. */
    suspend fun setSupportContact(contact: String?)

    /**
     * Rewrite the not-sent voice messages' index in ONE transaction: [transform]
     * gets what is stored and returns what to store. A transform rather than a
     * setter because a park and a removal can land together, and a
     * read-then-write from either would lose the other's entry.
     */
    suspend fun updateParkedRecordings(transform: (List<ParkedRecording>) -> List<ParkedRecording>)

    /** The recorder's first-time PREVIEW line has been shown on this device (#79, S3.4). */
    suspend fun setRoundPreviewTaught()

    suspend fun resetKeepingServerUrl()
}

/**
 * How fast voice messages play on this device (#79) — 1, 1.5 or 2. Read and
 * written by the now-playing owner (ui/chat/NowPlaying.kt, StoredVoiceSpeed)
 * outside SettingsState, so a change never re-emits the app's settings; named
 * here so a sign-out keeps it with the other voice-message choices.
 */
val VOICE_PLAYBACK_SPEED_KEY = floatPreferencesKey("voice_playback_speed")

@Singleton
class DataStoreSettingsRepository @Inject constructor(
    private val dataStore: DataStore<Preferences>,
) : SettingsRepository {

    private object Keys {
        val SERVER_URL = stringPreferencesKey("server_url")
        /**
         * Stored as strings because Preferences DataStore has no
         * `Set<Long>` key type. Order carries no meaning, so a set rather
         * than a joined string.
         */
        val BLOCKED_USER_IDS = stringSetPreferencesKey("blocked_user_ids")
        val MAX_FAMILY_MEMBERS = intPreferencesKey("max_family_members")
        val SUPPORT_CONTACT = stringPreferencesKey("support_contact")
        val FAMILY_STATUS = stringPreferencesKey("family_status")
        val MY_USER_ID = longPreferencesKey("my_user_id")
        val MY_USERNAME = stringPreferencesKey("my_username")
        val MY_DISPLAY_NAME = stringPreferencesKey("my_display_name")
        val MY_AVATAR_VERSION = longPreferencesKey("my_avatar_version")
        val FAMILY_NAME = stringPreferencesKey("family_name")
        val PUSH_TOKEN = stringPreferencesKey("push_token")
        val PUSH_DEVICE_ID = longPreferencesKey("push_device_id")
        val PUSH_LANGUAGE = stringPreferencesKey("push_language")
        // Stored inverted so a missing key reads as "on".
        val LINK_PREVIEWS_DISABLED = booleanPreferencesKey("link_previews_disabled")
        // The four single values from before several families. Read only by
        // claimLegacyFamilyState, which moves them under the home family and
        // removes them.
        val BOARD_CURSOR = longPreferencesKey("board_cursor")
        // Per family since several families: "id:value" pairs, comma-joined
        // (LongMapCodec) — Preferences DataStore has no map key type.
        val BOARD_CURSORS = stringPreferencesKey("board_cursors")
        val PACK_CURSORS = stringPreferencesKey("pack_cursors")
        val BOARD_SEEN_NOTE_IDS = stringPreferencesKey("board_seen_note_ids")
        val BOARD_SEEN_CONTENT_SEQS = stringPreferencesKey("board_seen_content_seqs")
        // JSON, through FamilyListCodec: small lists of wire objects.
        val FAMILIES = stringPreferencesKey("families")
        val CURRENT_FAMILY_ID = longPreferencesKey("current_family_id")
        val PENDING_JOIN_REQUESTS = stringPreferencesKey("pending_join_requests")
        val INVITATIONS = stringPreferencesKey("invitations")
        val MEMBER_FAMILIES_ENABLED = booleanPreferencesKey("member_families_enabled")
        val MAX_FAMILIES_PER_ACCOUNT = intPreferencesKey("max_families_per_account")
        val MULTI_FAMILY_SERVER = booleanPreferencesKey("multi_family_server")
        val BOARD_SEEN_NOTE_ID = longPreferencesKey("board_seen_note_id")
        // A separate key rather than a reused one: the two numbers come
        // from different spaces — a note id and a board seq — and a device
        // that updates has a meaningful value for the old one and none for
        // the new (BoardBadge.contentMarkSeed).
        val BOARD_SEEN_CONTENT_SEQ = longPreferencesKey("board_seen_content_seq")
        val PACK_CURSOR = longPreferencesKey("pack_cursor")
        val PACK_MAX_ITEMS = intPreferencesKey("pack_max_items")
        val PACK_MAX_ITEM_BYTES = longPreferencesKey("pack_max_item_bytes")
        val ROUND_VIDEO_MAX_MS = longPreferencesKey("round_video_max_ms")
        val ROUND_VIDEO_MAX_BYTES = longPreferencesKey("round_video_max_bytes")
        // One joined string rather than a string SET: the order is the
        // whole meaning of "recent", and a set has none.
        val PACK_RECENTS = stringPreferencesKey("pack_recents")
        val REACTION_RECENTS = stringPreferencesKey("reaction_recents")
        // ReactionUse's own text (#135): pairs, which no key type can hold.
        // Removed wherever REACTION_RECENTS is — it is the same person's.
        val REACTION_USAGE = stringPreferencesKey("reaction_usage")
        // Stored inverted so a missing key reads as "on", like the link
        // preview key above.
        val MAP_PREVIEWS_DISABLED = booleanPreferencesKey("map_previews_disabled")
        val ASSISTANT_USER_ID = longPreferencesKey("assistant_user_id")
        val ASSISTANT_NAME = stringPreferencesKey("assistant_name")
        val ASSISTANT_VISION = booleanPreferencesKey("assistant_vision")
        val ASSISTANT_IMAGES = booleanPreferencesKey("assistant_images")
        val ASSISTANT_PROCESSOR = stringPreferencesKey("assistant_processor")
        val ASSISTANT_TRANSCRIBE = booleanPreferencesKey("assistant_transcribe")
        val ASSISTANT_TRANSCRIBE_MAX_BYTES = longPreferencesKey("assistant_transcribe_max_bytes")
        val ASSISTANT_CONSENT_AT = stringPreferencesKey("assistant_consent_at")
        // One newline-joined string rather than a string SET: the order is
        // the server's (web search, weather, Wikipedia) and a set has none.
        val ASSISTANT_LOOKUPS = stringPreferencesKey("assistant_lookups")
        val ASSISTANT_LOOKUP_CONSENT_AT = stringPreferencesKey("assistant_lookup_consent_at")
        // Stored PLAIN, not inverted like the two preview keys above: this
        // one's default is already `false`, so a missing key and an
        // explicit `false` say the same thing and neither can be read as
        // permission (docs/protocol.md, "Pictures").
        val FAMILY_AI_VISION = booleanPreferencesKey("family_ai_vision")
        // Stored plain and read with the protocol's own default (true) when
        // missing — the only one of the three whose absence means "on".
        val FAMILY_AI_HISTORY = booleanPreferencesKey("family_ai_history")
        // Plain, like FAMILY_AI_VISION and for its reason: a missing key
        // and an explicit `false` say the same thing.
        val FAMILY_AI_HISTORY_PHOTOS = booleanPreferencesKey("family_ai_history_photos")
        // Both plain, for FAMILY_AI_VISION's reason: a missing key and an
        // explicit `false` say the same thing — no greeting.
        val FAMILY_AI_GREETING = booleanPreferencesKey("family_ai_greeting")
        // Plain, for FAMILY_AI_VISION's reason: missing and `false` both
        // mean nobody else's recording is offered.
        val FAMILY_AI_TRANSCRIPTS = booleanPreferencesKey("family_ai_transcripts")
        // Plain, for FAMILY_AI_VISION's reason: missing and `false` both
        // mean nothing is looked up.
        val FAMILY_AI_LOOKUPS = booleanPreferencesKey("family_ai_lookups")
        val FAMILY_AI_FACTS = booleanPreferencesKey("family_ai_facts")
        val FAMILY_AI_FACTS_EDITORS = stringPreferencesKey("family_ai_facts_editors")
        val ASSISTANT_FACTS = booleanPreferencesKey("assistant_facts")
        val GREETINGS_ENABLED = booleanPreferencesKey("greetings_enabled")
        val CALLS_ENABLED = booleanPreferencesKey("calls_enabled")
        val VIDEO_CALLS_ENABLED = booleanPreferencesKey("video_calls_enabled")
        val FAMILY_REGISTRATION_ENABLED = booleanPreferencesKey("family_registration_enabled")
        val FAMILYLESS_ACCOUNT_TTL_DAYS = intPreferencesKey("familyless_account_ttl_days")
        val SUBSCRIPTIONS_ENABLED = booleanPreferencesKey("subscriptions_enabled")
        val SUBSCRIPTION_ACTIVE = booleanPreferencesKey("subscription_active")
        // JSON, through ParkedRecording's own codec: a list of small records,
        // which no Preferences key type can hold. Account-scoped: NOT among
        // the keys resetKeepingServerUrl keeps.
        val PARKED_RECORDINGS = stringPreferencesKey("parked_recordings")
        // Device-scoped (#79): kept by resetKeepingServerUrl, like the
        // preview switches — it is about this phone, not about the account.
        // (The hold's three device keys — review_before_sending,
        // held_release_taught, voice_coach_mark_shown — went with the hold
        // on 2026-10-06; a value a test build stored is never read, and the
        // next sign-out clears it.)
        val ROUND_PREVIEW_TAUGHT = booleanPreferencesKey("round_preview_taught")
    }

    override val state: Flow<SettingsState> = dataStore.data.map { prefs ->
        SettingsState(
            serverUrl = prefs[Keys.SERVER_URL],
            familyStatus = prefs[Keys.FAMILY_STATUS]
                ?.let { raw -> FamilyStatus.entries.firstOrNull { it.name == raw } }
                ?: FamilyStatus.NONE,
            myUserId = prefs[Keys.MY_USER_ID],
            myUsername = prefs[Keys.MY_USERNAME],
            myDisplayName = prefs[Keys.MY_DISPLAY_NAME],
            familyName = prefs[Keys.FAMILY_NAME],
            myAvatarVersion = prefs[Keys.MY_AVATAR_VERSION] ?: 0,
            pushToken = prefs[Keys.PUSH_TOKEN],
            pushDeviceId = prefs[Keys.PUSH_DEVICE_ID],
            pushLanguage = prefs[Keys.PUSH_LANGUAGE],
            // `toLongOrNull` rather than `toLong`: a corrupt entry must
            // not throw inside the map every screen collects.
            maxFamilyMembers = prefs[Keys.MAX_FAMILY_MEMBERS],
            supportContact = prefs[Keys.SUPPORT_CONTACT],
            blockedUserIds = prefs[Keys.BLOCKED_USER_IDS]
                ?.mapNotNull(String::toLongOrNull)
                ?.toSet()
                .orEmpty(),
            linkPreviewsEnabled = prefs[Keys.LINK_PREVIEWS_DISABLED] != true,
            boardCursors = LongMapCodec.decode(prefs[Keys.BOARD_CURSORS]),
            boardSeenNoteIds = LongMapCodec.decode(prefs[Keys.BOARD_SEEN_NOTE_IDS]),
            boardSeenContentSeqs = LongMapCodec.decode(prefs[Keys.BOARD_SEEN_CONTENT_SEQS]),
            packCursors = LongMapCodec.decode(prefs[Keys.PACK_CURSORS]),
            families = FamilyListCodec.decodeFamilies(prefs[Keys.FAMILIES]),
            currentFamilyId = prefs[Keys.CURRENT_FAMILY_ID],
            pendingJoinRequests = FamilyListCodec.decodePending(prefs[Keys.PENDING_JOIN_REQUESTS]),
            invitations = FamilyListCodec.decodeInvitations(prefs[Keys.INVITATIONS]),
            memberFamiliesEnabled = prefs[Keys.MEMBER_FAMILIES_ENABLED] == true,
            maxFamiliesPerAccount = prefs[Keys.MAX_FAMILIES_PER_ACCOUNT] ?: 0,
            multiFamilyServer = prefs[Keys.MULTI_FAMILY_SERVER] == true,
            packMaxItems = prefs[Keys.PACK_MAX_ITEMS] ?: 0,
            packMaxItemBytes = prefs[Keys.PACK_MAX_ITEM_BYTES] ?: 0L,
            roundVideoMaxMs = prefs[Keys.ROUND_VIDEO_MAX_MS] ?: 0L,
            roundVideoMaxBytes = prefs[Keys.ROUND_VIDEO_MAX_BYTES] ?: 0L,
            // `toLongOrNull`, for the block list's reason: a corrupt entry
            // must not throw inside the map every screen collects.
            packRecents = prefs[Keys.PACK_RECENTS]
                ?.split(',')
                ?.mapNotNull(String::toLongOrNull)
                .orEmpty(),
            mapPreviewsEnabled = prefs[Keys.MAP_PREVIEWS_DISABLED] != true,
            assistantUserId = prefs[Keys.ASSISTANT_USER_ID],
            assistantName = prefs[Keys.ASSISTANT_NAME],
            assistantVision = prefs[Keys.ASSISTANT_VISION] == true,
            assistantImages = prefs[Keys.ASSISTANT_IMAGES] == true,
            assistantProcessor = prefs[Keys.ASSISTANT_PROCESSOR],
            assistantTranscribe = prefs[Keys.ASSISTANT_TRANSCRIBE] == true,
            assistantTranscribeMaxBytes = prefs[Keys.ASSISTANT_TRANSCRIBE_MAX_BYTES] ?: 0L,
            assistantConsentAt = prefs[Keys.ASSISTANT_CONSENT_AT],
            assistantLookups = prefs[Keys.ASSISTANT_LOOKUPS]
                ?.split('\n')
                ?.filter { it.isNotBlank() }
                .orEmpty(),
            assistantLookupConsentAt = prefs[Keys.ASSISTANT_LOOKUP_CONSENT_AT],
            assistantFacts = prefs[Keys.ASSISTANT_FACTS] == true,
            familyAiVision = prefs[Keys.FAMILY_AI_VISION] == true,
            familyAiHistory = prefs[Keys.FAMILY_AI_HISTORY] ?: true,
            familyAiHistoryPhotos = prefs[Keys.FAMILY_AI_HISTORY_PHOTOS] == true,
            familyAiGreeting = prefs[Keys.FAMILY_AI_GREETING] == true,
            familyAiTranscripts = prefs[Keys.FAMILY_AI_TRANSCRIPTS] == true,
            familyAiLookups = prefs[Keys.FAMILY_AI_LOOKUPS] == true,
            familyAiFacts = prefs[Keys.FAMILY_AI_FACTS] == true,
            familyAiFactsEditors = prefs[Keys.FAMILY_AI_FACTS_EDITORS] ?: "owner",
            greetingsEnabled = prefs[Keys.GREETINGS_ENABLED] == true,
            callsEnabled = prefs[Keys.CALLS_ENABLED] == true,
            videoCallsEnabled = prefs[Keys.VIDEO_CALLS_ENABLED] == true,
            familyRegistrationEnabled = prefs[Keys.FAMILY_REGISTRATION_ENABLED] != false,
            familylessAccountTtlDays = prefs[Keys.FAMILYLESS_ACCOUNT_TTL_DAYS] ?: 0,
            subscriptionsEnabled = prefs[Keys.SUBSCRIPTIONS_ENABLED] == true,
            subscriptionActive = prefs[Keys.SUBSCRIPTION_ACTIVE] == true,
            // Never throws: a corrupt index reads as empty, like the block
            // list's `toLongOrNull`, and the sweep reclaims the files.
            parkedRecordings = ParkedRecording.decode(prefs[Keys.PARKED_RECORDINGS]),
            roundPreviewTaught = prefs[Keys.ROUND_PREVIEW_TAUGHT] == true,
        )
    }

    private fun Preferences.reactionScope() =
        ReactionRecents.Scope.of(this[Keys.SERVER_URL], this[Keys.MY_USER_ID])

    private fun Preferences.recentReactions() =
        this[Keys.REACTION_RECENTS]?.split(',').orEmpty()

    override val reactionRecents: Flow<ReactionRecents> = dataStore.data
        .map { prefs -> ReactionRecents(prefs.reactionScope(), prefs.recentReactions()) }
        .distinctUntilChanged()

    override suspend fun recordRecentReaction(scope: ReactionRecents.Scope, emoji: String) {
        try {
            dataStore.edit { prefs ->
                if (prefs.reactionScope() != scope) return@edit
                prefs[Keys.REACTION_RECENTS] = (listOf(emoji) + prefs.recentReactions())
                    .distinctBy(::reactionEmojiKey).take(24).joinToString(",")
            }
        } catch (_: IOException) {
            // Local picker history must not interfere with sending the reaction.
        }
    }

    override val reactionUsage: Flow<List<ReactionUse>> = dataStore.data
        .map { prefs -> ReactionUse.decode(prefs[Keys.REACTION_USAGE]) }
        .distinctUntilChanged()

    override suspend fun recordReactionUse(scope: ReactionRecents.Scope, emoji: String) {
        try {
            dataStore.edit { prefs ->
                if (prefs.reactionScope() != scope) return@edit
                val stored = ReactionUse.decode(prefs[Keys.REACTION_USAGE])
                val usage = ReactionUsage.with(stored, emoji)
                // A pick the rule does not count (the quick set) is not a write.
                if (usage != stored) prefs[Keys.REACTION_USAGE] = ReactionUse.encode(usage)
            }
        } catch (_: IOException) {
            // Local habits must not interfere with sending the reaction.
        }
    }

    override suspend fun setServerUrl(url: String) {
        dataStore.edit {
            if (it[Keys.SERVER_URL] != url) {
                it.remove(Keys.REACTION_RECENTS)
                it.remove(Keys.REACTION_USAGE)
            }
            it[Keys.SERVER_URL] = url
        }
    }

    override suspend fun setFamilyStatus(status: FamilyStatus) {
        dataStore.edit { it[Keys.FAMILY_STATUS] = status.name }
    }

    override suspend fun setProfile(
        userId: Long,
        username: String,
        displayName: String,
        avatarVersion: Long,
    ) {
        dataStore.edit {
            if (it[Keys.MY_USER_ID] != userId) {
                it.remove(Keys.REACTION_RECENTS)
                it.remove(Keys.REACTION_USAGE)
            }
            it[Keys.MY_USER_ID] = userId
            it[Keys.MY_USERNAME] = username
            it[Keys.MY_DISPLAY_NAME] = displayName
            it[Keys.MY_AVATAR_VERSION] = avatarVersion
        }
    }

    override suspend fun setMyAvatarVersion(version: Long) {
        dataStore.edit { it[Keys.MY_AVATAR_VERSION] = version }
    }

    override suspend fun setFamilyName(name: String?) {
        dataStore.edit {
            if (name == null) it.remove(Keys.FAMILY_NAME) else it[Keys.FAMILY_NAME] = name
        }
    }

    override suspend fun setPushToken(token: String?) {
        dataStore.edit {
            if (token == null) it.remove(Keys.PUSH_TOKEN) else it[Keys.PUSH_TOKEN] = token
        }
    }

    override suspend fun setPushDeviceId(deviceId: Long?) {
        dataStore.edit {
            if (deviceId == null) it.remove(Keys.PUSH_DEVICE_ID) else it[Keys.PUSH_DEVICE_ID] = deviceId
        }
    }

    override suspend fun setPushLanguage(language: String?) {
        dataStore.edit {
            if (language == null) it.remove(Keys.PUSH_LANGUAGE) else it[Keys.PUSH_LANGUAGE] = language
        }
    }

    override suspend fun setLinkPreviewsEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.LINK_PREVIEWS_DISABLED] = !enabled }
    }

    override suspend fun setBoardCursor(familyId: Long, seq: Long) {
        dataStore.edit { prefs -> prefs.putInMap(Keys.BOARD_CURSORS, familyId, seq) }
    }

    override suspend fun setFamilies(
        families: List<FamilyDto>,
        pendingJoinRequests: List<PendingJoinRequestDto>,
        invitations: List<InvitationDto>,
        memberFamiliesEnabled: Boolean,
        maxFamiliesPerAccount: Int,
        multiFamilyServer: Boolean,
    ) {
        dataStore.edit { prefs ->
            prefs[Keys.FAMILIES] = FamilyListCodec.encodeFamilies(families)
            prefs[Keys.PENDING_JOIN_REQUESTS] = FamilyListCodec.encodePending(pendingJoinRequests)
            prefs[Keys.INVITATIONS] = FamilyListCodec.encodeInvitations(invitations)
            prefs[Keys.MEMBER_FAMILIES_ENABLED] = memberFamiliesEnabled
            prefs[Keys.MAX_FAMILIES_PER_ACCOUNT] = maxFamiliesPerAccount
            prefs[Keys.MULTI_FAMILY_SERVER] = multiFamilyServer
        }
    }

    override suspend fun setCurrentFamilyId(familyId: Long?) {
        dataStore.edit { prefs ->
            if (familyId == null) prefs.remove(Keys.CURRENT_FAMILY_ID) else prefs[Keys.CURRENT_FAMILY_ID] = familyId
        }
    }

    override suspend fun setInvitations(invitations: List<InvitationDto>) {
        dataStore.edit { it[Keys.INVITATIONS] = FamilyListCodec.encodeInvitations(invitations) }
    }

    override suspend fun forgetFamily(familyId: Long) {
        dataStore.edit { prefs ->
            val families = FamilyListCodec.decodeFamilies(prefs[Keys.FAMILIES])
            prefs[Keys.FAMILIES] = FamilyListCodec.encodeFamilies(families.filter { it.id != familyId })
            for (key in listOf(Keys.BOARD_CURSORS, Keys.PACK_CURSORS, Keys.BOARD_SEEN_NOTE_IDS, Keys.BOARD_SEEN_CONTENT_SEQS)) {
                prefs[key] = LongMapCodec.encode(LongMapCodec.decode(prefs[key]) - familyId)
            }
        }
    }

    override suspend fun claimLegacyFamilyState(homeFamilyId: Long) {
        dataStore.edit { prefs ->
            fun move(legacy: Preferences.Key<Long>, map: Preferences.Key<String>) {
                val value = prefs[legacy] ?: return
                val held = LongMapCodec.decode(prefs[map])
                if (homeFamilyId !in held) prefs[map] = LongMapCodec.encode(held + (homeFamilyId to value))
                prefs.remove(legacy)
            }
            move(Keys.BOARD_CURSOR, Keys.BOARD_CURSORS)
            move(Keys.PACK_CURSOR, Keys.PACK_CURSORS)
            move(Keys.BOARD_SEEN_NOTE_ID, Keys.BOARD_SEEN_NOTE_IDS)
            move(Keys.BOARD_SEEN_CONTENT_SEQ, Keys.BOARD_SEEN_CONTENT_SEQS)
        }
    }

    override suspend fun setBoardSeenNoteId(familyId: Long, noteId: Long) {
        dataStore.edit { prefs ->
            // Never goes backwards: two screens marking it at once must not
            // resurrect a badge that was already cleared.
            val current = LongMapCodec.decode(prefs[Keys.BOARD_SEEN_NOTE_IDS])[familyId] ?: 0L
            if (noteId > current) prefs.putInMap(Keys.BOARD_SEEN_NOTE_IDS, familyId, noteId)
        }
    }

    override suspend fun setBoardSeenContentSeq(familyId: Long, seq: Long) {
        dataStore.edit { prefs ->
            val current = LongMapCodec.decode(prefs[Keys.BOARD_SEEN_CONTENT_SEQS])[familyId] ?: 0L
            if (seq > current) prefs.putInMap(Keys.BOARD_SEEN_CONTENT_SEQS, familyId, seq)
        }
    }

    override suspend fun setPackCursor(familyId: Long, seq: Long) {
        dataStore.edit { prefs -> prefs.putInMap(Keys.PACK_CURSORS, familyId, seq) }
    }

    private fun androidx.datastore.preferences.core.MutablePreferences.putInMap(
        key: Preferences.Key<String>,
        familyId: Long,
        value: Long,
    ) {
        this[key] = LongMapCodec.encode(LongMapCodec.decode(this[key]) + (familyId to value))
    }

    override suspend fun setPackLimits(maxItems: Int?, maxItemBytes: Long?) {
        dataStore.edit {
            it[Keys.PACK_MAX_ITEMS] = maxItems ?: 0
            it[Keys.PACK_MAX_ITEM_BYTES] = maxItemBytes ?: 0L
        }
    }

    override suspend fun setRoundVideoLimits(maxMs: Long?, maxBytes: Long?) {
        dataStore.edit {
            // Both or neither: one without the other is not a server that has them.
            val limits = RoundVideoLimits.of(maxMs, maxBytes)
            it[Keys.ROUND_VIDEO_MAX_MS] = limits?.maxMs ?: 0L
            it[Keys.ROUND_VIDEO_MAX_BYTES] = limits?.maxBytes ?: 0L
        }
    }

    override suspend fun setPackRecents(itemIds: List<Long>) {
        dataStore.edit { it[Keys.PACK_RECENTS] = itemIds.joinToString(",") }
    }

    override suspend fun setMapPreviewsEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.MAP_PREVIEWS_DISABLED] = !enabled }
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
        dataStore.edit { prefs ->
            if (userId != null && displayName != null) {
                prefs[Keys.ASSISTANT_USER_ID] = userId
                prefs[Keys.ASSISTANT_NAME] = displayName
                prefs[Keys.ASSISTANT_VISION] = vision
                prefs[Keys.ASSISTANT_IMAGES] = images
                // A server that named nobody leaves this cleared, which
                // is what turns the assistant off in this client.
                if (processor.isNullOrBlank()) {
                    prefs.remove(Keys.ASSISTANT_PROCESSOR)
                } else {
                    prefs[Keys.ASSISTANT_PROCESSOR] = processor
                }
                prefs[Keys.ASSISTANT_TRANSCRIBE] = transcribe
                if (transcribe) {
                    // Absent while transcribe is true means the
                    // protocol's default (docs/protocol.md, "Transcripts
                    // on request").
                    prefs[Keys.ASSISTANT_TRANSCRIBE_MAX_BYTES] =
                        transcribeMaxBytes ?: AssistantDto.DEFAULT_TRANSCRIBE_MAX_BYTES
                } else {
                    prefs.remove(Keys.ASSISTANT_TRANSCRIBE_MAX_BYTES)
                }
                // Absent and empty are the same answer: nobody to name.
                val named = lookups.orEmpty().map { it.trim() }.filter { it.isNotEmpty() }
                if (named.isEmpty()) {
                    prefs.remove(Keys.ASSISTANT_LOOKUPS)
                } else {
                    prefs[Keys.ASSISTANT_LOOKUPS] = named.joinToString("\n")
                }
                prefs[Keys.ASSISTANT_FACTS] = facts
            } else {
                // Cleared rather than left stale: a server that turned the
                // assistant off must stop offering `@ai` on the next resync.
                // The two capabilities go with it — an absent assistant has
                // none, and a stale `true` would offer a picture surface on
                // a server that has no assistant at all.
                prefs.remove(Keys.ASSISTANT_USER_ID)
                prefs.remove(Keys.ASSISTANT_NAME)
                prefs.remove(Keys.ASSISTANT_VISION)
                prefs.remove(Keys.ASSISTANT_IMAGES)
                prefs.remove(Keys.ASSISTANT_PROCESSOR)
                prefs.remove(Keys.ASSISTANT_TRANSCRIBE)
                prefs.remove(Keys.ASSISTANT_TRANSCRIBE_MAX_BYTES)
                prefs.remove(Keys.ASSISTANT_LOOKUPS)
                prefs.remove(Keys.ASSISTANT_FACTS)
            }
        }
    }

    override suspend fun setAssistantConsentAt(at: String?) {
        dataStore.edit { prefs ->
            if (at.isNullOrBlank()) {
                prefs.remove(Keys.ASSISTANT_CONSENT_AT)
            } else {
                prefs[Keys.ASSISTANT_CONSENT_AT] = at
            }
        }
    }

    override suspend fun setAssistantLookupConsentAt(at: String?) {
        dataStore.edit { prefs ->
            if (at.isNullOrBlank()) {
                prefs.remove(Keys.ASSISTANT_LOOKUP_CONSENT_AT)
            } else {
                prefs[Keys.ASSISTANT_LOOKUP_CONSENT_AT] = at
            }
        }
    }

    override suspend fun setFamilyAiVision(enabled: Boolean) {
        // Unconditional, false included. See the interface.
        dataStore.edit { it[Keys.FAMILY_AI_VISION] = enabled }
    }

    override suspend fun setFamilyAiHistory(enabled: Boolean) {
        dataStore.edit { it[Keys.FAMILY_AI_HISTORY] = enabled }
    }

    override suspend fun setFamilyAiHistoryPhotos(enabled: Boolean) {
        // Unconditional, false included. See the interface.
        dataStore.edit { it[Keys.FAMILY_AI_HISTORY_PHOTOS] = enabled }
    }

    override suspend fun setFamilyAiGreeting(enabled: Boolean) {
        dataStore.edit { it[Keys.FAMILY_AI_GREETING] = enabled }
    }

    override suspend fun setFamilyAiTranscripts(enabled: Boolean) {
        // Unconditional, false included. See the interface.
        dataStore.edit { it[Keys.FAMILY_AI_TRANSCRIPTS] = enabled }
    }

    override suspend fun setFamilyAiLookups(enabled: Boolean) {
        // Unconditional, false included. See the interface.
        dataStore.edit { it[Keys.FAMILY_AI_LOOKUPS] = enabled }
    }

    override suspend fun setFamilyAiFacts(enabled: Boolean, editors: String) {
        // Unconditional, false included. See the interface.
        dataStore.edit {
            it[Keys.FAMILY_AI_FACTS] = enabled
            it[Keys.FAMILY_AI_FACTS_EDITORS] = editors
        }
    }

    override suspend fun setGreetingsEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.GREETINGS_ENABLED] = enabled }
    }

    override suspend fun setCallsEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.CALLS_ENABLED] = enabled }
    }

    override suspend fun setVideoCallsEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.VIDEO_CALLS_ENABLED] = enabled }
    }

    override suspend fun setFamilyRegistrationEnabled(enabled: Boolean) {
        dataStore.edit { it[Keys.FAMILY_REGISTRATION_ENABLED] = enabled }
    }

    override suspend fun setFamilylessAccountTtlDays(days: Int) {
        dataStore.edit { it[Keys.FAMILYLESS_ACCOUNT_TTL_DAYS] = days }
    }

    override suspend fun setSubscriptions(enabled: Boolean, active: Boolean) {
        dataStore.edit {
            it[Keys.SUBSCRIPTIONS_ENABLED] = enabled
            it[Keys.SUBSCRIPTION_ACTIVE] = active
        }
    }

    override suspend fun setBlockedUserIds(ids: Collection<Long>) {
        // Unconditional, empty set included. See the interface.
        dataStore.edit { it[Keys.BLOCKED_USER_IDS] = ids.map(Long::toString).toSet() }
    }

    override suspend fun setMaxFamilyMembers(limit: Int?) {
        dataStore.edit { prefs ->
            if (limit == null) prefs.remove(Keys.MAX_FAMILY_MEMBERS) else prefs[Keys.MAX_FAMILY_MEMBERS] = limit
        }
    }

    override suspend fun setSupportContact(contact: String?) {
        dataStore.edit { prefs ->
            if (contact.isNullOrEmpty()) prefs.remove(Keys.SUPPORT_CONTACT) else prefs[Keys.SUPPORT_CONTACT] = contact
        }
    }

    override suspend fun updateParkedRecordings(
        transform: (List<ParkedRecording>) -> List<ParkedRecording>,
    ) {
        dataStore.edit { prefs ->
            val next = transform(ParkedRecording.decode(prefs[Keys.PARKED_RECORDINGS]))
            if (next.isEmpty()) {
                prefs.remove(Keys.PARKED_RECORDINGS)
            } else {
                prefs[Keys.PARKED_RECORDINGS] = ParkedRecording.encode(next)
            }
        }
    }

    override suspend fun setRoundPreviewTaught() {
        dataStore.edit { it[Keys.ROUND_PREVIEW_TAUGHT] = true }
    }

    override suspend fun resetKeepingServerUrl() {
        dataStore.edit { prefs ->
            val keepUrl = prefs[Keys.SERVER_URL]
            // Device-scoped, not account-scoped — see the interface doc.
            val keepPushToken = prefs[Keys.PUSH_TOKEN]
            // Likewise device-scoped, and a PRIVACY choice: a logout —
            // or any 401 — silently turning link previews back on would
            // start contacting third-party sites the user opted out of.
            val keepLinkPreviews = prefs[Keys.LINK_PREVIEWS_DISABLED]
            // Same reasoning as the line above, and the same consequence if
            // it is dropped: a logout — or any 401 — silently turning map
            // previews back on would resume asking Google for tiles that
            // this person opted out of.
            val keepMapPreviews = prefs[Keys.MAP_PREVIEWS_DISABLED]
            // The recorder's first-time line is this DEVICE's (#79): a
            // sign-out must not teach the same hand twice.
            val keepRoundPreviewTaught = prefs[Keys.ROUND_PREVIEW_TAUGHT]
            // The voice-message speed is this device's too (#79).
            val keepVoiceSpeed = prefs[VOICE_PLAYBACK_SPEED_KEY]
            prefs.clear()
            keepUrl?.let { prefs[Keys.SERVER_URL] = it }
            keepPushToken?.let { prefs[Keys.PUSH_TOKEN] = it }
            keepLinkPreviews?.let { prefs[Keys.LINK_PREVIEWS_DISABLED] = it }
            keepMapPreviews?.let { prefs[Keys.MAP_PREVIEWS_DISABLED] = it }
            keepRoundPreviewTaught?.let { prefs[Keys.ROUND_PREVIEW_TAUGHT] = it }
            keepVoiceSpeed?.let { prefs[VOICE_PLAYBACK_SPEED_KEY] = it }
        }
    }
}

/**
 * A small `Map<Long, Long>` as one Preferences string, `"3:88,5:12"`. Never
 * throws: an unreadable pair is skipped, so a corrupt entry costs a full
 * read rather than a crash inside the map every screen collects.
 */
object LongMapCodec {
    fun encode(map: Map<Long, Long>): String =
        map.entries.sortedBy { it.key }.joinToString(",") { "${it.key}:${it.value}" }

    fun decode(raw: String?): Map<Long, Long> =
        raw.orEmpty().split(',').mapNotNull { pair ->
            val key = pair.substringBefore(':', "").trim().toLongOrNull()
            val value = pair.substringAfter(':', "").trim().toLongOrNull()
            if (key != null && value != null) key to value else null
        }.toMap()
}

/**
 * The family list and what rides beside it, as JSON in one Preferences
 * string each — the wire's own objects, so nothing is lost between `/me` and
 * the next launch. Never throws: unreadable reads as empty, and the next
 * `/me` writes it again.
 */
object FamilyListCodec {
    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = false
    }
    private val families = ListSerializer(FamilyDto.serializer())
    private val pending = ListSerializer(PendingJoinRequestDto.serializer())
    private val invitations = ListSerializer(InvitationDto.serializer())

    fun encodeFamilies(list: List<FamilyDto>): String = json.encodeToString(families, list)
    fun encodePending(list: List<PendingJoinRequestDto>): String = json.encodeToString(pending, list)
    fun encodeInvitations(list: List<InvitationDto>): String = json.encodeToString(invitations, list)

    fun decodeFamilies(raw: String?): List<FamilyDto> = decode(raw) { json.decodeFromString(families, it) }
    fun decodePending(raw: String?): List<PendingJoinRequestDto> = decode(raw) { json.decodeFromString(pending, it) }
    fun decodeInvitations(raw: String?): List<InvitationDto> =
        decode(raw) { json.decodeFromString(invitations, it) }

    private inline fun <T> decode(raw: String?, read: (String) -> List<T>): List<T> {
        if (raw.isNullOrBlank()) return emptyList()
        return runCatching { read(raw) }.getOrDefault(emptyList())
    }
}
