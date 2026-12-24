/*
 * ChatScreen.kt
 * Family Connect (Android)
 *
 * The conversation. reverseLayout LazyColumn (index 0 = newest = bottom)
 * keyed by clientMsgId — the key survives the ack because ack UPDATEs
 * the row instead of replacing it. Bubbles: one Surface for both sides
 * — mine end-aligned on the brand blue with white words (MineBalloon.kt),
 * theirs start-aligned on surfaceContainerHigh — with 18dp corners tightened to 4dp against
 * same-sender run neighbors, capped at 80% of the row width.
 * Emoji-only messages render bare: transparent balloon, glyphs on the
 * EmojiOnly size ladder (identical on iOS). So does a message that is
 * nothing but photos or videos: no balloon, no inset, the tile IS the
 * message (isMediaOnly in ChatItems.kt). Text bodies go through
 * MessageLinks: URLs, emails and phone numbers render as tappable
 * links (browser / mail / dialer).
 * Status glyphs on my bubbles: clock (sending), ✓ (sent), ✓✓ (read —
 * direct chats only, serverId ≤ peerLastReadId), red error → retry/
 * delete dialog. Date pills between days; typing shows on a permanently
 * reserved app-bar subtitle line so the bar never changes height.
 * Scrolling within 10 items of the old end triggers loadOlder (spinner
 * in the list's oldest-end item); a small FAB overlaid above the input
 * bar jumps back to the newest message.
 * OPENING: a chat with anything unread opens ANCHORED at the oldest
 * unread message, under an "N new messages" divider, instead of at the
 * bottom. The decision is the ViewModel's (OpenAnchor.kt) and is taken
 * once; this file only performs it, through the same bounded
 * page-and-scroll pipeline a quote tap uses — pendingJump searches and
 * pages older, scrollToJump moves. An anchored open reads NOTHING:
 * the bottom is off screen, so the read collector's at-newest gate is
 * false, and until the move finishes `settled` holds that gate shut
 * whatever the empty list's index 0 claims. Both opening branches end
 * in viewModel.setSettled(), and everything that could yank the reader
 * back to the bottom (the arrival follow rule, the near-old-end
 * pagination trigger) waits for it.
 * Reactions: chips under the bubble (tap toggles, long-press shows who
 * reacted); long-press on an acked bubble opens a floating capsule
 * anchored above it (below near the top) with the quick set + my
 * off-list reaction + a "+" into the full categorized emoji picker
 * sheet (EMOJI_CATALOG); double-tap on an acked bubble toggles the
 * quick heart (DOUBLE_TAP_REACTION).
 *
 * iOS counterpart: ios/FamilyConnect/Views/ConversationView.swift
 */

package me.nettrash.familyconnect.ui.chat

import me.nettrash.familyconnect.ui.components.ProseKeyboard
import me.nettrash.familyconnect.ui.components.EmojiTypingInput
import me.nettrash.familyconnect.ui.components.proseValue
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.onClick as onSemanticsClick
import me.nettrash.familyconnect.ui.components.VoiceBubbleRules
import androidx.compose.material.icons.outlined.Speed
import androidx.compose.material.icons.automirrored.outlined.Subject
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.graphics.lerp
import me.nettrash.familyconnect.ui.components.WaveformBars
import me.nettrash.familyconnect.ui.components.VoicePlayDisc
import me.nettrash.familyconnect.ui.components.VoiceDrawing
import me.nettrash.familyconnect.data.repo.Waveform
import androidx.compose.runtime.CompositionLocalProvider
import android.content.ClipData
import android.content.Intent
import android.os.Build
import android.widget.Toast
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.Animatable
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.content.ReceiveContentListener
import androidx.compose.foundation.content.TransferableContent
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.Image
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.rememberLazyGridState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.produceState
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.text.input.ImeAction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import me.nettrash.familyconnect.data.push.PushLanguage
import me.nettrash.familyconnect.data.settings.ReactionRecents
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.then
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import me.nettrash.familyconnect.util.AttachmentSaving
import me.nettrash.familyconnect.util.MemberMention
import me.nettrash.familyconnect.data.net.dto.MentionsCodec
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.OpenInFull
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.automirrored.filled.CallMade
import androidx.compose.material.icons.automirrored.filled.CallMissed
import androidx.compose.material.icons.automirrored.filled.CallReceived
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.Brush
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.DoneAll
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentPaste
import androidx.compose.material.icons.filled.Poll
import androidx.compose.material.icons.outlined.CheckCircle
import androidx.compose.material.icons.outlined.HowToVote
import androidx.compose.material.icons.outlined.VideoCameraFront
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.automirrored.outlined.Reply
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.Folder
import androidx.compose.material.icons.outlined.Image
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.Videocam
import androidx.compose.material.icons.automirrored.outlined.InsertDriveFile
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Info
import androidx.compose.material.icons.outlined.Forum
import androidx.compose.material.icons.outlined.Block
import androidx.compose.material.icons.outlined.Flag
import androidx.compose.material.icons.outlined.LockOpen
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SheetValue
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberBottomSheetState
import androidx.compose.material3.ripple
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.RectangleShape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.Layout
import me.nettrash.familyconnect.ui.components.LocalMotionHold
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.unit.Constraints
import androidx.compose.foundation.layout.RowScope
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.toClipEntry
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.isTraversalGroup
import androidx.compose.material3.surfaceColorAtElevation
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntRect
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupPositionProvider
import androidx.compose.ui.window.PopupProperties
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import me.nettrash.familyconnect.ui.stickers.ChatSticker
import me.nettrash.familyconnect.ui.stickers.StickerNotices
import me.nettrash.familyconnect.ui.stickers.StickerPanelSheet
import me.nettrash.familyconnect.ui.stickers.StickerPreviewDialog
import me.nettrash.familyconnect.ui.stickers.StickerViewModel
import android.view.accessibility.AccessibilityManager
import androidx.core.app.ActivityCompat
import androidx.compose.ui.platform.LocalFocusManager
import android.content.res.Configuration
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.material.icons.filled.Pause
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.focus.focusProperties
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.activity.compose.BackHandler
import androidx.compose.runtime.DisposableEffect
import me.nettrash.familyconnect.data.repo.ParkedRecording
import me.nettrash.familyconnect.ui.components.KeepScreenAwake
import me.nettrash.familyconnect.ui.components.findActivity
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.ui.components.ConversationColumn
import me.nettrash.familyconnect.ui.components.conversationComposerColumn
import me.nettrash.familyconnect.data.db.ChatEntity
import me.nettrash.familyconnect.data.db.MessageEntity
import me.nettrash.familyconnect.data.db.MessageStatus
import me.nettrash.familyconnect.data.net.LinkPreviewState
import me.nettrash.familyconnect.data.net.dto.ReactionsCodec
import me.nettrash.familyconnect.data.net.dto.AttachmentDto
import me.nettrash.familyconnect.data.net.dto.AttachmentsCodec
import me.nettrash.familyconnect.data.repo.AssistantFailure
import me.nettrash.familyconnect.data.repo.GallerySaver
import me.nettrash.familyconnect.data.net.dto.ReplyToDto
import android.net.Uri
import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import androidx.compose.material.icons.filled.Place
import me.nettrash.familyconnect.data.repo.LocationProvider
import androidx.compose.material.icons.filled.Mic
import android.graphics.BitmapFactory
import androidx.compose.material.icons.filled.PhotoCamera
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.ui.graphics.asImageBitmap
import me.nettrash.familyconnect.data.repo.MediaPrep
import androidx.core.content.FileProvider
import java.io.File
import java.time.ZoneOffset
import me.nettrash.familyconnect.ui.components.AssistantConsentDialog
import me.nettrash.familyconnect.ui.components.AttachmentAlbum
import me.nettrash.familyconnect.ui.components.AttachmentGroup
import me.nettrash.familyconnect.ui.components.Avatar
import me.nettrash.familyconnect.ui.components.DestructiveTextButton
import me.nettrash.familyconnect.ui.components.EmptyState
import me.nettrash.familyconnect.ui.components.OfflineBanner
import me.nettrash.familyconnect.util.TimeFormat
import me.nettrash.familyconnect.util.GroupRules
import me.nettrash.familyconnect.util.FamilyFacts
import me.nettrash.familyconnect.ui.facts.AddFactDialog
import me.nettrash.familyconnect.ui.facts.FamilyFactsViewModel
import androidx.compose.material.icons.outlined.Lightbulb
import kotlin.math.roundToInt
import androidx.annotation.StringRes
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.RadioButton
import androidx.compose.foundation.text.selection.SelectionContainer
import me.nettrash.familyconnect.ui.components.AssistantReportSheet
import me.nettrash.familyconnect.ui.components.ReportSheet
import androidx.compose.runtime.mutableStateSetOf
import androidx.compose.material.icons.outlined.Shield
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.ui.platform.LocalWindowInfo

/**
 * The long-pressed message plus its bubble's window bounds — the
 * floating reaction capsule anchors to those bounds. Not a one-shot
 * snapshot: the pressed bubble stays composed under the popup, and its
 * onPositioned keeps anchorBounds current while the capsule is open
 * (the focusable popup closes the keyboard, shifting the list).
 */
internal data class ReactionPickerTarget(
    val item: ChatListItem.MessageItem,
    val anchorBounds: Rect,
)

/**
 * Who is being reported, and about what.
 *
 * [messageId] names one message; null reports the PERSON. Captured when
 * the sheet opens rather than read back when it is submitted, because the
 * row underneath can be edited or swept while the sheet is up — and the
 * report is about what was there when somebody objected to it.
 */
internal data class ReportTarget(
    val userId: Long,
    val displayName: String,
    val messageId: Long?,
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun ChatScreen(
    onBack: () -> Unit,
    /** The family chat's open polls (docs/protocol.md, "Finding the open ones"). */
    onOpenPolls: (Long) -> Unit = {},
    /** A chain of replies on its own screen — (chatId, rootId) (docs/protocol.md, "Threads"). */
    onOpenThread: (Long, Long) -> Unit = { _, _ -> },
    /** Open another chat — the one-to-one a tapped mention leads to (docs/protocol.md, "Mentioning a member"). */
    onOpenChat: (Long) -> Unit = {},
    /** A group's info — its name, members and admin actions (docs/protocol.md, "Groups"). */
    onOpenGroupInfo: (Long) -> Unit = {},
    viewModel: ChatViewModel = hiltViewModel(),
    /**
     * The family's chat stickers: the panel, and the larger view a tap
     * opens (docs/protocol.md, "Sticker pack"). Its own model because the
     * thread screen and the Family screen need the same things.
     */
    stickerViewModel: StickerViewModel = hiltViewModel(),
) {
    val items by viewModel.items.collectAsStateWithLifecycle()
    // Null on a server that predates packs, and then nothing about
    // stickers is offered — no button, no "Add to family stickers".
    val stickerLimits by stickerViewModel.limits.collectAsStateWithLifecycle()
    var stickerPanelOpen by rememberSaveable { mutableStateOf(false) }
    var viewingSticker by remember { mutableStateOf<AttachmentDto?>(null) }
    StickerNotices(stickerViewModel)
    val mentionCandidates by viewModel.mentionCandidates.collectAsStateWithLifecycle()
    val chat by viewModel.chat.collectAsStateWithLifecycle()
    val typingUser by viewModel.typingUser.collectAsStateWithLifecycle()
    val myUserId by viewModel.myUserId.collectAsStateWithLifecycle()
    val recentReactions by viewModel.recentReactions.collectAsStateWithLifecycle(ReactionRecents())
    val reactionUsage by viewModel.reactionUsage.collectAsStateWithLifecycle(emptyList())
    val memberNames by viewModel.memberNames.collectAsStateWithLifecycle()
    val memberAvatars by viewModel.memberAvatars.collectAsStateWithLifecycle()
    val callsEnabled by viewModel.callsEnabled.collectAsStateWithLifecycle()
    val videoCallsEnabled by viewModel.videoCallsEnabled.collectAsStateWithLifecycle()
    val openPollsToAnswer by viewModel.openPollsToAnswer.collectAsStateWithLifecycle()
    // Which rows the assistant is still writing into. In-memory only, so a
    // row that was mid-stream when the app was killed is not stuck looking
    // live after a relaunch.
    val streamingIds by viewModel.streamingMessageIds.collectAsStateWithLifecycle()
    // Rows an `ai_error` frame named. A picture answer streams nothing, so
    // its failure is an empty balloon and nothing else unless the bubble
    // says so (docs/protocol.md, "Pictures"). Each remembers HOW it failed,
    // which picks the sentence (docs/protocol.md, "The assistant").
    val failedAssistantAnswers by viewModel.failedAssistantAnswers.collectAsStateWithLifecycle()
    val sendRefusals by viewModel.sendRefusals.collectAsStateWithLifecycle()
    // The two picture affordances, each behind its own capability check —
    // no surface at all where the server cannot do the thing, rather than
    // a disabled one that lies about what would happen.
    val canShowAssistantPicture by viewModel.canShowAssistantPicture.collectAsStateWithLifecycle()
    val offersDrawButton by viewModel.offersDrawButton.collectAsStateWithLifecycle()
    // What the composer must say out loud about what is staged, right now.
    val assistantPictureNotice by viewModel.assistantPictureNotice.collectAsStateWithLifecycle()
    val mentionPictureNotice by viewModel.mentionPictureNotice.collectAsStateWithLifecycle()
    val showsPictureDescriptionHint by viewModel.showsPictureDescriptionHint.collectAsStateWithLifecycle()
    // Nothing reaches the model before this member has agreed
    // (docs/protocol.md, "Consenting to the assistant").
    val assistantProcessor by viewModel.assistantProcessor.collectAsStateWithLifecycle()
    val assistantConsentNeeded by viewModel.assistantConsentNeeded.collectAsStateWithLifecycle()
    val assistantIsUnnamed by viewModel.assistantIsUnnamed.collectAsStateWithLifecycle()
    val assistantConsentAsk by viewModel.assistantConsentAsk.collectAsStateWithLifecycle()
    // Null when the server has no assistant configured, which is what
    // decides whether the composer offers `@ai` at all.
    val assistantUserId by viewModel.assistantUserId.collectAsStateWithLifecycle()
    val isOnline by viewModel.isOnline.collectAsStateWithLifecycle()
    val socketState by viewModel.socketState.collectAsStateWithLifecycle()
    val loadingOlder by viewModel.loadingOlder.collectAsStateWithLifecycle()
    val initialLoadSettled by viewModel.initialLoadSettled.collectAsStateWithLifecycle()
    // Where this chat opens, and whether the opening is over. Null anchor
    // = still deciding; acting on it then would settle the screen before
    // there is anything to settle on.
    val openAnchor by viewModel.openAnchor.collectAsStateWithLifecycle()
    val settled by viewModel.settled.collectAsStateWithLifecycle()
    // The State itself, not its value: each bubble looks up its own link in
    // it (see MessageBubble's `linkPreviews`), so a preview landing for one
    // message recomposes that message — not this whole screen and every
    // bubble in the thread, which is what reading the map here did.
    val linkPreviews = viewModel.linkPreviews.collectAsStateWithLifecycle()
    val linkPreviewsEnabled by viewModel.linkPreviewsEnabled.collectAsStateWithLifecycle()
    val mapPreviewsEnabled by viewModel.mapPreviewsEnabled.collectAsStateWithLifecycle()

    val mediaState by viewModel.mediaState.collectAsStateWithLifecycle()
    val staged by viewModel.staged.collectAsStateWithLifecycle()
    val recordingMs by viewModel.recordingMs.collectAsStateWithLifecycle()
    // #79, Phase 0: today's recorder made safe. Nothing records during a
    // call; a recording something else stopped waits in its own "Voice
    // message not sent" row until it is sent or deleted (S2.8).
    //
    // Derived, so this screen's body reads a Boolean that changes twice per
    // recording — not the elapsed time, which ticks for as long as one runs
    // and used to recompose the whole screen (thread included) on every
    // tick. The composer, which draws the time, reads it in its own scope.
    val isRecording by remember { derivedStateOf { recordingMs != null } }
    val callLive by viewModel.callLive.collectAsStateWithLifecycle()
    val notSent by viewModel.notSent.collectAsStateWithLifecycle()
    val notSentInFlight by viewModel.notSentInFlight.collectAsStateWithLifecycle()
    val deleteAsk by viewModel.deleteAsk.collectAsStateWithLifecycle()
    // #79, Phase 1: voice in the Send slot. The shared reducer's state, and
    // what the recording rows draw from it.
    val hold by viewModel.hold.collectAsStateWithLifecycle()
    val voiceLevel by viewModel.voiceLevel.collectAsStateWithLifecycle()
    val voiceLevels by viewModel.voiceLevels.collectAsStateWithLifecycle()
    val voiceLine by viewModel.voiceLine.collectAsStateWithLifecycle()
    val announcement by viewModel.announcement.collectAsStateWithLifecycle()
    val stagedDeleteAsk by viewModel.stagedDeleteAsk.collectAsStateWithLifecycle()

    var failedActionTarget by remember { mutableStateOf<String?>(null) }

    // Leave when the chat itself goes.
    //
    // A direct chat can vanish under the reader: the peer deletes their
    // account, `member_deleted` lands, and ChatRepository drops the chat
    // and every message in it (docs/protocol.md, "Deleting an account" —
    // the frame reaches the peer precisely "because their chat is about to
    // vanish and nothing else would ever say why"). Nothing here reacted:
    // the title went blank, the thread emptied, and the composer stayed
    // live, so a message typed into it was stored against a chat that no
    // longer existed and came back FAILED with `chat_not_found` and no
    // explanation. Both Apple clients already step out of a chat that
    // disappears (ChatListView pops the pushed thread, MacChatView moves
    // the selection).
    //
    // Non-null → null, never plain null: `chat` is a StateFlow started
    // Eagerly with an initial null, so a first-frame `chat == null` is
    // Room not having answered yet and popping on it would close the
    // screen every time it opened.
    val currentOnBack by rememberUpdatedState(onBack)
    var chatWasSeen by remember { mutableStateOf(false) }
    LaunchedEffect(chat != null) {
        if (chat != null) chatWasSeen = true else if (chatWasSeen) currentOnBack()
    }

    // The album open full screen — one message's photos and videos and
    // the page it opened on — and the picker that starts a send.
    var viewingAlbum by remember { mutableStateOf<AttachmentAlbum?>(null) }

    // The message the floating capsule is open for, and the one the "+"
    // full-picker sheet is open for. Both are transient snapshots.
    var pickerTarget by remember(recentReactions.scope) { mutableStateOf<ReactionPickerTarget?>(null) }
    var reportTarget by remember { mutableStateOf<ReportTarget?>(null) }
    // The assistant reply being reported, by server id. Its own state
    // because it goes to its own endpoint and its own reader — the people
    // who run the server, never the family owner (docs/protocol.md,
    // "Reporting the assistant").
    var assistantReportTarget by remember { mutableStateOf<Long?>(null) }
    // Held by the SCREEN, not by the row. A reveal is a peek — per row,
    // per device, never on the wire and never stored — but "per row" has
    // to survive the row leaving the LazyColumn and coming back, or
    // scrolling away silently re-hides what somebody chose to look at.
    // Cleared with the screen, which is what makes it not a setting.
    val revealedMessages = remember { mutableStateSetOf<String>() }
    // Stands in for a sender the roster cannot name — somebody who left,
    // or a roster still catching up.
    val memberFallbackName = stringResource(R.string.s_someone)
    val memberYou = stringResource(R.string.s_you)

    val blockedUserIds by viewModel.blockedUserIds.collectAsStateWithLifecycle()
    val mayAddFact by viewModel.mayAddFact.collectAsStateWithLifecycle()
    // A message's words on their way to the family's facts: the Add dialog
    // is up while this is set.
    var addingFact by remember { mutableStateOf<FamilyFacts.Prefill?>(null) }
    val supportContact by viewModel.supportContact.collectAsStateWithLifecycle()
    var fullPickerTarget by remember(recentReactions.scope) { mutableStateOf<ChatListItem.MessageItem?>(null) }
    val listState = rememberLazyListState()
    // Whether the thread's moving pictures hold still: while it scrolls,
    // and while a full-screen viewer is over it (LocalMotionHold says why,
    // and why this is a State handed down rather than a Boolean). Derived,
    // so it changes only at the edges, never per scrolled pixel.
    val motionHold = remember {
        derivedStateOf { listState.isScrollInProgress || viewingAlbum != null || viewingSticker != null }
    }
    // Set by tapping a quote, or by the opening anchor; cleared once the
    // target is found (or given up on). Held here rather than in the
    // ViewModel because it is purely a scroll intent — nothing about it
    // survives leaving the screen. The DECISION to anchor is the
    // ViewModel's and does survive, which is the difference.
    var pendingJump by remember { mutableStateOf<JumpRequest?>(null) }
    var highlightedMessageId by remember { mutableStateOf<Long?>(null) }
    var jumpPagesTried by remember { mutableIntStateOf(0) }
    var scrollToJump by remember { mutableStateOf<JumpRequest?>(null) }
    // Half the viewport, so animateScrollToItem's top-edge alignment lands
    // the target in the middle instead.
    val centreOffsetPx = LocalWindowInfo.current.containerSize.height / 2
    // How far below the top edge an anchored open lands the divider. The
    // margin is not decoration: land the target flush against the top and
    // the near-old-end band fires load-older, whose own window growth
    // fights the scroll that just happened. It also leaves room for the
    // divider itself on the pass where the row has not been built yet.
    val anchorTopMarginPx = with(LocalDensity.current) { ANCHOR_TOP_MARGIN.roundToPx() }
    val focusRequester = remember { FocusRequester() }
    // Reply, from the menu and from TalkBack's actions on the message (#241).
    fun beginReplyTo(entity: MessageEntity) {
        val serverId = entity.serverId ?: return
        viewModel.beginReply(
            ReplyToDto(
                messageId = serverId,
                senderId = entity.senderId,
                // Cut exactly as the server will, so the
                // banner and the final bubble agree.
                excerpt = ReplyToDto.excerpt(entity.body),
            ),
        )
        focusRequester.requestFocus()
    }
    val replyDraft by viewModel.replyDraft.collectAsStateWithLifecycle()
    val editTarget by viewModel.editTarget.collectAsStateWithLifecycle()
    // The poll being written, and whether this chat may hold one at all
    // (the family chat only — anywhere else the server says invalid_poll).
    val pollDraft by viewModel.pollDraft.collectAsStateWithLifecycle()
    val canCreatePoll by viewModel.canCreatePoll.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    // Copy and share from the message context menu.
    val clipboard = LocalClipboard.current
    // Hoisted: a coroutine is not a composable context.
    val clipLabel = stringResource(R.string.s_message)
    // Resolved out here: toasts and the attachment-busy notice fire from
    // click handlers and coroutines, which are not composable contexts.
    val copiedLabel = stringResource(R.string.s_copied)
    val savedToGalleryLabel = stringResource(R.string.s_saved_to_gallery)
    val savedLabel = stringResource(R.string.s_saved)
    val preparingLabel = stringResource(R.string.s_preparing)
    val context = LocalContext.current
    // A failed block or report has no other surface: the menu has already
    // closed and nothing on screen changed, so without this the tap would
    // read as having worked.
    LaunchedEffect(Unit) {
        viewModel.transientMessages.collect { message ->
            Toast.makeText(context, message, Toast.LENGTH_SHORT).show()
        }
    }

    // The system photo picker: no permission, no gallery access — it
    // hands back the picked Uris and nothing else, which is the whole
    // reason this app never asks for READ_MEDIA_IMAGES. Multiple since a
    // message learned to carry up to ten attachments; the picker itself
    // enforces the cap.
    val pickMedia = rememberLauncherForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia(AttachmentDto.MAX_PER_MESSAGE),
    ) { uris ->
        if (uris.isNotEmpty()) {
            val items = uris.map { uri ->
                // Guarded: `getType` reaches into the picker's provider and
                // throws for a Uri it does not recognise — on the main
                // thread, where that is a crash rather than a failed pick.
                val type = runCatching { context.contentResolver.getType(uri) }
                    .getOrNull()
                    .orEmpty()
                uri to type.startsWith("video/")
            }
            viewModel.stageMedia(items)
        }
    }
    // OpenMultipleDocuments, not GetContent: it returns Uris whose read
    // permission this process actually holds, which is what makes the copy
    // in MediaPrep.prepareFile work. "*/*" because the family is never told
    // what they may send (protocol.md, "Files"). The staging cap trims a
    // selection past ten with a notice.
    val pickFile = rememberLauncherForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments(),
    ) { uris -> if (uris.isNotEmpty()) viewModel.stageFiles(uris) }

    // Pasting. Two doors into the same staging: the attach menu's Paste,
    // which reads the clipboard itself and works with the field unfocused,
    // and the field's own paste gesture (below, via contentReceiver) —
    // which is also where Ctrl+V from a hardware keyboard, a keyboard that
    // inserts pictures, and a drop onto the composer arrive.
    //
    // Neither door decides anything: both hand the whole clipboard to the
    // ViewModel, which asks PastedMedia.decide what it is. What differs is
    // only what they do with WORDS — see pasteIntoField.
    //
    // Reading the clipboard is a suspend call — deliberately, since it can
    // reach across to another app's provider — hence the scope.
    val pasteFromClipboard: () -> Unit = {
        scope.launch { viewModel.pasteFromClipboard(clipboard.getClipEntry()?.clipData) }
    }
    val pasteContent: (TransferableContent) -> ChatViewModel.PasteResult = { transferable ->
        // The transferable itself is the keep-alive: content committed by a
        // keyboard carries a read grant that dies when its InputContentInfo
        // is collected, and the copy runs on another thread.
        viewModel.pasteIntoField(transferable.clipEntry.clipData, keepAlive = transferable)
    }

    // The camera. MediaStore's capture intents hand the picture back into a
    // Uri WE provide, via the FileProvider the app already declares for
    // opening downloaded files.
    //
    // Since video calls, the manifest DECLARES android.permission.CAMERA —
    // and the capture intents are documented to throw SecurityException
    // when an app declares that permission without HOLDING it. The old
    // rule (never declare it; the hand-off needs no permission at all) has
    // therefore inverted: the hand-off is now gated on the runtime grant,
    // asked at the moment of use exactly like the microphone below, and
    // the grant continues the capture. The rule itself is CaptureGate's,
    // pinned on the JVM.
    //
    // Saveable (#209): the camera app is another activity, and Android may
    // rebuild this one while it is open — a rotation inside the camera, or
    // the system taking the memory back. A plain `remember` came back null
    // and the photo taken was dropped without a word. A Uri is Parcelable.
    var pendingCapture by rememberSaveable { mutableStateOf<Uri?>(null) }
    var pendingCaptureIsVideo by rememberSaveable { mutableStateOf(false) }
    val takePicture = rememberLauncherForActivityResult(
        ActivityResultContracts.TakePicture(),
    ) { ok ->
        val uri = pendingCapture
        pendingCapture = null
        if (ok && uri != null) viewModel.stageMedia(uri, isVideo = false)
    }
    val captureVideo = rememberLauncherForActivityResult(
        ActivityResultContracts.CaptureVideo(),
    ) { ok ->
        val uri = pendingCapture
        pendingCapture = null
        if (ok && uri != null) viewModel.stageMedia(uri, isVideo = true)
    }
    val launchCapture: (Boolean) -> Unit = { isVideo ->
        val uri = viewModel.newCaptureUri(context, isVideo)
        if (uri != null) {
            pendingCapture = uri
            pendingCaptureIsVideo = isVideo
            if (isVideo) captureVideo.launch(uri) else takePicture.launch(uri)
        }
    }
    // A permission Android will not ask for again (a19): after the second
    // refusal every tap was answered by the system at once, and a toast was
    // all anybody saw. Refused for good, the same line comes in a dialog with
    // Open settings, the way voice and round-video recording already offer
    // it. Android tells "for good" apart only after an answer: no rationale
    // to show for any of the permissions asked (the microphone's rule below).
    var refusedForGood by rememberSaveable { mutableStateOf<Int?>(null) }
    val refused: (Int, Array<String>) -> Unit = { message, permissions ->
        val activity = context.findActivity()
        val forGood = activity != null &&
            permissions.none { ActivityCompat.shouldShowRequestPermissionRationale(activity, it) }
        if (forGood) {
            refusedForGood = message
        } else {
            Toast.makeText(context, message, Toast.LENGTH_LONG).show()
        }
    }
    val capturePermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            launchCapture(pendingCaptureIsVideo)
        } else {
            refused(R.string.e_camera_permission, arrayOf(Manifest.permission.CAMERA))
        }
    }
    val startCapture: (Boolean) -> Unit = { isVideo ->
        val held = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
        if (CaptureGate.mayLaunchCapture(held)) {
            launchCapture(isVideo)
        } else {
            pendingCaptureIsVideo = isVideo
            capturePermission.launch(Manifest.permission.CAMERA)
        }
    }

    // Recording a voice message (#79). RECORD_AUDIO really is required, and
    // it is asked when the SHARED reducer says so (RecordGesture): a tap's or
    // a menu's prompt records on Allow — the tap meant "record" (S2.2). The
    // screen only says
    // what the permission is: granted, askable, or refused for good — which
    // Android tells apart only after asking (shouldShowRequestPermission-
    // Rationale is false both before the first ask and after the last), so
    // "for good" is learnt from an answer and kept here.
    var micRefusedForGood by rememberSaveable { mutableStateOf(false) }
    val accessibility = remember(context) { context.getSystemService(AccessibilityManager::class.java) }
    val voiceEnvironment: () -> ChatViewModel.VoiceEnvironment = {
        val granted = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) micRefusedForGood = false
        ChatViewModel.VoiceEnvironment(
            permission = when {
                granted -> RecordGesture.Permission.GRANTED
                micRefusedForGood -> RecordGesture.Permission.DENIED
                else -> RecordGesture.Permission.NOT_ASKED
            },
            // S6: Android's word for "a screen reader runs" is touch exploration.
            assistive = accessibility?.isTouchExplorationEnabled == true,
        )
    }
    val micPermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val forGood = !granted && context.findActivity()?.let { activity ->
            !ActivityCompat.shouldShowRequestPermissionRationale(activity, Manifest.permission.RECORD_AUDIO)
        } == true
        micRefusedForGood = forGood
        viewModel.permissionAnswered(granted, permanent = forGood)
    }
    // S1.2's **can record**: a device with no microphone at all (a TV, some
    // Chromebooks) gets today's disabled Send, never a microphone.
    val canRecordSound = remember(context) {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_MICROPHONE)
    }
    // The paperclip's and the microphone menu's "Record voice message".
    val startRecording: () -> Unit = { viewModel.recordVoiceMessage(voiceEnvironment()) }
    // Refused for good: the strip's Open Settings goes to this app's page.
    val openAppSettings: () -> Unit = {
        val _ = runCatching {
            context.startActivity(
                Intent(
                    android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", context.packageName, null),
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }
    }

    // Recording a video message (#79, Phase 3). The recorder is the app's
    // (MainActivity provides it), a layer over everything; this chat only
    // opens it — from the video button, the paperclip, the microphone's menu
    // and its TalkBack action (S3.1) — and does what only it can for it.
    val videoRecorder = LocalVideoMessageRecorder.current
    val roundVideoOffered by viewModel.roundVideoOffered.collectAsStateWithLifecycle()
    // The recorder is open over this chat: its composer row is not drawn
    // (ComposerUnderRecorder), and the slot is S1.3's row 1.
    val recorderOpen = videoRecorder?.let { it.state.collectAsStateWithLifecycle().value.isOpen } == true
    // Hidden on a device without a camera (S1.2, S1.4).
    val hasCamera = remember(context) {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }
    // What a quote names in place of an empty excerpt (#79, #96), resolved
    // here: the recorder's session is built outside composition.
    val quotedVideoMessage = stringResource(R.string.s_video_message)
    val quotedGif = stringResource(R.string.s_gif)
    val quotedSticker = stringResource(R.string.s_sticker)
    val openVideoRecorder: () -> Unit = open@{
        val recorder = videoRecorder ?: return@open
        if (!viewModel.mayOpenVideoRecorder()) return@open
        val reply = viewModel.replyDraft.value
        val appContext = context.applicationContext
        fun granted(permission: String) =
            ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
        recorder.open(
            session = VideoMessageRecorder.Session(
                chatId = viewModel.chatId,
                reply = reply,
                replyAuthor = reply?.senderId?.let { sender ->
                    if (sender == myUserId) memberYou else memberNames[sender] ?: memberFallbackName
                }.orEmpty(),
                replyExcerpt = reply?.let { draft ->
                    if (draft.excerpt.isEmpty()) {
                        when (quotedMedia(items, draft.messageId)) {
                            QuotedMedia.VIDEO_MESSAGE -> quotedVideoMessage
                            QuotedMedia.GIF -> quotedGif
                            QuotedMedia.STICKER -> quotedSticker
                            null -> draft.excerpt
                        }
                    } else {
                        draft.excerpt
                    }
                }.orEmpty(),
                voiceBlocked = viewModel.notSent.value.isNotEmpty(),
            ),
            host = object : RecorderHost {
                override fun recordVoiceInstead() {
                    viewModel.recordVoiceMessage(
                        ChatViewModel.VoiceEnvironment(
                            permission = if (granted(Manifest.permission.RECORD_AUDIO)) {
                                RecordGesture.Permission.GRANTED
                            } else {
                                RecordGesture.Permission.NOT_ASKED
                            },
                            assistive = appContext.getSystemService(AccessibilityManager::class.java)
                                ?.isTouchExplorationEnabled == true,
                        ),
                    )
                }

                override fun sent(replyId: Long?) = viewModel.videoMessageSent(replyId)
                override fun replyDropped() = viewModel.cancelReply()
                override fun announce(text: Int) = viewModel.announceFromRecorder(text)
            },
            permissions = VideoMessageRecorder.Permissions(
                camera = granted(Manifest.permission.CAMERA),
                microphone = granted(Manifest.permission.RECORD_AUDIO),
                cameraRefusedForGood = recorder.cameraRefusedForGood,
                microphoneRefusedForGood = recorder.microphoneRefusedForGood || micRefusedForGood,
            ),
        )
    }

    // Placing a call: the microphone permission, asked the same way, and
    // the grant places the call. A refused start means this device is on
    // a call already (docs/protocol.md: one call per person). A VIDEO
    // call asks for the camera TOGETHER with the microphone — but only
    // the microphone is required: a denied camera still places the call,
    // camera off (protocol.md, "Video"), and the call screen keeps that
    // state honest.
    val placeCall: (Boolean) -> Unit = { video ->
        if (!viewModel.startCall(video)) {
            Toast.makeText(context, R.string.e_call_failed_to_start, Toast.LENGTH_SHORT).show()
        }
    }
    val callPermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            placeCall(false)
        } else {
            refused(R.string.e_microphone_permission, arrayOf(Manifest.permission.RECORD_AUDIO))
        }
    }
    val startCall: () -> Unit = {
        val held = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        if (held) placeCall(false) else callPermission.launch(Manifest.permission.RECORD_AUDIO)
    }
    val videoCallPermissions = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { grants ->
        if (grants[Manifest.permission.RECORD_AUDIO] == true) {
            // A toast still, refused for good or not: the call is placed,
            // camera off, and its screen is about to cover this one.
            if (grants[Manifest.permission.CAMERA] != true) {
                Toast.makeText(context, R.string.e_camera_permission, Toast.LENGTH_LONG).show()
            }
            placeCall(true)
        } else {
            refused(R.string.e_microphone_permission, arrayOf(Manifest.permission.RECORD_AUDIO))
        }
    }
    val startVideoCall: () -> Unit = {
        val micHeld = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
        val camHeld = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.CAMERA,
        ) == PackageManager.PERMISSION_GRANTED
        if (micHeld && camHeld) {
            placeCall(true)
        } else {
            videoCallPermissions.launch(
                arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.CAMERA),
            )
        }
    }

    // Sharing a location. Asked at the moment of use, and the grant
    // CONTINUES the action rather than making the person tap again — the
    // same rule the microphone follows. `RequestMultiplePermissions`
    // because either coarse or fine is enough: a member who allows only
    // approximate location still gets the feature.
    val locationPermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { grants ->
        if (grants.values.any { it }) {
            viewModel.shareLocation()
        } else {
            refused(R.string.e_location_permission, LocationProvider.PERMISSIONS)
        }
    }
    val shareLocation: () -> Unit = {
        if (viewModel.hasLocationPermission()) {
            viewModel.shareLocation()
        } else {
            locationPermission.launch(LocationProvider.PERMISSIONS)
        }
    }

    // Saving (#138, util/AttachmentSaving.kt). What a saved copy is called
    // is the shared rule: a file keeps its name, anything else is named by
    // its kind — in the reader's language — and when it was sent.
    val resources = LocalResources.current
    val kindWord: (AttachmentDto) -> String = { resources.getString(AttachmentSaving.kindWord(it)) }

    // Saving to the gallery. On 26–28 the write needs a permission first;
    // `pendingSave` holds what the user asked for across that prompt so the
    // grant continues the action instead of dropping it.
    var pendingSave by remember { mutableStateOf<Pair<AttachmentDto, String>?>(null) }
    val runSave: (AttachmentDto, String) -> Unit = { attachment, name ->
        scope.launch {
            when (viewModel.saveToGallery(context, attachment, name)) {
                GallerySaver.Result.SAVED ->
                    Toast.makeText(context, savedToGalleryLabel, Toast.LENGTH_SHORT).show()
                GallerySaver.Result.NEEDS_PERMISSION ->
                    viewModel.reportSaveNeedsPermission()
                GallerySaver.Result.FAILED -> Unit // the strip already says so
            }
        }
    }
    val requestStorage = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission(),
    ) { granted ->
        val save = pendingSave
        pendingSave = null
        when {
            save == null -> Unit
            granted -> runSave(save.first, save.second)
            else -> viewModel.reportSaveNeedsPermission()
        }
    }
    val saveToGallery: (AttachmentDto, String) -> Unit = { attachment, name ->
        if (viewModel.savingNeedsPermission) {
            pendingSave = attachment to name
            requestStorage.launch(android.Manifest.permission.WRITE_EXTERNAL_STORAGE)
        } else {
            runSave(attachment, name)
        }
    }
    // Save to… is the system's own save screen — Android's "Save to Files"
    // (#79 for a voice message, #138 for every kind): the person picks the
    // folder, and the copy is confirmed once it is there.
    val saveToDocument = rememberDocumentSave(
        onChosen = { attachment, destination ->
            scope.launch {
                if (viewModel.saveToDocument(attachment, destination)) {
                    Toast.makeText(context, savedLabel, Toast.LENGTH_SHORT).show()
                }
            }
        },
        onOrphaned = { destination -> scope.launch { viewModel.discardDocument(destination) } },
    )

    // Sharing an attachment: fetch the bytes if this device does not have
    // them, then hand the file to the chooser. A content:// Uri from
    // FileProvider, never file:// — and never the raw bitmap, which would
    // re-encode what the sender sent.
    val shareAttachment: (AttachmentDto, String) -> Unit = { attachment, caption ->
        scope.launch {
            viewModel.reportAttachmentBusy(preparingLabel)
            val file = viewModel.localFile(attachment)
            if (file == null) {
                viewModel.reportAttachmentOpenFailed(downloaded = false)
            } else {
                viewModel.clearMediaState()
                val shared = shareWithSystem(context, file, attachment.mime, caption)
                if (!shared) viewModel.reportAttachmentOpenFailed(downloaded = true)
            }
        }
    }

    // Downloading a file and handing it to an app that can read it: the
    // default one on a tap, the system's chooser for "Open with…" (#138).
    // Failures land in the composer's strip, which is the one place this
    // screen already reports trouble with an attachment.
    val openFile: (AttachmentDto, Boolean) -> Unit = { attachment, choose ->
        scope.launch {
            // Say something immediately: a large PDF takes seconds, and a
            // tap that looks like nothing invites a second tap.
            viewModel.reportAttachmentBusy(preparingLabel)
            val file = viewModel.localFile(attachment)
            val opened = file != null && openWithSystem(context, file, attachment.mime, choose)
            if (opened) {
                viewModel.clearMediaState()
            } else {
                viewModel.reportAttachmentOpenFailed(file != null)
            }
        }
    }

    // One attachment of a message, and what the menu or the viewer asked
    // for it. [siblings] and [sentAt] are what its saved name is made of.
    val actOn: (AttachmentDto, AttachmentSaving.Action, List<AttachmentDto>, Long) -> Unit =
        { attachment, action, siblings, sentAt ->
            val name = AttachmentSaving.fileName(attachment, siblings, sentAt, word = kindWord)
            when (action) {
                AttachmentSaving.Action.GALLERY -> saveToGallery(attachment, name)
                AttachmentSaving.Action.SAVE_TO -> saveToDocument(attachment, name)
                AttachmentSaving.Action.OPEN_WITH -> openFile(attachment, true)
            }
        }

    val haptics = LocalHapticFeedback.current
    // Every path that actually applies a toggle (chip tap, capsule pick,
    // grid pick) funnels through here so the confirm tick fires exactly
    // when the reaction changes.
    val applyToggle: (Long, String) -> Unit = { serverId, emoji ->
        haptics.performHapticFeedback(HapticFeedbackType.Confirm)
        viewModel.toggleReaction(serverId, emoji)
    }
    // A pick from the capsule or the full picker is a habit (#135) when it
    // SETS the reaction: taking one's own reaction off is not using it.
    // Chips and the double-tap do not come through here.
    val recordReactionUse: (String?, String) -> Unit = { mine, emoji ->
        if (emoji != mine) recentReactions.scope?.let { viewModel.recordReactionUse(it, emoji) }
    }

    // The screen counts as "reading" only while RESUMED — this also
    // registers/clears the open chat for the unread-bump rule.
    LifecycleResumeEffect(Unit) {
        viewModel.setResumed(true)
        onPauseOrDispose { viewModel.setResumed(false) }
    }

    // A recording never outlives the screen it was started on (#79, S4).
    // ON_STOP — the app to the background, the screen locked, the call
    // screen or another app over this one — stops it and keeps it as "not
    // sent"; this screen leaving composition is leaving the chat, which also
    // turns a voice message in review into one — unless the chat's own
    // thread or polls came over it (openOwnThread, openOwnPolls below). A
    // configuration change is neither: the activity is rebuilt around the
    // same ViewModel and the recording carries on, so both ask the activity
    // first.
    val lifecycleOwner = LocalLifecycleOwner.current
    val hostActivity = remember(context) { context.findActivity() }
    val playbackOwner = LocalPlaybackCoordinator.current
    DisposableEffect(lifecycleOwner, viewModel) {
        viewModel.screenAttached()
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) {
                viewModel.screenStopped(hostActivity?.isChangingConfigurations == true)
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            viewModel.screenDetached(hostActivity?.isChangingConfigurations == true)
            // Leaving the chat STOPS whatever plays (S4) — a voice note and a
            // circle alike. A rebuilt activity is not leaving: the
            // now-playing owner keeps a circle going through it.
            if (hostActivity?.isChangingConfigurations != true) playbackOwner?.stopAll()
        }
    }
    // The chat's OWN thread and polls come over it, which is not leaving it
    // (S4 lists the back button, another chat, the rail, a notification tap;
    // on the iPhone both are sheets). The ViewModel is told first, so the
    // screen leaving composition under them stops only a recording, and a
    // voice message in review comes back with its photos, words and reply.
    val openOwnThread: (Long, Long) -> Unit = { chatId, rootId ->
        viewModel.coverWithOwnScreen()
        onOpenThread(chatId, rootId)
    }
    val openOwnPolls: (Long) -> Unit = { chatId ->
        viewModel.coverWithOwnScreen()
        onOpenPolls(chatId)
    }
    // Android's Back while recording is Stop, into review — never Delete,
    // and never leaving the chat with the recording still running (S2.5).
    BackHandler(enabled = isRecording) { viewModel.stopRecording() }
    // Auto-lock would turn a long story into a parked draft halfway through.
    KeepScreenAwake(isRecording)

    // What only the screen can do for the reducer: the permission prompt,
    // the haptics (phones only — a tablet's smallest width is 600 dp or more,
    // S2.9), and where focus goes (S2.4): to the slot when a recording turns
    // hands-free — the keyboard goes down — and back to the field when it
    // ends, where a hardware keyboard would otherwise press the microphone
    // again with its next Enter.
    val slotFocus = remember { FocusRequester() }
    val focusManager = LocalFocusManager.current
    val softwareKeyboard = LocalSoftwareKeyboardController.current
    val configuration = LocalConfiguration.current
    val hapticsOnThisDevice by rememberUpdatedState(voiceHapticsOn(configuration.smallestScreenWidthDp))
    val keyboardAttached by rememberUpdatedState(
        configuration.keyboard != Configuration.KEYBOARD_NOKEYS &&
            configuration.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO,
    )
    LaunchedEffect(viewModel) {
        viewModel.voiceEffects.collect { effect ->
            when (effect) {
                ChatViewModel.VoiceEffect.AskPermission ->
                    micPermission.launch(Manifest.permission.RECORD_AUDIO)
                is ChatViewModel.VoiceEffect.Haptic ->
                    if (hapticsOnThisDevice) haptics.performHapticFeedback(effect.haptic.feedback())
                ChatViewModel.VoiceEffect.FocusSlot -> {
                    focusManager.clearFocus(force = true)
                    val _ = runCatching { slotFocus.requestFocus() }
                }
                ChatViewModel.VoiceEffect.Ended ->
                    if (keyboardAttached) {
                        val _ = runCatching { focusRequester.requestFocus() }
                        // ...WITHOUT the on-screen keyboard (#106, section 3):
                        // focusing a text field raises the IME on any device
                        // set to show it beside a physical keyboard, so a
                        // Delete tapped on the recording row used to open the
                        // keyboard by itself, over the conversation, though
                        // nobody had asked to type. The field takes focus for
                        // the physical keyboard's sake alone (S2.4); the IME
                        // comes when the field is tapped. A frame later, once
                        // the field's own show request has gone out.
                        withFrameNanos { }
                        softwareKeyboard?.hide()
                    }
            }
        }
    }
    // One thing of the chat's plays at a time, and nothing over a recording
    // (S1.7): starting one pauses what plays, and every play control says why
    // it waits.
    // The app's now-playing owner (#79, Phase 2), provided by MainActivity;
    // a chat composed without one (a test) keeps its own.
    val playback = playbackOwner ?: remember { PlaybackCoordinator() }
    LaunchedEffect(isRecording) { if (isRecording) playback.pauseAll() }
    val recordingGate = remember(isRecording) {
        RecordingGate(recording = isRecording, explain = viewModel::explainPlaybackWhileRecording)
    }

    // The other half of "reading": whether the newest message is on
    // screen at all. Same index <= 1 test the follow rule below uses
    // (reverseLayout, so index 0 is the newest, at the bottom; 1 covers
    // the anchor holding onto the previous newest row). Only the
    // LazyListState knows this, so the screen has to hand it over —
    // without it the ViewModel reports a chat read wherever the list
    // happens to be parked, and the server's marker never comes back.
    LaunchedEffect(listState) {
        snapshotFlow { listState.firstVisibleItemIndex <= 1 }
            .distinctUntilChanged()
            .collect { viewModel.setAtNewest(it) }
    }

    // THE OPENING BRANCHES. Both of them end in setSettled(), which is
    // what lets the read collector believe the list's position — see
    // ChatViewModel's header for why an unsettled screen must never be
    // trusted to say "at the newest message".
    //
    // Gated on the ViewModel's own `settled` rather than on a
    // rememberSaveable: it survives a rotation exactly as one would, so
    // a reader who has already scrolled away is not re-anchored — and
    // unlike a saveable it cannot outlive the flow it gates, which is
    // what would leave a restored screen anchored and never settled,
    // i.e. never able to report a read at all.
    LaunchedEffect(openAnchor) {
        val decision = openAnchor ?: return@LaunchedEffect
        if (settled) return@LaunchedEffect
        when (decision) {
            // Nothing unread, or the anchor gave up: the chat opens
            // where it always did, and there is nothing to wait for.
            is OpenAnchor.Newest -> viewModel.setSettled()
            // Anchored: hand the target to the same pipeline a quote tap
            // uses. Whichever way that ends — found and scrolled, or out
            // of pages — it settles.
            is OpenAnchor.Message ->
                pendingJump = JumpRequest(serverId = decision.serverId, anchor = true)
        }
    }

    // Jump to a quoted message, or to the opening anchor. Best-effort by
    // design: the thread holds a bounded window, so this pages older a
    // few times looking for the target and then gives up — for a quote
    // the excerpt is already on screen, which is most of what the tap was
    // asking for. Pages OLDER only: both kinds of target point backwards.
    // Searching for the target: pages older, bounded, then gives up. It
    // deliberately does NOT scroll or highlight — writing pendingJump
    // from inside an effect keyed on pendingJump cancels that same
    // effect, which is what silently killed the scroll and the highlight
    // mid-flight. Finding it hands over to the effect below.
    LaunchedEffect(pendingJump, items) {
        val request = pendingJump ?: return@LaunchedEffect
        val found = items.any {
            it is ChatListItem.MessageItem && it.entity.serverId == request.serverId
        }
        when {
            found -> {
                jumpPagesTried = 0
                pendingJump = null
                scrollToJump = request
            }
            // A page is already in flight; this effect re-runs when it lands.
            loadingOlder -> Unit
            // Bounded on its OWN count, never on the window growing:
            // loadOlder widens the window whether or not the network
            // answered, so an offline search would otherwise appear to
            // make progress forever while fetching nothing. Without a cap
            // this also re-fires on every later change to `items` (a new
            // message arriving is enough) and would keep paging a history
            // that does not contain the target — the normal case for a
            // quote once a chat is old enough.
            items.isNotEmpty() && jumpPagesTried < ChatViewModel.MAX_JUMP_PAGES -> {
                jumpPagesTried++
                viewModel.loadOlder()
            }
            else -> {
                pendingJump = null
                jumpPagesTried = 0
                // Out of pages. For an anchored open that is the
                // give-up: the reader stays at the newest message, and
                // the screen has to settle or it would never report a
                // read again.
                if (request.anchor) viewModel.setSettled()
            }
        }
    }

    // Doing the move, keyed only on the request it is moving to, so
    // nothing it writes can restart it. `items` is read but not a key: a
    // message arriving mid-scroll must not cancel the highlight, and the
    // index is recomputed inside anyway.
    LaunchedEffect(scrollToJump) {
        val request = scrollToJump ?: return@LaunchedEffect
        if (request.anchor) {
            // The offset comes from the LIST's viewport, not from the
            // configuration's screen height — the latter counts neither
            // the IME nor the composer, and in a reverseLayout list an
            // offset that is too small lands the anchor at the BOTTOM
            // edge with every unread message off screen ABOVE it, which
            // looks exactly like the bug this feature exists to fix. The
            // viewport is only known once the list has laid out, so wait
            // for it rather than reading a zero on the first frame.
            // Bounded, because the ONE thing this must never do is fail
            // to finish: settling is what re-arms read reporting, and a
            // screen that waits forever for a viewport it is never going
            // to get would stop reporting reads for as long as it is
            // open. Timing out means opening where we already are, which
            // is the same answer the search's give-up gives.
            val viewportPx = withTimeoutOrNull(ANCHOR_VIEWPORT_TIMEOUT_MS) {
                snapshotFlow { listState.layoutInfo.viewportSize.height }.first { it > 0 }
            }
            if (viewportPx != null) {
                val offset = -(viewportPx - anchorTopMarginPx).coerceAtLeast(0)
                // Twice, recomputing between: item indices are not
                // message indices (date pills are interleaved), the
                // divider row is built from the same state change that
                // started this and may not be in `items` on the first
                // pass, and a message arriving mid-move shifts
                // everything by one. The second pass costs nothing when
                // the first one already landed.
                repeat(2) { pass ->
                    val index = anchorIndex(items, request.serverId)
                    if (index >= 0) listState.scrollToItem(index, scrollOffset = offset)
                    if (pass == 0) delay(ANCHOR_SETTLE_MS)
                }
            }
            // Settled BEFORE the key is cleared: this is the line that
            // re-arms read reporting, and it must not depend on how
            // Compose schedules the restart of an effect that just
            // rewrote its own key.
            viewModel.setSettled()
            scrollToJump = null
            return@LaunchedEffect
        }
        val index = items.indexOfFirst {
            it is ChatListItem.MessageItem && it.entity.serverId == request.serverId
        }
        if (index >= 0) {
            // Centred, like iOS: the quoted message with its neighbourhood
            // still visible, rather than jammed against the bottom edge.
            listState.animateScrollToItem(index, scrollOffset = -centreOffsetPx)
            highlightedMessageId = request.serverId
            delay(HIGHLIGHT_MS)
            if (highlightedMessageId == request.serverId) highlightedMessageId = null
        }
        scrollToJump = null
    }

    // guarded loadOlder. derivedStateOf collapses scroll churn into a
    // boolean edge; the effect only runs on the flip to true. The
    // items.isNotEmpty() guard lives INSIDE the derivation (items is
    // snapshot state, so it stays reactive): the chat-empty item alone
    // must not count as "near the old end", and guarding in the effect
    // body instead would latch nearOldEnd true during the empty state
    // and never re-flip once messages arrive.
    val nearOldEnd by remember {
        derivedStateOf {
            val info = listState.layoutInfo
            val last = info.visibleItemsInfo.lastOrNull()?.index ?: 0
            items.isNotEmpty() && info.totalItemsCount > 0 && last >= info.totalItemsCount - 10
        }
    }
    // Suppressed until the screen has settled. An anchored open parks
    // the reader well up the list, which is inside this trigger's band —
    // so it would fire a page fetch on open, in a race with the anchor
    // search's own bounded paging, for history nobody has scrolled to
    // yet. The anchor search calls loadOlder directly for what it needs;
    // once the screen settles this takes over as usual.
    LaunchedEffect(nearOldEnd, settled) {
        if (nearOldEnd && settled) viewModel.loadOlder()
    }

    // Follow new messages explicitly. The LazyColumn only auto-follows
    // an index-0 insert while resting at EXACTLY offset zero — a few
    // pixels of drift (keyboard churn, a hair of overscroll) and a
    // fresh message stays hidden below the fold. Same rules as iOS: my
    // own send always lands the list on the new bubble, an inbound
    // message follows only when the user is already at the bottom
    // (index ≤ 1 covers "the anchor held onto the previous newest
    // row"); a reader deep in history is never yanked down.
    val newestMessage by remember {
        derivedStateOf {
            items.firstOrNull { it is ChatListItem.MessageItem } as? ChatListItem.MessageItem
        }
    }
    var lastNewestKey by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(newestMessage?.key) {
        val newest = newestMessage ?: return@LaunchedEffect
        val previousKey = lastNewestKey
        lastNewestKey = newest.key
        // First emission = the chat opening at the bottom, not a new
        // message; a same-key relaunch is just this effect settling.
        if (previousKey == null || previousKey == newest.key) return@LaunchedEffect
        // Not while the screen is still opening. index <= 1 is true of
        // every list that has not been scrolled yet, anchored or not, so
        // a message arriving mid-open would pull the reader to the
        // bottom out from under the anchor that is about to move them.
        if (!settled) return@LaunchedEffect
        if (newest.entity.senderId == myUserId || listState.firstVisibleItemIndex <= 1) {
            listState.animateScrollToItem(0)
        }
    }

    // The bar tonally lifts once messages scroll beneath it. Driven
    // from the list, not pinnedScrollBehavior: reverseLayout inverts
    // the nestedScroll deltas the behavior reads (and old-end overscroll
    // can latch the bar lifted), while canScrollForward is true exactly
    // while older messages extend beneath the bar.
    val barLifted by remember { derivedStateOf { listState.canScrollForward } }
    val barColor by animateColorAsState(
        targetValue = if (barLifted) {
            MaterialTheme.colorScheme.surfaceContainer
        } else {
            MaterialTheme.colorScheme.surface
        },
        label = "chatBarLift",
    )

    // "Show text" under every recording here reaches the screen's own
    // Transcripts through this, rather than through every bubble's
    // parameters (docs/protocol.md, "Transcripts on request").
    CompositionLocalProvider(
        LocalTranscripts provides viewModel.transcripts,
        LocalPlaybackCoordinator provides playback,
        LocalRecordingGate provides recordingGate,
    ) {
    Scaffold(
        modifier = Modifier
            // The conversation pane, for the video recorder: its circle and
            // controls stand over it, and its scrim is lighter here (#79, S3.3).
            .onGloballyPositioned { coordinates -> videoRecorder?.paneBounds = coordinates.boundsInRoot() },
        topBar = {
            TopAppBar(
                title = {
                    // A group's name is the way into its info, as on the
                    // other clients — the Info button beside it is the same
                    // door for whoever does not think to tap a title.
                    val groupId = chat?.takeIf { GroupRules.isGroup(it.kind) }?.id
                    Column(
                        modifier = if (groupId != null) {
                            Modifier.clickable(onClickLabel = stringResource(R.string.s_group_info)) {
                                onOpenGroupInfo(groupId)
                            }
                        } else {
                            Modifier
                        },
                    ) {
                        Text(
                            text = chat?.title ?: "",
                            style = MaterialTheme.typography.titleMedium,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        // The subtitle line is reserved even while nobody is
                        // typing, so the bar never changes height. Sized from
                        // the label's own line height (sp → dp), not a fixed
                        // dp, so large font scales don't clip the text.
                        val subtitleHeight = with(LocalDensity.current) {
                            MaterialTheme.typography.labelSmall.lineHeight.toDp()
                        }
                        Box(modifier = Modifier.height(subtitleHeight)) {
                            // Keep the last name around for the fade-out —
                            // typingUser is already null during the exit.
                            val lastTypingUser = remember { mutableStateOf("") }
                            typingUser?.let { lastTypingUser.value = it }
                            // Fully qualified: picks the top-level overload —
                            // the enclosing bar Column's ColumnScope extension
                            // is not callable implicitly from this Box.
                            androidx.compose.animation.AnimatedVisibility(
                                visible = typingUser != null,
                                enter = fadeIn(tween(150)),
                                exit = fadeOut(tween(150)),
                            ) {
                                Text(
                                    text = stringResource(R.string.s_is_typing, lastTypingUser.value),
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.primary,
                                    maxLines = 1,
                                    // An ellipsis, not a hard clip mid-glyph, for a long name.
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.s_back))
                    }
                },
                actions = {
                    // A direct chat is the one place a call can start from:
                    // a call lives in a direct chat (docs/protocol.md,
                    // "Voice calls"). Hidden, not disabled, on a server
                    // that has calls off.
                    if (callsEnabled && GroupRules.offersCalls(chat?.kind)) {
                        // The KIND is chosen here, at placement, and fixed
                        // for the call's life (docs/protocol.md, "Video")
                        // — hence two buttons, never a mid-call switch.
                        //
                        // Disabled while recording (#79, S1.7): a call over a
                        // recording has no right answer, and nothing records
                        // during one.
                        if (videoCallsEnabled) {
                            IconButton(onClick = startVideoCall, enabled = !isRecording) {
                                Icon(Icons.Filled.Videocam, contentDescription = stringResource(R.string.s_video_call))
                            }
                        }
                        IconButton(onClick = startCall, enabled = !isRecording) {
                            Icon(Icons.Filled.Call, contentDescription = stringResource(R.string.s_voice_call))
                        }
                    }
                    // The way back to a decision the family has scrolled past
                    // (docs/protocol.md, "Finding the open ones"). The family
                    // chat and groups only, because polls exist nowhere else
                    // — which is also why this slot was empty there: the
                    // whole block above is gated on a DIRECT chat, so the
                    // family chat carried no action at all.
                    //
                    // The badge counts open polls THIS READER has not voted in
                    // (util/OpenPollsBadge.kt, mirrored on iOS), not all open
                    // polls: a count that stays lit after you have answered
                    // everything, until somebody else closes them, stops
                    // meaning anything within a day.
                    if (GroupRules.offersPolls(chat?.kind)) {
                        BadgedBox(
                            badge = {
                                if (openPollsToAnswer > 0) {
                                    Badge { Text(openPollsToAnswer.toString()) }
                                }
                            },
                        ) {
                            IconButton(onClick = { chat?.id?.let(openOwnPolls) }) {
                                Icon(
                                    Icons.Filled.Poll,
                                    contentDescription = stringResource(R.string.s_open_polls),
                                )
                            }
                        }
                    }
                    // A group's info (docs/protocol.md, "Groups").
                    chat?.takeIf { GroupRules.isGroup(it.kind) }?.let { group ->
                        IconButton(onClick = { onOpenGroupInfo(group.id) }) {
                            Icon(
                                Icons.Outlined.Info,
                                contentDescription = stringResource(R.string.s_group_info),
                            )
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = barColor),
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                // What the Scaffold's padding already covers — the system
                // bars, the navigation bar at the bottom among them — is
                // consumed here, so the two below add only the REST: the
                // navigation bar used to be added twice (an empty 24dp band
                // under the composer), and with the keyboard up the IME's
                // whole height went on top of the Scaffold's share of it,
                // which on a phone lying down was the composer's last 24dp
                // (#106, section 3, fix 4).
                .consumeWindowInsets(padding)
                .imePadding()
                .navigationBarsPadding()
                // A hardware keyboard (S1.6, S2.4): Ctrl+Shift+R records a voice
                // message, and pressed during one STOPS it into review — a
                // shortcut never sends; Esc while recording is Stop. A held key
                // repeats, and a repeat must not toggle it back.
                .onPreviewKeyEvent { event ->
                    if (event.type != KeyEventType.KeyDown || event.nativeKeyEvent.repeatCount > 0) {
                        return@onPreviewKeyEvent false
                    }
                    when {
                        event.key == Key.R && event.isCtrlPressed && event.isShiftPressed &&
                            !event.isAltPressed && !event.isMetaPressed -> {
                            viewModel.recordVoiceMessage(voiceEnvironment())
                            true
                        }
                        event.key == Key.Escape && isRecording -> {
                            viewModel.stopRecording()
                            true
                        }
                        else -> false
                    }
                },
        ) {
            OfflineBanner(isOnline = isOnline, socketState = socketState)

            BoxWithConstraints(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth(),
            ) {
                // The conversation's column (#106, ConversationColumn —
                // `min(pane − 2 × gutter, 1024)`, centred), replacing #44's
                // 560dp readable column: bubbles keep a readable measure by
                // their OWN cap (bubbleMaxWidth, 560dp), so the column can
                // use a tablet's width instead of leaving 40% of it empty.
                // Padding rather than a narrower list, so a drag anywhere in
                // the window still scrolls the thread and the empty state's
                // fillParentMaxSize still means the whole pane. On a phone
                // the padding is the 12dp it always was.
                val listPadding = ConversationColumn.listPadding(maxWidth)
                // How far the column stands in from where a phone's would:
                // zero until the 1024dp cap binds. What the jump-to-newest
                // button adds to its own margin, to stay at the column's edge.
                val columnInset = ConversationColumn.composerInset(maxWidth)
                // The width every row is laid out at, said once for all of
                // them (LocalBubbleRowWidth says why): the list's width less
                // its horizontal content padding, in whole pixels, each side
                // rounded the way LazyColumn rounds its own padding — so it
                // is the very number each row's BoxWithConstraints used to
                // report.
                val density = LocalDensity.current
                val rowWidth = with(density) {
                    val sidePx = listPadding.roundToPx()
                    (constraints.maxWidth - 2 * sidePx).coerceAtLeast(0).toDp()
                }
                CompositionLocalProvider(
                    LocalBubbleRowWidth provides rowWidth,
                    LocalMotionHold provides motionHold,
                ) {
                    LazyColumn(
                        state = listState,
                        modifier = Modifier.fillMaxSize(),
                        reverseLayout = true,
                        contentPadding = PaddingValues(
                            horizontal = listPadding,
                            vertical = 8.dp,
                        ),
                    ) {
                        if (items.isEmpty() && initialLoadSettled) {
                            item(key = "chat-empty") {
                                Box(
                                    modifier = Modifier.fillParentMaxSize(),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    EmptyState(
                                        icon = Icons.Outlined.Forum,
                                        title = stringResource(R.string.s_no_messages_yet),
                                        // A 1:1 chat is not "your family chat",
                                        // and neither is a group.
                                        subtitle = stringResource(
                                            if (chat?.kind == GroupRules.DIRECT || GroupRules.isGroup(chat?.kind)) {
                                                R.string.s_say_hi_direct
                                            } else {
                                                R.string.s_say_hi_family
                                            },
                                        ),
                                    )
                                }
                            }
                        }
                        items(
                            items,
                            key = { it.key },
                            // Per row KIND, so a row scrolling in reuses the
                            // slot of one of its own kind rather than whatever
                            // left last — a day pill's slot is no start for a
                            // bubble.
                            contentType = { it.contentType },
                        ) { item ->
                            // A jumped-to bubble is briefly tinted, so the eye
                            // lands on the right one in a wall of text.
                            val jumped = item is ChatListItem.MessageItem &&
                                item.entity.serverId != null &&
                                item.entity.serverId == highlightedMessageId
                            val highlight = jumpTint(
                                jumped = jumped,
                                tint = MaterialTheme.colorScheme.primary.copy(alpha = 0.12f),
                            )
                            Box(
                                modifier = Modifier
                                    // Fading in and sliding are for a chat that
                                    // is OPEN. While it is still opening (the
                                    // anchor scroll, the first pages of a
                                    // catch-up landing) every row would animate
                                    // into a position the reader has not been
                                    // shown yet — work for frames nobody sees.
                                    .animateItem(
                                        fadeInSpec = if (settled) tween(200) else null,
                                        placementSpec = if (settled) {
                                            spring(stiffness = Spring.StiffnessMediumLow)
                                        } else {
                                            null
                                        },
                                    )
                                    .background(highlight, RoundedCornerShape(12.dp)),
                            ) {
                                when (item) {
                                    is ChatListItem.DateSeparator -> DateSeparatorPill(item.label)
                                    is ChatListItem.NewMessagesDivider ->
                                        NewMessagesDividerRow(item.count)
                                    is ChatListItem.MessageItem -> MessageBubble(
                                        blockedUserIds = blockedUserIds,
                                        revealedMessages = revealedMessages,
                                        item = item,
                                        chat = chat,
                                        isMine = item.entity.senderId == myUserId,
                                        fromAssistant = assistantUserId != null &&
                                            item.entity.senderId == assistantUserId,
                                        // Asked of the ROW, not only of the
                                        // live set: a picture answer produces
                                        // no deltas to put an id in it, and a
                                        // relaunch mid-answer starts with it
                                        // empty (AssistantAnswer).
                                        isStreaming = AssistantAnswer.isWorking(
                                            entity = item.entity,
                                            isAssistantChat = chat?.kind == "ai",
                                            assistantUserId = assistantUserId,
                                            myUserId = myUserId,
                                            streamingIds = streamingIds,
                                            failedIds = failedAssistantAnswers.keys,
                                        ),
                                        answerFailure = item.entity.serverId
                                            ?.let { failedAssistantAnswers[it] },
                                        myUserId = myUserId,
                                        memberNames = memberNames,
                                        memberAvatars = memberAvatars,
                                        linkPreviews = linkPreviews,
                                        previewsEnabled = linkPreviewsEnabled,
                                        mapPreviewsEnabled = mapPreviewsEnabled,
                                        onRequestPreview = viewModel::requestLinkPreview,
                                        streamUrl = viewModel::attachmentStreamUrl,
                                        onFailedTap = { failedActionTarget = it },
                                        onToggleReaction = applyToggle,
                                        onVote = { serverId, optionId ->
                                            haptics.performHapticFeedback(HapticFeedbackType.Confirm)
                                            viewModel.vote(serverId, optionId)
                                        },
                                        // Not while recording, like the toolbar's (#79, S1.7).
                                        onCallBack = if (callsEnabled && GroupRules.offersCalls(chat?.kind) && !isRecording) {
                                            startCall
                                        } else {
                                            null
                                        },
                                        onTapQuote = {
                                            pendingJump = JumpRequest(serverId = it, anchor = false)
                                        },
                                        onOpenThread = { rootId -> chat?.id?.let { openOwnThread(it, rootId) } },
                                        onTapMention = { userId -> viewModel.openDirectChat(userId, onOpenChat) },
                                        onReply = { replied -> beginReplyTo(replied.entity) },
                                        onOpenAttachment = { attachment ->
                                            if (attachment.isSticker) {
                                                // Shown larger, with "Add to
                                                // family stickers" — not the
                                                // photo viewer, which zooms a
                                                // photograph and would draw
                                                // frame zero on black.
                                                viewingSticker = attachment
                                            } else if (attachment.isFile) {
                                                openFile(attachment, false)
                                            } else {
                                                // Built here, the one place the
                                                // whole message is in scope: the
                                                // viewer pages through all of its
                                                // media, starting on the tapped
                                                // one, and the per-attachment
                                                // callbacks below stay as they are.
                                                viewingAlbum = AttachmentAlbum.opening(
                                                    item.entity.attachmentList,
                                                    attachment,
                                                    sentAt = item.entity.createdAt,
                                                )
                                            }
                                        },
                                        onLongPress = { pressed, bounds ->
                                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                            pickerTarget = ReactionPickerTarget(pressed, bounds)
                                        },
                                        // While the capsule is open its anchor
                                        // tracks the bubble's live bounds — the
                                        // focusable popup closes the keyboard and
                                        // the list shifts under it, so a one-shot
                                        // snapshot would go stale. No-op (no
                                        // state write) while no capsule is open.
                                        //
                                        // The bounds are worked out only for
                                        // that one bubble: every other row's
                                        // placement costs a key comparison.
                                        onPositioned = { positioned, coordinates ->
                                            val current = pickerTarget
                                            if (current != null && current.item.key == positioned.key) {
                                                val rect = coordinates.boundsInWindow()
                                                if (current.anchorBounds != rect) {
                                                    pickerTarget = current.copy(anchorBounds = rect)
                                                }
                                            }
                                        },
                                    )
                                }
                            }
                        }
                        if (items.isNotEmpty()) {
                            // Last index = the visually-top (oldest) end. The 32dp
                            // box is always composed so the item's height truly
                            // never changes; only the spinner inside fades, so
                            // appearing never shifts the oldest messages and the
                            // exit animation can actually play. Gated on a
                            // non-empty list so this extra item never renders in
                            // an empty chat; the chat-empty item is likewise
                            // excluded from the nearOldEnd trigger by its
                            // items.isNotEmpty() guard.
                            item(key = "chat-older-loading") {
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(32.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    androidx.compose.animation.AnimatedVisibility(
                                        visible = loadingOlder,
                                        enter = fadeIn(tween(150)),
                                        exit = fadeOut(tween(150)),
                                    ) {
                                        CircularProgressIndicator(
                                            modifier = Modifier.size(20.dp),
                                            strokeWidth = 2.dp,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                // Scroll-to-newest: a pure overlay above the input bar; in
                // this reverseLayout list index 0 is the newest message.
                // The decision is showScrollToNewest's (see its header):
                // settled AND meaningfully off the bottom — the read
                // gate's own at-newest shape. The old `index > 5` hid
                // the button behind several screens of tall bubbles, and
                // an unsettled screen must never flash it mid-open.
                val showScrollToBottom by remember(settled) {
                    derivedStateOf {
                        showScrollToNewest(
                            settled = settled,
                            firstVisibleItemIndex = listState.firstVisibleItemIndex,
                        )
                    }
                }
                androidx.compose.animation.AnimatedVisibility(
                    visible = showScrollToBottom,
                    enter = scaleIn() + fadeIn(),
                    exit = scaleOut() + fadeOut(),
                    // At the trailing edge of the COLUMN, not of the window:
                    // a control pinned 300dp right of the last bubble is
                    // nowhere near the thing it acts on.
                    modifier = Modifier
                        .align(Alignment.BottomEnd)
                        .padding(start = 16.dp, top = 16.dp, bottom = 16.dp, end = 16.dp + columnInset),
                ) {
                    SmallFloatingActionButton(
                        onClick = { scope.launch { listState.animateScrollToItem(0) } },
                        containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                        contentColor = MaterialTheme.colorScheme.primary,
                    ) {
                        Icon(
                            imageVector = Icons.Filled.KeyboardArrowDown,
                            contentDescription = stringResource(R.string.s_scroll_to_newest),
                        )
                    }
                }
            }

            viewingAlbum?.let { album ->
                AttachmentViewer(
                    album = album,
                    streamUrl = viewModel::attachmentStreamUrl,
                    onShare = { attachment ->
                        viewingAlbum = null
                        shareAttachment(attachment, "")
                    },
                    onSave = { attachment, action ->
                        viewingAlbum = null
                        // The album holds every photo, video and GIF of the
                        // message, so it numbers them as the message would.
                        actOn(attachment, action, album.items, album.sentAt ?: System.currentTimeMillis())
                    },
                    onDismiss = { viewingAlbum = null },
                )
            }
            // While the video recorder is open the composer row is not drawn
            // and takes no hits: the recorder's own bar is where it was
            // (#79, decision 41).
            //
            // The composer keeps its full height whatever is left for it
            // (#106, section 3, fix 4): a phone lying down with the keyboard
            // up leaves about 60dp under the top bar, and the row used to
            // take what the Column could still give it — squeezed to a
            // sliver, the field and the slot cut in half. Measured at its
            // own height and anchored to the bottom, it wins over the list
            // (which collapses, as it must) and any overflow rises under the
            // top bar instead of out of the row.
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .wrapContentHeight(align = Alignment.Bottom, unbounded = true),
            ) {
            ComposerUnderRecorder(recorderOpen = recorderOpen) {
            InputBar(
                state = viewModel.inputState,
                onSend = viewModel::send,
                // Shown, not sent: answering a video message, an animation or
                // a sticker, the banner names it — its excerpt is its empty
                // body (#79, S5.7; #96). The draft the send carries stays the
                // server's cut.
                replyDraft = replyDraft?.let { draft ->
                    val named = if (draft.excerpt.isEmpty()) quotedMedia(items, draft.messageId) else null
                    if (named != null) draft.copy(excerpt = quotedMediaLabel(named)) else draft
                },
                replyAuthorName = replyDraft?.senderId?.let { sender ->
                    if (sender == myUserId) {
                        stringResource(R.string.s_you)
                    } else {
                        memberNames[sender] ?: stringResource(R.string.s_someone)
                    }
                } ?: "",
                onCancelReply = viewModel::cancelReply,
                mentionCandidates = mentionCandidates,
                onPickMention = viewModel::acceptMention,
                focusRequester = focusRequester,
                isEditing = editTarget != null,
                onCancelEdit = viewModel::cancelEdit,
                mediaState = mediaState,
                onPickMedia = {
                    pickMedia.launch(
                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo),
                    )
                },
                onPickFile = { pickFile.launch(arrayOf("*/*")) },
                onPasteFromClipboard = pasteFromClipboard,
                onPasteContent = pasteContent,
                onPasteTruncated = viewModel::reportPasteTruncated,
                showsPoll = canCreatePoll,
                onStartPoll = viewModel::beginPoll,
                showsStickers = stickerLimits != null,
                onOpenStickers = { stickerPanelOpen = true },
                staged = staged,
                onTakePhoto = { startCapture(false) },
                onTakeVideo = { startCapture(true) },
                onRecordAudio = startRecording,
                // The video entries (#79, S1.4–S1.6): S1.2's **round
                // available** — this server has video messages, this device
                // a camera, and this build records them — in a family or a
                // direct chat. The button itself is decided per keystroke.
                videoEntries = ComposerSlot.DoorInputs(
                    slot = ComposerSlot.SlotInputs(
                        recorderOpen = false,
                        recording = hold.recording,
                        editing = editTarget != null,
                        draftBlank = true,
                        staged = staged.isNotEmpty(),
                        assistantChat = chat?.kind == "ai",
                        canRecord = canRecordSound,
                        call = callLive,
                        busy = mediaState.isBusy,
                        notSent = notSent.isNotEmpty(),
                    ),
                    // Any chat of people — the family chat, a direct chat or
                    // a group (GroupRules.offersVideoMessages).
                    familyOrDirectChat = GroupRules.offersVideoMessages(chat?.kind),
                    serverOffersRound = roundVideoOffered,
                    hasCamera = hasCamera,
                    encoderProbePasses = true,
                    recordsRoundVideo = ComposerSlot.RECORDS_ROUND_VIDEO,
                ),
                onRecordVideo = openVideoRecorder,
                // Not during a call, and not while a recording nobody has
                // finished deciding about waits (#79, S1.5).
                recordAudioEnabled = !callLive && notSent.isEmpty(),
                // Removed from the assistant's chat on every client (S1.5,
                // Decision 24): every message there is a consented model call.
                showsRecordVoice = chat?.kind != "ai",
                assistantChat = chat?.kind == "ai",
                hasCamera = hasCamera,
                recordingMs = recordingMs,
                onStopRecording = viewModel::stopRecording,
                // The Send slot (#79, S1.3): what it is, and the voice
                // recording the shared reducer has.
                // `draftBlank` is the field's, and InputBar reads it there —
                // reading the draft up here would recompose the whole screen
                // on every keystroke.
                slotInputs = ComposerSlot.SlotInputs(
                    recorderOpen = recorderOpen,
                    recording = hold.recording,
                    editing = editTarget != null,
                    draftBlank = true,
                    staged = staged.isNotEmpty(),
                    assistantChat = chat?.kind == "ai",
                    canRecord = canRecordSound,
                    call = callLive,
                    busy = mediaState.isBusy,
                    notSent = notSent.isNotEmpty(),
                ),
                hold = hold,
                voiceLevel = voiceLevel,
                voiceLevels = voiceLevels,
                voiceLine = voiceLine,
                announcement = announcement,
                slotFocus = slotFocus,
                onActivateSlot = { viewModel.activateSlot(voiceEnvironment()) },
                onSendFromSlot = viewModel::sendFromSlot,
                onSlotPressIgnored = viewModel::slotPressIgnored,
                onDeleteRecording = viewModel::deleteRecording,
                onOtherAction = viewModel::otherAction,
                notSentFile = viewModel::notSentFile,
                onOpenSettings = openAppSettings,
                notSent = notSent,
                notSentInFlight = notSentInFlight,
                notSentReplyAuthor = { senderId ->
                    if (senderId == myUserId) memberYou else memberNames[senderId] ?: memberFallbackName
                },
                onSendNotSent = viewModel::sendNotSent,
                onDeleteNotSent = viewModel::deleteNotSent,
                onDiscardStaged = viewModel::discardStaged,
                onDismissMediaError = viewModel::clearMediaState,
                // The family chat, on a server with an assistant that names
                // its processor — the rule iOS has always used (#106).
                showsAssistantMention = AssistantConsent.offersMention(
                    chatKind = chat?.kind,
                    hasAssistant = assistantUserId != null,
                    processor = assistantProcessor,
                ),
                onShareLocation = shareLocation,
                // The picture affordances. Each is absent, not disabled,
                // wherever the server cannot do the thing — an affordance
                // that silently does nothing is worse than one that is not
                // there (docs/protocol.md, "Pictures").
                showsAssistantPicture = canShowAssistantPicture,
                onShowAssistantPicture = {
                    // Images only. A video is never shown to the
                    // assistant at any setting, so offering to pick one
                    // from THIS door would be offering something that
                    // cannot happen.
                    pickMedia.launch(
                        PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly),
                    )
                },
                showsDraw = offersDrawButton,
                onAskForPicture = viewModel::insertDrawToken,
                pictureNotice = assistantPictureNotice,
                mentionPictureNotice = mentionPictureNotice,
                showsPictureDescriptionHint = showsPictureDescriptionHint,
                assistantProcessor = assistantProcessor,
                assistantConsentNeeded = assistantConsentNeeded,
                assistantIsUnnamed = assistantIsUnnamed,
                onReviewAssistantConsent = viewModel::send,
            )
            }
            }
        }
    }
    }

    // "Delete this recording?" — ten seconds or more of a recording that
    // cannot be made again (#79, S2.5, S2.7, S2.8): one that was just stopped
    // to be asked about (Keep: review), a staged one, or a not-sent one (Keep:
    // where it is). Dismissing it is Keep.
    val askingAboutRecording = hold.phase is RecordGesture.Phase.AskingDelete
    if (askingAboutRecording || stagedDeleteAsk != null || deleteAsk != null) {
        val answer: (Boolean) -> Unit = { delete ->
            when {
                askingAboutRecording -> viewModel.answerRecordingDelete(delete)
                stagedDeleteAsk != null -> viewModel.answerStagedDelete(delete)
                else -> viewModel.answerDeleteAsk(delete)
            }
        }
        AlertDialog(
            onDismissRequest = { answer(false) },
            title = { Text(stringResource(R.string.s_delete_this_recording)) },
            confirmButton = {
                DestructiveTextButton(
                    label = stringResource(R.string.s_delete),
                    onClick = { answer(true) },
                )
            },
            dismissButton = {
                TextButton(onClick = { answer(false) }) {
                    Text(stringResource(R.string.s_keep))
                }
            },
        )
    }

    if (stickerPanelOpen) {
        StickerPanelSheet(
            viewModel = stickerViewModel,
            onPick = { item ->
                // ONE TAP SENDS: no caption, no confirmation. The sheet
                // closes so the sticker is seen landing in the thread.
                stickerPanelOpen = false
                viewModel.beginStickerSend { quote ->
                    stickerViewModel.send(item, viewModel.chatId, quote)
                }
            },
            onDismiss = { stickerPanelOpen = false },
        )
    }

    viewingSticker?.let { attachment ->
        StickerPreviewDialog(
            attachment = attachment,
            viewModel = stickerViewModel,
            onDismiss = { viewingSticker = null },
        )
    }

    addingFact?.let { prefill ->
        // Asked for here, not above: the facts model exists only once
        // somebody adds one from this chat.
        AddFactDialog(
            viewModel = hiltViewModel<FamilyFactsViewModel>(),
            prefill = prefill,
            onDismiss = { addingFact = null },
        )
    }

    pickerTarget?.let { target ->
        // The popup defers every close until its exit animations settle
        // (see ReactionPickerPopup) — so onPick only applies the toggle
        // (instantly), and the actual removal always arrives via
        // onDismiss / onMore afterwards.
        ReactionPickerPopup(
            target = target,
            transcripts = viewModel.transcripts,
            myUserId = myUserId,
            reactionExtras = remember(reactionUsage) { ReactionUsage.quickExtras(reactionUsage) },
            onPick = { emoji ->
                target.item.entity.serverId?.let {
                    applyToggle(it, emoji)
                    recordReactionUse(target.item.myReaction, emoji)
                }
            },
            onMore = {
                pickerTarget = null
                fullPickerTarget = target.item
            },
            onEdit = {
                val entity = target.item.entity
                pickerTarget = null
                entity.serverId?.let { serverId ->
                    viewModel.beginEdit(serverId, entity.body)
                    focusRequester.requestFocus()
                }
            },
            onReply = {
                pickerTarget = null
                beginReplyTo(target.item.entity)
            },
            onViewThread = {
                val entity = target.item.entity
                pickerTarget = null
                entity.serverId?.let { serverId ->
                    chat?.id?.let { openOwnThread(it, entity.threadRootId ?: serverId) }
                }
            },
            canViewThread = target.item.entity.serverId != null &&
                (target.item.entity.threadRootId != null || target.item.entity.replyCount > 0),
            // A video message opens in the existing viewer, with scrubbing
            // (#79, S5.4) — the same place a tap on a video tile goes.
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
                entity.serverId?.let { viewModel.closePoll(it) }
            },
            onCopy = {
                val body = target.item.entity.body
                pickerTarget = null
                // setClipEntry is suspend, hence the scope.
                scope.launch {
                    clipboard.setClipEntry(
                        ClipData.newPlainText(clipLabel, body).toClipEntry(),
                    )
                    // Android 13+ shows its own copy confirmation; ours
                    // on top of it would be a second one. A toast rather
                    // than a snackbar because this screen's bottom edge
                    // is the input bar, which a snackbar would cover.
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
                val body = entity.body
                // The first attachment with a file — never a location, which
                // has none to hand over (#138); a location shares its words.
                val attachment = AttachmentSaving.shareTarget(entity.attachmentList)
                pickerTarget = null
                if (attachment != null) {
                    shareAttachment(attachment, body)
                } else {
                    val send = Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_TEXT, body)
                    }
                    context.startActivity(Intent.createChooser(send, null))
                }
            },
            // Words only, for a member who may add, on their own message
            // (#262): never a recording or a call's record (docs/protocol.md,
            // "The family's own assistant").
            onAddFact = target.item.entity.takeIf { entity ->
                FamilyFacts.offersFromMessage(
                    body = entity.body,
                    isMine = entity.senderId == myUserId,
                    isRecording = RecordingMenu.kindOf(entity) != null,
                    isCall = entity.call != null,
                    mayAdd = mayAddFact,
                )
            }?.let { entity ->
                {
                    pickerTarget = null
                    addingFact = FamilyFacts.prefill(entity.body)
                }
            },
            onReport = {
                val entity = target.item.entity
                pickerTarget = null
                // THE ASSISTANT'S PATH, when the bubble is its reply: a
                // different endpoint and a different reader, so a different
                // sheet (docs/protocol.md, "Reporting the assistant").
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
                        // Resolved OUTSIDE the lambda: `context.getString`
                        // in a composable is what
                        // LocalContextGetResourceValueCall exists to catch,
                        // and the fallback is the same for every sender
                        // anyway.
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

    reportTarget?.let { target ->
        ReportSheet(
            displayName = target.displayName,
            supportContact = supportContact,
            // From a bubble, so a message is always named.
            isAboutMessage = target.messageId != null,
            onDismiss = { reportTarget = null },
            onSubmit = { reason ->
                viewModel.report(
                    reportedUserId = target.userId,
                    reason = reason,
                    messageId = target.messageId,
                ) {
                    reportTarget = null
                }
            },
        )
    }

    // The assistant's own sheet, to the people who run the server
    // (docs/protocol.md, "Reporting the assistant"). Report on an assistant
    // reply set this target but nothing drew it, so the tap did nothing
    // (found in #209).
    assistantReportTarget?.let { messageId ->
        AssistantReportSheet(
            supportContact = supportContact,
            onDismiss = { assistantReportTarget = null },
            onSubmit = { reason, note ->
                viewModel.reportAssistant(messageId, reason, note) { assistantReportTarget = null }
            },
        )
    }

    fullPickerTarget?.let { target ->
        ReactionSearchSheet(
            recents = recentReactions.choices,
            onPick = { emoji ->
                target.entity.serverId?.let { serverId ->
                    applyToggle(serverId, emoji)
                    recentReactions.scope?.let { viewModel.recordRecentReaction(it, emoji) }
                    recordReactionUse(target.myReaction, emoji)
                }
                fullPickerTarget = null
            },
            onDismiss = { fullPickerTarget = null },
        )
    }

    pollDraft?.let { draft ->
        PollComposerSheet(
            draft = draft,
            onQuestionChange = viewModel::setPollQuestion,
            onOptionChange = viewModel::setPollOption,
            onAddOption = viewModel::addPollOption,
            onRemoveOption = viewModel::removePollOption,
            onSend = viewModel::sendPoll,
            onDismiss = viewModel::cancelPoll,
        )
    }

    // The consent screen, raised by a send that would reach the model
    // (docs/protocol.md, "Consenting to the assistant"). Everything the
    // person needs is on it, not only behind the policy link.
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

    refusedForGood?.let { message ->
        AlertDialog(
            onDismissRequest = { refusedForGood = null },
            text = { Text(stringResource(message)) },
            confirmButton = {
                TextButton(onClick = {
                    refusedForGood = null
                    openAppSettings()
                }) {
                    Text(stringResource(R.string.s_open_settings))
                }
            },
            dismissButton = {
                TextButton(onClick = { refusedForGood = null }) {
                    Text(stringResource(R.string.s_not_now))
                }
            },
        )
    }

    failedActionTarget?.let { clientMsgId ->
        // Why, when the server said so in words this app has — a paid
        // family past its storage, above all (docs/protocol.md, "Paid
        // families"); otherwise the usual line.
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
}

/**
 * The least height the message menu is given, however little room the
 * capsule leaves it: one row at the default font and the panel's padding.
 */
private val MENU_LEAST_HEIGHT = 56.dp

/**
 * Full-window Popup hosting the scrim and the floating reaction capsule.
 * The position provider pins the popup to the window origin, so the
 * capsule can be absolutely placed against the bubble's boundsInWindow:
 * horizontally centered on the bubble, directly above it — or below when
 * the bubble sits too near the top — and clamped to the window with a
 * margin. Back press, scrim tap, and picking all dismiss — deferred:
 * each close path flips the shared transition off via exitThen and only
 * runs its action once the exit animations have settled, because
 * clearing pickerTarget immediately would unmount the Popup and the
 * declared exits could never play.
 */
@Composable
internal fun ReactionPickerPopup(
    target: ReactionPickerTarget,
    /**
     * The screen's transcripts, for "Show text" on a recording. A parameter,
     * not [LocalTranscripts]: this popup is composed outside the block that
     * provides that local, so the local is null here — and a required
     * parameter makes every caller say which transcripts it means.
     */
    transcripts: Transcripts?,
    myUserId: Long?,
    /** The reader's habits, as [ReactionUsage.quickExtras] names them (#135). */
    reactionExtras: List<String>,
    onPick: (String) -> Unit,
    onMore: () -> Unit,
    onReply: () -> Unit,
    /** Open the chain this message belongs to (docs/protocol.md, "Threads"). */
    onViewThread: () -> Unit = {},
    canViewThread: Boolean = false,
    /** A video message's "Open full screen" (#79, S5.4); null on everything else. */
    onOpenFullScreen: (() -> Unit)? = null,
    onEdit: () -> Unit,
    onClosePoll: () -> Unit,
    onCopy: () -> Unit,
    onShare: () -> Unit,
    /** Save to gallery, Save to… or Open with… one of the message's attachments (#138). */
    onAttachmentAction: (AttachmentDto, AttachmentSaving.Action) -> Unit,
    onReport: () -> Unit,
    onToggleBlock: () -> Unit,
    /** Everybody the reader has blocked, for the Block/Unblock label. */
    blockedUserIds: Set<Long>,
    /** The assistant's reserved account, which may be neither blocked nor reported. */
    assistantUserId: Long?,
    /** Whether this is the assistant's own chat, where every sender is it. */
    isAiChat: Boolean,
    onDismiss: () -> Unit,
    /** The chat's kind, for whether "Show text" may be asked here. */
    chatKind: String? = null,
    /** "Add to family facts"; null where this message does not offer it. */
    onAddFact: (() -> Unit)? = null,
) {
    // A recording — a voice message or a video message — gets the menu that
    // fits it (#79, the approved design): Show text, Playback speed (voice),
    // Save, Open full screen (video); no Copy or Edit where there is no text.
    val entity = target.item.entity
    val recordingKind = RecordingMenu.kindOf(entity)
    val recording = if (recordingKind != null) roundOf(entity) ?: voiceOf(entity) else null
    val transcriptAction = rememberTranscriptMenuAction(
        transcripts = transcripts,
        attachment = recording,
        chatKind = chatKind,
        chatId = entity.chatId,
        messageServerId = entity.serverId,
        senderId = entity.senderId,
    )
    val voiceSpeed = LocalPlaybackCoordinator.current?.voiceSpeed
    val speed by (voiceSpeed?.speed ?: remember { kotlinx.coroutines.flow.MutableStateFlow(1f) })
        .collectAsStateWithLifecycle()
    val speedName = stringResource(VoiceBubbleRules.speedLabel(speed))
    // What each attachment action can take (#138): every attachment with a
    // file — never a location — and the gallery only for photos, videos and
    // GIFs, so a recording keeps its one Save to… (#79).
    val resources = LocalResources.current
    val attachments = entity.attachmentList
    val kindWord: (AttachmentDto) -> String = { resources.getString(AttachmentSaving.kindWord(it)) }
    val galleryChoices = AttachmentSaving.choices(attachments, AttachmentSaving.Action.GALLERY, kindWord)
    val saveToChoices = AttachmentSaving.choices(attachments, AttachmentSaving.Action.SAVE_TO, kindWord)
    val openWithChoices = AttachmentSaving.choices(attachments, AttachmentSaving.Action.OPEN_WITH, kindWord)
    val atWindowOrigin = remember {
        object : PopupPositionProvider {
            override fun calculatePosition(
                anchorBounds: IntRect,
                windowSize: IntSize,
                layoutDirection: LayoutDirection,
                popupContentSize: IntSize,
            ): IntOffset = IntOffset.Zero
        }
    }
    // Shared entrance/exit transition: the scrim fades, the capsule
    // scales+fades against the bubble's edge. Hoisted above the Popup so
    // onDismissRequest can route through exitThen too.
    val entrance = remember { MutableTransitionState(false).apply { targetState = true } }
    var pending by remember { mutableStateOf<(() -> Unit)?>(null) }
    // Play the exit, then run the close action; the first caller wins so
    // a scrim tap during an in-flight exit can't re-arm a second action.
    fun exitThen(action: () -> Unit) {
        if (pending == null) {
            pending = action
            entrance.targetState = false
        }
    }
    LaunchedEffect(entrance) {
        snapshotFlow { entrance.isIdle && !entrance.currentState }
            .collect { exited -> if (exited) pending?.invoke() }
    }
    Popup(
        popupPositionProvider = atWindowOrigin,
        onDismissRequest = { exitThen(onDismiss) },
        properties = PopupProperties(focusable = true),
    ) {
        var containerSize by remember { mutableStateOf(IntSize.Zero) }
        var capsuleSize by remember { mutableStateOf(IntSize.Zero) }
        var menuSize by remember { mutableStateOf(IntSize.Zero) }
    // Which page the menu shows. Reset with the popup, so a reader who
    // left it on Safety does not reopen into Safety on another message,
    // one tap from Block.
    var onSafetyPage by remember { mutableStateOf(false) }
    // Or the attachments one action can take, when there are several to
    // choose from (#138) — measured the same way as Safety.
    var choicesPage by remember { mutableStateOf<AttachmentSaving.Action?>(null) }
        val density = LocalDensity.current
        val margin = with(density) { 12.dp.roundToPx() }
        val gap = with(density) { 8.dp.roundToPx() }

        val anchor = target.anchorBounds
        val showBelow = anchor.top - gap - capsuleSize.height < margin
        val x = (anchor.center.x - capsuleSize.width / 2f).roundToInt()
            .coerceIn(margin, maxOf(margin, containerSize.width - capsuleSize.width - margin))
        val y = if (showBelow) {
            (anchor.bottom + gap).roundToInt()
                .coerceAtMost(maxOf(margin, containerSize.height - capsuleSize.height - margin))
        } else {
            anchor.top.roundToInt() - gap - capsuleSize.height
        }
        val capsuleBottom = y + capsuleSize.height
        // At most the larger of the two spaces the capsule leaves, above
        // it and below it (#241). Taller than that, the rows scroll inside
        // it: in landscape or at a large font, a long menu used to stick
        // to the top edge with its last rows, Share and Safety among them,
        // off the screen. One row's height at the least. Nothing until the
        // popup has been measured.
        val menuMaxHeight = if (containerSize.height == 0) {
            Dp.Unspecified
        } else {
            with(density) {
                maxOf(
                    containerSize.height - margin - capsuleBottom - gap,
                    y - gap - margin,
                    MENU_LEAST_HEIGHT.roundToPx(),
                ).toDp()
            }
        }
        val menuModifier = Modifier
            .onSizeChanged { menuSize = it }
            .heightIn(max = menuMaxHeight)
        // The menu goes under the bubble, but never on top of the
        // capsule: a bubble taller than the window pins BOTH against the
        // same edge, and the menu is drawn second, so without this it
        // would simply cover the capsule and take the reactions with it.
        // Stack under the capsule when there is room, otherwise above.
        // The height above always fits one of the two.
        val menuX = (anchor.center.x - menuSize.width / 2f).roundToInt()
            .coerceIn(margin, maxOf(margin, containerSize.width - menuSize.width - margin))
        val preferredMenuY = (anchor.bottom.roundToInt() + gap)
            .coerceIn(margin, maxOf(margin, containerSize.height - menuSize.height - margin))
        val overlapsCapsule = preferredMenuY < capsuleBottom + gap &&
            preferredMenuY + menuSize.height > y - gap
        val menuY = when {
            !overlapsCapsule -> preferredMenuY
            capsuleBottom + gap + menuSize.height <= containerSize.height - margin ->
                capsuleBottom + gap
            else -> maxOf(margin, y - gap - menuSize.height)
        }

        Box(
            modifier = Modifier
                .fillMaxSize()
                .onSizeChanged { containerSize = it },
        ) {
            AnimatedVisibility(visibleState = entrance, enter = fadeIn(), exit = fadeOut()) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(Color.Black.copy(alpha = 0.32f))
                        .clickable(
                            interactionSource = remember { MutableInteractionSource() },
                            indication = null,
                            onClick = { exitThen(onDismiss) },
                        ),
                )
            }
            AnimatedVisibility(
                visibleState = entrance,
                enter = fadeIn() + scaleIn(
                    initialScale = 0.8f,
                    transformOrigin = TransformOrigin(0.5f, if (showBelow) 0f else 1f),
                ),
                exit = fadeOut() + scaleOut(),
                modifier = Modifier.offset { IntOffset(x, y) },
            ) {
                ReactionCapsule(
                    myReaction = target.item.myReaction,
                    extras = reactionExtras,
                    onPick = { emoji ->
                        // Apply the toggle immediately — the optimistic chip
                        // update must not wait for the capsule's exit — and
                        // defer only the popup removal.
                        onPick(emoji)
                        exitThen(onDismiss)
                    },
                    onMore = { exitThen(onMore) },
                    modifier = Modifier.onSizeChanged { capsuleSize = it },
                )
            }
            AnimatedVisibility(
                visibleState = entrance,
                enter = fadeIn() + scaleIn(
                    initialScale = 0.8f,
                    transformOrigin = TransformOrigin(0.5f, 0f),
                ),
                exit = fadeOut() + scaleOut(),
                modifier = Modifier.offset { IntOffset(menuX, menuY) },
            ) {
                // Two pages in the same measured panel: Safety swaps the
                // rows, `onSizeChanged` re-measures, and the placement
                // arithmetic above follows for free.
                if (onSafetyPage) {
                    MessageSafetyMenu(
                        isSenderBlocked = target.item.entity.senderId in blockedUserIds,
                        // The assistant is not a member: there is nothing to
                        // block, and the report goes down its own path.
                        isAssistantReply = SafetyRules.canReportAssistant(
                            senderId = target.item.entity.senderId,
                            myUserId = myUserId,
                            assistantUserId = assistantUserId,
                            isAiChat = isAiChat,
                            hasServerId = target.item.entity.serverId != null,
                        ),
                        onBack = { onSafetyPage = false },
                        onReport = { exitThen(onReport) },
                        onToggleBlock = { exitThen(onToggleBlock) },
                        modifier = menuModifier,
                    )
                } else if (choicesPage != null) {
                    val action = choicesPage ?: AttachmentSaving.Action.SAVE_TO
                    MessageAttachmentChoicesMenu(
                        choices = when (action) {
                            AttachmentSaving.Action.GALLERY -> galleryChoices
                            AttachmentSaving.Action.SAVE_TO -> saveToChoices
                            AttachmentSaving.Action.OPEN_WITH -> openWithChoices
                        },
                        onBack = { choicesPage = null },
                        onPick = { attachment -> exitThen { onAttachmentAction(attachment, action) } },
                        modifier = menuModifier,
                    )
                } else {
                MessageContextMenu(
                    onReply = { exitThen(onReply) },
                    onViewThread = { exitThen(onViewThread) },
                    onOpenFullScreen = onOpenFullScreen?.let { open -> { exitThen(open) } },
                    onEdit = { exitThen(onEdit) },
                    onClosePoll = { exitThen(onClosePoll) },
                    onCopy = { exitThen(onCopy) },
                    onShare = { exitThen(onShare) },
                    modifier = menuModifier,
                    galleryChoices = galleryChoices,
                    saveToChoices = saveToChoices,
                    openWithChoices = openWithChoices,
                    onAttachmentAction = { attachment, action ->
                        exitThen { onAttachmentAction(attachment, action) }
                    },
                    showChoices = { action -> choicesPage = action },
                    // Words to share, or an attachment with a file: a
                    // location on its own has neither (#138).
                    canShare = RecordingMenu.offersShare(recordingKind) &&
                        (entity.body.isNotEmpty() || AttachmentSaving.shareTarget(attachments) != null),
                    canReply = target.item.entity.serverId != null,
                    canViewThread = canViewThread,
                    // The reader's own, and never a sticker — the rule is
                    // [canEditMessage]'s, where a test holds it.
                    canEdit = canEditMessage(target.item.entity, myUserId),
                    // Closing is the AUTHOR's, and one-way — the family
                    // owner does not outrank them here, exactly as with
                    // editing. Hidden once the poll is already closed:
                    // the server would no-op it, and an action that does
                    // nothing is worse than no action.
                    canClosePoll = target.item.poll?.closed == false &&
                        target.item.entity.serverId != null &&
                        target.item.entity.senderId == myUserId,
                    canCopy = RecordingMenu.offersCopy(target.item.entity),
                    // Somebody else's message, and one the server can name.
                    // Never my own: `cannot_report_self` refuses that, and
                    // blocking yourself is refused too.
                    //
                    // NEVER THE ASSISTANT either. Its reserved account
                    // belongs to no family (`family_id IS NULL`), so both
                    // endpoints answer `not_same_family` — and a VISIBLE
                    // refusal is exactly what this feature may not produce.
                    // iOS and macOS exclude it the same way; without this
                    // the three apps disagree in public on every `@ai`
                    // answer.
                    canModerate = SafetyRules.canModerateMember(
                        senderId = target.item.entity.senderId,
                        myUserId = myUserId,
                        assistantUserId = assistantUserId,
                        isAiChat = isAiChat,
                        hasServerId = target.item.entity.serverId != null,
                    ) ||
                        // THE ASSISTANT'S OWN ROW (docs/protocol.md,
                        // "Reporting the assistant"): a reply may be
                        // reported, to the people who run the server rather
                        // than to the family owner. The Safety page below
                        // draws the one row that applies.
                        SafetyRules.canReportAssistant(
                            senderId = target.item.entity.senderId,
                            myUserId = myUserId,
                            assistantUserId = assistantUserId,
                            isAiChat = isAiChat,
                            hasServerId = target.item.entity.serverId != null,
                        ),
                    showSafety = { onSafetyPage = true },
                    onShowText = transcriptAction?.let { action ->
                        TranscriptMenuAction(action.label) { exitThen(action.run) }
                    },
                    playbackSpeed = speedName.takeIf { RecordingMenu.offersSpeed(recordingKind) && voiceSpeed != null },
                    onCyclePlaybackSpeed = { voiceSpeed?.step() },
                    onAddFact = onAddFact?.let { add -> { exitThen(add) } },
                )
                }
            }
        }
    }
}

/**
 * The actions under the bubble, beside the reaction capsule above it.
 * Copy and share are both purely local — the message text is already in
 * hand — so neither waits on the network or on the popup's exit.
 */
/**
 * "Replying to X" above the input field, with the way out. Its appearance
 * changes the input bar's height — which is fine here, unlike on iOS,
 * because the thread is a reverseLayout list anchored at the newest
 * message.
 */
@Composable
private fun ReplyBanner(
    authorName: String,
    excerpt: String,
    onCancel: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 12.dp, end = 4.dp, top = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .width(3.dp)
                .height(32.dp)
                .background(MaterialTheme.colorScheme.primary, RoundedCornerShape(1.5.dp)),
        )
        Spacer(Modifier.width(8.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = stringResource(R.string.s_replying_to, authorName),
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.primary,
            )
            Text(
                text = excerpt,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        IconButton(onClick = onCancel) {
            Icon(
                imageVector = Icons.Filled.Close,
                contentDescription = stringResource(R.string.s_cancel_reply),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * stringResource(R.string.s_editing_message) above the input field, with the way out. Cancelling
 * puts the displaced draft back — the composer was borrowed, and giving it
 * back unchanged is the least surprising thing it can do.
 */
@Composable
private fun EditBanner(onCancel: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 12.dp, end = 4.dp, top = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = Icons.Outlined.Edit,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = stringResource(R.string.s_editing_message),
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.weight(1f),
        )
        IconButton(onClick = onCancel) {
            Icon(
                imageVector = Icons.Filled.Close,
                contentDescription = stringResource(R.string.s_cancel_editing),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
internal fun MessageContextMenu(
    onReply: () -> Unit,
    onEdit: () -> Unit,
    onClosePoll: () -> Unit,
    onCopy: () -> Unit,
    onShare: () -> Unit,
    modifier: Modifier = Modifier,
    onViewThread: () -> Unit = {},
    /** A video message's "Open full screen" (#79, S5.4); null — no row — on anything else. */
    onOpenFullScreen: (() -> Unit)? = null,
    /**
     * Reply needs a server id to quote, so it is hidden — not disabled —
     * on a message that has not been acked yet.
     */
    canReply: Boolean = true,
    /** In a chain — a reply, or a root somebody answered (docs/protocol.md, "Threads"). */
    canViewThread: Boolean = false,
    /** Only the author may edit, and only once the message has an id. */
    canEdit: Boolean = false,
    /** Only the author may close their poll, and only while it is open. */
    canClosePoll: Boolean = false,
    /** A photo sent without a caption has nothing to copy. */
    canCopy: Boolean = true,
    /**
     * The attachments "Save to gallery", "Save to…" and "Open with…" can
     * each take (#138, [AttachmentSaving.choices]); an empty list — no row —
     * where none can. One is acted on straight away; several open a page
     * that lists them ([showChoices]).
     */
    galleryChoices: List<AttachmentSaving.Choice> = emptyList(),
    saveToChoices: List<AttachmentSaving.Choice> = emptyList(),
    openWithChoices: List<AttachmentSaving.Choice> = emptyList(),
    onAttachmentAction: (AttachmentDto, AttachmentSaving.Action) -> Unit = { _, _ -> },
    showChoices: (AttachmentSaving.Action) -> Unit = {},
    /** Not a voice message ([RecordingMenu.offersShare]), and something to share. */
    canShare: Boolean = true,
    /**
     * Somebody else's message, so it can be reported and its sender
     * blocked. Never true on my own — reporting yourself is refused
     * (`cannot_report_self`) and blocking yourself likewise.
     */
    canModerate: Boolean = false,
    /** Open the Safety page. */
    showSafety: () -> Unit = {},
    /** A recording's "Show text" / "Hide text" (#79); null — no row — on anything else, or while it is fetched. */
    onShowText: TranscriptMenuAction? = null,
    /** A voice message's "Playback speed" and its value now (#79); null on anything else. */
    playbackSpeed: String? = null,
    /** Steps the speed 1× → 1.5× → 2× and leaves the menu open, so the new value is seen. */
    onCyclePlaybackSpeed: () -> Unit = {},
    /**
     * "Add to family facts" (docs/protocol.md, "The family's own
     * assistant"); null — no row — for a member who may not add, and on a
     * message without words ([me.nettrash.familyconnect.util.FamilyFacts.offersFromMessage]).
     */
    onAddFact: (() -> Unit)? = null,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 3.dp,
        shadowElevation = 6.dp,
        modifier = modifier.width(IntrinsicSize.Max),
    ) {
        // Scrolls when the popup caps its height (#241).
        Column(modifier = Modifier.verticalScroll(rememberScrollState()).padding(vertical = 4.dp)) {
            if (canReply) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_reply),
                    icon = Icons.AutoMirrored.Outlined.Reply,
                    onClick = onReply,
                )
            }
            if (canViewThread) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_view_thread),
                    icon = Icons.Outlined.Forum,
                    onClick = onViewThread,
                )
            }
            if (onShowText != null) {
                MessageContextMenuItem(
                    label = stringResource(onShowText.label),
                    icon = Icons.AutoMirrored.Outlined.Subject,
                    onClick = onShowText.run,
                )
            }
            if (playbackSpeed != null) {
                val speedA11y = stringResource(R.string.s_playback_speed_a11y, playbackSpeed)
                MessageContextMenuItem(
                    label = stringResource(R.string.s_playback_speed),
                    icon = Icons.Outlined.Speed,
                    onClick = onCyclePlaybackSpeed,
                    trailing = playbackSpeed,
                    a11yLabel = speedA11y,
                )
            }
            if (canEdit) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_edit),
                    icon = Icons.Outlined.Edit,
                    onClick = onEdit,
                )
            }
            if (canClosePoll) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_close_poll),
                    icon = Icons.Outlined.HowToVote,
                    onClick = onClosePoll,
                )
            }
            if (canCopy) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_copy),
                    icon = Icons.Outlined.ContentCopy,
                    onClick = onCopy,
                )
            }
            // After Copy, as iOS, the Mac and the web place it: both take
            // the message's words somewhere else.
            if (onAddFact != null) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_add_to_family_facts),
                    icon = Icons.Outlined.Lightbulb,
                    onClick = onAddFact,
                )
            }
            // One row per action, for whichever attachments it can take
            // (#138): one is acted on, several are listed to pick from.
            fun choose(action: AttachmentSaving.Action, choices: List<AttachmentSaving.Choice>) {
                val only = choices.singleOrNull()
                if (only != null) onAttachmentAction(only.attachment, action) else showChoices(action)
            }
            if (galleryChoices.isNotEmpty()) {
                // Android's chooser cannot do this on its own, unlike
                // iOS's share sheet — hence a row of its own here.
                MessageContextMenuItem(
                    label = stringResource(R.string.s_save_to_gallery),
                    icon = Icons.Outlined.Download,
                    onClick = { choose(AttachmentSaving.Action.GALLERY, galleryChoices) },
                )
            }
            if (saveToChoices.isNotEmpty()) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_save_to),
                    icon = Icons.Outlined.Folder,
                    onClick = { choose(AttachmentSaving.Action.SAVE_TO, saveToChoices) },
                )
            }
            if (openWithChoices.isNotEmpty()) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_open_with),
                    icon = Icons.AutoMirrored.Outlined.OpenInNew,
                    onClick = { choose(AttachmentSaving.Action.OPEN_WITH, openWithChoices) },
                )
            }
            // After Save, as iOS, Windows and the web order a video
            // message's menu; only a video message has it, and a video
            // message has no Edit, poll or Copy above.
            if (onOpenFullScreen != null) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_open_full_screen),
                    icon = Icons.Filled.OpenInFull,
                    onClick = onOpenFullScreen,
                )
            }
            if (canShare) {
                MessageContextMenuItem(
                    label = stringResource(R.string.s_share),
                    icon = Icons.Outlined.Share,
                    onClick = onShare,
                )
            }
            if (canModerate) {
                // Report and Block live one level down, under Safety —
                // matching iOS and macOS. The panel MEASURES itself here
                // (Modifier.onSizeChanged at the popup), so swapping the
                // rows needs no arithmetic; iOS has to compute both pages'
                // heights by hand.
                MessageContextMenuItem(
                    label = stringResource(R.string.s_safety),
                    icon = Icons.Outlined.Shield,
                    onClick = showSafety,
                )
            }
        }
    }
}

/**
 * The attachments one action can take, when a message has several (#138):
 * the way back first, as on the Safety page, then one row each — a file by
 * its own name, anything else by its kind and number
 * ([AttachmentSaving.choices]).
 */
@Composable
internal fun MessageAttachmentChoicesMenu(
    choices: List<AttachmentSaving.Choice>,
    onBack: () -> Unit,
    onPick: (AttachmentDto) -> Unit,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 3.dp,
        shadowElevation = 6.dp,
        modifier = modifier.width(IntrinsicSize.Max),
    ) {
        // Scrolls when the popup caps its height (#241).
        Column(modifier = Modifier.verticalScroll(rememberScrollState()).padding(vertical = 4.dp)) {
            MessageContextMenuItem(
                label = stringResource(R.string.s_back),
                icon = Icons.AutoMirrored.Outlined.ArrowBack,
                onClick = onBack,
            )
            choices.forEach { choice ->
                val attachment = choice.attachment
                MessageContextMenuItem(
                    label = choice.label,
                    icon = when {
                        attachment.isFile -> Icons.AutoMirrored.Outlined.InsertDriveFile
                        attachment.isAudio -> Icons.Outlined.Mic
                        attachment.isVideo -> Icons.Outlined.Videocam
                        else -> Icons.Outlined.Image
                    },
                    onClick = { onPick(attachment) },
                )
            }
        }
    }
}

/** The Safety page of [MessageContextMenu]: Report and Block, plus the way back. */
@Composable
private fun MessageSafetyMenu(
    isSenderBlocked: Boolean,
    onBack: () -> Unit,
    onReport: () -> Unit,
    onToggleBlock: () -> Unit,
    modifier: Modifier = Modifier,
    /** An assistant reply: one row, and it is the assistant's report. */
    isAssistantReply: Boolean = false,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 3.dp,
        shadowElevation = 6.dp,
        modifier = modifier.width(IntrinsicSize.Max),
    ) {
        // Scrolls when the popup caps its height (#241).
        Column(modifier = Modifier.verticalScroll(rememberScrollState()).padding(vertical = 4.dp)) {
            // First, so the way out is the first thing to find and the two
            // destructive rows are not where the finger already was.
            MessageContextMenuItem(
                label = stringResource(R.string.s_back),
                icon = Icons.AutoMirrored.Outlined.ArrowBack,
                onClick = onBack,
            )
            MessageContextMenuItem(
                // Two labels, because the two reports go to two readers: a
                // row that said "Report…" for an assistant reply would tell
                // somebody their family owner was about to read their own
                // private thread.
                label = if (isAssistantReply) {
                    stringResource(R.string.s_report_this_reply_ellipsis)
                } else {
                    stringResource(R.string.s_report_ellipsis)
                },
                icon = Icons.Outlined.Flag,
                onClick = onReport,
                tint = MaterialTheme.colorScheme.error,
            )
            if (isAssistantReply) {
                // And nothing else: the assistant is not a member, so there
                // is no Block half to draw.
                return@Column
            }
            MessageContextMenuItem(
                label = if (isSenderBlocked) {
                    stringResource(R.string.s_unblock)
                } else {
                    stringResource(R.string.s_block)
                },
                icon = if (isSenderBlocked) Icons.Outlined.LockOpen else Icons.Outlined.Block,
                onClick = onToggleBlock,
                // Unblocking is not destructive — it gives something
                // back — so only the Block direction is tinted.
                tint = if (isSenderBlocked) {
                    LocalContentColor.current
                } else {
                    MaterialTheme.colorScheme.error
                },
            )
        }
    }
}

@Composable
private fun MessageContextMenuItem(
    label: String,
    icon: ImageVector,
    onClick: () -> Unit,
    tint: Color = LocalContentColor.current,
    /** A value at the trailing edge — the playback speed's "1×". */
    trailing: String? = null,
    /** Said instead of the words, where the value needs saying with them. */
    a11yLabel: String? = null,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .then(if (a11yLabel != null) Modifier.clearAndSetSemantics {
                contentDescription = a11yLabel
                role = Role.Button
                onSemanticsClick { onClick(); true }
            } else Modifier)
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Icon(icon, contentDescription = null, tint = tint, modifier = Modifier.size(20.dp))
        Text(text = label, style = MaterialTheme.typography.bodyLarge, color = tint, modifier = Modifier.weight(1f, fill = false))
        if (trailing != null) {
            Spacer(Modifier.weight(1f))
            Text(
                text = trailing,
                style = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                color = MaterialTheme.colorScheme.primary,
            )
        }
    }
}

/**
 * The capsule itself: the quick set, then the reader's habits (#135: the
 * emoji they used last and the ones they use most), plus my current
 * reaction as an extra trailing item when it is none of those (so it can
 * always be seen and un-toggled), plus the "+" into the full picker. The
 * order is [ReactionUsage.capsule]'s. The row scrolls horizontally, which
 * is what lets up to five more cells fit a narrow screen.
 */
@Composable
private fun ReactionCapsule(
    myReaction: String?,
    extras: List<String>,
    onPick: (String) -> Unit,
    onMore: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val emojis = remember(myReaction, extras) { ReactionUsage.capsule(myReaction, extras) }
    Surface(
        shape = RoundedCornerShape(28.dp),
        color = MaterialTheme.colorScheme.surface,
        tonalElevation = 3.dp,
        shadowElevation = 6.dp,
        modifier = modifier,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 8.dp, vertical = 6.dp),
        ) {
            emojis.forEach { emoji ->
                // key so each cell's press state stays with its emoji when
                // the habits and the trailing off-list reaction slide in
                // and out.
                key(emoji) {
                    val selected = emoji == myReaction
                    val pressSource = remember { MutableInteractionSource() }
                    val pressScale = emojiPressScale(pressSource)
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .graphicsLayer {
                                scaleX = pressScale.value
                                scaleY = pressScale.value
                            }
                            .clip(CircleShape)
                            .background(
                                if (selected) {
                                    MaterialTheme.colorScheme.primaryContainer
                                } else {
                                    Color.Transparent
                                },
                            )
                            .clickable(
                                interactionSource = pressSource,
                                indication = ripple(),
                            ) { onPick(emoji) }
                            // The fill is the only sign of the reader's
                            // current reaction; TalkBack says it (#241).
                            .semantics { this.selected = emoji == myReaction }
                            .padding(5.dp),
                    ) {
                        Text(emoji, style = MaterialTheme.typography.titleLarge)
                    }
                }
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(MaterialTheme.colorScheme.surfaceVariant)
                    .clickable(onClick = onMore)
                    .padding(6.dp),
            ) {
                Icon(
                    imageVector = Icons.Filled.Add,
                    contentDescription = stringResource(R.string.s_more_reactions),
                    modifier = Modifier.size(22.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ReactionSearchSheet(
    recents: List<String>,
    onPick: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    val language = PushLanguage.of(stringResource(R.string.push_language))
    val loadedIndex by produceState(ReactionSearch.cachedIndex(language), language) {
        value = withContext(Dispatchers.Default) { ReactionSearch.index(language) }
    }
    val index = loadedIndex?.takeIf { it.tag == language }
    var query by rememberSaveable { mutableStateOf("") }
    val searching = ReactionSearch.normalize(query).isNotEmpty()
    val results = remember(index, query) { index?.search(query).orEmpty() }
    val recent = remember(recents) { ReactionSearch.recents(recents) }
    val gridScroll = rememberLazyGridState()
    val keyboard = LocalSoftwareKeyboardController.current
    val sheetTitle = stringResource(R.string.s_react)
    val searchLabel = stringResource(R.string.s_reaction_search)
    val recentLabel = stringResource(R.string.s_reaction_recents)
    var picked by remember { mutableStateOf(false) }

    fun jumpToSection(header: Int) {
        query = ""
        gridScroll.requestScrollToItem(header)
    }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        modifier = Modifier.semantics { paneTitle = sheetTitle },
        // Straight to full height, as skipPartiallyExpanded = true did.
        sheetState = rememberBottomSheetState(
            initialValue = SheetValue.Hidden,
            enabledValues = setOf(SheetValue.Hidden, SheetValue.Expanded),
        ),
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            Modifier
                .fillMaxWidth()
                .imePadding()
                .heightIn(max = 520.dp),
        ) {
            OutlinedTextField(
                value = query,
                onValueChange = {
                    query = it
                    gridScroll.requestScrollToItem(0)
                },
                label = { Text(searchLabel) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { keyboard?.hide() }),
                trailingIcon = if (query.isNotEmpty()) {
                    {
                        IconButton(onClick = { jumpToSection(0) }) {
                            Icon(Icons.Default.Close, contentDescription = stringResource(R.string.s_reaction_search_clear))
                        }
                    }
                } else {
                    null
                },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp),
            )
            LazyVerticalGrid(
                columns = GridCells.Adaptive(minSize = 48.dp),
                state = gridScroll,
                contentPadding = PaddingValues(horizontal = 16.dp, vertical = 4.dp),
                modifier = Modifier.fillMaxWidth().weight(1f),
            ) {
                val pick: (String) -> Unit = { emoji ->
                    if (!picked) {
                        picked = true
                        keyboard?.hide()
                        onPick(emoji)
                    }
                }
                if (searching) {
                    if (results.isEmpty() && index != null) {
                        item(span = { GridItemSpan(maxLineSpan) }) {
                            Text(
                                stringResource(R.string.s_reaction_search_empty),
                                modifier = Modifier.padding(vertical = 16.dp),
                            )
                        }
                    }
                    items(results, key = { "result:$it" }) { emoji ->
                        ReactionEmojiCell(emoji, index?.name(emoji) ?: emoji, pick)
                    }
                } else {
                    if (recent.isNotEmpty()) {
                        reactionSection("recent", { recentLabel }, recent, index, pick)
                    }
                    EMOJI_CATALOG.forEach { category ->
                        reactionSection(category.name, { stringResource(category.titleRes) }, category.emoji, index, pick)
                    }
                }
            }

            LazyRow(contentPadding = PaddingValues(horizontal = 16.dp)) {
                if (recent.isNotEmpty()) {
                    item(key = "recent") {
                        IconButton(onClick = { jumpToSection(0) }) {
                            Icon(Icons.Default.Schedule, contentDescription = recentLabel)
                        }
                    }
                }
                var sectionStart = if (recent.isEmpty()) 0 else 1 + recent.size
                EMOJI_CATALOG.forEach { category ->
                    val header = sectionStart
                    item(key = category.name) {
                        val title = stringResource(category.titleRes)
                        IconButton(
                            onClick = { jumpToSection(header) },
                            modifier = Modifier.semantics { contentDescription = title },
                        ) {
                            Text(category.emoji.first(), modifier = Modifier.clearAndSetSemantics {})
                        }
                    }
                    sectionStart += 1 + category.emoji.size
                }
            }
        }
    }
}

private fun LazyGridScope.reactionSection(
    key: String,
    title: @Composable () -> String,
    emoji: List<String>,
    index: ReactionSearch.Index?,
    onPick: (String) -> Unit,
) {
    item(key = "header:$key", span = { GridItemSpan(maxLineSpan) }) {
        Text(
            text = title(),
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier
                .fillMaxWidth()
                .padding(top = 8.dp, bottom = 4.dp)
                .semantics { heading() },
        )
    }
    items(emoji, key = { "$key:$it" }) { glyph ->
        ReactionEmojiCell(glyph, index?.name(glyph) ?: glyph, onPick)
    }
}

@Composable
private fun ReactionEmojiCell(emoji: String, label: String, onPick: (String) -> Unit) {
    val pressSource = remember { MutableInteractionSource() }
    val pressScale = emojiPressScale(pressSource)
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .height(48.dp)
            .graphicsLayer {
                scaleX = pressScale.value
                scaleY = pressScale.value
            }
            .clip(RoundedCornerShape(8.dp))
            .clickable(
                interactionSource = pressSource,
                indication = ripple(),
                role = Role.Button,
            ) { onPick(emoji) }
            .semantics { contentDescription = label },
    ) {
        Text(emoji, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.clearAndSetSemantics {})
    }
}

/**
 * Shared press feedback for emoji cells (capsule + full grid): a bouncy
 * scale to apply from graphicsLayer while pressed. Returned as State so
 * the value is read in the draw phase only — the pop is draw-only and
 * never shifts neighboring cells.
 */
@Composable
private fun emojiPressScale(interactionSource: MutableInteractionSource): State<Float> {
    val pressed by interactionSource.collectIsPressedAsState()
    return animateFloatAsState(
        targetValue = if (pressed) 1.2f else 1f,
        animationSpec = spring(dampingRatio = Spring.DampingRatioMediumBouncy),
        label = "emojiPressScale",
    )
}

@Composable
internal fun DateSeparatorPill(day: TimeFormat.DayLabel) {
    val label = when (day) {
        TimeFormat.DayLabel.Today -> stringResource(R.string.s_today)
        TimeFormat.DayLabel.Yesterday -> stringResource(R.string.s_yesterday)
        is TimeFormat.DayLabel.Date -> day.text
    }
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        // Outlined lowest-tone pill so the separator reads as chrome, not
        // as another message bubble.
        Surface(
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainerLowest,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
            )
        }
    }
}

/**
 * "N new messages" — the line the reader started from.
 *
 * A rule with the count in the middle, in the primary tint so it reads
 * as a mark rather than as chrome (the day pill is deliberately the
 * quieter of the two, and they can sit one above the other). Full width
 * and centred, so it works over either side's bubbles.
 *
 * The count is the chat's unread count as it stood at OPEN and does not
 * tick down while the reader reads — see ChatListItem.NewMessagesDivider.
 *
 * iOS counterpart: the same row in ConversationView's day-section model.
 */
@Composable
private fun NewMessagesDividerRow(count: Int) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val line = MaterialTheme.colorScheme.primary.copy(alpha = 0.4f)
        HorizontalDivider(modifier = Modifier.weight(1f), color = line)
        Text(
            text = pluralStringResource(R.plurals.s_n_new_messages, count, count),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.padding(horizontal = 12.dp),
        )
        HorizontalDivider(modifier = Modifier.weight(1f), color = line)
    }
}

/**
 * The width a bubble's ROW is laid out at, when the list that holds it
 * already knows it — null where it does not, and the bubble then measures
 * for itself.
 *
 * A bubble needs the row's width during COMPOSITION (its balloon is capped
 * at 80% of it, and an inline formula at that less the inset), and finding
 * it out there used to mean a BoxWithConstraints in every row: a
 * subcomposition per bubble, the costliest layout there is to put in a
 * LazyColumn, paid again by every row that scrolled in. The chat list
 * knows the number already — it is its own width less its content padding —
 * so it says it once, here, and works it out in pixels exactly the way the
 * list's own measuring does, so the cap is the very value BoxWithConstraints
 * reported.
 */
internal val LocalBubbleRowWidth = compositionLocalOf<Dp?> { null }

/** No link previews, for a list that does without them (the thread screen). */
internal val NoLinkPreviews: State<Map<String, LinkPreviewState>> = object : State<Map<String, LinkPreviewState>> {
    override val value: Map<String, LinkPreviewState> get() = emptyMap()
}

/**
 * The row's box: a plain one when [rowWidth] is known, a BoxWithConstraints
 * that measures it otherwise (a list that does not provide
 * [LocalBubbleRowWidth]). Either way [content] is handed the row's width.
 */
@Composable
private fun BubbleRowBox(rowWidth: Dp?, content: @Composable (Dp) -> Unit) {
    if (rowWidth != null) {
        Box(modifier = Modifier.fillMaxWidth()) { content(rowWidth) }
    } else {
        BoxWithConstraints(modifier = Modifier.fillMaxWidth()) { content(maxWidth) }
    }
}

/**
 * Where a bubble was last placed, held WITHOUT snapshot state: nothing
 * draws from it, so nothing should be invalidated when it moves — and it
 * moves on every frame of a scroll. The window bounds are worked out on
 * demand, from the live coordinates, which is the same rectangle the last
 * placement would have reported.
 */
private class PlacedCoordinates {
    var coordinates: LayoutCoordinates? = null

    fun windowBounds(): Rect = coordinates?.takeIf { it.isAttached }?.boundsInWindow() ?: Rect.Zero
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun MessageBubble(
    item: ChatListItem.MessageItem,
    chat: ChatEntity?,
    isMine: Boolean,
    /** Handed down for the who-reacted list; the row's own hiding is on [item]. */
    blockedUserIds: Set<Long>,
    /**
     * The rows the reader has peeked at, held by the screen so a reveal
     * survives the row scrolling out of the list and back.
     */
    revealedMessages: MutableSet<String>,
    /** The assistant is still writing into this row. */
    isStreaming: Boolean,
    /**
     * An `ai_error` frame named this row: the answer stopped early and
     * nothing more is coming (docs/protocol.md, "Pictures") — and HOW, which
     * picks the sentence it shows. Null when it did not fail.
     */
    answerFailure: AssistantFailure?,
    myUserId: Long?,
    memberNames: Map<Long, String>,
    memberAvatars: Map<Long, Long>,
    /**
     * Preview state for every link the app has looked at, keyed by URL — as
     * the State that holds the map, so only a bubble whose own link changed
     * redraws when a preview lands (BubbleContent reads its one entry
     * through derivedStateOf).
     */
    linkPreviews: State<Map<String, LinkPreviewState>>,
    previewsEnabled: Boolean,
    /** Whether a shared location draws a map — the reader's own setting. */
    mapPreviewsEnabled: Boolean,
    onRequestPreview: (String) -> Unit,
    streamUrl: suspend (Long) -> Pair<String, Map<String, String>>?,
    onFailedTap: (String) -> Unit,
    onToggleReaction: (Long, String) -> Unit,
    /** (message server id, option id) — a tap on a poll option. */
    onVote: (Long, Long) -> Unit,
    onLongPress: (ChatListItem.MessageItem, Rect) -> Unit,
    /**
     * Every placement of the balloon, with its coordinates rather than its
     * bounds: the caller turns them into window bounds only for the one
     * bubble an open capsule is anchored to (see [PlacedCoordinates]).
     */
    onPositioned: (ChatListItem.MessageItem, LayoutCoordinates) -> Unit,
    onTapQuote: (Long) -> Unit,
    onOpenAttachment: (AttachmentDto) -> Unit,
    /** Tapping a call record calls back; null where calling is not possible. */
    onCallBack: (() -> Unit)? = null,
    /** Open the chain this message roots (docs/protocol.md, "Threads"). */
    onOpenThread: (Long) -> Unit = {},
    /** A tap on a member the message names (docs/protocol.md, "Mentioning a member"). */
    onTapMention: (Long) -> Unit = {},
    /**
     * The menu's Reply, offered to TalkBack on the message itself (#241);
     * null where nothing can be answered.
     */
    onReply: ((ChatListItem.MessageItem) -> Unit)? = null,
    /**
     * The assistant wrote this row. Decides only whether the link-preview
     * card is drawn ([LookupFooter.suppressesPreview]): an answer's
     * sources, and words it is still writing, are never fetched.
     */
    fromAssistant: Boolean = false,
) {
    val entity = item.entity
    // 18dp corners, tightened to 4dp where a bubble meets a same-sender
    // run mate on the sender's side (the Google Messages idiom). In this
    // reverseLayout list the OLDER neighbor renders above, so isRunStart
    // is the visually-top bubble of a run and isRunEnd the bottom one;
    // run ends keep the full 18dp corner on their outer edge.
    val base = 18.dp
    val tight = 4.dp
    val bubbleShape = if (isMine) {
        RoundedCornerShape(
            topStart = base,
            topEnd = if (item.isRunStart) base else tight,
            bottomEnd = if (item.isRunEnd) base else tight,
            bottomStart = base,
        )
    } else {
        RoundedCornerShape(
            topStart = if (item.isRunStart) base else tight,
            topEnd = base,
            bottomEnd = base,
            bottomStart = if (item.isRunEnd) base else tight,
        )
    }
    // Long-press opens the floating capsule — acked messages only: a
    // pending row has no server id to react to yet. The bubble's layout
    // coordinates are kept on every placement so the capsule anchors to
    // where the bubble actually is, and its window bounds are worked out
    // from them only when somebody asks — the long-press, or an open
    // capsule re-anchoring. They used to be computed, and written into a
    // snapshot state, on every placement of every bubble: every frame of
    // every scroll, for a value read once in a while. Each placement still
    // forwards the coordinates via onPositioned so an already-open capsule
    // can re-anchor when the list shifts. clip keeps
    // pressed content inside the bubble's rounded shape; indication is
    // null because the onClick is empty (kept only so combinedClickable
    // preserves the long-press semantics) — a casual tap should not
    // ripple, the capsule's spring-out is the long-press feedback.
    val bubbleCoordinates = remember { PlacedCoordinates() }
    // Detected links are resolved once here because two places need
    // them: BubbleContent draws and hit-tests them, and the bubble's
    // semantics below turns each into a custom action — the tap
    // detector is a raw pointerInput, which contributes no click action,
    // so without these the links would be sighted-only.
    val emojiFontSize = remember(entity.body) { EmojiOnly.displayFontSize(entity.body) }
    // A message that is nothing but photos or videos draws BARE — no
    // balloon, no inset and no bubble-shaped clip; the tile is the message
    // (isMediaOnly in ChatItems.kt says what keeps the balloon, and why).
    // Decided up here because the clip is part of the modifier chain
    // below: an 18dp balloon corner over the tile's own 14dp corner at
    // zero inset would shave the tile into a shape neither of them has.
    val mediaOnly = remember(entity, isStreaming) { isMediaOnly(entity, isStreaming) }
    // A STICKER is bare too, and more so: "drawn with NO BUBBLE — the
    // picture alone, its transparency showing the chat behind it"
    // (docs/protocol.md, "Sticker pack"). Unlike a bare photo it stays bare
    // when it is a REPLY — replying with a sticker is how one answers
    // something, and the quote then sits above it on the chat background.
    val sticker = remember(entity) { stickerOf(entity) }
    // A VIDEO MESSAGE is bare the same way (#79, S5.2): the circle alone on
    // the chat background, its quote above it when it is a reply.
    val round = remember(entity) { roundOf(entity) }
    val bareMedia = mediaOnly || sticker != null || round != null
    // A reveal is a PEEK, not a setting: per row and per device, never on
    // the wire, never stored, and gone on the next launch. Keyed on the
    // message so a recycled row cannot inherit somebody else's reveal, and
    // held by the SCREEN so scrolling away does not undo it
    // (docs/protocol.md, "Blocking a member").
    val isHidden = item.isHiddenByBlock && item.key !in revealedMessages
    // A hidden row is never bare and never media-shaped: it draws one line
    // of placeholder text in an ordinary balloon, whatever the message
    // underneath it turns out to be.
    val surfaceShape = if (bareMedia && !isHidden) RectangleShape else bubbleShape
    // Markdown, then the links and member names inside each block —
    // BubbleBodies says why the order is load-bearing, and why the answer
    // is kept there rather than only here: a row that scrolls away and
    // back used to redo the markdown pass and Linkify in the frame it
    // reappeared in. Remembered here as well, so a recomposition of a row
    // that stays on screen does not even ask.
    val bodyBlocks = remember(entity.body, entity.mentionsJson, emojiFontSize) {
        BubbleBodies.blocks(entity.body, entity.mentionsJson, emojiOnly = emojiFontSize != null)
    }
    val uriHandler = LocalUriHandler.current
    BubbleRowBox(LocalBubbleRowWidth.current) { rowWidth ->
        // Four fifths of the row on a phone, as always; at most 560dp on a
        // wide pane (#106) — the column grew to use the pane, the balloon
        // did not, so a line of text stays readable and a photo's balloon
        // stays photo-sized.
        val bubbleMaxWidth = ConversationColumn.bubbleMaxWidth(rowWidth)
        // What TalkBack offers on the message (#241). Resolved out here:
        // the semantics lambda below is not composable.
        val messageActionsLabel = stringResource(R.string.s_message_actions)
        val revealLabel = stringResource(R.string.s_reveal)
        val replyLabel = stringResource(R.string.s_reply)
        val heartLabel = if (item.myReaction == DOUBLE_TAP_REACTION) {
            stringResource(R.string.s_remove_reaction)
        } else {
            stringResource(R.string.s_react_with, DOUBLE_TAP_REACTION)
        }
        val bubbleModifier = Modifier
            .widthIn(max = bubbleMaxWidth)
            .onGloballyPositioned {
                bubbleCoordinates.coordinates = it
                onPositioned(item, it)
            }
            .clip(surfaceShape)
            // BEFORE the clickable below, on purpose: of two modifiers on
            // one node that both set the click action, the earlier one is
            // what TalkBack gets.
            .semantics {
                val serverId = entity.serverId
                // A hidden row offers nothing but its reveal and its
                // menu: its links would read its words out, and Reply or
                // the heart would act on a message the reader has not read.
                if (!isHidden) {
                    val actions = buildList {
                        if (serverId != null) {
                            if (onReply != null) {
                                add(CustomAccessibilityAction(replyLabel) { onReply(item); true })
                            }
                            // The double-tap heart, which TalkBack's own
                            // double-tap can never reach.
                            add(
                                CustomAccessibilityAction(heartLabel) {
                                    onToggleReaction(serverId, DOUBLE_TAP_REACTION)
                                    true
                                },
                            )
                        }
                        bodyBlocks.forEach { bodyBlock ->
                            // The RENDERED text of THIS block, not the raw
                            // body and not some concatenation of all of
                            // them: the label is a slice at the span's own
                            // offsets, and slicing anything else here would
                            // announce the wrong words.
                            val text = (bodyBlock.block as? MessageMarkdown.Block.Text)
                                ?.rendered?.text.orEmpty()
                            bodyBlock.links.forEach { span ->
                                add(
                                    CustomAccessibilityAction(
                                        MessageLinks.accessibilityLabel(text, span),
                                    ) {
                                        MemberMention.userIdFrom(span.url)?.let { userId ->
                                            onTapMention(userId)
                                            true
                                        } ?: runCatching { uriHandler.openUri(span.url) }.isSuccess
                                    },
                                )
                            }
                        }
                    }
                    if (actions.isNotEmpty()) customActions = actions
                    // A sighted tap on a message does nothing, and a
                    // TalkBack double-tap that does nothing is a dead end:
                    // here it opens the menu the long press opens.
                    if (serverId != null) {
                        onSemanticsClick(label = messageActionsLabel) {
                            onLongPress(item, bubbleCoordinates.windowBounds())
                            true
                        }
                    }
                }
            }
            .then(
                if (entity.serverId != null) {
                    Modifier.combinedClickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClickLabel = if (isHidden) revealLabel else null,
                        onLongClickLabel = messageActionsLabel,
                        // Normally a no-op. On a HIDDEN row it is the
                        // reveal — one tap, and nothing else happens: no
                        // frame, no request, and no movement of the read
                        // marker, which advances through hidden rows as
                        // they scroll past whether they were revealed or
                        // not (docs/protocol.md, "Blocking a member").
                        onClick = { if (isHidden) revealedMessages.add(item.key) },
                        // Double-tap = the quick heart (Tapback idiom),
                        // through the same toggle path as the capsule,
                        // so a second double-tap removes it. onClick is
                        // a no-op, so the double-tap wait delays nothing.
                        // Refused while hidden: hearting a message you
                        // cannot read is not something to make easy, and
                        // the reaction would be visible to its sender.
                        onDoubleClick = {
                            if (!isHidden) {
                                onToggleReaction(entity.serverId, DOUBLE_TAP_REACTION)
                            }
                        },
                        onLongClick = { onLongPress(item, bubbleCoordinates.windowBounds()) },
                    )
                } else if (entity.status == MessageStatus.FAILED) {
                    // A message that never reached the server: the whole
                    // bubble opens Retry/Delete (#209), not only the small
                    // error mark beside the time. It has no id yet, so no
                    // menu, reply or reaction applies to it.
                    Modifier.clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClickLabel = stringResource(R.string.s_retry),
                        onClick = { onFailedTap(entity.clientMsgId) },
                    )
                } else {
                    Modifier
                },
            )
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 2.dp),
            horizontalAlignment = if (isMine) Alignment.End else Alignment.Start,
        ) {
            if (item.showSenderName && !isHidden) {
                // The sender's face rides the name line at the head of a
                // run rather than in a gutter beside every bubble: the
                // thread's layout — and the run-corner geometry above —
                // stays exactly as it was. Same choice as iOS.
                // "Someone" for a sender who has left, as quotes and typing
                // say, rather than "Member 1234" (#258, a16).
                val senderName = item.senderName ?: stringResource(R.string.s_someone)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(start = 4.dp, bottom = 2.dp),
                ) {
                    Avatar(
                        name = senderName,
                        userId = entity.senderId,
                        size = 20,
                        avatarVersion = memberAvatars[entity.senderId] ?: 0L,
                    )
                    Spacer(Modifier.width(5.dp))
                    Text(
                        text = senderName,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }
            // Emoji-only messages render bare: no balloon, just the
            // glyphs (padding, long-press target and capsule anchoring
            // unchanged). Content color goes onSurface on both sides so
            // the timestamp/status row stays readable on the bare
            // background. Same treatment as iOS.
            val isEmojiOnly = remember(entity.body) {
                EmojiOnly.displayFontSize(entity.body) != null
            }
            // Bare = no fill, and everything on it takes the chat
            // background's content colour rather than the tint's:
            // emoji-only, and media-only (which also drops the inset and
            // the clip — see `surfaceShape`). One flag for both, so
            // nothing adapts to one half of the rule and not the other.
            val isBare = (isEmojiOnly || bareMedia) && !isHidden
            // My own balloon is the brand blue with white words (#261, b24 —
            // MineBalloon.kt), whatever the wallpaper's colours.
            val onMineBalloon = isMine && !isBare
            Surface(
                shape = surfaceShape,
                color = when {
                    isBare -> Color.Transparent
                    isMine -> mineBalloonColor()
                    else -> MaterialTheme.colorScheme.surfaceContainerHigh
                },
                contentColor = if (onMineBalloon) {
                    OnMineBalloon
                } else {
                    MaterialTheme.colorScheme.onSurface
                },
                modifier = bubbleModifier,
            ) {
                // The widest an inline formula may be drawn: the balloon's
                // cap less its 12dp inset on either side.
                CompositionLocalProvider(
                    LocalRichMaxWidth provides bubbleMaxWidth - 24.dp,
                    LocalOnMineBalloon provides onMineBalloon,
                ) {
                    BubbleContent(
                        fromAssistant = fromAssistant,
                        entity = entity,
                        item = item,
                        isHidden = isHidden,
                        blockedUserIds = blockedUserIds,
                        chat = chat,
                        isMine = isMine,
                        isStreaming = isStreaming,
                        answerFailure = answerFailure,
                        mediaOnly = bareMedia,
                        sticker = sticker,
                        round = round,
                        emojiFontSize = emojiFontSize,
                        blocks = bodyBlocks,
                        memberNames = memberNames,
                        memberAvatars = memberAvatars,
                        myUserId = myUserId,
                        linkPreviews = linkPreviews,
                        previewsEnabled = previewsEnabled,
                        mapPreviewsEnabled = mapPreviewsEnabled,
                        onRequestPreview = onRequestPreview,
                        streamUrl = streamUrl,
                        onOpenLink = { val _ = runCatching { uriHandler.openUri(it) } },
                        onFailedTap = onFailedTap,
                        onToggleReaction = { emoji ->
                            entity.serverId?.let { onToggleReaction(it, emoji) }
                        },
                        onVote = { optionId ->
                            entity.serverId?.let { onVote(it, optionId) }
                        },
                        onCallBack = onCallBack,
                        onDoubleTap = {
                            entity.serverId?.let { onToggleReaction(it, DOUBLE_TAP_REACTION) }
                        },
                        onTextLongPress = { onLongPress(item, bubbleCoordinates.windowBounds()) },
                        onTapQuote = onTapQuote,
                        onOpenAttachment = onOpenAttachment,
                        onOpenThread = onOpenThread,
                        onTapMention = onTapMention,
                    )
                }
            }
        }
    }
}

/**
 * The quoted message inside a reply's balloon: an accent bar, the author,
 * and the server's excerpt.
 *
 * It draws the SNAPSHOT the server sent rather than looking up a live row —
 * the quoted message may be pages back or not cached at all — so it renders
 * identically whatever this device happens to hold. Jumping is the tap
 * handler's job, and degrades to nothing when the target is not loaded.
 */
/**
 * A scroll intent: which message, and which of the two idioms.
 *
 * A quote tap CENTRES its target and tints it; the opening anchor lands
 * it near the TOP with the unread messages readable below, and tints
 * nothing — the divider is the mark, and a highlight would be a second
 * one saying something slightly different.
 */
private data class JumpRequest(
    val serverId: Long,
    val anchor: Boolean,
)

/**
 * The row an anchored open scrolls to: the "N new messages" divider if
 * the builder has produced it, otherwise the message itself.
 *
 * Recomputed at scroll time and never captured — item indices are not
 * message indices (the builder interleaves date pills and this divider),
 * and a message arriving mid-move shifts every one of them.
 */
private fun anchorIndex(items: List<ChatListItem>, serverId: Long): Int {
    val divider = items.indexOfFirst { it is ChatListItem.NewMessagesDivider }
    if (divider >= 0) return divider
    return items.indexOfFirst {
        it is ChatListItem.MessageItem && it.entity.serverId == serverId
    }
}

/**
 * How far below the top edge an anchored open lands the divider — see
 * anchorTopMarginPx at the call site for why it is not zero.
 */
private val ANCHOR_TOP_MARGIN = 72.dp

/**
 * One frame between an anchored open's two scroll passes: the list has
 * to lay out at the new position (and take on the divider row, if it
 * arrived with the same state change) before the second pass can read a
 * true index. Long enough to be a frame on a slow device, short enough
 * that nobody sees two moves.
 */
private const val ANCHOR_SETTLE_MS = 32L

/**
 * How long an anchored open waits for the list to report a viewport
 * before giving up and opening where it is. Generous — this is a
 * backstop against never settling, not a deadline anybody should hit.
 */
private const val ANCHOR_VIEWPORT_TIMEOUT_MS = 1_000L

/** How long a jumped-to bubble stays tinted. Same as iOS. */
internal const val HIGHLIGHT_MS = 1_600L

/** The list slot kind a row reuses — see the `contentType` at the call site. */
private val ChatListItem.contentType: String
    get() = when (this) {
        is ChatListItem.MessageItem -> "message"
        is ChatListItem.DateSeparator -> "date"
        is ChatListItem.NewMessagesDivider -> "unread"
    }

/**
 * The tint under a jumped-to row: [tint] while [jumped], fading in and out
 * over 250ms — what `animateColorAsState(tween(250))` drew, made cheap for
 * the rows that are NOT jumped to, which is all of them but one.
 *
 * animateColorAsState starts an effect in every row it is called in, and
 * this was called in every row of the thread: one coroutine per row that
 * scrolled in, each waiting for a highlight that almost never comes. Here a
 * row holds only an idle Animatable, and the effect exists only while the
 * colour is somewhere other than transparent or headed somewhere else —
 * the jumped row, for its tint and its fade back out.
 */
@Composable
internal fun jumpTint(jumped: Boolean, tint: Color): Color {
    val target = if (jumped) tint else Color.Transparent
    // Starts AT the target, as animateColorAsState's does: a row composed
    // while already jumped to shows its tint at once rather than fading in.
    val colour = remember { Animatable(target) }
    if (colour.targetValue != target || colour.value != Color.Transparent) {
        LaunchedEffect(target) { colour.animateTo(target, tween(250)) }
    }
    return colour.value
}

@Composable
private fun QuoteBlock(
    authorName: String,
    excerpt: String,
    isMine: Boolean,
    /** The second level, already resolved to "<name>: <excerpt>", or null. */
    parentLine: String? = null,
    /** The quoted author is blocked, so neither name nor excerpt is drawn. */
    replyHidden: Boolean = false,
    /** The second level's author is blocked. Independent of [replyHidden]. */
    parentHidden: Boolean = false,
    onClick: () -> Unit,
    onDoubleClick: () -> Unit,
    onLongClick: () -> Unit,
) {
    // On my own balloon the theme accent is blue on blue, so the bar and
    // name take the balloon's content colour there (white) and the theme
    // accent on theirs — the same rule the link colour follows.
    val accent = if (isMine) LocalContentColor.current else MaterialTheme.colorScheme.primary
    // Resolved here, not inside `semantics` — that lambda is not
    // composable, and the sentence is localised like the visible one.
    // TalkBack gets the SAME masking the screen does. Reading the name
    // and excerpt aloud would defeat the whole thing for the one reader
    // most dependent on the label being honest — and this label is
    // pre-resolved from `authorName`/`excerpt`, so masking only the
    // visible text would have left it leaking.
    val replyPhrase = if (replyHidden) {
        stringResource(R.string.s_replying_to_hidden)
    } else {
        stringResource(R.string.s_replying_to_excerpt, authorName, excerpt)
    }
    val quoteDescription = when {
        parentLine == null -> replyPhrase
        parentHidden -> "$replyPhrase, ${stringResource(R.string.s_which_replied_to_hidden)}"
        else -> stringResource(R.string.s_replying_to_excerpt_with_parent, authorName, excerpt, parentLine)
    }
    Row(
        modifier = Modifier
            .clip(RoundedRectangle6)
            .background(LocalContentColor.current.copy(alpha = 0.08f))
            // combinedClickable, not clickable: a child that only handles
            // taps still CONSUMES the press, so long-pressing or
            // double-tapping over the quote silently did nothing instead of
            // opening the capsule or leaving a heart. The bubble's own
            // gestures are handed through.
            .combinedClickable(
                onClick = onClick,
                onDoubleClick = onDoubleClick,
                onLongClick = onLongClick,
            )
            .padding(end = 6.dp)
            .semantics {
                contentDescription = quoteDescription
                role = Role.Button
            },
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .padding(vertical = 4.dp)
                .width(3.dp)
                .height(30.dp)
                .background(accent, RoundedCornerShape(1.5.dp)),
        )
        Spacer(Modifier.width(6.dp))
        Column(modifier = Modifier.padding(vertical = 4.dp)) {
            // The second level first, and quieter: it is context for the
            // quote below it, not the thing being answered. One line only —
            // two levels at two lines each would be a wall of grey above
            // every reply in a busy thread.
            if (parentLine != null) {
                Text(
                    text = parentLine,
                    style = MaterialTheme.typography.labelSmall,
                    color = quietInk(0.5f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = authorName,
                style = MaterialTheme.typography.labelSmall,
                color = accent,
            )
            Text(
                text = excerpt,
                style = MaterialTheme.typography.bodySmall,
                color = quietInk(0.75f),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

private val RoundedRectangle6 = RoundedCornerShape(6.dp)

/**
 * The wrapping chip row plus the who-reacted DropdownMenu.
 *
 * A tap never takes a reaction away. On a chip I am not part of it
 * joins that reaction (moving mine if I had a different one — the
 * protocol allows one per user); on a chip I AM part of it opens the
 * who-reacted list instead, where my own row is the explicit "tap to
 * remove". Removing used to ride on the same tap that shows who
 * reacted — miss the long-press threshold by a hair and your reaction
 * was gone — and undoing something you never meant to do is a worse
 * failure than one extra tap. Long-press still opens the list from any
 * chip.
 *
 * New chips scale+fade in; the row animates its size as chips come and
 * go.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReactionChipsRow(
    item: ChatListItem.MessageItem,
    /**
     * Filters the WHO-REACTED list only. The chip's count comes from
     * [buildReactionChips] and is deliberately not filtered.
     */
    blockedUserIds: Set<Long>,
    memberNames: Map<Long, String>,
    memberAvatars: Map<Long, Long>,
    myUserId: Long?,
    isMine: Boolean,
    onToggle: (String) -> Unit,
) {
    // Resolved lazily when the list opens — no per-frame decode of the
    // row's reactionsJson for every visible bubble.
    var details by remember { mutableStateOf<List<ReactionDetail>?>(null) }
    // Window-x of the row and of each chip, deliberately NOT snapshot
    // state: written on every placement, read only inside the long-press
    // handler, so scroll churn never invalidates composition. Feeds the
    // menu's x-offset so it opens under the pressed chip (LTR-only math —
    // the app is hardcoded English).
    val rowLeft = remember { floatArrayOf(0f) }
    val chipLefts = remember { mutableMapOf<String, Float>() }
    var menuOffsetX by remember { mutableStateOf(0.dp) }
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    // Resolved out here: openDetails runs in tap handlers, which are not
    // composable contexts. The same strings feed buildReactionDetails so
    // the popup rows and the avatar lookup agree on the labels.
    val youLabel = stringResource(R.string.s_you)
    val someoneLabel = stringResource(R.string.s_someone)
    // Opening the list: decode the reactions once, resolve the names,
    // and point the menu at the chip that was pressed.
    val openDetails: (String) -> Unit = { emoji ->
        val reactions = ReactionsCodec.decode(item.entity.reactionsJson)
        menuOffsetX = with(density) {
            ((chipLefts[emoji] ?: rowLeft[0]) - rowLeft[0]).toDp()
        }
        details = buildReactionDetails(
            reactions = reactions,
            names = memberNames,
            myUserId = myUserId ?: -1L,
            youLabel = youLabel,
            memberFallback = { someoneLabel },
            blockedUserIds = blockedUserIds,
        )
    }
    Box(modifier = Modifier.onGloballyPositioned { rowLeft[0] = it.boundsInWindow().left }) {
        FlowRow(
            // Wrapped rows hug the balloon's own edge, like iOS's
            // FlowLayout rowAlignment.
            horizontalArrangement = Arrangement.spacedBy(
                4.dp,
                if (isMine) Alignment.End else Alignment.Start,
            ),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            modifier = Modifier
                // Breathing room between the message and its reactions —
                // they are about the message, not part of it. Matches the
                // 6pt + 2pt the iOS balloon ends up with.
                .padding(top = 8.dp)
                .animateContentSize(),
        ) {
            item.reactionChips.forEach { chip ->
                key(chip.emoji) {
                    // A chip new to this message animates in once; chips
                    // that were already there keep their settled state.
                    // "Already appeared" survives lazy disposal via
                    // rememberSaveable, so a bubble scrolling back into
                    // view re-seeds the transition settled instead of
                    // replaying the entrance.
                    var hasAppeared by rememberSaveable { mutableStateOf(false) }
                    val appeared = remember {
                        MutableTransitionState(hasAppeared).apply { targetState = true }
                    }
                    SideEffect { hasAppeared = true }
                    AnimatedVisibility(
                        visibleState = appeared,
                        enter = fadeIn() + scaleIn(initialScale = 0.5f),
                    ) {
                        ReactionChipView(
                            chip = chip,
                            // Additive tap only; removing goes through
                            // the list (see this composable's header).
                            onTap = {
                                if (chip.includesMe) {
                                    openDetails(chip.emoji)
                                } else {
                                    onToggle(chip.emoji)
                                }
                            },
                            onLongPress = {
                                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                openDetails(chip.emoji)
                            },
                            modifier = Modifier.onGloballyPositioned {
                                chipLefts[chip.emoji] = it.boundsInWindow().left
                            },
                        )
                    }
                }
            }
        }
        DropdownMenu(
            expanded = details != null,
            onDismissRequest = { details = null },
            offset = DpOffset(x = menuOffsetX, y = 0.dp),
            shape = MaterialTheme.shapes.medium,
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
        ) {
            details?.forEach { detail ->
                // My own row is the remove control — the only place a
                // reaction comes off, so it can never happen by accident.
                // Mine-ness comes from the chip, not from matching the
                // "You" label, which is display text.
                val mine = item.reactionChips.firstOrNull { it.emoji == detail.emoji }
                    ?.includesMe == true
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .then(
                            if (mine) {
                                Modifier.clickable {
                                    onToggle(detail.emoji)
                                    details = null
                                }
                            } else {
                                Modifier
                            },
                        )
                        .padding(horizontal = 16.dp, vertical = 6.dp),
                ) {
                    // The row aggregates one emoji's reactors; its avatar is
                    // the first, found by id rather than by name (my "You"
                    // entry resolves to my real name so the initials stay
                    // mine).
                    val leadName = detail.names.firstOrNull() ?: "?"
                    val leadId = detail.userIds.firstOrNull() ?: 0L
                    Avatar(
                        name = if (leadId == myUserId) {
                            memberNames[leadId] ?: leadName
                        } else {
                            leadName
                        },
                        userId = leadId,
                        size = 24,
                        avatarVersion = memberAvatars[leadId] ?: 0L,
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(detail.emoji, style = MaterialTheme.typography.titleMedium)
                    Spacer(Modifier.width(10.dp))
                    Text(
                        text = detail.names.joinToString(", "),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    if (mine) {
                        Spacer(Modifier.width(12.dp))
                        Text(
                            text = stringResource(R.string.s_tap_to_remove),
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ReactionChipView(
    chip: ReactionChip,
    onTap: () -> Unit,
    onLongPress: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(12.dp)
    // No fill. A filled pill has to pick a surface colour, and every
    // choice is wrong somewhere: surfaceContainerLowest is the DARKEST
    // tone in a dark scheme, so it read as a black blob on the balloon,
    // and a wash of the balloon's own colour loses contrast on the
    // tinted side. Transparent sidesteps both, and the emoji and count
    // then inherit the balloon's content colour — the colour the
    // message text already uses, so contrast is whatever the bubble
    // already guarantees.
    val onBubble = LocalContentColor.current
    // What TalkBack says (#241): the border is the only sign that the
    // reaction is the reader's own, and the tap does different things on
    // either side of it — adds the reader's on somebody else's, lists who
    // reacted on their own.
    val seeWhoReacted = stringResource(R.string.s_see_who_reacted)
    val tapLabel = if (chip.includesMe) seeWhoReacted else stringResource(R.string.s_react_with, chip.emoji)
    val yours = stringResource(R.string.s_your_reaction)
    Surface(
        shape = shape,
        color = Color.Transparent,
        contentColor = onBubble,
        // Full strength, never a wash: this hairline is the ONLY thing
        // separating my reaction from someone else's (a count of 1 draws
        // no number), and the tap rule diverges on exactly that. Not
        // `primary` either — on my own balloon that is close to the
        // background it would sit on.
        border = if (chip.includesMe) BorderStroke(1.dp, onBubble) else null,
        modifier = modifier
            .clip(shape)
            .combinedClickable(
                onClick = onTap,
                onClickLabel = tapLabel,
                onLongClick = onLongPress,
                onLongClickLabel = seeWhoReacted,
            )
            .semantics {
                selected = chip.includesMe
                if (chip.includesMe) stateDescription = yours
            },
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 4.dp),
        ) {
            // Explicit, and the same number iOS uses: the two were
            // drifting apart (bodyLarge is 16sp, .footnote is 13pt) for
            // the same UI element.
            Text(
                text = chip.emoji,
                style = MaterialTheme.typography.bodyLarge.copy(fontSize = 18.sp),
            )
            // Count changes pop: old value scales+fades out, new one in;
            // the default SizeTransform animates the width when a chip
            // crosses the 1 ↔ 2 "shows a number at all" boundary.
            AnimatedContent(
                targetState = chip.count,
                transitionSpec = {
                    (fadeIn() + scaleIn(initialScale = 0.5f))
                        .togetherWith(fadeOut() + scaleOut(targetScale = 0.5f))
                },
                label = "reaction-count",
            ) { count ->
                Text(
                    text = if (count > 1) " $count" else "",
                    style = MaterialTheme.typography.labelMedium,
                )
            }
        }
    }
}

/**
 * The line a call record draws: an outbound / inbound / missed glyph and
 * the wording for its outcome. A tap calls back where that is possible;
 * the bubble's own double-tap and long-press are re-emitted so the heart
 * and the capsule keep working over it, as they do over a poll.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun CallRecordRow(
    line: CallRecordLine,
    video: Boolean,
    isMine: Boolean,
    onCallBack: (() -> Unit)?,
    onDoubleTap: () -> Unit,
    onLongPress: () -> Unit,
) {
    val icon = when (line) {
        is CallRecordLine.Missed, is CallRecordLine.DeclinedByMe -> Icons.AutoMirrored.Filled.CallMissed
        is CallRecordLine.NoAnswer, is CallRecordLine.DeclinedByThem -> Icons.AutoMirrored.Filled.CallMade
        is CallRecordLine.Completed, is CallRecordLine.Failed ->
            if (isMine) Icons.AutoMirrored.Filled.CallMade else Icons.AutoMirrored.Filled.CallReceived
    }
    val text = when (line) {
        is CallRecordLine.Completed -> stringResource(
            if (video) R.string.s_video_call_with_duration else R.string.s_voice_call_with_duration,
            CallRecordWording.duration(line.durationSecs),
        )
        CallRecordLine.NoAnswer -> stringResource(R.string.s_no_answer)
        CallRecordLine.Missed ->
            stringResource(if (video) R.string.s_missed_video_call else R.string.s_missed_voice_call)
        CallRecordLine.DeclinedByThem ->
            stringResource(if (video) R.string.s_video_call_declined else R.string.s_voice_call_declined)
        CallRecordLine.DeclinedByMe ->
            stringResource(if (video) R.string.s_declined_video_call else R.string.s_declined_voice_call)
        is CallRecordLine.Failed -> line.durationSecs
            ?.let { stringResource(R.string.s_call_failed_with_duration, CallRecordWording.duration(it)) }
            ?: stringResource(R.string.s_call_failed)
    }
    val missed = line is CallRecordLine.Missed
    Row(
        modifier = Modifier
            .combinedClickable(
                onClick = { onCallBack?.invoke() },
                onDoubleClick = onDoubleTap,
                onLongClick = onLongPress,
            )
            .padding(vertical = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = if (missed) balloonError() else LocalContentColor.current,
            modifier = Modifier.size(20.dp),
        )
        Text(
            text = text,
            style = MaterialTheme.typography.bodyMedium,
            color = if (missed) balloonError() else LocalContentColor.current,
        )
    }
}

/**
 * The poll inside a bubble: one row per option, each with the share of
 * the vote it holds drawn behind it, the faces of the people who chose
 * it, and its count — then a footer saying how much of the family has
 * answered.
 *
 * Colours are derived from the balloon's own content colour rather than
 * from a theme role, the same rule the reaction chips follow: one set of
 * alphas then works on both tones, where a fixed role loses contrast on
 * one of them under dynamic colour.
 *
 * The gestures are the load-bearing part. A child that only handles taps
 * still CONSUMES the press, so an option row that took `clickable` would
 * silently kill the bubble's double-tap heart and its long-press capsule
 * over the whole poll — which is most of the balloon. It takes
 * `combinedClickable` and hands both of them straight back, exactly as
 * QuoteBlock does.
 *
 * iOS counterpart: the shared poll bubble in
 * ios/FamilyConnect/Views/ConversationView.swift.
 *
 * `internal` rather than private since 2026-09-09: the open-polls screen
 * (`ui/polls/OpenPollsScreen.kt`) draws the same poll, because voting from
 * there has to be the same act as voting here — same bars, same faces, same
 * "N of M voted", same refusal on a closed poll. A second, simpler poll
 * control would be a second place for those rules to drift.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun PollBlock(
    poll: PollView,
    memberAvatars: Map<Long, Long>,
    /** Acked and still open — a closed poll shows its result and refuses taps. */
    canVote: Boolean,
    onVote: (Long) -> Unit,
    onDoubleTap: () -> Unit,
    onLongPress: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val shape = RoundedCornerShape(10.dp)
    val onBubble = LocalContentColor.current
    // Fainter on my blue balloon: 10 % and 18 % of white stacked made the
    // words over a full bar 3.6 : 1 in the dark scheme (#261, b24).
    val onMine = LocalOnMineBalloon.current
    val pollGround = if (onMine) POLL_GROUND_ON_MINE else 0.10f
    val pollFill = if (onMine) POLL_FILL_ON_MINE else 0.18f
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        poll.options.forEach { option ->
            // The bar grows into its new share rather than jumping, so a
            // vote landing from another phone reads as something that
            // happened rather than as a redraw.
            val fraction by animateFloatAsState(
                targetValue = option.fraction,
                animationSpec = tween(250),
                label = "poll-bar",
            )
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(shape)
                    .background(onBubble.copy(alpha = pollGround))
                    .then(
                        // Full strength, never a wash: this hairline is
                        // the only thing saying which option is MINE, and
                        // the tap rule diverges on exactly that.
                        if (option.isMine) {
                            Modifier.border(BorderStroke(1.dp, onBubble), shape)
                        } else {
                            Modifier
                        },
                    )
                    .combinedClickable(
                        onClick = { if (canVote) onVote(option.id) },
                        onDoubleClick = onDoubleTap,
                        onLongClick = onLongPress,
                    )
                    // A closed poll's row is not a button: it still
                    // takes a long press for the capsule, but a tap on it
                    // does nothing and must not announce that it does.
                    .then(
                        if (canVote) Modifier.semantics { role = Role.Button } else Modifier,
                    ),
            ) {
                if (fraction > 0f) {
                    // matchParentSize, so the fill takes the height the
                    // CONTENT settled on without contributing to it —
                    // fillMaxHeight alone in a wrap-content Box measures
                    // against the incoming max and blows the row open.
                    Box(modifier = Modifier.matchParentSize()) {
                        Box(
                            modifier = Modifier
                                .fillMaxHeight()
                                .fillMaxWidth(fraction)
                                .background(onBubble.copy(alpha = pollFill)),
                        )
                    }
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 10.dp, vertical = 8.dp),
                ) {
                    if (option.isMine) {
                        Icon(
                            imageVector = Icons.Outlined.CheckCircle,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                        Spacer(Modifier.width(6.dp))
                    }
                    Text(
                        text = option.text,
                        style = MaterialTheme.typography.bodyMedium,
                        // fill = true, so the faces and the count are
                        // pushed to the row's far edge instead of
                        // trailing whatever length the text happened to be.
                        modifier = Modifier.weight(1f),
                    )
                    Spacer(Modifier.width(8.dp))
                    // Who voted, by their face — bounded, because an
                    // option every one of nine members chose must not
                    // push the count off the row. Mine leads
                    // (buildPollView), and everybody the row has no space
                    // for is behind the "+N" that ends the strip.
                    if (option.voters.isNotEmpty()) {
                        VoterFaces(
                            voters = option.voters,
                            memberAvatars = memberAvatars,
                            onDoubleTap = onDoubleTap,
                            onLongPress = onLongPress,
                        )
                    }
                    if (option.count > 0) {
                        Text(
                            text = "${option.count}",
                            style = MaterialTheme.typography.labelMedium,
                            color = quietInk(0.72f, onBubble),
                        )
                    }
                }
            }
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(top = 2.dp),
        ) {
            Text(
                // Who has NOT answered is the useful number in a family,
                // and it needs a denominator — so the roster's size, and
                // only the plain count until the roster has answered.
                // Plurals, not format strings: German, Spanish, French,
                // Russian and both Serbian scripts inflect on the count even
                // though English does not. The quantity is the vote count in
                // both, and it is passed twice — once to pick the form, once
                // to fill the %1$d.
                text = if (poll.familySize > 0) {
                    pluralStringResource(
                        R.plurals.s_voted_of_family,
                        poll.votedCount,
                        poll.votedCount,
                        poll.familySize)
                } else {
                    pluralStringResource(
                        R.plurals.s_voted_total, poll.votedCount, poll.votedCount)
                },
                style = MaterialTheme.typography.labelSmall,
                color = quietInk(0.72f, onBubble),
            )
            if (poll.closed) {
                Text(
                    text = " · " + stringResource(R.string.s_poll_closed),
                    style = MaterialTheme.typography.labelSmall,
                    color = quietInk(0.72f, onBubble),
                )
            }
        }
    }
}

/** Faces drawn beside one option before the count takes over. */
private const val MAX_POLL_VOTER_FACES = 4

/**
 * The faces beside one poll option — and the list of everybody behind
 * them.
 *
 * Four faces fit on a row that also has to hold the option's own text.
 * On an option nine members chose, the fifth voter onward used to exist
 * only inside the count, which quietly undoes the decision this feature
 * was built on: in a family, WHO voted is the interesting half. So the
 * strip ends in a "+5" and opens the full list.
 *
 * The list is the same surface the reaction chips already use — a
 * DropdownMenu anchored under what was pressed, one row per person, face
 * first — rather than a second kind of answer to the same question. No
 * header: the menu hangs off the option it belongs to.
 *
 * The gestures are the load-bearing part, exactly as in [PollBlock].
 * This strip sits INSIDE the option row, and a child that handles a tap
 * still CONSUMES the press, so it takes `combinedClickable` and hands
 * the double-tap and the long-press straight back to the balloon — the
 * quick heart and the reaction capsule survive over the faces too. Only
 * the plain tap is claimed, and it deliberately does NOT vote: an
 * affordance that exists to show you something must not also cast a
 * ballot, and the rest of the row is still there for voting.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun VoterFaces(
    voters: List<PollVoter>,
    memberAvatars: Map<Long, Long>,
    onDoubleTap: () -> Unit,
    onLongPress: () -> Unit,
) {
    var showVoters by remember { mutableStateOf(false) }
    val onBubble = LocalContentColor.current
    val hidden = voters.size - MAX_POLL_VOTER_FACES
    // One announcement for the whole strip: a merged node reading five
    // sets of initials tells a screen reader nothing.
    val label = stringResource(R.string.s_who_voted)
    Box {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .combinedClickable(
                    onClick = { showVoters = true },
                    onDoubleClick = onDoubleTap,
                    onLongClick = onLongPress,
                )
                .semantics(mergeDescendants = true) {
                    contentDescription = label
                    role = Role.Button
                },
        ) {
            voters.take(MAX_POLL_VOTER_FACES).forEach { voter ->
                Avatar(
                    name = voter.name,
                    userId = voter.userId,
                    size = 18,
                    avatarVersion = memberAvatars[voter.userId] ?: 0L,
                )
                Spacer(Modifier.width(2.dp))
            }
            if (hidden > 0) {
                // A bare count, like the option's own total beside it —
                // nothing to translate, and it inflects in no language.
                Text(
                    text = "+$hidden",
                    style = MaterialTheme.typography.labelMedium,
                    color = quietInk(0.72f, onBubble),
                )
                Spacer(Modifier.width(4.dp))
            }
        }
        DropdownMenu(
            expanded = showVoters,
            onDismissRequest = { showVoters = false },
            shape = MaterialTheme.shapes.medium,
            containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
        ) {
            // Everybody, in the order the option holds them — mine first
            // (buildPollView), the same order the faces are drawn in.
            voters.forEach { voter ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
                ) {
                    Avatar(
                        name = voter.name,
                        userId = voter.userId,
                        size = 24,
                        avatarVersion = memberAvatars[voter.userId] ?: 0L,
                    )
                    Spacer(Modifier.width(10.dp))
                    Text(text = voter.name, style = MaterialTheme.typography.bodyMedium)
                }
            }
        }
    }
}

/**
 * The poll composer: a question and two to ten options.
 *
 * A sheet rather than a screen because it is one message being written —
 * the composer is still behind it, and the reply it was primed with
 * travels with the poll. Everything it refuses is what the SERVER would
 * refuse (see PollDraft), so Send is dark until the poll is one the
 * family could actually answer, rather than lighting up and failing.
 *
 * The draft lives in the ViewModel, so a rotation with a half-written
 * poll in it loses nothing.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PollComposerSheet(
    draft: PollDraft,
    onQuestionChange: (String) -> Unit,
    onOptionChange: (Int, String) -> Unit,
    onAddOption: () -> Unit,
    onRemoveOption: (Int) -> Unit,
    onSend: () -> Unit,
    onDismiss: () -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        containerColor = MaterialTheme.colorScheme.surfaceContainerLow,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 24.dp)
                .padding(bottom = 24.dp)
                // The option list can outgrow the sheet on a small screen
                // with ten of them and the keyboard up.
                .verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = stringResource(R.string.s_new_poll),
                style = MaterialTheme.typography.titleLarge,
            )
            // Emoji as you type (#101), like every prose field.
            val (questionValue, onQuestionValue) = proseValue(draft.question, onQuestionChange)
            OutlinedTextField(
                value = questionValue,
                onValueChange = onQuestionValue,
                label = { Text(stringResource(R.string.s_question)) },
                singleLine = false,
                keyboardOptions = ProseKeyboard.Sentences,
                modifier = Modifier.fillMaxWidth(),
            )
            draft.options.forEachIndexed { index, option ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    val (optionValue, onOptionValue) = proseValue(option) { onOptionChange(index, it) }
                    OutlinedTextField(
                        value = optionValue,
                        onValueChange = onOptionValue,
                        placeholder = { Text(stringResource(R.string.s_option)) },
                        singleLine = true,
                        keyboardOptions = ProseKeyboard.Sentences,
                        modifier = Modifier.weight(1f),
                    )
                    // Never below two: one option is not a question.
                    if (draft.canRemoveOption) {
                        IconButton(onClick = { onRemoveOption(index) }) {
                            Icon(
                                imageVector = Icons.Filled.Close,
                                contentDescription = stringResource(R.string.s_remove_option),
                                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
            if (draft.canAddOption) {
                TextButton(onClick = onAddOption) {
                    Icon(Icons.Filled.Add, contentDescription = null)
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.s_add_option))
                }
            }
            Row(
                horizontalArrangement = Arrangement.End,
                modifier = Modifier.fillMaxWidth(),
            ) {
                TextButton(onClick = onDismiss) {
                    Text(stringResource(R.string.s_cancel))
                }
                Spacer(Modifier.width(8.dp))
                Button(onClick = onSend, enabled = draft.isValid) {
                    Text(stringResource(R.string.s_send))
                }
            }
        }
    }
}

@Composable
private fun BubbleContent(
    entity: MessageEntity,
    item: ChatListItem.MessageItem,
    /**
     * Draw the placeholder instead of the message. NOT `item.isHiddenByBlock`
     * directly: the bubble folds the per-device reveal into it, and this
     * view must never see one without the other.
     */
    isHidden: Boolean,
    /** For the who-reacted list, which drops blocked reactors by name. */
    blockedUserIds: Set<Long>,
    chat: ChatEntity?,
    isMine: Boolean,
    /** The assistant is still writing into this row. */
    isStreaming: Boolean,
    /** The answer stopped early, and how — see [MessageBubble]. */
    answerFailure: AssistantFailure?,
    /**
     * Nothing but photos/videos: the balloon is gone (MessageBubble), so
     * the content's inset goes with it — the tile's edge is the message's
     * edge — and the timestamp row takes the phone's 4dp hug instead of
     * the balloon's 12dp. Resolved by the caller, which owns the fill.
     */
    mediaOnly: Boolean = false,
    /**
     * The message's picture when it was sent as a STICKER, else null. Drawn
     * in the one fixed box from its original bytes, in place of the photo
     * tile (docs/protocol.md, "Sticker pack"). Resolved by the caller.
     */
    sticker: AttachmentDto? = null,
    /**
     * The message's video when it was sent as a VIDEO MESSAGE, else null:
     * drawn as a circle that plays in place (#79, S5). Resolved by the caller.
     */
    round: AttachmentDto? = null,
    /** Emoji-ladder size for an emoji-only body, else null. Resolved by the caller. */
    emojiFontSize: Float?,
    /**
     * The body with markdown applied, and the links in each block.
     * Resolved by the caller, because the bubble's semantics need the same
     * rendered text the drawing does — every offset below indexes its own
     * block's `rendered.text`, never `entity.body`. A body with no table is
     * exactly one block, which is what keeps this the code path it always
     * was for the messages people actually send.
     */
    blocks: List<BodyBlock>,
    memberNames: Map<Long, String>,
    memberAvatars: Map<Long, Long>,
    myUserId: Long?,
    /** Preview state for every link the app has looked at, keyed by URL (see MessageBubble). */
    linkPreviews: State<Map<String, LinkPreviewState>>,
    /** False = this device never requests a linked page (Settings). */
    previewsEnabled: Boolean,
    /** Whether a shared location draws a map — the reader's own setting. */
    mapPreviewsEnabled: Boolean,
    onRequestPreview: (String) -> Unit,
    /** Where audio streams from, with the auth header it needs. */
    streamUrl: suspend (Long) -> Pair<String, Map<String, String>>?,
    onOpenLink: (String) -> Unit,
    onFailedTap: (String) -> Unit,
    /** Toggle one emoji for me on this message (no-op until the message is acked). */
    onToggleReaction: (String) -> Unit,
    /** Cast or clear my vote on one poll option (no-op until acked). */
    onVote: (Long) -> Unit,
    /** Tapping a call record calls the other person back; null where that is not possible. */
    onCallBack: (() -> Unit)? = null,
    /** Double-tap over link text — the quick heart, same as the bubble's own gesture. */
    onDoubleTap: () -> Unit,
    /** Long-press over link text — opens the reaction capsule, same as the bubble's own gesture. */
    onTextLongPress: () -> Unit,
    /** Tapping the quote asks to jump to the quoted message. */
    onTapQuote: (Long) -> Unit,
    /** Tapping a photo or video opens it full screen. */
    onOpenAttachment: (AttachmentDto) -> Unit,
    /** Open the chain this message roots (docs/protocol.md, "Threads"). */
    onOpenThread: (Long) -> Unit = {},
    /** A tap on a member the message names (docs/protocol.md, "Mentioning a member"). */
    onTapMention: (Long) -> Unit = {},
    /** The assistant wrote this row — see [MessageBubble]. */
    fromAssistant: Boolean = false,
) {
    // Everything that is CONTENT shares one left edge, whichever side the
    // balloon is on — the quote, the attachment, the body and the link
    // card — with ONE deliberate exception the product owner reversed:
    // in MY OWN replies the BODY text is right-aligned again — but only
    // while it fits in one or two lines; from the third line on the body
    // reads as a paragraph and goes back to Start. TextBlock makes that
    // call per block from its laid-out line count (ReplyBodyAlignment)
    // and applies it to BOTH the block's edge in this Column and the
    // ragging of its lines, because the two must agree: a block narrower
    // than the balloon (hard line breaks under a wide quote) pinned at
    // End with Start-ragged lines is neither right-aligned nor arranged
    // to the left — while the QUOTE above it keeps the left edge, so its
    // accent bar still points at the first character of the excerpt.
    // Everything else stays
    // left-aligned for the original reason: aligning ALL content to the
    // balloon's own side floated a short quote's accent bar away from
    // the text it points at.
    //
    // The chip row and the timestamp still hug the balloon's edge, and they
    // now say so themselves — see their `align` modifiers below. iOS makes
    // the same split with a nested leading VStack.
    Column(
        modifier = if (mediaOnly) Modifier else Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalAlignment = Alignment.Start,
    ) {
        // Everything above the timestamp is skipped while hidden — no
        // body, no quote, no attachment, no poll, no link preview, no
        // reaction chips. The timestamp below STAYS: "a hidden row draws
        // the placeholder AND the timestamp, and nothing else"
        // (docs/protocol.md, "Blocking a member").
        if (isHidden) {
            // ASK FOR WHAT A VISIBLE ROW WOULD ASK FOR, AND DRAW NONE OF IT.
            //
            // This is the requirement with no compile-time signal and no
            // visual one. The natural implementation simply stops
            // fetching, reads as obviously correct, and rebuilds the
            // oracle protocol.md spends a paragraph refusing: a link
            // preview is a request to a THIRD party, the poster of the
            // link owns that host's log, and a family that is one distinct
            // fetcher short from the day somebody blocked them has said so
            // out loud, repeatably and on demand.
            //
            // The link preview alone, and deliberately: attachments and
            // avatars reach the family's OWN server, whose operator can
            // see everything anyway, so skipping those loses defence in
            // depth rather than the oracle itself. `previewsEnabled` still
            // decides it — the setting "decides the fetch for every row
            // alike and is never evaluated per sender".
            val hiddenSuppressed = LookupFooter.suppressesPreview(
                fromAssistant = fromAssistant,
                body = entity.body,
                isStreaming = isStreaming,
                failed = answerFailure != null,
            )
            val hiddenPreviewUrl = remember(blocks, hiddenSuppressed) {
                if (hiddenSuppressed) null else MessageLinks.firstDrawnWebLinkUrl(blocks.map { it.block })
            }
            if (hiddenPreviewUrl != null && previewsEnabled) {
                LaunchedEffect(hiddenPreviewUrl) { onRequestPreview(hiddenPreviewUrl) }
            }
            Text(
                text = stringResource(R.string.s_hidden_blocked_member),
                style = MaterialTheme.typography.bodyMedium,
                fontStyle = FontStyle.Italic,
                color = LocalContentColor.current.copy(alpha = 0.62f),
            )
        } else {
        // The quote sits inside the balloon, above the reply's own text —
        // same placement as iOS.
        val quotedId = entity.replyToMessageId
        val quotedSender = entity.replySenderId
        val quotedExcerpt = entity.replyExcerpt
        if (quotedId != null && quotedSender != null && quotedExcerpt != null) {
            // The same all-three-or-nothing rule one level down. A missing
            // second level is expected: the quoted message was not itself a
            // reply, or its own parent has been swept by retention.
            val parentSender = entity.replyParentSenderId
            val parentExcerpt = entity.replyParentExcerpt
            // The two levels mask INDEPENDENTLY. A reply by an unblocked
            // member to a blocked one, whose own parent is a third person,
            // is the ordinary shape that proves it: one flag for both gets
            // this wrong in both directions — over-masking a readable
            // parent, or leaking a blocked reply.
            val replyHidden = item.isReplyHidden
            val parentHidden = item.isParentHidden
            val hiddenLabel = stringResource(R.string.s_hidden_blocked_member)
            val parentLine = if (parentSender != null && parentExcerpt != null) {
                if (parentHidden) {
                    // No name and no text: the placeholder is the whole
                    // line, or the excerpt carries 120 characters of a
                    // blocked member into a bubble that is not hidden.
                    hiddenLabel
                } else {
                    val name = when (parentSender) {
                        myUserId -> stringResource(R.string.s_you)
                        else -> memberNames[parentSender] ?: stringResource(R.string.s_someone)
                    }
                    "$name: $parentExcerpt"
                }
            } else {
                null
            }
            QuoteBlock(
                authorName = if (replyHidden) {
                    hiddenLabel
                } else {
                    when (quotedSender) {
                        myUserId -> stringResource(R.string.s_you)
                        else -> memberNames[quotedSender] ?: stringResource(R.string.s_someone)
                    }
                },
                excerpt = when {
                    replyHidden -> ""
                    // The quoted message is a circle, an animation or a sticker
                    // this list holds: its excerpt is its (empty) body, so the
                    // quote names it (#79, S5.7; #96).
                    quotedExcerpt.isEmpty() && item.quotedMedia != null -> quotedMediaLabel(item.quotedMedia)
                    else -> quotedExcerpt
                },
                isMine = isMine,
                parentLine = parentLine,
                replyHidden = replyHidden,
                parentHidden = parentHidden,
                onClick = { onTapQuote(quotedId) },
                onDoubleClick = onDoubleTap,
                onLongClick = onTextLongPress,
            )
            Spacer(Modifier.height(4.dp))
        }
        // Emoji-only messages render on the EmojiOnly size ladder (one
        // emoji biggest through four smallest); everything else is body
        // text. Same ladder as iOS. lineHeight goes back to the font's
        // own metrics — bodyMedium's fixed line height would clip a
        // 96sp glyph.
        // Detected links underline; on my bubble they keep the content
        // color (white: primary would be blue on blue), on theirs they
        // take primary — mirrors iOS (white vs accent).
        val linkColor = if (isMine) LocalContentColor.current else MaterialTheme.colorScheme.primary
        // A mention is BOLD and keeps the body's colour on every bubble
        // (docs/protocol.md, "Mentioning a member"): primary IS the tint of
        // my own balloon, so a tinted @Anna vanished into it.
        val mentionColor = LocalContentColor.current
        val acked = entity.serverId != null
        // The detector coroutines outlive recomposition and keep the
        // lambda instance they started with (pointerInput only restarts on
        // a KEY change, and these keys never move), so the callbacks are
        // read through rememberUpdatedState — captured directly, the
        // capsule would reopen against the `item` snapshot from this
        // bubble's very first touch and show a stale reaction.
        val currentDoubleTap by rememberUpdatedState(onDoubleTap)
        val currentLongPress by rememberUpdatedState(onTextLongPress)
        // The width of whatever else is in this balloon — a photo, a link
        // card. Text left to itself wraps to the width it WANTS (Compose
        // balances the lines), which under a wide card reads as a narrow
        // paragraph floating over it. Measuring the block and setting it as
        // the text's MINIMUM makes the text wrap against the same edge
        // without widening the balloon, which fillMaxWidth would do: the
        // card wraps its content here, so the balloon is card-width, not
        // the full constraint.
        //
        // Keyed to the message: LazyColumn reuses slots, and a stale width
        // from the previous occupant would stretch an unrelated bubble.
        var blockWidth by remember(entity.clientMsgId) { mutableIntStateOf(0) }
        val measureBlock = Modifier.onSizeChanged { size ->
            if (size.width > blockWidth) blockWidth = size.width
        }

        // The attachments sit above the caption, inside the balloon — one
        // exactly as before, an album as a stack of cards, files and audio
        // as rows (see AttachmentGroup).
        // Remembered with the row, like the sticker and circle decisions in
        // MessageBubble: attachmentList is a getter over a JSON column, and
        // this body recomposes far more often than the row's data changes.
        val bubbleAttachments = remember(entity) { entity.attachmentList }
        if (round != null) {
            // Before the sticker's branch, and not an AttachmentGroup: a
            // video tile opens the viewer, and a circle plays where it is.
            RoundVideoBubble(
                attachment = round,
                isMine = isMine,
                acked = acked,
                sending = !acked && entity.status == MessageStatus.SENDING,
                streamUrl = streamUrl,
                onOpenFullScreen = { onOpenAttachment(round) },
                onLongPress = onTextLongPress,
                onDoubleTap = onDoubleTap,
                modifier = measureBlock,
            )
            // "Show text" under it, outside its gestures, under the same
            // rules as under a video tile (S5.5) — the sticker's branch has
            // no footer, so this one draws its own. The bubble is bare, so
            // the line already takes the chat background's ink.
            TranscriptLine(
                attachment = round,
                chatKind = chat?.kind,
                chatId = entity.chatId,
                messageServerId = entity.serverId,
                senderId = entity.senderId,
                modifier = Modifier.padding(top = 4.dp),
            )
        } else if (sticker != null) {
            // Not an AttachmentGroup: that draws a photograph — cropped to
            // its tile, from its preview when it has one. A sticker is
            // fitted whole and drawn from its ORIGINAL bytes, which is the
            // only copy with its transparency and its animation.
            ChatSticker(
                attachment = sticker,
                onOpen = { onOpenAttachment(sticker) },
                onLongPress = onTextLongPress,
                onDoubleTap = onDoubleTap,
                modifier = measureBlock,
            )
        } else if (bubbleAttachments.isNotEmpty()) {
            AttachmentGroup(
                attachments = bubbleAttachments,
                showMapPreviews = mapPreviewsEnabled,
                onOpen = onOpenAttachment,
                modifier = measureBlock,
                streamUrl = streamUrl,
                onLongPress = onTextLongPress,
                onDoubleTap = onDoubleTap,
                onBalloon = !mediaOnly,
                // "Show text" under a voice note, an audio file or a video,
                // when this member may ask (docs/protocol.md, "Transcripts on
                // request").
                recordingFooter = { attachment, videoNumber ->
                    TranscriptLine(
                        attachment = attachment,
                        chatKind = chat?.kind,
                        chatId = entity.chatId,
                        messageServerId = entity.serverId,
                        senderId = entity.senderId,
                        videoNumber = videoNumber,
                    )
                },
                isMine = isMine,
                acked = acked,
            )
            if (entity.body.isNotEmpty()) Spacer(Modifier.height(6.dp))
        }
        // The row exists but nothing has arrived yet: a bare cursor says
        // "working" where an empty balloon looks broken. iOS and macOS draw
        // the same thing.
        if (isStreaming && entity.body.isEmpty()) {
            StreamingCursor()
        } else if (answerFailure != null && entity.body.isEmpty() && bubbleAttachments.isEmpty()) {
            // The answer stopped with nothing on the row at all — which is
            // every PICTURE answer that failed, because an image model
            // produces no token stream and so there are no deltas to have
            // left something behind (docs/protocol.md, "Pictures"). The
            // empty row was created before the provider was called
            // precisely so a failure would have somewhere to fail; this is
            // that somewhere. A text answer that failed half-written keeps
            // its half instead, and says nothing extra. A refusal by the
            // provider's own filter says so instead of "ask again", which
            // would only earn the same refusal (docs/protocol.md, "The
            // assistant"). A paid family's used-up allowance names the day
            // it starts again — the 1st of a UTC month, named in UTC
            // (docs/protocol.md, "Paid families").
            val failureDate = AssistantAnswer.failureDate(answerFailure)
            Text(
                text = if (failureDate != null) {
                    stringResource(
                        AssistantAnswer.failureSentence(answerFailure),
                        TimeFormat.calendarDay(failureDate, zone = ZoneOffset.UTC),
                    )
                } else {
                    stringResource(AssistantAnswer.failureSentence(answerFailure))
                },
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                fontStyle = FontStyle.Italic,
            )
        }
        // A call record draws its own wording from the outcome and the
        // side, never the body — which is the server's English placeholder
        // for clients that predate calls (docs/protocol.md, "Voice calls").
        val callRecord = entity.call
        if (callRecord != null) {
            CallRecordRow(
                line = CallRecordWording.line(callRecord, isMine = isMine),
                video = callRecord.video,
                isMine = isMine,
                onCallBack = onCallBack,
                onDoubleTap = onDoubleTap,
                onLongPress = onTextLongPress,
            )
        }
        // A photo needs no caption, and an empty Text would still take a
        // line's height inside the balloon.
        if (entity.body.isNotEmpty() && callRecord == null) {
            val minTextWidth = with(LocalDensity.current) { blockWidth.toDp() }
            // The one alignment exception — see the header comment: my
            // own REPLY right-aligns its body under the left-aligned
            // quote, while the body is at most two lines. This is only
            // the INTENT: TextBlock makes the per-line-count call
            // (ReplyBodyAlignment) and places itself by it. Only
            // plain-text blocks flip; a table keeps its full-width
            // footprint and per-column alignment.
            val bodyAlignsEnd = isMine &&
                quotedId != null && quotedSender != null && quotedExcerpt != null
            blocks.forEachIndexed { index, bodyBlock ->
                // Blocks stack, and the newline that separated them in the
                // source went with the split — this gap stands in for it.
                if (index > 0) Spacer(Modifier.height(6.dp))
                when (val block = bodyBlock.block) {
                    is MessageMarkdown.Block.Text -> TextBlock(
                        rendered = block.rendered,
                        links = bodyBlock.links,
                        // `/draw` is a request only at the very start of
                        // the body, so only the first block may carry the
                        // highlight for it — and it is decided from the RAW
                        // body, which is the string the server parses.
                        drawSource = if (index == 0) entity.body else null,
                        // The cursor rides the LAST block, and only when
                        // that block is text — see below for a body that
                        // ends in a table.
                        showCursor = isStreaming && index == blocks.lastIndex,
                        emojiFontSize = emojiFontSize,
                        linkColor = linkColor,
                        mentionColor = mentionColor,
                        minWidth = minTextWidth,
                        acked = acked,
                        endAligned = bodyAlignsEnd,
                        onDoubleTap = onDoubleTap,
                        onLongPress = onTextLongPress,
                        onTapMention = onTapMention,
                    )
                    // Width-greedy on purpose: the table takes the balloon's
                    // whole width, `measureBlock` reports it, and the text
                    // blocks wrap against that instead of floating narrow
                    // beside a wide grid.
                    is MessageMarkdown.Block.Table -> MarkdownTable(
                        table = block,
                        modifier = measureBlock.fillMaxWidth(),
                    )
                    // A formula, a diagram or a graph (#97): its natural
                    // width at most, the balloon's at least as a cap — and
                    // measured, so the text blocks wrap against a wide
                    // diagram rather than floating narrow beside it.
                    is MessageMarkdown.Block.Rich -> RichBlockView(
                        block = block,
                        onDoubleTap = if (acked) ({ currentDoubleTap() }) else null,
                        onLongPress = { currentLongPress() },
                        modifier = measureBlock,
                    )
                }
            }
            // The assistant is still writing and the last thing rendered is
            // a grid or a drawing: the cursor becomes a block of its own
            // rather than landing inside a cell or on a picture.
            if (isStreaming && blocks.isNotEmpty() && blocks.last().block !is MessageMarkdown.Block.Text) {
                Spacer(Modifier.height(6.dp))
                StreamingCursor()
            }
        }
        // The poll, under its own question — which IS the body above,
        // so there is nothing to draw twice. A poll with no acked message
        // yet (the optimistic row of one just sent) draws its options and
        // refuses taps: there is no message id to vote against.
        item.poll?.let { poll ->
            if (entity.body.isNotEmpty()) Spacer(Modifier.height(8.dp))
            PollBlock(
                poll = poll,
                memberAvatars = memberAvatars,
                canVote = acked && !poll.closed,
                onVote = onVote,
                onDoubleTap = onDoubleTap,
                onLongPress = onTextLongPress,
                modifier = measureBlock.fillMaxWidth(),
            )
        }
        // The first web link's preview, once it has landed. Asking for
        // it is what starts the fetch — gated on the setting, so a
        // switched-off device never touches the linked site.
        //
        // Over the BLOCKS rather than over the resolved link spans: a
        // table's cells carry no spans by construction, so sourcing the
        // URL from the spans alone left a URL typed into a cell with no
        // card and no other way in — the cell is not tappable either.
        // See MessageLinks.firstDrawnWebLinkUrl.
        //
        // NOT for an assistant answer's sources, nor for words it is still
        // writing or stopped writing (docs/protocol.md, "Looking things
        // up"; LookupFooter says why each): those links stay tappable in
        // the text and this device never fetches them unasked.
        val previewSuppressed = LookupFooter.suppressesPreview(
            fromAssistant = fromAssistant,
            body = entity.body,
            isStreaming = isStreaming,
            failed = answerFailure != null,
        )
        val previewUrl = remember(blocks, previewSuppressed) {
            if (previewSuppressed) null else MessageLinks.firstDrawnWebLinkUrl(blocks.map { it.block })
        }
        if (previewUrl != null && previewsEnabled) {
            LaunchedEffect(previewUrl) { onRequestPreview(previewUrl) }
            // This link's entry alone: derived, so the bubble is invalidated
            // only when THIS entry changes, not whenever any preview in the
            // chat does.
            val state = remember(previewUrl, linkPreviews) {
                derivedStateOf { linkPreviews.value[previewUrl] }
            }.value
            if (state is LinkPreviewState.Loaded) {
                LinkPreviewCard(
                    preview = state.preview,
                    image = state.image,
                    onOpen = onOpenLink,
                    modifier = measureBlock,
                    // Only once acked — there is no message id to react to
                    // before that, same gate the text detector uses.
                    onDoubleTap = if (acked) ({ currentDoubleTap() }) else null,
                    onLongPress = { currentLongPress() },
                )
            }
        }

        // Chips live INSIDE the balloon, under the text and above the
        // timestamp: they belong to the message, and outside they made
        // the bubble's footprint ragged. Their own colours are derived
        // from the bubble's content colour, so one rule works on both
        // tones (a primary chip is invisible on my blue bubble).
        if (item.reactionChips.isNotEmpty()) {
            // Boxed only to carry the alignment: `ReactionChipsRow` takes
            // no modifier, and the chips have to keep hugging the same edge
            // as the timestamp now the Column itself is Start-aligned.
            Box(modifier = Modifier.align(if (isMine) Alignment.End else Alignment.Start)) {
                ReactionChipsRow(
                    item = item,
                    blockedUserIds = blockedUserIds,
                    memberNames = memberNames,
                    memberAvatars = memberAvatars,
                    myUserId = myUserId,
                    isMine = isMine,
                    onToggle = onToggleReaction,
                )
            }
        }
        }

        if (item.showTimestamp || isMine) {
            Spacer(Modifier.size(2.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.End,
                modifier = Modifier
                    .align(Alignment.End)
                    // Under a bare tile there is no balloon inset to sit
                    // in; the phone hugs its timestamp 4pt inside the
                    // tile's edge, and so does this.
                    .padding(horizontal = if (mediaOnly) 4.dp else 0.dp),
            ) {
                if (item.showTimestamp) {
                    Text(
                        text = TimeFormat.bubbleTime(entity.createdAt),
                        style = MaterialTheme.typography.labelSmall,
                        // Derived from the bubble's content color, not a
                        // fixed role — onSurfaceVariant is unreadable on
                        // my blue bubble.
                        color = quietInk(0.72f),
                    )
                }
                if (entity.editSeq > 0) {
                    // Beside the timestamp, not inside the balloon: it is
                    // metadata about the message, like the time and the
                    // delivery tick, not part of what was said. Same
                    // placement as iOS.
                    if (item.showTimestamp) Spacer(Modifier.width(4.dp))
                    Text(
                        text = stringResource(R.string.s_edited),
                        style = MaterialTheme.typography.labelSmall,
                        color = quietInk(0.72f),
                    )
                }
                if (isMine) {
                    Spacer(Modifier.width(4.dp))
                    StatusGlyph(entity = entity, chat = chat, onFailedTap = onFailedTap)
                }
            }
        }
        // The chain's affordance, with the message and not as a bubble of
        // its own; never on a hidden row, which draws the placeholder and
        // the timestamp and nothing else (docs/protocol.md, "Threads").
        if (entity.replyCount > 0 && !isHidden) {
            ThreadChip(
                count = entity.replyCount,
                onClick = { entity.serverId?.let(onOpenThread) },
                modifier = Modifier.align(if (isMine) Alignment.End else Alignment.Start),
            )
        }
    }
}

/**
 * "N replies ›" under a root somebody answered — a tap opens the chain on
 * its own screen (docs/protocol.md, "Threads"). iOS: MessageBubbleView
 * .threadChip.
 */
@Composable
private fun ThreadChip(count: Long, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val label = pluralStringResource(R.plurals.s_n_replies, count.toInt(), count.toInt())
    val hint = stringResource(R.string.s_open_thread)
    // White on my own balloon, where the theme's primary is blue on blue.
    val accent = balloonAccent()
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = onClick)
            .padding(horizontal = 6.dp, vertical = 2.dp)
            .semantics(mergeDescendants = true) { contentDescription = "$label. $hint" },
    ) {
        Icon(
            imageVector = Icons.Outlined.Forum,
            contentDescription = null,
            tint = accent,
            modifier = Modifier.size(14.dp),
        )
        Spacer(Modifier.width(4.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = accent,
        )
        Icon(
            imageVector = Icons.AutoMirrored.Filled.KeyboardArrowRight,
            contentDescription = null,
            tint = accent,
            modifier = Modifier.size(14.dp),
        )
    }
}

/**
 * The roster offered while a member types `@` (docs/protocol.md, "Mentioning
 * a member"): a row of names above the composer, narrowed as the name is
 * typed; picking one rewrites the trailing `@prefix` into `@Name `. iOS:
 * MentionSuggestions.
 *
 * Since #106 the assistant leads it in the family chat — its own button
 * left the composer row — drawn with the assistant's sparkle and its own
 * name, and picked as `@ai ` (MemberMention.accept), never as that name.
 */
@Composable
internal fun MentionSuggestionsRow(
    candidates: List<MemberMention.Suggestion>,
    onPick: (MemberMention.Suggestion) -> Unit,
    modifier: Modifier = Modifier,
) {
    LazyRow(
        modifier = modifier.fillMaxWidth(),
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        items(candidates, key = { it.key }) { suggestion ->
            when (suggestion) {
                is MemberMention.Suggestion.Assistant -> {
                    // What it does, for TalkBack: the chip reads its name,
                    // and picking it asks the assistant rather than naming
                    // a member.
                    val label = stringResource(R.string.s_ask_the_assistant)
                    AssistChip(
                        onClick = { onPick(suggestion) },
                        label = { Text("@" + suggestion.displayName, maxLines = 1) },
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Filled.AutoAwesome,
                                contentDescription = null,
                                modifier = Modifier.size(AssistChipDefaults.IconSize),
                            )
                        },
                        modifier = Modifier
                            .testTag("mention-assistant")
                            .semantics { contentDescription = label },
                    )
                }
                is MemberMention.Suggestion.Member -> {
                    val member = suggestion.mention
                    val label = stringResource(R.string.s_mention_member, member.name)
                    AssistChip(
                        onClick = { onPick(suggestion) },
                        label = { Text("@" + member.name, maxLines = 1) },
                        modifier = Modifier.semantics { contentDescription = label },
                    )
                }
            }
        }
    }
}

/** The assistant's "still writing" mark, drawn where the text will land. */
@Composable
private fun StreamingCursor() {
    Text(
        text = "▍",
        style = MaterialTheme.typography.bodyMedium,
        color = LocalContentColor.current.copy(alpha = 0.6f),
    )
}

/**
 * One text block of a body: the string as drawn, and the tap arbitration
 * over it.
 *
 * ONE `TextLayoutResult` and ONE offset space, which is why this is a
 * composable and not a loop body — [links] index [rendered]`.text` and
 * nothing else, so a body split by a table needs a layout result per
 * block. Share one between two and every tap in the second resolves
 * against the first one's glyphs, silently opening the wrong destination.
 *
 * The gesture detector stays a raw `pointerInput` (never
 * `LinkAnnotation.Url`, see [MessageLinks]) and arbitrates all three
 * gestures itself: a linked body must still heart on double-tap and open
 * the reaction capsule on long-press. Blocks with no links skip it
 * entirely and let the balloon's own `combinedClickable` handle them —
 * which is every ordinary message.
 *
 * A ColumnScope extension because the block places ITSELF at End or
 * Start in the balloon's Column: the own-reply edge is decided from the
 * laid-out line count, which only this composable knows.
 */
@Composable
private fun ColumnScope.TextBlock(
    rendered: MessageMarkdown.Rendered,
    /** Links in THIS block's rendered text. */
    links: List<LinkSpan>,
    /** The assistant's cursor rides this block — the last one only. */
    showCursor: Boolean,
    /**
     * The RAW message body when this is the FIRST block — the only place a
     * `/draw` can be the picture token rather than five characters of text
     * — and null otherwise.
     *
     * The BODY rather than a flag because the server decides from the raw
     * string and this block draws the rendered one; `MessageLinks.withMentions`
     * explains why handing it only the rendered text made the bubble and
     * the server disagree.
     */
    drawSource: String?,
    /** Emoji-ladder size for an emoji-only body, else null. */
    emojiFontSize: Float?,
    linkColor: Color,
    mentionColor: Color,
    /** What else in the balloon is already this wide — see `measureBlock`. */
    minWidth: Dp,
    /** Acked: there is a message id to react to. */
    acked: Boolean,
    modifier: Modifier = Modifier,
    /**
     * The body of my own reply — see BubbleContent's header comment. The
     * INTENT only: whether it actually sits and rags End is decided here
     * from the laid-out line count (ReplyBodyAlignment).
     */
    endAligned: Boolean = false,
    onDoubleTap: () -> Unit,
    onLongPress: () -> Unit,
    /** A tap on a member the message names (docs/protocol.md, "Mentioning a member"). */
    onTapMention: (Long) -> Unit = {},
) {
    val body = remember(rendered, links, linkColor, mentionColor, showCursor, drawSource) {
        // Members named ride the link list for the hit test, but draw as
        // the assistant's mention does — bold, tinted, no underline.
        val (memberSpans, linkSpans) = links.partition { MemberMention.userIdFrom(it.url) != null }
        val linked = MessageLinks.styled(
            MessageLinks.styled(
                rendered.annotated,
                linkSpans,
                SpanStyle(color = linkColor, textDecoration = TextDecoration.Underline),
            ),
            memberSpans,
            SpanStyle(color = mentionColor, fontWeight = FontWeight.Bold),
        )
        val styled = MessageLinks.withMentions(
            linked,
            SpanStyle(color = mentionColor, fontWeight = FontWeight.Bold),
            rawBody = drawSource,
            math = rendered.math,
        )
        // While the assistant is writing, the text ends in a cursor
        // rather than just stopping mid-word — the same signal iOS and
        // macOS give. APPENDED, never inserted: every link offset in
        // `links` indexes this block, and the hand-rolled hit test below
        // matches those offsets against this laid-out string, so anything
        // added ahead of them would silently misdirect taps.
        if (showCursor) buildAnnotatedString { append(styled); append("▍") } else styled
    }
    var textLayout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val uriHandler = LocalUriHandler.current
    // The detector coroutine outlives recomposition and keeps the lambda
    // instance it started with (pointerInput only restarts on a KEY
    // change, and these keys never move), so the callbacks are read
    // through rememberUpdatedState — captured directly, the capsule would
    // reopen against the snapshot from this bubble's very first touch and
    // show a stale reaction.
    val currentDoubleTap by rememberUpdatedState(onDoubleTap)
    val currentLongPress by rememberUpdatedState(onLongPress)
    val textModifier = if (links.isEmpty()) {
        Modifier
    } else {
        Modifier.pointerInput(links, acked) {
            detectTapGestures(
                onTap = { position ->
                    val layout = textLayout ?: return@detectTapGestures
                    // Resolves a tap to a character offset and opens the
                    // span under it (glyph-box check so the empty space
                    // past a short line does not count as its last link).
                    val span = linkSpanAt(layout, links, position)
                        ?: return@detectTapGestures
                    // A member's name, not a page.
                    MemberMention.userIdFrom(span.url)?.let { userId ->
                        onTapMention(userId)
                        return@detectTapGestures
                    }
                    // openUri throws when no app handles the scheme
                    // (tel: on some tablets) — a dead tap beats a crash.
                    val _ = runCatching { uriHandler.openUri(span.url) }
                },
                onDoubleTap = if (acked) ({ currentDoubleTap() }) else null,
                onLongPress = if (acked) ({ currentLongPress() }) else null,
            )
        }
    }
    // End through two lines, Start from three — decided ONCE, here, where
    // the line count is known, and applied to both the block's edge in
    // the Column and the ragging of its lines. Deciding the edge from the
    // intent alone (at the call site) put a hard-broken three-liner —
    // narrower than the balloon under a wide quote, so not the widest
    // child — at End with Start-ragged lines: neither alignment, and not
    // what iOS draws. Before the first layout the count is unknown;
    // assumed short, so a short body never flashes Start-then-End — a
    // long one lays out once more, which is the cheaper of the two
    // visible corrections.
    val alignsEnd = ReplyBodyAlignment.alignsEnd(endAligned, textLayout?.lineCount ?: 1)
    // Inline formulas (#97): each drawn one becomes a picture laid over its
    // own source characters, so no offset moves and the link hit test
    // above keeps resolving against the same string.
    val inlineMath = rememberInlineMath(rendered.annotated)
    Text(
        text = body,
        inlineContent = inlineMath,
        onTextLayout = { textLayout = it },
        // linkSpanAt queries the laid-out result (getLineLeft/Right,
        // getBoundingBox), which already reflects the alignment — no
        // offset compensation needed for an End-aligned block, and the
        // result is the one for the alignment the flip settled on.
        textAlign = if (alignsEnd) TextAlign.End else null,
        // The align comes FIRST, so the pointerInput region matches the
        // box as placed.
        modifier = modifier
            .align(if (alignsEnd) Alignment.End else Alignment.Start)
            .then(textModifier)
            .widthIn(min = minWidth),
        style = if (emojiFontSize != null) {
            MaterialTheme.typography.bodyMedium.copy(
                fontSize = emojiFontSize.sp,
                lineHeight = TextUnit.Unspecified,
            )
        } else {
            MaterialTheme.typography.bodyMedium
        },
    )
}

/**
 * A pipe table inside a balloon: a Column of weighted Rows, header bold
 * over a hairline rule.
 *
 * It NEVER scrolls horizontally. The columns share the balloon's width by
 * weight and the cells wrap, which costs a few more lines of height and
 * nothing else — where a nested scrollable inside the bounded non-lazy
 * window the Apple clients draw the same conversation in is the exact
 * shape that produced two captured hang reports. Cells hold no links and
 * no gesture of their own, so the balloon's `combinedClickable` still
 * carries the heart and the capsule over the whole grid.
 */
@Composable
private fun MarkdownTable(table: MessageMarkdown.Block.Table, modifier: Modifier = Modifier) {
    Column(modifier = modifier) {
        MarkdownTableRow(cells = table.header, alignments = table.alignments, header = true)
        HorizontalDivider(
            // Derived from the bubble's content color, like the timestamp:
            // outlineVariant is lost on my blue bubble.
            color = LocalContentColor.current.copy(alpha = 0.3f),
            thickness = Dp.Hairline,
        )
        for (row in table.rows) {
            MarkdownTableRow(cells = row, alignments = table.alignments, header = false)
        }
    }
}

@Composable
private fun MarkdownTableRow(
    cells: List<AnnotatedString>,
    alignments: List<TextAlign>,
    header: Boolean,
) {
    Row(modifier = Modifier.fillMaxWidth()) {
        cells.forEachIndexed { index, cell ->
            Text(
                text = cell,
                // A cell may hold an inline formula too (rule 4).
                inlineContent = rememberInlineMath(cell),
                style = MaterialTheme.typography.bodyMedium,
                // Only the base weight: a cell's own `**bold**` spans still
                // win over it, in the header as well.
                fontWeight = if (header) FontWeight.Bold else null,
                textAlign = alignments.getOrElse(index) { TextAlign.Start },
                modifier = Modifier
                    .weight(1f)
                    .padding(
                        end = if (index == cells.lastIndex) 0.dp else 8.dp,
                        top = 3.dp,
                        bottom = 3.dp,
                    ),
            )
        }
    }
}

/**
 * The preview under a message's first web link: image (when the page
 * offers one), title, description, host.
 *
 * It renders only once the fetch has landed — no skeleton, no reserved
 * space, so a linked bubble changes height once rather than twice.
 * Cut out of the balloon in the app's own low tone for the same reason
 * the reaction chips are: washes of the balloon's own colour lose
 * contrast on one tone or the other.
 *
 * iOS counterpart: ios/FamilyConnect/Views/LinkPreviewCard.swift.
 */
@Composable
private fun LinkPreviewCard(
    preview: LinkPreview,
    image: ImageBitmap?,
    onOpen: (String) -> Unit,
    modifier: Modifier = Modifier,
    /** The bubble's own gestures, forwarded. */
    onDoubleTap: (() -> Unit)? = null,
    onLongPress: () -> Unit = {},
) {
    val shape = RoundedCornerShape(12.dp)
    Surface(
        shape = shape,
        color = MaterialTheme.colorScheme.surfaceContainerLowest,
        contentColor = MaterialTheme.colorScheme.onSurface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = modifier
            .padding(top = 6.dp)
            .clip(shape)
            // combinedClickable, not clickable: a plain click handler
            // fired onOpen TWICE on a double tap — the link opened, then
            // opened again — and it consumed the press, so the balloon's
            // heart and reaction capsule never saw it over the card.
            // Compose waits out the double-tap timeout when onDoubleClick
            // is non-null, which is what makes them exclusive.
            .combinedClickable(
                onClickLabel = stringResource(R.string.s_open_link),
                onClick = { onOpen(preview.url) },
                onDoubleClick = onDoubleTap,
                onLongClick = onLongPress,
            ),
    ) {
        Column {
            if (image != null) {
                Image(
                    bitmap = image,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(120.dp),
                )
            }
            Column(modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp)) {
                Text(
                    text = preview.siteName,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = preview.title,
                    style = MaterialTheme.typography.labelLarge,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                preview.description?.let { description ->
                    Text(
                        text = description,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }
    }
}

/**
 * The link span under [position] in ONE laid-out text block, or null when
 * the point misses the text.
 *
 * [layout] and [spans] must come from the SAME block: the offsets are that
 * block's, and resolving them against another block's layout would answer
 * with whatever glyphs happen to sit at those numbers.
 *
 * Neither half of this is what the text APIs hand you directly.
 * getOffsetForPosition answers with the nearest CURSOR BOUNDARY, so a
 * tap on the right half of a glyph rounds UP to the next character —
 * comparing that character's box against the finger rejects the tap and
 * leaves every glyph half dead. And on the y axis the lookup CLAMPS
 * rather than misses, so a point above or below the text resolves to
 * the first or last line at that x; that is reachable here because a
 * pointerInput node also receives taps from the 48dp minimum-touch-
 * target expansion around it, i.e. from the bubble's padding.
 *
 * So: reject anything outside the resolved line's own box, then turn
 * the boundary back into the character actually under the finger.
 */
private fun linkSpanAt(
    layout: TextLayoutResult,
    spans: List<LinkSpan>,
    position: Offset,
): LinkSpan? {
    val length = layout.layoutInput.text.length
    if (length == 0) return null
    val line = layout.getLineForVerticalPosition(position.y)
    if (position.y < layout.getLineTop(line) || position.y > layout.getLineBottom(line)) return null
    if (position.x < layout.getLineLeft(line) || position.x > layout.getLineRight(line)) return null
    val boundary = layout.getOffsetForPosition(position)
    val index = when {
        boundary >= length -> length - 1
        boundary > 0 && position.x < layout.getBoundingBox(boundary).left -> boundary - 1
        else -> boundary
    }
    return spans.firstOrNull { index >= it.start && index < it.end }
}

@Composable
private fun StatusGlyph(
    entity: MessageEntity,
    chat: ChatEntity?,
    onFailedTap: (String) -> Unit,
) {
    // Neutral glyphs follow the bubble's content color (same reasoning
    // as the timestamp); READ keeps primary and FAILED keeps error.
    val metaColor = quietInk(0.72f)
    // ✓✓ only in direct chats: the family chat and a group have many
    // readers and one peer marker would lie (docs/protocol.md, "Groups").
    val read = GroupRules.drawsSeenTicks(chat?.kind) &&
        entity.serverId != null &&
        entity.serverId <= (chat?.peerLastReadId ?: 0L)
    Crossfade(
        targetState = entity.status to read,
        animationSpec = tween(150),
        label = "statusGlyph",
    ) { (status, isRead) ->
        when (status) {
            MessageStatus.SENDING -> Icon(
                imageVector = Icons.Filled.Schedule,
                contentDescription = stringResource(R.string.s_sending),
                modifier = Modifier.size(14.dp),
                tint = metaColor,
            )
            MessageStatus.SENT -> Icon(
                imageVector = if (isRead) Icons.Filled.DoneAll else Icons.Filled.Check,
                contentDescription = stringResource(
                    if (isRead) R.string.s_read else R.string.s_sent,
                ),
                modifier = Modifier.size(14.dp),
                tint = if (isRead) balloonAccent() else metaColor,
            )
            MessageStatus.FAILED -> Icon(
                imageVector = Icons.Filled.ErrorOutline,
                contentDescription = stringResource(R.string.s_failed_tap_to_retry),
                modifier = Modifier
                    .size(16.dp)
                    .clickable { onFailedTap(entity.clientMsgId) },
                tint = balloonError(),
            )
        }
    }
}

/**
 * What the composer says, in the member's own assistant chat, about the
 * photographs staged on the message they are about to send.
 *
 * This strip is where the protocol's "say what it is about to do, at the
 * moment it matters" actually lands. It hangs off the STAGED list rather
 * than off any one door into it, so the picker, a paste, a drop onto the
 * field and the camera all raise the same sentence — there is no way to
 * put a photograph in front of the assistant without having read it.
 *
 * When something will be left out it says so too, and names it. That
 * mirrors what the server does with the model itself: a picture left out
 * is told, never silently dropped, "for the reason every other note in
 * this section exists: a model that is not told what is missing invents
 * it" (docs/protocol.md, "Pictures"). The member deserves the same
 * courtesy — the alternative is a photo they believe they showed it.
 */
@Composable
private fun AssistantPictureStrip(notice: AiPictureNotice) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            imageVector = Icons.Filled.AutoAwesome,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(16.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = when (notice) {
                    is AiPictureNotice.WillShow -> stringResource(
                        // One picture or several: two whole sentences
                        // rather than a formatted count, so nine locales
                        // agree with themselves without a plural table
                        // for a number that is only ever 0..4.
                        //
                        // ZERO is the case where everything staged is too
                        // large or in an encoding no deployment reads: the
                        // locks are open and nothing goes through them
                        // anyway, so the sentence is the same one a shut
                        // lock earns and the line below says why.
                        when (notice.shown) {
                            0 -> R.string.s_assistant_will_not_see_picture
                            1 -> R.string.s_assistant_sees_this_picture
                            else -> R.string.s_assistant_sees_these_pictures
                        },
                    )
                    AiPictureNotice.WillNotShow ->
                        stringResource(R.string.s_assistant_will_not_see_picture)
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (notice is AiPictureNotice.WillShow) {
                if (notice.extraPhotos > 0) {
                    Text(
                        text = stringResource(
                            R.string.s_assistant_picture_extra_left_out,
                            AiPictureNotice.MAX_PHOTOS,
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (notice.unreadablePhotos > 0) {
                    // Named rather than dropped in silence, which is the
                    // rule the server applies to the MODEL and the member
                    // is owed the same courtesy (docs/protocol.md,
                    // "Pictures").
                    Text(
                        text = stringResource(R.string.s_assistant_picture_unreadable_left_out),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (notice.otherAttachments > 0) {
                    Text(
                        text = stringResource(R.string.s_assistant_picture_others_left_out),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

/**
 * The family composer's sentence for an `@ai` draft that is about to carry
 * a photograph — staged on it, on the message it replies to, or both (#56;
 * docs/protocol.md, "What a client's family-chat composer must say").
 *
 * The same shape as [AssistantPictureStrip], and the same courtesy: what
 * goes is said, which photo it is is said, and what will be left out — past
 * the shared budget, or unreadable — is named rather than dropped in
 * silence. What it deliberately does NOT say is "nothing else from this
 * chat": with `ai_history` on a transcript goes with the mention, so the
 * honest promise is about PHOTOS — no other photo in this chat does.
 * And since the owner's third switch, not even that where it is false:
 * with `ai_history_photos` in effect and places left of the four, the
 * sentence says "up to N of the most recent photos in this chat may go
 * too" instead — and shows for a bare `@ai` draft, on which all four may
 * be somebody else's recent picture (docs/protocol.md, "Recent photos
 * from the family chat").
 */
/**
 * The line a composer shows while the assistant question is unanswered —
 * and the line it shows where the question cannot be asked at all
 * (docs/protocol.md, "Consenting to the assistant").
 *
 * One composable for both because they are the same shape and the same
 * courtesy the picture strips pay: say what would happen, at the moment it
 * would happen, in the place where the person can act on it. A null
 * [processor] is the second case — this server named nobody — and then
 * there is no door, because there is nothing to open.
 */
@Composable
private fun AssistantConsentStrip(processor: String?, onReview: (() -> Unit)?) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            imageVector = Icons.Filled.Info,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(16.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(
                text = if (processor != null) {
                    stringResource(R.string.s_this_goes_to_processor_not_agreed, processor)
                } else {
                    stringResource(R.string.s_server_named_no_processor)
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (onReview != null) {
                TextButton(onClick = onReview, contentPadding = PaddingValues(0.dp)) {
                    Text(stringResource(R.string.s_review_ellipsis))
                }
            }
        }
    }
}

/**
 * The one sentence said beside a picture request — in the composer while
 * `/draw` is being typed, and in the board's event dialog beside "Draw a
 * backdrop" — about what the provider's filter tends to refuse
 * (docs/protocol.md, "Pictures"). Small secondary text rather than a
 * strip with an icon: it is advice, not a disclosure, and it must not
 * outweigh the ones above it. Plain [Text], so a screen reader reads it
 * in place with the control it sits by.
 */
@Composable
internal fun PictureDescriptionHintText(modifier: Modifier = Modifier) {
    Text(
        text = stringResource(R.string.s_describe_in_general_words),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = modifier.fillMaxWidth(),
    )
}

@Composable
private fun MentionPictureStrip(notice: MentionPictureNotice) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            imageVector = Icons.Filled.AutoAwesome,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(16.dp),
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            // The owner's third switch, in effect and with places left of
            // the four: the sentence says "up to N recent photos may go
            // too" and drops "no other photo in this chat does", which
            // would be false. With the four spent by the member's own
            // photos nothing from the history travels, and #56's sentence
            // is exactly right — so it is the one shown, the same words a
            // family without the switch reads, because the same thing
            // happens (docs/protocol.md, "Recent photos from the family
            // chat" — the strip's rule).
            val recent = notice.recentUpTo ?: 0
            Text(
                // Which photo, and one or several: whole sentences rather
                // than a formatted count, for the reason the private strip
                // gives — nine locales agree with themselves without a
                // plural table for a number that is only ever 0..4. The
                // "up to N" is a count all the same, and one a partitive
                // ("N of the most recent photos") keeps grammatical at
                // every N in every language shipped.
                //
                // ZERO is every pointed-at photo being unreadable: the
                // locks are open and nothing goes through them anyway, so
                // the sentence is the private strip's shut-lock one and the
                // line below says why — unless recent photos may still fill
                // the places it did not spend, which the first row says.
                text = if (recent > 0) {
                    stringResource(
                        when {
                            notice.shown == 0 -> R.string.s_assistant_mention_sees_recent_only
                            notice.shownOnMention > 0 && notice.shownOnQuote > 0 ->
                                R.string.s_assistant_mention_sees_both_and_recent
                            notice.shownOnMention == 1 ->
                                R.string.s_assistant_mention_sees_this_picture_and_recent
                            notice.shownOnMention > 1 ->
                                R.string.s_assistant_mention_sees_these_pictures_and_recent
                            notice.shownOnQuote == 1 ->
                                R.string.s_assistant_mention_sees_quoted_picture_and_recent
                            else -> R.string.s_assistant_mention_sees_quoted_pictures_and_recent
                        },
                        recent,
                    )
                } else {
                    stringResource(
                        when {
                            notice.shown == 0 -> R.string.s_assistant_will_not_see_picture
                            notice.shownOnMention > 0 && notice.shownOnQuote > 0 ->
                                R.string.s_assistant_mention_sees_both
                            notice.shownOnMention == 1 -> R.string.s_assistant_mention_sees_this_picture
                            notice.shownOnMention > 1 -> R.string.s_assistant_mention_sees_these_pictures
                            notice.shownOnQuote == 1 -> R.string.s_assistant_mention_sees_quoted_picture
                            else -> R.string.s_assistant_mention_sees_quoted_pictures
                        },
                    )
                },
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (notice.extraPhotos > 0) {
                // The "4" is the protocol's, held once in AiPictureNotice,
                // and the sentence says the order it is counted in.
                Text(
                    text = stringResource(
                        R.string.s_assistant_mention_extra_left_out,
                        AiPictureNotice.MAX_PHOTOS,
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (notice.unreadablePhotos > 0) {
                Text(
                    text = stringResource(R.string.s_assistant_picture_unreadable_left_out),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            if (notice.otherAttachments > 0) {
                Text(
                    text = stringResource(R.string.s_assistant_picture_others_left_out),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }
}

/**
 * What the composer shows while a photo or video is on its way — and the
 * composer's notice line (#79, S1.3: a dimmed control says why here).
 */
@Composable
internal fun MediaStrip(
    state: ChatViewModel.MediaSendState,
    onDismiss: () -> Unit,
    /** The microphone refused for good: Android's app settings (#79, S2.2). */
    onOpenSettings: () -> Unit = {},
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        when (state) {
            ChatViewModel.MediaSendState.Preparing,
            ChatViewModel.MediaSendState.Uploading,
            -> {
                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(
                    text = stringResource(
                        if (state == ChatViewModel.MediaSendState.Preparing) {
                            R.string.s_preparing
                        } else {
                            R.string.s_sending_ellipsis
                        },
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            is ChatViewModel.MediaSendState.Working -> {
                CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                Text(
                    text = state.label,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            is ChatViewModel.MediaSendState.Failed -> {
                Icon(
                    imageVector = Icons.Filled.ErrorOutline,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.error,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = state.reason,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.weight(1f),
                )
                if (state.opensSettings) {
                    TextButton(onClick = onOpenSettings) { Text(stringResource(R.string.s_open_settings)) }
                }
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.s_dismiss)) }
            }
            is ChatViewModel.MediaSendState.Notice -> {
                Icon(
                    imageVector = Icons.Outlined.Info,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(16.dp),
                )
                Text(
                    text = state.text,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.weight(1f),
                )
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.s_dismiss)) }
            }
            ChatViewModel.MediaSendState.Idle -> Unit
        }
    }
}

/**
 * The not-sent chip (#79, S2.8, the approved design): "Not sent" in the
 * warning colour, ▶, the note's own waveform, its length, Send and ✕, on a
 * chip whose edge is tinted with the warning — a recording something other
 * than the person stopped (a call, the app leaving the screen, leaving the
 * chat, the recorder failing). It quotes the
 * reply it was recorded under and shows its caption, and its Send sends it
 * with those and nothing else. Its ▶ plays the waiting file. To TalkBack the
 * chip says what it is in full: "Voice message not sent · 0:42".
 */
@Composable
internal fun NotSentVoiceMessageRow(
    entry: ParkedRecording,
    replyAuthorName: String?,
    enabled: Boolean,
    sending: Boolean,
    onSend: () -> Unit,
    onDelete: () -> Unit,
    playing: Boolean = false,
    /** Where the waiting file's ▶ has got to, for the played bars and the clock. */
    positionMs: Long = 0L,
    /** Null where nothing can play it (no file). */
    onTogglePlay: (() -> Unit)? = null,
    /** A recording runs: ▶ is dimmed and says why (S1.7). */
    playDimmed: Boolean = false,
    onPlayDimmed: () -> Unit = {},
) {
    val sendLabel = stringResource(R.string.s_send_voice_message)
    val warning = voiceWarning()
    val whole = stringResource(R.string.s_voice_message_not_sent, formatDuration(entry.durationMs))
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(start = 12.dp, end = 12.dp, top = 6.dp),
    ) {
        NotSentChipLayout(
            modifier = Modifier
                .widthIn(max = 360.dp)
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(1.dp, lerp(MaterialTheme.colorScheme.outlineVariant, warning, 0.45f), RoundedCornerShape(14.dp))
                .padding(start = 10.dp, end = 2.dp, top = 2.dp, bottom = 2.dp)
                .semantics(mergeDescendants = false) { contentDescription = whole }
                .testTag("voice-not-sent-${entry.id}"),
            label = {
                Text(
                    text = stringResource(R.string.s_not_sent),
                    style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                    color = warning,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { hideFromAccessibility() },
                )
            },
            body = {
                VoiceChipBody(
                    durationMs = entry.durationMs,
                    waveform = entry.waveform,
                    playing = playing,
                    positionMs = positionMs,
                    onTogglePlay = onTogglePlay,
                    playDimmed = playDimmed,
                    onPlayDimmed = onPlayDimmed,
                    labelsWaveform = false,
                )
            },
        ) {
            TextButton(
                onClick = onSend,
                enabled = enabled && !sending,
                contentPadding = PaddingValues(horizontal = 8.dp),
                // The word on the button is "Send"; what it sends is said
                // to TalkBack in full.
                modifier = Modifier
                    .heightIn(min = 48.dp)
                    .semantics { contentDescription = sendLabel },
            ) {
                Text(stringResource(R.string.s_send), fontWeight = FontWeight.SemiBold, maxLines = 1)
            }
            IconButton(onClick = onDelete, enabled = enabled && !sending) {
                Icon(
                    Icons.Filled.Close,
                    contentDescription = stringResource(R.string.s_delete_recording),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.size(20.dp),
                )
            }
        }
        val reply = entry.replyTo
        if (reply != null && replyAuthorName != null) {
            Text(
                text = stringResource(R.string.s_replying_to_excerpt, replyAuthorName, reply.excerpt),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.primary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 2.dp),
            )
        }
        if (entry.caption.isNotBlank()) {
            Text(
                text = entry.caption,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 2.dp),
            )
        }
    }
}

/**
 * The not-sent chip's arrangement: "Not sent", the body (▶, waveform,
 * length) and the actions (Send, ✕) on one line, as the design draws it,
 * when they fit with at least [NOT_SENT_MIN_WAVE] of waveform; otherwise
 * "Not sent" moves to a line of its own above; and where even the body and
 * the actions do not fit side by side — large text on a narrow phone — the
 * actions go to a line of their own at the end. A plain Row measures the
 * fixed pieces first and gives the waveform what is left, which on a
 * 360-unit phone was nothing, with the length cut off.
 */
@Composable
private fun NotSentChipLayout(
    label: @Composable () -> Unit,
    body: @Composable () -> Unit,
    modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit,
) {
    Layout(
        contents = listOf(
            label,
            body,
            { Row(verticalAlignment = Alignment.CenterVertically) { actions() } },
        ),
        modifier = modifier,
    ) { (labelMeasurables, bodyMeasurables, actionMeasurables), constraints ->
        val labelPart = labelMeasurables.single()
        val bodyPart = bodyMeasurables.single()
        val actionPart = actionMeasurables.single()
        val gap = 6.dp.roundToPx()
        val labelWidth = labelPart.maxIntrinsicWidth(Constraints.Infinity)
        val actionsWidth = actionPart.maxIntrinsicWidth(Constraints.Infinity)
        val bodyNeeds = bodyPart.maxIntrinsicWidth(Constraints.Infinity) + NOT_SENT_MIN_WAVE.roundToPx()
        val oneLine = labelWidth + gap + bodyNeeds + gap + actionsWidth
        val width = if (constraints.hasBoundedWidth) constraints.maxWidth else oneLine
        val loose = Constraints(maxWidth = width)
        when {
            oneLine <= width -> {
                val labelPlaced = labelPart.measure(loose)
                val actionsPlaced = actionPart.measure(loose)
                val bodyWidth = (width - labelPlaced.width - actionsPlaced.width - 2 * gap).coerceAtLeast(0)
                val bodyPlaced = bodyPart.measure(Constraints.fixedWidth(bodyWidth))
                val height = maxOf(labelPlaced.height, bodyPlaced.height, actionsPlaced.height)
                    .coerceAtLeast(constraints.minHeight)
                layout(width, height) {
                    labelPlaced.placeRelative(0, (height - labelPlaced.height) / 2)
                    bodyPlaced.placeRelative(labelPlaced.width + gap, (height - bodyPlaced.height) / 2)
                    actionsPlaced.placeRelative(width - actionsPlaced.width, (height - actionsPlaced.height) / 2)
                }
            }
            bodyNeeds + gap + actionsWidth <= width -> {
                val labelTop = 4.dp.roundToPx()
                val labelPlaced = labelPart.measure(loose)
                val actionsPlaced = actionPart.measure(loose)
                val bodyWidth = (width - actionsPlaced.width - gap).coerceAtLeast(0)
                val bodyPlaced = bodyPart.measure(Constraints.fixedWidth(bodyWidth))
                val rowTop = labelTop + labelPlaced.height
                val rowHeight = maxOf(bodyPlaced.height, actionsPlaced.height)
                val height = (rowTop + rowHeight).coerceAtLeast(constraints.minHeight)
                layout(width, height) {
                    labelPlaced.placeRelative(0, labelTop)
                    bodyPlaced.placeRelative(0, rowTop + (rowHeight - bodyPlaced.height) / 2)
                    actionsPlaced.placeRelative(width - actionsPlaced.width, rowTop + (rowHeight - actionsPlaced.height) / 2)
                }
            }
            else -> {
                val labelTop = 4.dp.roundToPx()
                val labelPlaced = labelPart.measure(loose)
                val bodyPlaced = bodyPart.measure(Constraints.fixedWidth(width))
                val actionsPlaced = actionPart.measure(loose)
                val bodyTop = labelTop + labelPlaced.height
                val actionsTop = bodyTop + bodyPlaced.height
                val height = (actionsTop + actionsPlaced.height).coerceAtLeast(constraints.minHeight)
                layout(width, height) {
                    labelPlaced.placeRelative(0, labelTop)
                    bodyPlaced.placeRelative(0, bodyTop)
                    actionsPlaced.placeRelative(width - actionsPlaced.width, actionsTop)
                }
            }
        }
    }
}

/** The least waveform the not-sent chip keeps on its line before it rearranges. */
private val NOT_SENT_MIN_WAVE = 48.dp

/**
 * The middle of a voice chip — the review chip's and the not-sent chip's
 * (the approved design): the 30-unit accent ▶, the note's own waveform with
 * the played bars in the accent, and its length — "0:12 / 0:42" while it
 * plays (S2.7) — in tabular digits.
 */
@Composable
private fun VoiceChipBody(
    durationMs: Long,
    waveform: String?,
    playing: Boolean,
    positionMs: Long,
    onTogglePlay: (() -> Unit)?,
    playDimmed: Boolean,
    onPlayDimmed: () -> Unit,
    modifier: Modifier = Modifier,
    /**
     * Whether the waveform says "Voice message, 0:42" to TalkBack. False
     * where the chip around it already says so in full (the not-sent chip's
     * "Voice message not sent · 0:42"), so the length is not heard twice.
     */
    labelsWaveform: Boolean = true,
) {
    val levels = remember(waveform) { Waveform.levelsOrPlaceholder(waveform) }
    val label = stringResource(R.string.s_voice_message_a11y, formatDuration(durationMs))
    val reason = stringResource(R.string.s_play_after_recording)
    Row(
        modifier = modifier,
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        if (onTogglePlay != null) {
            VoicePlayDisc(
                playing = playing,
                onClick = if (playDimmed) onPlayDimmed else onTogglePlay,
                disc = VoiceDrawing.CHIP_DISC,
                dimmed = playDimmed,
                dimmedReason = reason,
            )
        }
        WaveformBars(
            levels = levels,
            played = { bars -> if (playing || positionMs > 0L) Waveform.playedBars(positionMs, durationMs, bars) else 0 },
            active = MaterialTheme.colorScheme.primary,
            inactive = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.28f),
            decorative = !labelsWaveform,
            modifier = Modifier
                .weight(1f)
                .height(VoiceDrawing.CHIP_WAVE_HEIGHT)
                .then(if (labelsWaveform) Modifier.semantics { contentDescription = label } else Modifier)
                .testTag("voice-chip-wave"),
        )
        Text(
            text = if (playing) "${formatDuration(positionMs)} / ${formatDuration(durationMs)}" else formatDuration(durationMs),
            style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            modifier = Modifier.testTag("voice-chip-time"),
        )
    }
}

/** `0:07` — what a counter counts up in, and what a bubble shows. */
private fun formatDuration(ms: Long): String {
    val whole = (ms / 1000).coerceAtLeast(0)
    return "%d:%02d".format(whole / 60, whole % 60)
}

/**
 * Everything staged, as a horizontally scrolling row of chips — each with
 * its OWN remove, since dropping the third photo of five must not touch
 * the other four. The one-line hint below is shared by the whole set.
 */
@Composable
private fun StagedAttachmentRow(
    staged: List<MediaPrep.Prepared>,
    onDiscard: (Int) -> Unit,
) {
    Column(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState())
                .padding(horizontal = 12.dp)
                .padding(top = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            staged.forEachIndexed { index, item ->
                if (item.voiceNote) {
                    // Review (S2.7): ▶ plays the LOCAL file before anything leaves.
                    key(item.file) {
                        val player = rememberNotePlayer(item.file)
                        val gate = LocalRecordingGate.current
                        StagedAttachmentChip(
                            staged = item,
                            onDiscard = { onDiscard(index) },
                            playing = player.playing,
                            positionMs = player.positionMs,
                            onTogglePlay = player::toggle,
                            playDimmed = gate.recording,
                            onPlayDimmed = gate.explain,
                        )
                    }
                } else {
                    StagedAttachmentChip(staged = item, onDiscard = { onDiscard(index) })
                }
            }
        }
        Text(
            text = stringResource(R.string.s_add_a_message_or_send_it_on_its_own),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 2.dp),
        )
    }
}

/**
 * One staged item. A voice note in review is "[▶] Voice message · 0:42 [✕]"
 * and, while it plays, "[❚❚] 0:12 / 0:42" (#79, S2.7); its ✕ is "Delete
 * recording", and asks first at ten seconds or more.
 */
@Composable
internal fun StagedAttachmentChip(
    staged: MediaPrep.Prepared,
    onDiscard: () -> Unit,
    playing: Boolean = false,
    positionMs: Long = 0L,
    /** A voice note's ▶; null for everything else. */
    onTogglePlay: (() -> Unit)? = null,
    /** A recording runs: ▶ is dimmed and says why (S1.7). */
    playDimmed: Boolean = false,
    onPlayDimmed: () -> Unit = {},
) {
    if (staged.voiceNote) {
        StagedVoiceNoteChip(staged, onDiscard, playing, positionMs, onTogglePlay, playDimmed, onPlayDimmed)
        return
    }
    val bitmap = remember(staged) {
        staged.previewJpeg?.let { bytes ->
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)?.asImageBitmap()
        }
    }
    Row(
        modifier = Modifier.widthIn(max = 220.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(
            modifier = Modifier
                .size(44.dp)
                .clip(RoundedCornerShape(8.dp))
                .background(MaterialTheme.colorScheme.surfaceContainerHighest),
            contentAlignment = Alignment.Center,
        ) {
            if (bitmap != null) {
                Image(
                    bitmap = bitmap,
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.matchParentSize(),
                )
            } else {
                Icon(
                    Icons.AutoMirrored.Filled.InsertDriveFile,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            // An animation is a picture that moves (#96): no play glyph on it,
            // here or in the bubble — the chip's words say "GIF".
            if (staged.kind == AttachmentDto.KIND_VIDEO && !staged.animation) {
                // The same 45%-black circle the bubble thumbnails and grid
                // cells put behind their play glyph (Attachments.kt) — a
                // bare white glyph disappears on a bright first frame.
                Box(
                    modifier = Modifier
                        .size(24.dp)
                        .clip(CircleShape)
                        .background(Color.Black.copy(alpha = 0.45f)),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        Icons.Filled.PlayArrow,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = Color.White,
                    )
                }
            }
        }
        Text(
            text = staged.name?.takeIf { it.isNotBlank() }
                ?: if (staged.voiceNote) {
                    // A voice note carries no name (#79): its identity is
                    // its length.
                    stringResource(
                        R.string.s_voice_message_with_length,
                        formatDuration(staged.durationMs?.toLong() ?: 0L),
                    )
                } else {
                    stringResource(
                        when {
                            staged.animation -> R.string.s_gif
                            staged.kind == AttachmentDto.KIND_VIDEO -> R.string.s_video
                            else -> R.string.s_photo
                        },
                    )
                },
            style = MaterialTheme.typography.labelLarge,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
        IconButton(onClick = onDiscard) {
            Icon(
                Icons.Filled.Close,
                contentDescription = stringResource(R.string.s_remove_attachment),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/** The staged chip's voice-note face (S2.7, the approved design): ▶, its waveform, its length, ✕. */
@Composable
private fun StagedVoiceNoteChip(
    staged: MediaPrep.Prepared,
    onDiscard: () -> Unit,
    playing: Boolean,
    positionMs: Long,
    onTogglePlay: (() -> Unit)?,
    playDimmed: Boolean,
    onPlayDimmed: () -> Unit,
) {
    val lengthMs = staged.durationMs?.toLong() ?: 0L
    Row(
        modifier = Modifier
            .width(300.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(MaterialTheme.colorScheme.surface)
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(14.dp))
            .padding(start = 2.dp, end = 0.dp)
            .testTag("voice-review-chip"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        VoiceChipBody(
            durationMs = lengthMs,
            waveform = staged.waveform,
            playing = playing,
            positionMs = positionMs,
            onTogglePlay = onTogglePlay,
            playDimmed = playDimmed,
            onPlayDimmed = onPlayDimmed,
            modifier = Modifier.weight(1f),
        )
        IconButton(onClick = onDiscard) {
            Icon(
                Icons.Filled.Close,
                contentDescription = stringResource(R.string.s_delete_recording),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

/**
 * ▶ / ❚❚ for a voice note that has not been sent. While a recording runs it
 * is dimmed — not disabled: it says "You can play this after recording."
 * when pressed, and TalkBack hears that as its state (S1.7, S6).
 */
@Composable
internal fun NotePlayButton(
    playing: Boolean,
    dimmed: Boolean,
    onToggle: () -> Unit,
    onDimmed: () -> Unit,
) {
    val reason = stringResource(R.string.s_play_after_recording)
    IconButton(
        onClick = if (dimmed) onDimmed else onToggle,
        modifier = Modifier.semantics { if (dimmed) stateDescription = reason },
    ) {
        Icon(
            imageVector = if (playing) Icons.Filled.Pause else Icons.Filled.PlayArrow,
            contentDescription = stringResource(if (playing) R.string.s_pause else R.string.s_play),
            tint = MaterialTheme.colorScheme.primary.copy(alpha = if (dimmed) 0.38f else 1f),
        )
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun InputBar(
    state: TextFieldState,
    onSend: () -> Unit,
    replyDraft: ReplyToDto?,
    replyAuthorName: String,
    onCancelReply: () -> Unit,
    /**
     * The roster offered while a member is being named (docs/protocol.md,
     * "Mentioning a member") — the assistant first, in the family chat (#106).
     */
    mentionCandidates: List<MemberMention.Suggestion> = emptyList(),
    onPickMention: (MemberMention.Suggestion) -> Unit = {},
    focusRequester: FocusRequester,
    isEditing: Boolean,
    onCancelEdit: () -> Unit,
    mediaState: ChatViewModel.MediaSendState,
    staged: List<MediaPrep.Prepared>,
    onPickMedia: () -> Unit,
    onPickFile: () -> Unit,
    /** The attach menu's Paste: whatever is on the clipboard, right now. */
    onPasteFromClipboard: () -> Unit,
    /**
     * A clipboard arriving through the field's own paste (or Ctrl+V, or a
     * drop, or a keyboard that inserts pictures). The verdict that comes
     * back is what tells this field how much of it is left to paste.
     */
    onPasteContent: (TransferableContent) -> ChatViewModel.PasteResult,
    /** A paste or a drop was cut short for being longer than a body may be. */
    onPasteTruncated: () -> Unit,
    onTakePhoto: () -> Unit,
    onTakeVideo: () -> Unit,
    onRecordAudio: () -> Unit,
    /**
     * Whether "Record voice message" may start one now: not during a call,
     * and not while a voice message that was not sent waits (#79, S1.5).
     */
    recordAudioEnabled: Boolean = true,
    /** "Record voice message" is offered at all — never in the assistant's chat (S1.5). */
    showsRecordVoice: Boolean = true,
    /**
     * This is the member's own `ai` chat: the attach menu takes images only
     * there, and has no recording group (#78).
     */
    assistantChat: Boolean = false,
    /**
     * The device has a camera to hand off to (FEATURE_CAMERA_ANY): without
     * one the attach menu has no "Camera" (#78).
     */
    hasCamera: Boolean = false,
    /**
     * Everything the video entries are decided from (#79, S1.2, S1.4) but the
     * draft, which is read here per keystroke; null offers none — a thread,
     * a test, a build that does not record video.
     */
    videoEntries: ComposerSlot.DoorInputs? = null,
    /**
     * Open the video recorder (S3.1) — the video button, the paperclip's
     * "Record video message", the microphone's menu and its TalkBack action.
     * Dimmed ways in come here too, and are told why (S1.3).
     */
    onRecordVideo: () -> Unit = {},
    /**
     * What the trailing slot is (S1.3) — all but the draft, which is read
     * here, where the field is: the slot is decided per keystroke.
     */
    slotInputs: ComposerSlot.SlotInputs? = null,
    /** The slot's voice recording as the shared reducer has it (#79, S2). */
    hold: RecordGesture.HoldState = RecordGesture.HoldState(),
    /** The level meter's lit bars and the row's line (S2.9). */
    voiceLevel: Int = 0,
    /** The live waveform's levels, oldest first (#79, the approved design). */
    voiceLevels: List<Int> = emptyList(),
    voiceLine: ChatViewModel.VoiceLine? = null,
    /** What the composer's polite live region says next (S6). */
    announcement: ChatViewModel.VoiceAnnouncement? = null,
    /** Where focus goes when a recording starts (S2.4). */
    slotFocus: FocusRequester = remember { FocusRequester() },
    /**
     * The slot activated — the microphone, the Send arrow or the Stop square —
     * by a completed tap however long it was held, a click, Enter or TalkBack.
     */
    onActivateSlot: () -> Unit = {},
    /** The slot's row-4 Save or row-5 Send, behind the activation guard. */
    onSendFromSlot: () -> Unit = onSend,
    /**
     * Asked as any press goes DOWN on the slot: whether it goes down inside
     * the activation guard, and is then ignored whole (S1.1).
     */
    onSlotPressIgnored: (ComposerSlot.Slot) -> Boolean = { false },
    /** The recording row's Delete, and TalkBack's "Delete recording". */
    onDeleteRecording: () -> Unit = {},
    /** Any other composer action, which lifts the slot's activation guard (S1.1). */
    onOtherAction: () -> Unit = {},
    /** Where a not-sent message's bytes are, for its ▶ (S2.8). */
    notSentFile: (ParkedRecording) -> File? = { null },
    /** The strip's Open Settings, after the microphone was refused for good (S2.2). */
    onOpenSettings: () -> Unit = {},
    /** This chat's voice messages that were not sent (#79, S2.8). */
    notSent: List<ParkedRecording> = emptyList(),
    /** Those whose send is under way: their Send does nothing until it lands. */
    notSentInFlight: Set<String> = emptySet(),
    /** Who wrote the message a not-sent one answers, by sender id. */
    notSentReplyAuthor: (Long) -> String = { "" },
    onSendNotSent: (String) -> Unit = {},
    onDeleteNotSent: (String) -> Unit = {},
    /**
     * Offer to start a poll. The FAMILY CHAT only — a poll is a family
     * deciding something together, and anywhere else the server answers
     * `invalid_poll` (docs/protocol.md, "Polls").
     */
    showsPoll: Boolean,
    onStartPoll: () -> Unit,
    /**
     * Offer the sticker panel. Only on a server that HAS packs — the
     * absence of `max_pack_items` on `GET /families/mine` is the whole
     * capability check, so there is no button that leads to a 404
     * (docs/protocol.md, "Sticker pack").
     */
    showsStickers: Boolean = false,
    onOpenStickers: () -> Unit = {},
    recordingMs: Long?,
    onStopRecording: () -> Unit,
    onDiscardStaged: (Int) -> Unit,
    onDismissMediaError: () -> Unit,
    /** Share where this device is, once. */
    onShareLocation: () -> Unit,
    /**
     * Offer the `@ai` mention — since #106 the paperclip's "Ask the
     * assistant", which appends `@ai ` as the row's button used to (the
     * `@` strip offers it too, through [mentionCandidates]). Only in the
     * family chat, and only on a server that has an assistant AND names
     * its processor ([AssistantConsent.offersMention]; docs/protocol.md,
     * "Mentioning the assistant in the family chat").
     */
    showsAssistantMention: Boolean,
    /**
     * Offer to show the assistant a photograph. The member's OWN `ai`
     * chat only, and only when BOTH locks are open — this server has a
     * deployment that can see, and the family's owner has turned
     * `ai_vision` on (docs/protocol.md, "Pictures"). False is the common
     * case and means no such item exists at all. The family chat gets no
     * item of its own: since #56 a photo on an `@ai` message, or on the
     * message it replies to, travels under the same two locks through the
     * ordinary "Photo or video" door and the reply affordance already
     * here (docs/protocol.md, "Showing the assistant a picture from the
     * family chat").
     */
    showsAssistantPicture: Boolean,
    onShowAssistantPicture: () -> Unit,
    /**
     * Offer the "Ask for a picture" button (`/draw`). The assistant chat
     * only (#78), and only where this server can MAKE a picture: on one
     * that cannot, `/draw` is just text answered in words, so the
     * affordance would promise something that will not happen.
     */
    showsDraw: Boolean,
    onAskForPicture: () -> Unit,
    /**
     * What must be said, right now, about the pictures staged in an `ai`
     * chat — including what will be left out. Null when there is nothing
     * to say, which is every chat that is not the assistant's and every
     * message with no photograph on it.
     */
    pictureNotice: AiPictureNotice?,
    /**
     * The FAMILY chat's counterpart (#56): what must be said when an `@ai`
     * draft is about to carry a photo — staged on it, or on the message
     * it replies to. Null everywhere else and whenever nothing will go —
     * except under the owner's `ai_history_photos`, when a bare `@ai`
     * draft may carry the chat's recent photos and the strip says so.
     */
    mentionPictureNotice: MentionPictureNotice?,
    /**
     * A picture request is being typed where this client offers `/draw`:
     * say that real names and brands are often refused, while the member
     * can still describe it another way ([PictureDescriptionHint]).
     */
    showsPictureDescriptionHint: Boolean,
    /**
     * WHO would receive what is typed, verbatim as the operator named
     * them. Null on a server that named nobody (docs/protocol.md,
     * "Consenting to the assistant").
     */
    assistantProcessor: String?,
    /**
     * This draft would go to the model and nobody has agreed to that yet:
     * the strip says where it would go, with the door to the screen that
     * asks on it.
     */
    assistantConsentNeeded: Boolean,
    /**
     * This draft would reach an assistant the server refuses to name, so
     * it goes nowhere at all — there is no honest way to ask.
     */
    assistantIsUnnamed: Boolean,
    /** Opens the consent screen, which is what Send does here too. */
    onReviewAssistantConsent: () -> Unit,
) {
    // S1.2's **round available** in a family or a direct chat: the paperclip's
    // and the microphone menu's "Record video message", and TalkBack's action
    // on the microphone (S1.5, S1.6). The paperclip's is disabled while busy,
    // mid-edit and during a call; the others say why.
    val videoRoundAvailable = videoEntries?.let { it.roundAvailable && it.familyOrDirectChat } == true
    val recordVideoEnabled = videoEntries?.slot?.let { !it.busy && !it.editing && !it.call } == true
    ComposerSurface {
        Column(modifier = Modifier.fillMaxWidth()) {
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            // The bar spans the window; what is IN it is held to the
            // conversation's column (#106, ConversationColumn), centred the
            // same way, so the attach button and Send sit over the bubbles
            // they act on rather than at the window's far edges — and the
            // composer is exactly as wide as the messages above it, where
            // #44's 560dp cap squeezed it to a phone's width under a
            // pane-wide bar.
            Column(modifier = Modifier.conversationComposerColumn()) {
            // What stacks above the row, in one order on every client (#106,
            // docs/composer-and-wide-layout-2026-10-20.md, 2.4), top to bottom
            // and nearest the field being what is being written: the notices,
            // the voice messages not sent, the reply or edit banner, the staged
            // attachments, the mention suggestions, then the row — with the
            // busy/failure line directly above the row. The mentions used to
            // sit on top, far from the `@` that raised them, and the notices
            // below the banner.
            //
            // The consent first of the notices: nothing goes to the model until this
            // member has said so, and the strip appears as the draft
            // becomes one that would travel — in the assistant's own chat
            // from the first character, in the family chat the moment
            // `@ai` is typed (docs/protocol.md, "Consenting to the
            // assistant").
            if (assistantConsentNeeded && assistantProcessor != null) {
                AssistantConsentStrip(
                    processor = assistantProcessor,
                    onReview = onReviewAssistantConsent,
                )
            } else if (assistantIsUnnamed) {
                // Nothing to agree TO on such a server, so there is no
                // screen to raise — only this, and a send that does not
                // happen.
                AssistantConsentStrip(processor = null, onReview = null)
            }
            if (pictureNotice != null) {
                AssistantPictureStrip(notice = pictureNotice)
            }
            // Never both: the one above is the assistant's own chat, this
            // one the family chat.
            if (mentionPictureNotice != null) {
                MentionPictureStrip(notice = mentionPictureNotice)
            }
            // A picture request being typed: the words are still the
            // member's to change, which is the moment to say what the
            // provider's filter tends to refuse (docs/protocol.md,
            // "Pictures").
            if (showsPictureDescriptionHint) {
                PictureDescriptionHintText(
                    modifier = Modifier.padding(horizontal = 12.dp, vertical = 4.dp),
                )
            }
            // Each in its own row, never carried by the composer's Send: a
            // recording nobody finished deciding about cannot ride out with
            // the next text, and its caption never leaves without it (S2.8).
            notSent.forEach { entry ->
                key(entry.id) {
                    // Its ▶ plays the waiting file itself (S2.8).
                    val player = notSentFile(entry)?.let { rememberNotePlayer(it) }
                    val gate = LocalRecordingGate.current
                    NotSentVoiceMessageRow(
                        entry = entry,
                        replyAuthorName = entry.replyTo?.let { notSentReplyAuthor(it.senderId) },
                        // An edit has borrowed the composer, and a ✕ gives the
                        // caption back to it; and while another attachment is
                        // being prepared or sent, the strip is that one's.
                        enabled = !isEditing && !mediaState.isBusy,
                        sending = entry.id in notSentInFlight,
                        onSend = { onSendNotSent(entry.id) },
                        onDelete = { onDeleteNotSent(entry.id) },
                        playing = player?.playing == true,
                        positionMs = player?.positionMs ?: 0L,
                        onTogglePlay = player?.let { it::toggle },
                        playDimmed = gate.recording,
                        onPlayDimmed = gate.explain,
                    )
                }
            }
            if (replyDraft != null) {
                ReplyBanner(
                    authorName = replyAuthorName,
                    excerpt = replyDraft.excerpt,
                    onCancel = onCancelReply,
                )
            }
            if (isEditing) {
                EditBanner(onCancel = onCancelEdit)
            }
            if (staged.isNotEmpty()) {
                StagedAttachmentRow(staged = staged, onDiscard = onDiscardStaged)
            }
            if (mentionCandidates.isNotEmpty()) {
                MentionSuggestionsRow(candidates = mentionCandidates, onPick = onPickMention)
            }
            // "Sending…" or what went wrong, against the row it is about (2.4).
            if (mediaState != ChatViewModel.MediaSendState.Idle) {
                MediaStrip(state = mediaState, onDismiss = onDismissMediaError, onOpenSettings = onOpenSettings)
            }
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 8.dp, vertical = 6.dp),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // The state-based field, on purpose: it edits the
                // TextFieldState buffer synchronously (the IME talks to
                // that same buffer), so the ViewModel's clear-on-send
                // cannot race a late IME event resurrecting the sent
                // text — the failure mode of value/onValueChange over
                // an async flow.
                // Editing borrows the composer to rewrite an existing
                // message, which has no second attachment to add.
                // One "attach" intent with two sources — the composer is
                // too narrow for two buttons beside the field.
                //
                // THE ROW (#106, docs/composer-and-wide-layout-2026-10-20.md,
                // 2.1): the paperclip ALONE before the field, the stickers
                // (and the assistant chat's paintbrush, and the empty
                // field's video button) INSIDE it at its trailing edge, the
                // slot after it. Three buttons used to stand before the
                // field and left it 120dp on a 412dp phone, 35dp in a
                // 600dp split pane; `@ai` moved into the paperclip's menu
                // and the `@` strip, and nothing in the row moves under the
                // thumb when the first character is typed.
                //
                // While a voice message is recorded, its row takes the field's
                // place AND the buttons' (S2.4).
                val handsFree = hold.phase as? RecordGesture.Phase.HandsFree
                val recordingRow = handsFree != null
                if (!recordingRow) {
                    var attachMenuOpen by remember { mutableStateOf(false) }
                    // "Camera" swaps the menu's content for its two choices
                    // in place (#78); closing the menu, however it closes,
                    // brings the next opening back to the top level.
                    var cameraPage by remember { mutableStateOf(false) }
                    val closeAttachMenu = {
                        attachMenuOpen = false
                        cameraPage = false
                    }
                    Box {
                        IconButton(
                            onClick = {
                                // The person's own action: it lifts the guard (S1.1).
                                onOtherAction()
                                cameraPage = false
                                attachMenuOpen = true
                            },
                            // isBusy, not "is Idle": a FAILED notice is a
                            // sentence waiting to be dismissed, and it used to
                            // grey this button out — so an error from one paste
                            // blocked the next one until something cleared it.
                            // Greyed at the cap too: a message carries at most
                            // ten attachments, and offering an add that can
                            // only be refused is worse than a disabled button.
                            enabled = !isEditing && !mediaState.isBusy &&
                                staged.size < AttachmentDto.MAX_PER_MESSAGE,
                            // A 48dp target, as every control of the row (#106).
                            modifier = Modifier.size(ComposerSlot.MIN_TARGET_ANDROID_DP.dp),
                        ) {
                            Icon(
                                imageVector = Icons.Filled.AttachFile,
                                contentDescription = stringResource(R.string.s_attach_a_photo_video_or_file),
                            )
                        }
                        DropdownMenu(
                            expanded = attachMenuOpen,
                            onDismissRequest = closeAttachMenu,
                        ) {
                            // One menu on every client, in the same order and
                            // the same three groups (#78,
                            // docs/attachment-menu-2026-10-07.md); AttachMenu
                            // decides which items exist, this decides how each
                            // looks and whether it is enabled right now.
                            val takePhotoItem: @Composable () -> Unit = {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.s_take_photo)) },
                                    leadingIcon = {
                                        Icon(Icons.Filled.PhotoCamera, contentDescription = null)
                                    },
                                    onClick = {
                                        closeAttachMenu()
                                        onTakePhoto()
                                    },
                                )
                            }
                            if (cameraPage) {
                                // The way back, headed with where it is: the
                                // arrow says "Back", the words say "Camera".
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.s_camera)) },
                                    leadingIcon = {
                                        Icon(
                                            Icons.AutoMirrored.Filled.ArrowBack,
                                            contentDescription = stringResource(R.string.s_back),
                                        )
                                    },
                                    onClick = { cameraPage = false },
                                )
                                HorizontalDivider()
                                takePhotoItem()
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.s_take_video)) },
                                    leadingIcon = {
                                        Icon(Icons.Filled.Videocam, contentDescription = null)
                                    },
                                    onClick = {
                                        closeAttachMenu()
                                        onTakeVideo()
                                    },
                                )
                            } else {
                                val groups = AttachMenu.groups(
                                    assistantChat = assistantChat,
                                    assistantPictures = showsAssistantPicture,
                                    hasCamera = hasCamera,
                                    recordVoice = showsRecordVoice,
                                    recordVideo = videoRoundAvailable,
                                    poll = showsPoll,
                                    askAssistant = showsAssistantMention,
                                )
                                groups.forEachIndexed { index, group ->
                                    if (index > 0) HorizontalDivider()
                                    group.forEach { item ->
                                        when (item) {
                                            AttachMenu.Item.PHOTO_OR_VIDEO -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_photo_or_video)) },
                                                leadingIcon = { Icon(Icons.Filled.Image, contentDescription = null) },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onPickMedia()
                                                },
                                            )
                                            // In place of "Photo or video", and worded
                                            // as what it DOES rather than what it
                                            // attaches: this is the one item in this
                                            // menu that sends pixels off this server,
                                            // and the protocol asks a client to say so
                                            // where the choice is made rather than only
                                            // on a settings screen somebody read once.
                                            AttachMenu.Item.SHOW_ASSISTANT_PICTURE -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_show_the_assistant_a_picture)) },
                                                leadingIcon = {
                                                    Icon(Icons.Filled.AutoAwesome, contentDescription = null)
                                                },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onShowAssistantPicture()
                                                },
                                            )
                                            AttachMenu.Item.CAMERA -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_camera)) },
                                                leadingIcon = {
                                                    Icon(Icons.Filled.PhotoCamera, contentDescription = null)
                                                },
                                                trailingIcon = {
                                                    Icon(
                                                        Icons.AutoMirrored.Filled.KeyboardArrowRight,
                                                        contentDescription = null,
                                                    )
                                                },
                                                onClick = { cameraPage = true },
                                            )
                                            // The assistant chat's camera: images only
                                            // there, so a photo straight away rather
                                            // than a page of one choice.
                                            AttachMenu.Item.TAKE_PHOTO -> takePhotoItem()
                                            AttachMenu.Item.TAKE_VIDEO -> Unit
                                            AttachMenu.Item.FILE -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_file)) },
                                                leadingIcon = {
                                                    Icon(Icons.AutoMirrored.Filled.InsertDriveFile, contentDescription = null)
                                                },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onPickFile()
                                                },
                                            )
                                            // Inside the menu on purpose: it inherits the
                                            // button's guard (no attaching mid-edit or mid-
                                            // upload) for free, and it is the door that works
                                            // when the text field has no focus at all.
                                            AttachMenu.Item.PASTE -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_paste)) },
                                                leadingIcon = {
                                                    Icon(Icons.Filled.ContentPaste, contentDescription = null)
                                                },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onPasteFromClipboard()
                                                },
                                            )
                                            // "Record voice message" (S1.5): with words typed or
                                            // items staged it records BESIDE them — the slot is
                                            // then Stop, and the note is staged with them.
                                            AttachMenu.Item.RECORD_VOICE -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_record_voice_message)) },
                                                leadingIcon = { Icon(Icons.Filled.Mic, contentDescription = null) },
                                                enabled = recordAudioEnabled,
                                                onClick = {
                                                    closeAttachMenu()
                                                    onRecordAudio()
                                                },
                                            )
                                            // "Record video message", right below (S1.5): it
                                            // works with words typed or items staged — a
                                            // video message always travels alone, and they
                                            // stay in the composer. Disabled while busy,
                                            // mid-edit and during a call.
                                            AttachMenu.Item.RECORD_VIDEO -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_record_video_message)) },
                                                leadingIcon = {
                                                    Icon(Icons.Outlined.VideoCameraFront, contentDescription = null)
                                                },
                                                enabled = recordVideoEnabled,
                                                onClick = {
                                                    closeAttachMenu()
                                                    onRecordVideo()
                                                },
                                            )
                                            // "Ask the assistant" (#106): what the row's
                                            // sparkle button did, in words, where people
                                            // look for words — `@ai ` at the end of the
                                            // draft, and the field focused to write the
                                            // question.
                                            AttachMenu.Item.ASK_ASSISTANT -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_ask_the_assistant)) },
                                                leadingIcon = {
                                                    Icon(Icons.Filled.AutoAwesome, contentDescription = null)
                                                },
                                                onClick = {
                                                    closeAttachMenu()
                                                    AssistantMention.appendedToken(state.text.toString())?.let { token ->
                                                        state.edit { append(token) }
                                                    }
                                                    val _ = runCatching { focusRequester.requestFocus() }
                                                },
                                            )
                                            AttachMenu.Item.LOCATION -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_share_your_location)) },
                                                leadingIcon = { Icon(Icons.Filled.Place, contentDescription = null) },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onShareLocation()
                                                },
                                            )
                                            // A poll is one more thing a message can
                                            // carry, and it inherits the paperclip's
                                            // guard (nothing attaches mid-edit or
                                            // mid-upload) for free.
                                            AttachMenu.Item.POLL -> DropdownMenuItem(
                                                text = { Text(stringResource(R.string.s_poll)) },
                                                leadingIcon = {
                                                    Icon(Icons.Filled.Poll, contentDescription = null)
                                                },
                                                onClick = {
                                                    closeAttachMenu()
                                                    onStartPoll()
                                                },
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                // The field's OWN paste — the long-press menu, Ctrl+V from
                // a hardware keyboard, a keyboard that inserts pictures,
                // and a drop onto the composer, which all arrive here.
                //
                // No policy lives in this door any more. It used to decide
                // for itself whether attaching was possible (a stricter
                // test than the ViewModel's, so a paste was refused merely
                // because an unrelated error notice was showing) and to
                // pick the item out of the clip itself. Both are the RULE's
                // business now: this only turns the verdict into what
                // Compose wants back — what is LEFT for the field to paste.
                //
                // Through an updated state, so the listener survives a
                // recomposition that only produced a new lambda instance.
                val pasteHandler by rememberUpdatedState(onPasteContent)
                val pasteReceiver = remember {
                    ReceiveContentListener { transferable ->
                        when (pasteHandler(transferable)) {
                            // Staged, or refused because the composer is
                            // busy: either way nothing of this clip belongs
                            // in the field. Consumed whole rather than left
                            // behind — an unconsumed media Uri is dropped
                            // silently by the field's own paste, which is a
                            // gesture that visibly does nothing at all.
                            ChatViewModel.PasteResult.STAGING,
                            ChatViewModel.PasteResult.BUSY,
                            -> null
                            // Words, and anything the rule could not place:
                            // handed back untouched so the field inserts
                            // them where the CARET is. The length cap is
                            // the transformation below, since that
                            // insertion happens inside the field.
                            else -> transferable
                        }
                    }
                }
                // Told once per cut-short paste; typing into a full field
                // stops in silence. See BodyLengthLimit.
                val truncated by rememberUpdatedState(onPasteTruncated)
                val bodyLimit = remember { BodyLengthLimit { truncated() } }
                // Emoji as you type (#101) runs first, so the length limit
                // has the last word on what the field holds.
                val proseInput = remember(bodyLimit) { EmojiTypingInput().then(bodyLimit) }
                // The row a voice recording takes the field's place with
                // (S2.4). The field stays composed UNDER it — invisible,
                // hidden from TalkBack — so words typed before a recording
                // beside them are kept.
                val covered = recordingRow
                // The rows cross-fade in and out over the field in 150 ms (the
                // approved design); without animations they simply are there.
                val fadeSteady = animationsRemoved()
                val fieldAlpha by animateFloatAsState(
                    targetValue = if (covered) 0f else 1f,
                    animationSpec = if (fadeSteady) snap() else tween(ComposerSlot.SLOT_CROSSFADE_MS.toInt()),
                    label = "fieldUnderTheRow",
                )
                // The video button inside the empty field (#79, S1.4): decided
                // per keystroke by the shared rule — gone the moment a
                // character is typed, dimmed in rows 7 and 8.
                val videoDoor = videoEntries
                    ?.let { ComposerSlot.videoDoor(it.copy(slot = it.slot.copy(draftBlank = state.text.isBlank()))) }
                    ?: ComposerSlot.Door.Hidden
                // What sits inside the field, at its trailing edge (#106): the
                // stickers always — empty or typing, so nothing moves under
                // the thumb; the assistant chat's paintbrush beside them; and
                // the empty field's video button. None of them while a
                // recording row covers the field: they are the field's.
                val showsVideoDoor = videoDoor != ComposerSlot.Door.Hidden && !covered
                val fieldStickers = showsStickers && !covered
                val fieldDraw = showsDraw && !covered
                val hasTrailing = showsVideoDoor || fieldStickers || fieldDraw
                Box(modifier = Modifier.weight(1f)) {
                    ComposerPill(
                        modifier = Modifier.fillMaxWidth().alpha(fieldAlpha),
                        trailing = {
                            if (fieldStickers) {
                                StickerFieldButton(
                                    // An edit borrows the composer to rewrite one
                                    // message; a sticker is a new one.
                                    enabled = !isEditing,
                                    onClick = {
                                        onOtherAction()
                                        onOpenStickers()
                                    },
                                )
                            }
                            if (fieldDraw) {
                                // The assistant chat's "Ask for a picture" stays a
                                // button (#78, the owner's choice; #106 kept it),
                                // inside the field beside the stickers: that chat
                                // has no microphone and no video button, so there
                                // is room. It attaches nothing — it rewrites the
                                // draft into a request, because the token has to
                                // be FIRST.
                                FieldIconButton(
                                    // An edit borrows the composer to rewrite one
                                    // message, which calls no model.
                                    enabled = !isEditing,
                                    onClick = {
                                        onOtherAction()
                                        onAskForPicture()
                                        focusRequester.requestFocus()
                                    },
                                ) {
                                    Icon(
                                        imageVector = Icons.Filled.Brush,
                                        contentDescription = stringResource(R.string.s_ask_for_a_picture),
                                    )
                                }
                            }
                            if (showsVideoDoor) {
                                VideoDoorButton(door = videoDoor, onOpen = onRecordVideo)
                            }
                        },
                    ) {
                    TextField(
                        state = state,
                        inputTransformation = proseInput,
                        // Sentence capitals (#97): the keyboard capitalises
                        // only a field that asks. Edit reuses this field.
                        keyboardOptions = ProseKeyboard.Sentences,
                        // heightIn beats the field's 56.dp defaultMinSize, which
                        // only applies when the incoming min constraint is zero.
                        modifier = Modifier
                            .weight(1f)
                            .heightIn(min = ComposerPillMinHeight)
                            .semantics { if (covered) hideFromAccessibility() }
                            // Hands-free, focus is the slot's: Tab walks Delete,
                            // Stop and the slot, never the hidden field (S2.4).
                            .focusProperties { canFocus = handsFree == null }
                            .focusRequester(focusRequester)
                            .contentReceiver(pasteReceiver)
                            // A hardware keyboard (#106, 2.3): Enter sends and
                            // Shift+Enter breaks the line, as on the Mac, the
                            // web and Windows; Ctrl/Cmd+Enter keeps sending.
                            // The on-screen keyboard's Enter is still a line
                            // break — ComposerKeys tells the two apart by the
                            // event, never by the window. Send never records
                            // (S1.3): Enter in an empty field does nothing.
                            .onPreviewKeyEvent { event ->
                                when (event.composerAction()) {
                                    ComposerKeys.Action.SEND -> {
                                        onSend()
                                        true
                                    }
                                    ComposerKeys.Action.NEWLINE, ComposerKeys.Action.PASS -> false
                                }
                            },
                        contentPadding = composerFieldPadding(hasTrailing),
                        placeholder = {
                            // Truncated, never overlapped, by the video button (S1.4).
                            Text(stringResource(R.string.s_message), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        },
                        lineLimits = TextFieldLineLimits.MultiLine(
                            minHeightInLines = 1,
                            maxHeightInLines = 5,
                        ),
                        colors = composerFieldColors(),
                    )
                    }
                    val rowKind = if (handsFree != null) VoiceRowKind.HANDS_FREE else VoiceRowKind.NONE
                    Crossfade(
                        targetState = rowKind,
                        animationSpec = if (fadeSteady) snap() else tween(ComposerSlot.SLOT_CROSSFADE_MS.toInt()),
                        modifier = Modifier.matchParentSize(),
                        label = "voiceRow",
                    ) { kind ->
                        when (kind) {
                            VoiceRowKind.HANDS_FREE -> RecordingRow(
                                recordedMs = recordingMs ?: 0L,
                                level = voiceLevel,
                                line = voiceLine,
                                besideDraft = handsFree?.besideDraft == true,
                                onDelete = onDeleteRecording,
                                onStop = onStopRecording,
                                levels = voiceLevels,
                                modifier = Modifier.fillMaxSize().keepsTouchesFromTheField(),
                            )
                            VoiceRowKind.NONE -> Unit
                        }
                    }
                    // The polite live region (S6) — "Recording", "Voice message
                    // sent" — laid over the field, so it costs the bar no height.
                    // LAST, on top: a node the field or a row covered would be
                    // dropped from what TalkBack is told.
                    VoiceAnnouncer(announcement)
                }
                // The Send slot (#79, S1.3): Send when there is something to
                // send, the microphone when the composer is empty — decided
                // here, per keystroke, by the shared rules. It never changes
                // size or place, so the field never jumps.
                val draftBlank = state.text.isBlank()
                val slot = when {
                    slotInputs != null -> ComposerSlot.composerSlot(slotInputs.copy(draftBlank = draftBlank))
                    !draftBlank || staged.isNotEmpty() -> ComposerSlot.Slot.Send
                    else -> ComposerSlot.Slot.SendDisabled
                }
                RecordSendButton(
                    slot = slot,
                    onActivate = onActivateSlot,
                    onSend = onSendFromSlot,
                    onStopAndListen = onStopRecording,
                    onDeleteRecording = onDeleteRecording,
                    onRecordFromMenu = onRecordAudio,
                    onRecordVideo = if (videoRoundAvailable) onRecordVideo else null,
                    focusRequester = slotFocus,
                    pressIgnored = onSlotPressIgnored,
                    // The 44dp disc in a 48dp box: level with the 48dp pill
                    // and paperclip, whose centres it would otherwise sit
                    // 2dp below in a bottom-aligned row.
                    modifier = Modifier.padding(vertical = SLOT_LEVELLING),
                )
            }
        }
        }
    }
}

/**
 * Hand a downloaded attachment to whatever app can read it — the default
 * one, or with [choose] the system's chooser ("Open with…", #138), which
 * asks every time even where a default is set.
 *
 * The Uri comes from FileProvider: a `file://` one has thrown
 * FileUriExposedException since Android 7, and the grant here is scoped to
 * this single Intent rather than to the directory. Returns false when
 * nothing on the device can open the type — the caller says so rather than
 * letting the tap do nothing.
 */
internal fun openWithSystem(context: Context, file: File, mime: String, choose: Boolean = false): Boolean {
    val uri = runCatching {
        FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    }.getOrNull() ?: return false

    val view = Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(uri, mime.ifEmpty { "*/*" })
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    // The chooser shows apps whatever is installed, so ask first whether
    // anything can take it at all: an empty chooser is a tap that did
    // nothing, and the caller has a message for that.
    if (choose && view.resolveActivity(context.packageManager) == null) return false
    val intent = if (choose) Intent.createChooser(view, null) else view
    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    return runCatching { context.startActivity(intent); true }.getOrDefault(false)
}

/**
 * Hand an attachment to the system chooser.
 *
 * ACTION_SEND with a FileProvider Uri: `file://` has thrown since Android
 * 7, and the read grant rides on this one Intent. The caption goes along
 * as EXTRA_TEXT so a photo shared with its words keeps them — apps that
 * only want the stream ignore it.
 *
 * Returns false when nothing on the device can take it, so the caller can
 * say so rather than leaving the tap looking broken.
 */
internal fun shareWithSystem(
    context: Context,
    file: File,
    mime: String,
    caption: String,
): Boolean {
    val uri = runCatching {
        FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    }.getOrNull() ?: return false

    val send = Intent(Intent.ACTION_SEND).apply {
        type = mime.ifEmpty { "*/*" }
        putExtra(Intent.EXTRA_STREAM, uri)
        if (caption.isNotEmpty()) putExtra(Intent.EXTRA_TEXT, caption)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    return runCatching {
        context.startActivity(Intent.createChooser(send, null))
        true
    }.getOrDefault(false)
}

/** Which row takes the field's place while a voice message is recorded (S2.4). */
private enum class VoiceRowKind { NONE, HANDS_FREE }

/**
 * The composer's panel: what `Surface(tonalElevation = 3.dp)` draws — the
 * tonal colour, content colour, elevation for what is inside, a traversal
 * group, and touches stopped from falling through — WITHOUT its clip. (It
 * was made for the held microphone's swell, which reached past the bar's
 * top edge; the hold is gone — #79, revised 2026-10-06 — and the panel
 * stays as it is drawn.)
 */
@Composable
private fun ComposerSurface(content: @Composable () -> Unit) {
    val elevation = androidx.compose.material3.LocalAbsoluteTonalElevation.current + 3.dp
    val colors = MaterialTheme.colorScheme
    val panel = if (androidx.compose.material3.LocalTonalElevationEnabled.current) {
        colors.surfaceColorAtElevation(elevation)
    } else {
        colors.surface
    }
    CompositionLocalProvider(
        LocalContentColor provides colors.onSurface,
        androidx.compose.material3.LocalAbsoluteTonalElevation provides elevation,
    ) {
        Box(
            modifier = Modifier
                .background(panel)
                .semantics(mergeDescendants = false) { isTraversalGroup = true }
                .pointerInput(Unit) {},
            propagateMinConstraints = true,
        ) {
            content()
        }
    }
}

/**
 * Save to… through the system's save screen — a voice message's Save
 * (#79), and every attachment's (#138) — as one function to call with the
 * attachment and the name the screen should suggest.
 *
 * The attachment being saved is kept in SAVED state, not plain `remember`:
 * MainActivity declares no configChanges, so a rotation or a theme change
 * while the save screen is up recreates this screen, and a plain `remember`
 * forgot which attachment it was — leaving the document the save screen had
 * just created as an empty file. [onOrphaned] is handed any document that
 * arrives with no attachment to put in it, so that cannot be left behind
 * either.
 */
@Composable
internal fun rememberDocumentSave(
    onChosen: (AttachmentDto, Uri) -> Unit,
    onOrphaned: (Uri) -> Unit,
): (AttachmentDto, String) -> Unit {
    var pending by rememberSaveable(stateSaver = PendingAttachmentSaver) {
        mutableStateOf<AttachmentDto?>(null)
    }
    val launcher = rememberLauncherForActivityResult(CreateTypedDocument) { destination ->
        val attachment = pending
        pending = null
        when {
            destination == null -> Unit
            attachment != null -> onChosen(attachment, destination)
            else -> onOrphaned(destination)
        }
    }
    return { attachment, name ->
        pending = attachment
        runCatching {
            launcher.launch(attachment.mime to name)
        }.onFailure { pending = null }
    }
}

/** One attachment through saved instance state, as the same JSON the database keeps. */
internal val PendingAttachmentSaver: androidx.compose.runtime.saveable.Saver<AttachmentDto?, String> =
    androidx.compose.runtime.saveable.Saver(
        save = { attachment -> attachment?.let { AttachmentsCodec.encode(listOf(it)) } },
        restore = { raw -> AttachmentsCodec.decode(raw)?.singleOrNull() },
    )

/**
 * ACTION_CREATE_DOCUMENT for a file of a given type and name — the stock
 * CreateDocument contract fixes its type when it is made, and one save
 * screen serves a voice message's AAC, a photo's JPEG and a file's PDF.
 */
private object CreateTypedDocument : androidx.activity.result.contract.ActivityResultContract<Pair<String, String>, Uri?>() {
    override fun createIntent(context: Context, input: Pair<String, String>): Intent =
        Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(input.first.ifEmpty { "application/octet-stream" })
            .putExtra(Intent.EXTRA_TITLE, input.second)

    override fun parseResult(resultCode: Int, intent: Intent?): Uri? =
        intent?.data?.takeIf { resultCode == android.app.Activity.RESULT_OK }
}

/** The word a quote shows for a message with no words of its own (#79, #96). */
@Composable
private fun quotedMediaLabel(kind: QuotedMedia): String = stringResource(
    when (kind) {
        QuotedMedia.VIDEO_MESSAGE -> R.string.s_video_message
        QuotedMedia.GIF -> R.string.s_gif
        QuotedMedia.STICKER -> R.string.s_sticker
    },
)
