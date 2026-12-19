/*
 * MainActivity.kt
 * Family Connect (Android)
 *
 * The single Activity. Edge-to-edge; waits for MainViewModel's boot
 * snapshot (spinner while null), then composes the theme + NavHost
 * exactly once with the start destination the snapshot dictates. All
 * later routing is event-driven inside AppNavHost.
 *
 * Push taps land here as intent extras carrying the FCM data-payload
 * keys ("kind", "chat_id") — identically for a system-tray notification
 * (FCM copies the data payload onto the launcher intent) and for one the
 * app built itself (PushNotifications uses the same keys on purpose).
 * Cold start reads them in onCreate; a tap while running arrives via
 * onNewIntent (manifest launchMode singleTop). Either way they parse to
 * a PendingRoute held in MainViewModel until AppNavHost consumes it.
 *
 * iOS counterpart: ios/FamilyConnect/App/RootView.swift
 */

package me.nettrash.familyconnect

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.text.format.DateFormat
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dagger.hilt.android.AndroidEntryPoint
import me.nettrash.familyconnect.calls.CallBackRegistry
import me.nettrash.familyconnect.calls.CallNotifications
import me.nettrash.familyconnect.calls.TelecomCalls
import me.nettrash.familyconnect.data.push.PendingRoute
import me.nettrash.familyconnect.data.push.PushNotifications
import me.nettrash.familyconnect.data.push.PushRouteParser
import me.nettrash.familyconnect.navigation.AppNavHost
import androidx.core.content.IntentCompat
import me.nettrash.familyconnect.data.repo.AttachmentRepository
import me.nettrash.familyconnect.data.repo.AvatarRepository
import me.nettrash.familyconnect.data.repo.ShareIn
import me.nettrash.familyconnect.navigation.startDestinationFor
import me.nettrash.familyconnect.ui.components.LocalAttachments
import me.nettrash.familyconnect.ui.components.LocalAvatars
import me.nettrash.familyconnect.ui.components.LocalNetworkPermissionForServer
import me.nettrash.familyconnect.data.settings.SettingsRepository
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import me.nettrash.familyconnect.ui.chat.LocalPlaybackCoordinator
import me.nettrash.familyconnect.ui.chat.LocalRichRenderer
import me.nettrash.familyconnect.rich.RichRenderer
import me.nettrash.familyconnect.ui.chat.NowPlaying
import me.nettrash.familyconnect.ui.chat.AppVideoMessageRecorder
import me.nettrash.familyconnect.ui.chat.LocalVideoMessageRecorder
import me.nettrash.familyconnect.ui.chat.VideoRecorderHost
import me.nettrash.familyconnect.ui.theme.FamilyConnectTheme
import me.nettrash.familyconnect.util.TimeFormat
import java.util.Locale
import javax.inject.Inject

@AndroidEntryPoint
class MainActivity : ComponentActivity() {

    private val viewModel: MainViewModel by viewModels()

    /**
     * App-scoped so profile pictures survive navigation; handed to the
     * whole tree through LocalAvatars rather than threaded through every
     * screen's ViewModel.
     */
    @Inject
    lateinit var avatars: AvatarRepository

    /** Photos and previews, cached on disk; provided the same way. */
    @Inject
    lateinit var attachments: AttachmentRepository

    @Inject
    lateinit var callBacks: CallBackRegistry

    /**
     * The now-playing owner (#79, S4, S5.3): one thing of the app's plays at
     * a time, with the audio focus while it does. App-scoped, so a circle
     * playing when this activity is rebuilt plays on.
     */
    @Inject
    lateinit var nowPlaying: NowPlaying

    /**
     * The video message recorder (#79, Phase 3, S8.4): app-scoped, with its
     * camera bound to a lifecycle of its own, so a rebuilt activity finds
     * the take still running and only re-attaches the preview.
     */
    @Inject
    lateinit var videoRecorder: AppVideoMessageRecorder

    /**
     * Draws formulas, diagrams and graphs in chat bubbles (#97): one hidden
     * web view and the drawings it made, app-scoped so neither is rebuilt
     * with the activity.
     */
    @Inject
    lateinit var richRenderer: RichRenderer

    /** The server address, for Android 17's local network grant (LocalNetworkAccess). */
    @Inject
    lateinit var settings: SettingsRepository

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Cold start only (savedInstanceState == null): on a recreation
        // (rotation, process restore) the same intent is redelivered and
        // must not re-fire an already-consumed deep link.
        if (savedInstanceState == null) {
            handlePushIntent(intent)
            handleCallBackIntent(intent)
            handleShareIntent(intent)
        }
        showOverLockScreenForCall(intent)
        setContent {
            CompositionLocalProvider(
                LocalAvatars provides avatars,
                LocalAttachments provides attachments,
                LocalPlaybackCoordinator provides nowPlaying,
                LocalVideoMessageRecorder provides videoRecorder,
                LocalRichRenderer provides richRenderer,
            ) {
                val boot by viewModel.bootState.collectAsStateWithLifecycle()
                // A family server on the home network needs Android 17's
                // local network grant before this phone can reach it at all.
                val serverUrl by remember {
                    settings.state.map { it.serverUrl }.distinctUntilChanged()
                }.collectAsStateWithLifecycle(initialValue = null)
                LocalNetworkPermissionForServer(serverUrl)
                val pendingRoute by viewModel.pendingRoute.collectAsStateWithLifecycle()
                // What the share flow has to say — one sentence, once. A
                // toast rather than UI state: the share may be refused
                // before there is any family UI to say it in.
                val shareNotice by viewModel.shareNotice.collectAsStateWithLifecycle()
                LaunchedEffect(shareNotice) {
                    shareNotice?.let { notice ->
                        val text = when (notice) {
                            is MainViewModel.ShareNotice.Words -> getString(notice.resId)
                            is MainViewModel.ShareNotice.Counted ->
                                resources.getQuantityString(notice.resId, notice.count, notice.count)
                        }
                        Toast.makeText(this@MainActivity, text, Toast.LENGTH_LONG).show()
                        viewModel.consumeShareNotice()
                    }
                }
                val snapshot = boot
                if (snapshot == null) {
                    // Themed boot chrome: without FamilyConnectTheme the first
                    // frame renders Compose's baseline purple on the raw window
                    // background before the real UI appears.
                    FamilyConnectTheme {
                        Surface(
                            modifier = Modifier.fillMaxSize(),
                            color = MaterialTheme.colorScheme.background,
                        ) {
                            Column(
                                modifier = Modifier.fillMaxSize(),
                                verticalArrangement = Arrangement.Center,
                                horizontalAlignment = Alignment.CenterHorizontally,
                            ) {
                                CircularProgressIndicator()
                                Spacer(modifier = Modifier.height(12.dp))
                                Text(
                                    text = stringResource(R.string.s_connecting),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                } else {
                    FamilyConnectTheme {
                        // remember → the NavHost keeps its original start
                        // destination even if recomposition delivers a newer
                        // snapshot; reroutes go through session events.
                        val start = remember { startDestinationFor(snapshot.status) }
                        // A notification tap or a shared item waits while
                        // the video recorder is open: it covers the window,
                        // and the chat under it must not change (#79, S4).
                        val recorder by videoRecorder.state.collectAsStateWithLifecycle()
                        // The recorder is a layer over everything this draws,
                        // never a Dialog (S3.3, S8.4).
                        VideoRecorderHost(videoRecorder) {
                            AppNavHost(
                                startDestination = start,
                                sessionEvents = viewModel.sessionEvents,
                                pendingRoute = pendingRoute.takeUnless { recorder.isOpen },
                                onPendingRouteConsumed = viewModel::consumePendingRoute,
                                callState = viewModel.callState,
                                shareFlow = viewModel.shareFlow,
                                onShareChatChosen = viewModel::shareChatChosen,
                                onCallBack = { route -> viewModel.callBack(route) },
                                onShareCancelled = viewModel::cancelShare,
                                sessionStatus = viewModel.sessionStatus,
                                holdShare = recorder.isOpen,
                            )
                        }
                    }
                }
            }
        }
    }

    /**
     * Times on the phone's clock (#221): 12- or 24-hour as Settings has it,
     * in the reader's language. Asked on every start, so a change made in
     * Settings is in place when the app comes back.
     */
    override fun onStart() {
        super.onStart()
        val locale = Locale.getDefault()
        val skeleton = if (DateFormat.is24HourFormat(this)) "Hm" else "hm"
        TimeFormat.useClock(DateFormat.getBestDateTimePattern(locale, skeleton), locale)
    }

    /**
     * The app to the background, the screen locked: what plays PAUSES (#79,
     * S4). A configuration change also stops the activity, and is not
     * leaving — a circle plays on through it.
     */
    override fun onStop() {
        super.onStop()
        if (!isChangingConfigurations) {
            nowPlaying.pauseAll()
            // The video recorder's PREVIEW closes, a take stops into REVIEW,
            // a clip in REVIEW waits (#79, S4). A rebuild is none of these.
            videoRecorder.backgrounded()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handlePushIntent(intent)
        handleCallBackIntent(intent)
        handleShareIntent(intent)
        showOverLockScreenForCall(intent)
    }

    /**
     * The Phone app's call log (Android 16.1+): "call back" hands over the
     * UUID Telecom gave the original call, and CallBackRegistry says who
     * that was. A UUID the registry does not know — another install, a
     * cleared registry — opens the app and nothing more.
     */
    private fun handleCallBackIntent(intent: Intent?) {
        intent ?: return
        if (intent.action != TelecomCalls.ACTION_CALL_BACK) return
        val uuid = intent.getStringExtra(TelecomCalls.EXTRA_UUID) ?: return
        val entry = callBacks.find(uuid) ?: return
        viewModel.onPendingRoute(PendingRoute.CallBack(entry.chatId, entry.peerUserId, entry.video))
    }

    private fun handlePushIntent(intent: Intent?) {
        intent ?: return
        val data = buildMap {
            intent.getStringExtra(PushNotifications.EXTRA_KIND)
                ?.let { put(PushNotifications.EXTRA_KIND, it) }
            intent.getStringExtra(PushNotifications.EXTRA_CHAT_ID)
                ?.let { put(PushNotifications.EXTRA_CHAT_ID, it) }
            intent.getStringExtra(PushNotifications.EXTRA_FAMILY_ID)
                ?.let { put(PushNotifications.EXTRA_FAMILY_ID, it) }
            intent.getStringExtra(PushNotifications.EXTRA_STAGE)
                ?.let { put(PushNotifications.EXTRA_STAGE, it) }
            intent.getStringExtra(PushRouteParser.KEY_CALL_ACTION)
                ?.let { put(PushRouteParser.KEY_CALL_ACTION, it) }
        }
        val route = PushRouteParser.parse(data) ?: return
        if (route is PendingRoute.Call && route.answer) viewModel.requestAnswer()
        // In its family: the switch happens before the route is followed.
        viewModel.onPendingRoute(route, familyId = PushRouteParser.familyId(data))
    }

    /**
     * Another app shared something here (ACTION_SEND / ACTION_SEND_MULTIPLE).
     *
     * Only the DESCRIPTIONS are built on this thread — scheme and media
     * type per stream, which is what ShareIn decides over. The bytes are
     * copied off-main by the ViewModel, and immediately: the read grants
     * on shared Uris are transient.
     */
    private fun handleShareIntent(intent: Intent?) {
        intent ?: return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        val uris: List<Uri> = when (action) {
            Intent.ACTION_SEND -> listOfNotNull(
                IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java),
            )
            else -> IntentCompat.getParcelableArrayListExtra(
                intent,
                Intent.EXTRA_STREAM,
                Uri::class.java,
            ).orEmpty()
        }
        val streams = uris.map { uri ->
            ShareIn.Stream(
                scheme = uri.scheme,
                // The provider's own answer first — it describes THIS item,
                // where the intent's type describes the whole share.
                // Guarded: `getType` reaches into another app's provider
                // and throws for a Uri whose grant has lapsed.
                mime = runCatching { contentResolver.getType(uri) }.getOrNull() ?: intent.type,
            )
        }
        viewModel.onShared(uris, streams, intent.getStringExtra(Intent.EXTRA_TEXT))
    }

    /**
     * A ringing call's full-screen intent (or its tap) lands on a phone
     * that may be locked and dark: show over the lock screen and wake it,
     * the way the dialler does. Only for a call — a message tap on a
     * locked phone should still ask for the unlock.
     */
    private fun showOverLockScreenForCall(intent: Intent?) {
        if (!CallNotifications.isCallIntent(intent)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
    }
}
