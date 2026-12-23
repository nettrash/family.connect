/*
 * ThreadScreen.kt
 * Family Connect (Android)
 *
 * A chain of replies on a screen of its own (docs/protocol.md, "Threads"):
 * the root at the top, the replies below it in order, a composer at the
 * bottom whose sends answer the root.
 *
 * WHY THE CHAT'S OWN BUBBLE. Rows draw with the chat's MessageBubble — the
 * same balloons, the same quotes, the same hidden-row rule for a blocked
 * member, the same reactions and polls — because a second, simpler
 * renderer here is a second place for those rules to drift.
 *
 * iOS counterpart: Views/ThreadView.swift
 */

package me.nettrash.familyconnect.ui.thread

import android.content.ClipData
import android.content.Intent
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.toClipEntry
import kotlinx.coroutines.delay
import me.nettrash.familyconnect.data.settings.ReactionRecents
import me.nettrash.familyconnect.ui.chat.HIGHLIGHT_MS
import me.nettrash.familyconnect.ui.chat.ReactionPickerPopup
import me.nettrash.familyconnect.ui.chat.ReactionPickerTarget
import me.nettrash.familyconnect.ui.chat.ReactionSearchSheet
import me.nettrash.familyconnect.ui.chat.ReactionUsage
import me.nettrash.familyconnect.ui.chat.ReportTarget
import me.nettrash.familyconnect.ui.chat.SafetyRules
import me.nettrash.familyconnect.ui.chat.SendRefusals
import me.nettrash.familyconnect.ui.chat.jumpTint
import me.nettrash.familyconnect.ui.chat.roundOf
import me.nettrash.familyconnect.ui.components.AssistantReportSheet
import me.nettrash.familyconnect.ui.components.BusyButtonContent
import me.nettrash.familyconnect.ui.components.DestructiveTextButton
import me.nettrash.familyconnect.ui.components.ReportSheet
import android.widget.Toast
import me.nettrash.familyconnect.ui.components.ProseKeyboard
import me.nettrash.familyconnect.ui.chat.LocalTranscripts
import androidx.compose.runtime.CompositionLocalProvider
import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.TextButton
import androidx.compose.ui.text.style.TextAlign
import me.nettrash.familyconnect.ui.components.OfflineBanner
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableStateSetOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.ui.components.AttachmentAlbum
import me.nettrash.familyconnect.ui.chat.AttachmentViewer
import me.nettrash.familyconnect.ui.chat.ChatListItem
import me.nettrash.familyconnect.ui.chat.DateSeparatorPill
import me.nettrash.familyconnect.ui.chat.MessageBubble
import me.nettrash.familyconnect.ui.chat.NoLinkPreviews
import me.nettrash.familyconnect.ui.components.LocalMotionHold
import me.nettrash.familyconnect.util.AttachmentSaving
import me.nettrash.familyconnect.util.GroupRules
import me.nettrash.familyconnect.util.MemberMention
import me.nettrash.familyconnect.ui.chat.MentionSuggestionsRow
import me.nettrash.familyconnect.ui.chat.ComposerKeys
import me.nettrash.familyconnect.ui.chat.ComposerPill
import me.nettrash.familyconnect.ui.chat.ComposerPillMinHeight
import me.nettrash.familyconnect.ui.chat.ComposerSlot
import me.nettrash.familyconnect.ui.chat.RecordSendButton
import me.nettrash.familyconnect.ui.chat.SLOT_LEVELLING
import me.nettrash.familyconnect.ui.chat.StickerFieldButton
import me.nettrash.familyconnect.ui.chat.composerAction
import me.nettrash.familyconnect.ui.chat.composerFieldColors
import me.nettrash.familyconnect.ui.chat.composerFieldPadding
import me.nettrash.familyconnect.ui.components.ConversationColumn
import me.nettrash.familyconnect.ui.components.conversationComposerColumn
import me.nettrash.familyconnect.ui.chat.openWithSystem
import me.nettrash.familyconnect.ui.chat.rememberDocumentSave
import me.nettrash.familyconnect.ui.chat.shareWithSystem
import me.nettrash.familyconnect.ui.components.AssistantConsentDialog
import me.nettrash.familyconnect.ui.components.EmojiTypingInput
import me.nettrash.familyconnect.ui.stickers.StickerNotices
import me.nettrash.familyconnect.ui.stickers.StickerPanelSheet
import me.nettrash.familyconnect.ui.stickers.StickerPreviewDialog
import me.nettrash.familyconnect.ui.stickers.StickerViewModel
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ThreadScreen(
    chatId: Long,
    rootId: Long,
    onBack: () -> Unit,
    /** Open another chat — the one-to-one a tapped mention leads to. */
    onOpenChat: (Long) -> Unit = {},
    /**
     * The chat itself went (ThreadViewModel.chatGone): leave past it, since
     * the conversation underneath is gone too. Plain Back by default.
     */
    onChatGone: () -> Unit = onBack,
    viewModel: ThreadViewModel = hiltViewModel(),
    /**
     * The family's chat stickers: the panel in this screen's composer, and
     * the larger view a tapped sticker opens (docs/protocol.md, "Sticker
     * pack").
     */
    stickerViewModel: StickerViewModel = hiltViewModel(),
) {
    val items by viewModel.items.collectAsStateWithLifecycle()
    // Leave when the chat itself goes — ChatScreen's rule, for a thread of a
    // group left, removed from or deleted (docs/protocol.md, "Groups").
    val chatGone by viewModel.chatGone.collectAsStateWithLifecycle()
    val currentOnChatGone by rememberUpdatedState(onChatGone)
    LaunchedEffect(chatGone) {
        if (chatGone) currentOnChatGone()
    }
    var viewingSticker by remember { mutableStateOf<AttachmentDto?>(null) }
    // Null on a server that predates packs, and then no button is drawn.
    val stickerLimits by stickerViewModel.limits.collectAsStateWithLifecycle()
    var stickerPanelOpen by rememberSaveable { mutableStateOf(false) }
    val assistantConsentAsk by viewModel.assistantConsentAsk.collectAsStateWithLifecycle()
    StickerNotices(stickerViewModel)
    val state by viewModel.state.collectAsStateWithLifecycle()
    val chat by viewModel.chat.collectAsStateWithLifecycle()
    val myUserId by viewModel.myUserId.collectAsStateWithLifecycle()
    val memberNames by viewModel.memberNames.collectAsStateWithLifecycle()
    val memberAvatars by viewModel.memberAvatars.collectAsStateWithLifecycle()
    val blockedUserIds by viewModel.blockedUserIds.collectAsStateWithLifecycle()
    // Narrowed to the group's members in a group (GroupRules.mentionRoster).
    val mentionRoster by viewModel.nameableRoster.collectAsStateWithLifecycle()
    val mapPreviewsEnabled by viewModel.mapPreviewsEnabled.collectAsStateWithLifecycle()
    // Rows this reader has peeked at: per row, per screen, never stored —
    // the chat's own reveal (protocol.md, "Blocking a member").
    val revealedMessages = remember { mutableStateSetOf<String>() }
    // The reply's text, kept across a rotation. Accepting "@Anna " puts the
    // caret after the name (setTextAndPlaceCursorAtEnd): left where it sat
    // after "@An", the next keystroke would split the token the server
    // checks for (docs/protocol.md, "Mentioning a member").
    val draft = rememberTextFieldState()
    // Emoji as you type (#101): the live replacement a Backspace takes back.
    val replyEmoji = remember { EmojiTypingInput() }
    // The Send disc's own focus, as the chat's slot has one.
    val sendFocus = remember { FocusRequester() }
    var viewingAlbum by remember { mutableStateOf<AttachmentAlbum?>(null) }
    var pendingSave by remember { mutableStateOf<Pair<AttachmentDto, String>?>(null) }
    val context = LocalContext.current
    val resources = LocalResources.current
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    // The chat's message menu, in the thread too (#209): the long-press
    // capsule and its full picker, Retry/Delete for a reply that failed, a
    // tapped quote's jump, the edit dialog and the report sheets. Before,
    // a long press and a tap on "Failed" did nothing here.
    val haptics = LocalHapticFeedback.current
    val clipboard = LocalClipboard.current
    val clipLabel = stringResource(R.string.s_message)
    val copiedLabel = stringResource(R.string.s_copied)
    val memberFallbackName = stringResource(R.string.s_someone)
    var pickerTarget by remember { mutableStateOf<ReactionPickerTarget?>(null) }
    var fullPickerTarget by remember { mutableStateOf<ChatListItem.MessageItem?>(null) }
    var failedActionTarget by remember { mutableStateOf<String?>(null) }
    var editTarget by remember { mutableStateOf<Pair<Long, String>?>(null) }
    var reportTarget by remember { mutableStateOf<ReportTarget?>(null) }
    var assistantReportTarget by remember { mutableStateOf<Long?>(null) }
    var highlightedMessageId by remember { mutableStateOf<Long?>(null) }
    val composerFocus = remember { FocusRequester() }
    val recentReactions by viewModel.recentReactions.collectAsStateWithLifecycle(ReactionRecents())
    val reactionUsage by viewModel.reactionUsage.collectAsStateWithLifecycle(emptyList())
    val assistantUserId by viewModel.assistantUserId.collectAsStateWithLifecycle()
    val supportContact by viewModel.supportContact.collectAsStateWithLifecycle()
    val sendRefusals by viewModel.sendRefusals.collectAsStateWithLifecycle()
    // A tapped quote scrolls to the message it quotes, tinted for a moment,
    // when that message is in this chain — the chat's jump.
    val jumpTo: (Long) -> Unit = { serverId ->
        val index = items.indexOfFirst { it is ChatListItem.MessageItem && it.entity.serverId == serverId }
        if (index >= 0) {
            scope.launch {
                listState.animateScrollToItem(index)
                highlightedMessageId = serverId
                delay(HIGHLIGHT_MS)
                if (highlightedMessageId == serverId) highlightedMessageId = null
            }
        }
    }
    // The chat's rule for moving pictures, here too: they hold still while
    // the chain scrolls or a viewer is over it (ui/components/MotionHold.kt).
    val motionHold = remember {
        derivedStateOf { listState.isScrollInProgress || viewingAlbum != null || viewingSticker != null }
    }
    val hasRoot = items.any { it is ChatListItem.MessageItem && it.entity.serverId == rootId }

    LaunchedEffect(chatId, rootId) { viewModel.start(chatId, rootId) }
    // New replies land at the end. The thread opens there, and follows a new
    // one down only when it is the reader's own or the reader is already at
    // the bottom (#209, [threadFollowsNewest]) — the chat's rule. Before, every
    // reply pulled the reader down from wherever they were reading.
    val newestMessage by remember {
        derivedStateOf { items.lastOrNull { it is ChatListItem.MessageItem } as? ChatListItem.MessageItem }
    }
    var lastNewestKey by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(newestMessage?.key) {
        val newest = newestMessage ?: return@LaunchedEffect
        val previousKey = lastNewestKey
        lastNewestKey = newest.key
        if (previousKey == newest.key) return@LaunchedEffect
        if (previousKey == null) {
            listState.scrollToItem(items.lastIndex)
            return@LaunchedEffect
        }
        val follows = threadFollowsNewest(
            isMine = newest.entity.senderId == myUserId,
            lastVisibleIndex = listState.layoutInfo.visibleItemsInfo.lastOrNull()?.index,
            previousNewestIndex = items.indexOfFirst { it.key == previousKey },
            newestIndex = items.indexOfFirst { it.key == newest.key },
        )
        if (follows) listState.animateScrollToItem(items.lastIndex)
    }
    val isOnline by viewModel.isOnline.collectAsStateWithLifecycle()
    val socketState by viewModel.socketState.collectAsStateWithLifecycle()

    // Saving and sharing from the viewer, and opening a file (#138). A
    // thread has no strip under its composer, so every outcome is a toast:
    // a save that says nothing, or a refused permission dropped silently,
    // reads as a tap that did nothing.
    val say: (Int) -> Unit = { message -> Toast.makeText(context, message, Toast.LENGTH_SHORT).show() }
    // A failed action has no other surface here (#209): without this the
    // tap would read as having worked.
    LaunchedEffect(Unit) {
        viewModel.transientMessages.collect { message ->
            Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
        }
    }
    val sayOutcome: (AttachmentSaving.Outcome) -> Unit = { say(AttachmentSaving.message(it)) }
    val runSave: (AttachmentDto, String) -> Unit = { attachment, name ->
        scope.launch { sayOutcome(viewModel.saveToGallery(context, attachment, name)) }
    }
    val requestStorage = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val save = pendingSave
        pendingSave = null
        when {
            save == null -> Unit
            granted -> runSave(save.first, save.second)
            else -> sayOutcome(AttachmentSaving.Outcome.NEEDS_PERMISSION)
        }
    }
    val saveToDocument = rememberDocumentSave(
        onChosen = { attachment, destination ->
            scope.launch { sayOutcome(viewModel.saveToDocument(attachment, destination)) }
        },
        onOrphaned = { destination -> scope.launch { viewModel.discardDocument(destination) } },
    )
    // A file in the chain opens in the app that reads it, as in the chat.
    val openFile: (AttachmentDto) -> Unit = { attachment ->
        scope.launch {
            val file = viewModel.localFile(attachment)
            when {
                file == null -> say(R.string.e_download_failed)
                !openWithSystem(context, file, attachment.mime) -> say(R.string.e_no_app_for_file)
            }
        }
    }
    // The menu's Save to gallery, Save to… and Open with… (#138), as the
    // chat's actOn.
    val actOn: (AttachmentDto, AttachmentSaving.Action, List<AttachmentDto>, Long) -> Unit =
        { attachment, action, siblings, sentAt ->
            val name = AttachmentSaving.fileName(
                attachment, siblings, sentAt,
                word = { resources.getString(AttachmentSaving.kindWord(it)) },
            )
            when (action) {
                AttachmentSaving.Action.GALLERY -> if (viewModel.savingNeedsPermission) {
                    pendingSave = attachment to name
                    requestStorage.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                } else {
                    runSave(attachment, name)
                }
                AttachmentSaving.Action.SAVE_TO -> saveToDocument(attachment, name)
                AttachmentSaving.Action.OPEN_WITH -> scope.launch {
                    val file = viewModel.localFile(attachment)
                    when {
                        file == null -> say(R.string.e_download_failed)
                        !openWithSystem(context, file, attachment.mime, choose = true) ->
                            say(R.string.e_no_app_for_file)
                    }
                }
            }
        }

    // "Show text" under every recording here reaches the screen's own
    // Transcripts through this, rather than through every bubble's
    // parameters (docs/protocol.md, "Transcripts on request").
    CompositionLocalProvider(LocalTranscripts provides viewModel.transcripts) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.s_thread)) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(
                            Icons.AutoMirrored.Filled.ArrowBack,
                            contentDescription = stringResource(R.string.s_back),
                        )
                    }
                },
            )
        },
        bottomBar = {
            Surface(tonalElevation = 2.dp) {
                Column(
                    modifier = Modifier
                        .navigationBarsPadding()
                        .imePadding()
                        // The chat's column (#106): the composer as wide as
                        // the chain above it, centred on a wide pane.
                        .conversationComposerColumn(),
                ) {
                // The roster, while a member is being named (docs/protocol.md,
                // "Mentioning a member") — the chat composer's own strip,
                // members only: a reply in a thread is not where #106 offers
                // the assistant, which the family chat's composer does. In a
                // group, as in the family chat.
                val mentionCandidates = if (GroupRules.offersMemberMentions(chat?.kind)) {
                    MemberMention.query(draft.text.toString())?.let { query ->
                        MemberMention.candidates(
                            mentionRoster, query, excluding = blockedUserIds + setOfNotNull(myUserId),
                        ).map { MemberMention.Suggestion.Member(it) }
                    }.orEmpty()
                } else {
                    emptyList()
                }
                if (mentionCandidates.isNotEmpty()) {
                    MentionSuggestionsRow(
                        candidates = mentionCandidates,
                        onPick = { suggestion ->
                            draft.setTextAndPlaceCursorAtEnd(MemberMention.accept(draft.text.toString(), suggestion))
                        },
                    )
                }
                // Disabled until the root is here to answer: a reply
                // with nothing to quote is not a reply in this chain.
                val canSend = hasRoot && draft.text.isNotBlank()
                val sendReply = {
                    if (canSend) {
                        viewModel.send(draft.text.toString())
                        draft.clearText()
                    }
                }
                // The main composer's row, less what a thread does not have
                // (#106, docs/composer-and-wide-layout-2026-10-20.md, 2.1):
                // the same filled pill with the stickers inside it, and the
                // same Send disc, disabled while blank — no paperclip and no
                // microphone, as before. It used to be an outlined field
                // with a grey glyph, a second product beside the first.
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    // A sticker can be sent in every chat a message can,
                    // and a thread's composer is one: it answers the root,
                    // like the words beside it.
                    val stickers = stickerLimits != null
                    ComposerPill(
                        modifier = Modifier.weight(1f),
                        trailing = {
                            if (stickers) {
                                StickerFieldButton(
                                    enabled = hasRoot,
                                    onClick = { stickerPanelOpen = true },
                                    modifier = Modifier.testTag("thread-stickers"),
                                )
                            }
                        },
                    ) {
                        // The chat composer's field: the pill's padding and
                        // colours, one line growing to five.
                        TextField(
                            state = draft,
                            // Emoji as you type (#101), like every prose field.
                            inputTransformation = replyEmoji,
                            keyboardOptions = ProseKeyboard.Sentences,
                            modifier = Modifier
                                .weight(1f)
                                .heightIn(min = ComposerPillMinHeight)
                                // Reply in the menu comes here: every send
                                // from this composer answers the chain.
                                .focusRequester(composerFocus)
                                // A hardware keyboard sends with Enter here too
                                // (#106, 2.3); the on-screen keyboard's Enter
                                // still breaks the line.
                                .onPreviewKeyEvent { event ->
                                    when (event.composerAction()) {
                                        ComposerKeys.Action.SEND -> {
                                            sendReply()
                                            true
                                        }
                                        ComposerKeys.Action.NEWLINE, ComposerKeys.Action.PASS -> false
                                    }
                                },
                            contentPadding = composerFieldPadding(hasTrailing = stickers),
                            placeholder = {
                                Text(
                                    stringResource(R.string.s_reply_in_thread),
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            },
                            lineLimits = TextFieldLineLimits.MultiLine(
                                minHeightInLines = 1,
                                maxHeightInLines = 5,
                            ),
                            colors = composerFieldColors(),
                        )
                    }
                    RecordSendButton(
                        slot = if (canSend) ComposerSlot.Slot.Send else ComposerSlot.Slot.SendDisabled,
                        onActivate = {},
                        onSend = sendReply,
                        onStopAndListen = {},
                        onDeleteRecording = {},
                        onRecordFromMenu = {},
                        focusRequester = sendFocus,
                        modifier = Modifier.padding(vertical = SLOT_LEVELLING),
                    )
                }
                }
            }
        },
    ) { padding ->
        Column(modifier = Modifier.fillMaxSize().padding(padding)) {
        // The chat's banner (#209): offline, a failed read is explained.
        OfflineBanner(isOnline = isOnline, socketState = socketState)
        BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
            // The chat's column (#106, ConversationColumn): the chain uses a
            // tablet's width, centred, its balloons capped at 560dp by the
            // bubble's own rule — the composer below is held to the same.
            val listPadding = ConversationColumn.listPadding(maxWidth)
            when {
                state.loading && items.isEmpty() ->
                    CircularProgressIndicator(modifier = Modifier.align(Alignment.Center))

                items.isEmpty() ->
                    // Nothing cached and nothing read: say so, and offer to
                    // read it again (#209) — it used to be a dead end.
                    Column(
                        modifier = Modifier.align(Alignment.Center).padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            text = stringResource(R.string.e_load_thread_failed),
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            textAlign = TextAlign.Center,
                        )
                        TextButton(onClick = viewModel::retry) {
                            Text(stringResource(R.string.s_retry))
                        }
                    }

                else -> Column(modifier = Modifier.fillMaxSize()) {
                    CompositionLocalProvider(LocalMotionHold provides motionHold) {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.weight(1f),
                            contentPadding = PaddingValues(horizontal = listPadding, vertical = 8.dp),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            items(items, key = { it.key }) { item ->
                                when (item) {
                                    is ChatListItem.DateSeparator -> DateSeparatorPill(item.label)
                                    is ChatListItem.NewMessagesDivider -> Unit
                                    is ChatListItem.MessageItem -> Box(
                                        modifier = Modifier.background(
                                            jumpTint(
                                                jumped = item.entity.serverId != null &&
                                                    item.entity.serverId == highlightedMessageId,
                                                tint = MaterialTheme.colorScheme.primary.copy(alpha = 0.12f),
                                            ),
                                            RoundedCornerShape(12.dp),
                                        ),
                                    ) { MessageBubble(
                                    item = item,
                                    chat = chat,
                                    isMine = item.entity.senderId == myUserId,
                                    blockedUserIds = blockedUserIds,
                                    revealedMessages = revealedMessages,
                                    isStreaming = false,
                                    answerFailure = null,
                                    myUserId = myUserId,
                                    memberNames = memberNames,
                                    memberAvatars = memberAvatars,
                                    // Link previews are the chat's fetch-and-
                                    // cache machinery; a chain does without.
                                    linkPreviews = NoLinkPreviews,
                                    previewsEnabled = false,
                                    mapPreviewsEnabled = mapPreviewsEnabled,
                                    onRequestPreview = {},
                                    streamUrl = viewModel::attachmentStreamUrl,
                                    onFailedTap = { failedActionTarget = it },
                                    onToggleReaction = viewModel::toggleReaction,
                                    onVote = viewModel::vote,
                                    onLongPress = { pressed, bounds ->
                                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        pickerTarget = ReactionPickerTarget(pressed, bounds)
                                    },
                                    // The open capsule follows its bubble, as in
                                    // the chat; every other row costs a key check.
                                    onPositioned = { positioned, coordinates ->
                                        val current = pickerTarget
                                        if (current != null && current.item.key == positioned.key) {
                                            val rect = coordinates.boundsInWindow()
                                            if (current.anchorBounds != rect) {
                                                pickerTarget = current.copy(anchorBounds = rect)
                                            }
                                        }
                                    },
                                    onTapQuote = jumpTo,
                                    onTapMention = { userId -> viewModel.openDirectChat(userId, onOpenChat) },
                                    // As the menu's Reply here: the composer,
                                    // which already answers the chain.
                                    onReply = { composerFocus.requestFocus() },
                                    onOpenAttachment = { attachment ->
                                        // Photos and videos open in the viewer,
                                        // paged through the message's media as
                                        // in the chat; a file opens in the app
                                        // that reads it (#138).
                                        if (attachment.isSticker) {
                                            // A sticker is shown larger, with
                                            // "Add to family stickers" — as in
                                            // the chat, not in the photo viewer.
                                            viewingSticker = attachment
                                        } else if (attachment.isFile) {
                                            openFile(attachment)
                                        } else {
                                            viewingAlbum = AttachmentAlbum.opening(
                                                item.entity.attachmentList,
                                                attachment,
                                                sentAt = item.entity.createdAt,
                                            )
                                        }
                                    },
                                    ) }
                                }
                            }
                        }
                    }
                    if (state.failed) {
                        // What is cached is drawn; what could not be
                        // fetched is said, rather than an empty screen
                        // over a real chain — with the way to read it again.
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                text = stringResource(R.string.s_thread_partial),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(onClick = viewModel::retry) {
                                Text(stringResource(R.string.s_retry))
                            }
                        }
                    }
                }
            }
        }
        }
    }
    }

    if (stickerPanelOpen) {
        StickerPanelSheet(
            viewModel = stickerViewModel,
            onPick = { item ->
                // One tap sends — no caption, no confirmation — and the
                // sheet closes so the sticker is seen landing in the chain.
                stickerPanelOpen = false
                viewModel.beginStickerSend { chat, quote ->
                    stickerViewModel.send(item, chat, quote)
                }
            },
            onDismiss = { stickerPanelOpen = false },
        )
    }

    pickerTarget?.let { target ->
        ReactionPickerPopup(
            target = target,
            transcripts = viewModel.transcripts,
            myUserId = myUserId,
            reactionExtras = remember(reactionUsage) { ReactionUsage.quickExtras(reactionUsage) },
            onPick = { emoji ->
                target.item.entity.serverId?.let { serverId ->
                    haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                    viewModel.toggleReaction(serverId, emoji)
                    // A habit when it SETS the reaction (#135), as in the chat.
                    if (emoji != target.item.myReaction) {
                        recentReactions.scope?.let { viewModel.recordReactionUse(it, emoji) }
                    }
                }
            },
            onMore = {
                pickerTarget = null
                fullPickerTarget = target.item
            },
            onEdit = {
                val entity = target.item.entity
                pickerTarget = null
                entity.serverId?.let { editTarget = it to entity.body }
            },
            // Every send from this composer already answers the chain, so
            // Reply is the composer, focused — as on the Mac.
            onReply = {
                pickerTarget = null
                composerFocus.requestFocus()
            },
            onOpenFullScreen = roundOf(target.item.entity)?.let { round ->
                {
                    pickerTarget = null
                    viewingAlbum = AttachmentAlbum.opening(
                        target.item.entity.attachmentList,
                        round,
                        sentAt = target.item.entity.createdAt,
                    )
                }
            },
            onClosePoll = {
                val entity = target.item.entity
                pickerTarget = null
                entity.serverId?.let(viewModel::closePoll)
            },
            onCopy = {
                val body = target.item.entity.body
                pickerTarget = null
                scope.launch {
                    clipboard.setClipEntry(ClipData.newPlainText(clipLabel, body).toClipEntry())
                    // Android 13+ confirms a copy itself.
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        Toast.makeText(context, copiedLabel, Toast.LENGTH_SHORT).show()
                    }
                }
            },
            onAttachmentAction = { attachment, action ->
                val entity = target.item.entity
                pickerTarget = null
                actOn(attachment, action, entity.attachmentList, entity.createdAt)
            },
            onShare = {
                val entity = target.item.entity
                // The first attachment with a file; a location shares its words.
                val attachment = AttachmentSaving.shareTarget(entity.attachmentList)
                pickerTarget = null
                if (attachment != null) {
                    scope.launch {
                        val file = viewModel.localFile(attachment)
                        when {
                            file == null -> say(R.string.e_download_failed)
                            !shareWithSystem(context, file, attachment.mime, entity.body) ->
                                say(R.string.e_no_app_for_file)
                        }
                    }
                } else {
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, entity.body)
                    }
                    context.startActivity(Intent.createChooser(send, null))
                }
            },
            onReport = {
                val entity = target.item.entity
                pickerTarget = null
                // An assistant reply goes to the people who run the server
                // (docs/protocol.md, "Reporting the assistant").
                if (SafetyRules.canReportAssistant(
                        senderId = entity.senderId,
                        myUserId = myUserId,
                        assistantUserId = assistantUserId,
                        isAiChat = chat?.kind == "ai",
                        hasServerId = entity.serverId != null,
                    )
                ) {
                    assistantReportTarget = entity.serverId
                } else {
                    reportTarget = ReportTarget(
                        userId = entity.senderId,
                        displayName = target.item.senderName ?: memberFallbackName,
                        messageId = entity.serverId,
                    )
                }
            },
            onToggleBlock = {
                val entity = target.item.entity
                val wasBlocked = entity.senderId in blockedUserIds
                pickerTarget = null
                viewModel.setBlocked(entity.senderId, blocked = !wasBlocked)
            },
            blockedUserIds = blockedUserIds,
            assistantUserId = assistantUserId,
            isAiChat = chat?.kind == "ai",
            onDismiss = { pickerTarget = null },
            chatKind = chat?.kind,
        )
    }

    fullPickerTarget?.let { target ->
        ReactionSearchSheet(
            recents = recentReactions.choices,
            onPick = { emoji ->
                target.entity.serverId?.let { serverId ->
                    haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                    viewModel.toggleReaction(serverId, emoji)
                    recentReactions.scope?.let { viewModel.recordRecentReaction(it, emoji) }
                    if (emoji != target.myReaction) {
                        recentReactions.scope?.let { viewModel.recordReactionUse(it, emoji) }
                    }
                }
                fullPickerTarget = null
            },
            onDismiss = { fullPickerTarget = null },
        )
    }

    failedActionTarget?.let { clientMsgId ->
        // The chat's "Message not sent" choice, and its words for why.
        val refusal = SendRefusals.sentence(sendRefusals[clientMsgId])
        AlertDialog(
            onDismissRequest = { failedActionTarget = null },
            title = { Text(stringResource(R.string.s_message_not_sent)) },
            text = { Text(stringResource(refusal ?: R.string.s_try_sending_it_again_or_delete_the_draft)) },
            confirmButton = {
                TextButton(onClick = {
                    viewModel.retry(clientMsgId)
                    failedActionTarget = null
                }) {
                    Text(stringResource(R.string.s_retry))
                }
            },
            dismissButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_delete),
                    onClick = {
                        viewModel.deleteFailed(clientMsgId)
                        failedActionTarget = null
                    },
                )
            },
        )
    }

    editTarget?.let { (messageId, body) ->
        EditReplyDialog(
            original = body,
            onDismiss = { editTarget = null },
            onSave = { text, onSettled ->
                viewModel.edit(messageId, text) { landed ->
                    onSettled(landed)
                    if (landed) editTarget = null
                }
            },
        )
    }

    reportTarget?.let { target ->
        ReportSheet(
            displayName = target.displayName,
            supportContact = supportContact,
            isAboutMessage = target.messageId != null,
            onDismiss = { reportTarget = null },
            onSubmit = { reason ->
                viewModel.report(reportedUserId = target.userId, reason = reason, messageId = target.messageId) {
                    reportTarget = null
                }
            },
        )
    }

    assistantReportTarget?.let { messageId ->
        AssistantReportSheet(
            supportContact = supportContact,
            onDismiss = { assistantReportTarget = null },
            onSubmit = { reason, note ->
                viewModel.reportAssistant(messageId, reason, note) { assistantReportTarget = null }
            },
        )
    }

    // The consent screen, raised by a sticker that would reach the model
    // (docs/protocol.md, "Consenting to the assistant") — the chat's own.
    assistantConsentAsk?.let { ask ->
        AssistantConsentDialog(
            processor = ask.processor,
            familyHistory = ask.familyHistory,
            familyVision = ask.familyVision,
            transcripts = ask.transcripts,
            facts = ask.facts,
            onAgree = { viewModel.agreeToTheAssistant(withLookups = false) },
            onDismiss = viewModel::dismissAssistantConsent,
            lookupProviders = ask.lookupProviders,
            onAgreeWithLookups = { viewModel.agreeToTheAssistant(withLookups = true) },
        )
    }

    // The consent screen, raised by "Show text": the asker is the one
    // sending the recording's sound to the provider (docs/protocol.md,
    // "Transcripts on request"). Agreeing asks for the text again.
    val transcriptConsentAsk by viewModel.transcripts.consentAsk.collectAsStateWithLifecycle()
    transcriptConsentAsk?.let { ask ->
        AssistantConsentDialog(
            processor = ask.processor,
            familyHistory = ask.familyHistory,
            familyVision = ask.familyVision,
            transcripts = ask.transcripts,
            facts = ask.facts,
            onAgree = viewModel.transcripts::agreed,
            onDismiss = viewModel.transcripts::dismissed,
        )
    }

    viewingSticker?.let { attachment ->
        StickerPreviewDialog(
            attachment = attachment,
            viewModel = stickerViewModel,
            onDismiss = { viewingSticker = null },
        )
    }

    viewingAlbum?.let { album ->
        AttachmentViewer(
            album = album,
            streamUrl = viewModel::attachmentStreamUrl,
            onShare = { attachment ->
                viewingAlbum = null
                scope.launch {
                    val file = viewModel.localFile(attachment)
                    when {
                        file == null -> say(R.string.e_download_failed)
                        !shareWithSystem(context, file, attachment.mime, "") -> say(R.string.e_no_app_for_file)
                    }
                }
            },
            onSave = { attachment, action ->
                viewingAlbum = null
                val name = AttachmentSaving.fileName(
                    attachment,
                    album.items,
                    album.sentAt ?: System.currentTimeMillis(),
                    word = { resources.getString(AttachmentSaving.kindWord(it)) },
                )
                when {
                    action != AttachmentSaving.Action.GALLERY -> saveToDocument(attachment, name)
                    viewModel.savingNeedsPermission -> {
                        pendingSave = attachment to name
                        requestStorage.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE)
                    }
                    else -> runSave(attachment, name)
                }
            },
            onDismiss = { viewingAlbum = null },
        )
    }
}

/**
 * Rewrite one of the reader's own replies (#209). A dialog rather than the
 * chat's borrowed composer: the thread's composer is for answering the
 * chain. It stays open until the server answers, and keeps the text when
 * the edit did not land.
 */
@Composable
private fun EditReplyDialog(
    original: String,
    onDismiss: () -> Unit,
    onSave: (text: String, onSettled: (Boolean) -> Unit) -> Unit,
) {
    var text by rememberSaveable { mutableStateOf(original) }
    var saving by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    AlertDialog(
        onDismissRequest = { if (!saving) onDismiss() },
        title = { Text(stringResource(R.string.s_edit)) },
        text = {
            Column {
                OutlinedTextField(
                    value = text,
                    onValueChange = {
                        text = it
                        failed = false
                    },
                    keyboardOptions = ProseKeyboard.Sentences,
                    modifier = Modifier.fillMaxWidth(),
                )
                if (failed) {
                    Text(
                        text = stringResource(R.string.e_save_try_again),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.padding(top = 8.dp),
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    saving = true
                    failed = false
                    onSave(text) { landed ->
                        saving = false
                        failed = !landed
                    }
                },
                enabled = !saving && text.isNotBlank() && text.trim() != original.trim(),
            ) {
                BusyButtonContent(stringResource(R.string.s_save), busy = saving)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !saving) { Text(stringResource(R.string.s_cancel)) }
        },
    )
}
