/*
 * AppNavHost.kt
 * Family Connect (Android)
 *
 * All navigation decisions in one file: the route table, the
 * status → start-destination mapping, per-screen forward navigation,
 * the session-event reroutes (Expired → AUTH, RemovedFromFamily →
 * FAMILY_GATE) which clear the entire back stack — after either event
 * the old stack refers to state that no longer exists — and the push-tap
 * deep link (PendingRoute), consumed exactly once and followed only while
 * the CURRENT session is in a family ([inFamilyUi]); any other status
 * means there is no family UI to deep-link into.
 *
 * Routes are plain strings (navigation-compose's string API) — typed
 * routes would drag in a serialization plugin dependency on the nav
 * graph for eight constants.
 *
 * iOS counterpart: ios/FamilyConnect/App/AppNavigation.swift
 */

package me.nettrash.familyconnect.navigation

import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.navigation.NavBackStackEntry
import androidx.compose.runtime.LaunchedEffect
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import me.nettrash.familyconnect.data.push.PendingRoute
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.SessionEvent
import me.nettrash.familyconnect.ui.stats.StatisticsScreen
import me.nettrash.familyconnect.ui.auth.AuthScreen
import me.nettrash.familyconnect.ui.board.BoardScreen
import me.nettrash.familyconnect.ui.polls.OpenPollsScreen
import me.nettrash.familyconnect.ui.thread.ThreadScreen
import me.nettrash.familyconnect.ui.chat.ChatScreen
import me.nettrash.familyconnect.ui.group.GroupInfoScreen
import me.nettrash.familyconnect.ui.chatlist.ChatListDetailPane
import me.nettrash.familyconnect.ui.chatlist.ChatListScreen
import me.nettrash.familyconnect.ui.components.isTwoPaneWindow
import me.nettrash.familyconnect.ui.familyadmin.FamilyAdminScreen
import me.nettrash.familyconnect.ui.familygate.FamilyGateMode
import me.nettrash.familyconnect.ui.familygate.FamilyGateScreen
import me.nettrash.familyconnect.MainViewModel
import me.nettrash.familyconnect.calls.CallState
import me.nettrash.familyconnect.ui.call.CallScreen
import me.nettrash.familyconnect.ui.share.SharePreparingSheet
import me.nettrash.familyconnect.ui.share.ShareTargetSheet
import me.nettrash.familyconnect.ui.serversetup.ServerSetupScreen
import me.nettrash.familyconnect.ui.settings.SettingsScreen
import me.nettrash.familyconnect.ui.waiting.WaitingScreen

object Routes {
    const val SERVER_SETUP = "server_setup"
    const val AUTH = "auth"
    const val FAMILY_GATE = "family_gate"

    /** "New family…" — the create card, from inside the app (docs/protocol.md, "Several families"). */
    const val NEW_FAMILY = "new_family"

    /** "Join another family…" — the join card, from inside the app. */
    const val JOIN_FAMILY = "join_family"
    const val WAITING = "waiting"
    const val CHAT_LIST = "chat_list"
    const val CHAT = "chat/{chatId}"
    const val SETTINGS = "settings"
    const val FAMILY_ADMIN = "family_admin"
    const val BOARD = "board"
    /** The family chat's open polls (docs/protocol.md, "Finding the open ones"). */
    const val OPEN_POLLS = "open_polls/{chatId}"
    const val STATISTICS = "statistics"
    const val CALL = "call"

    fun chat(chatId: Long) = "chat/$chatId"

    fun openPolls(chatId: Long) = "open_polls/$chatId"

    /** A chain of replies, on a screen of its own (docs/protocol.md, "Threads"). */
    const val THREAD = "thread/{chatId}/{rootId}"

    fun thread(chatId: Long, rootId: Long) = "thread/$chatId/$rootId"

    /** A group's name, members and admin actions (docs/protocol.md, "Groups"). */
    const val GROUP_INFO = "group_info/{chatId}"

    fun groupInfo(chatId: Long) = "group_info/$chatId"
}

// Shared-axis X (M3): forward pushes slide in from the right, pops slide
// back out — quarter-width offset so the motion reads as depth, not a
// full-page swipe. Phase resets use a fade-through instead: after a
// popUpTo(0) stack wipe there is no spatial "back", so a slide would
// imply a hierarchy that no longer exists. Whether a transition is a
// phase reset is a property of the transition — either endpoint being a
// phase-gate route — so it is decided here in the NavHost-level
// defaults, not by per-destination overrides (which would leave the
// other half of the transition sliding).
private val phaseGateRoutes = setOf(
    Routes.SERVER_SETUP,
    Routes.AUTH,
    Routes.FAMILY_GATE,
    Routes.WAITING,
)

private fun AnimatedContentTransitionScope<NavBackStackEntry>.isPhaseReset(): Boolean =
    initialState.destination.route in phaseGateRoutes ||
        targetState.destination.route in phaseGateRoutes

private fun sharedAxisEnter(): EnterTransition =
    slideInHorizontally(
        initialOffsetX = { it / 4 },
        animationSpec = tween(300, easing = FastOutSlowInEasing),
    ) + fadeIn(tween(300))

private fun sharedAxisExit(): ExitTransition =
    slideOutHorizontally(
        targetOffsetX = { -it / 4 },
        animationSpec = tween(300, easing = FastOutSlowInEasing),
    ) + fadeOut(tween(300))

private fun sharedAxisPopEnter(): EnterTransition =
    slideInHorizontally(
        initialOffsetX = { -it / 4 },
        animationSpec = tween(300, easing = FastOutSlowInEasing),
    ) + fadeIn(tween(300))

private fun sharedAxisPopExit(): ExitTransition =
    slideOutHorizontally(
        targetOffsetX = { it / 4 },
        animationSpec = tween(300, easing = FastOutSlowInEasing),
    ) + fadeOut(tween(300))

// Fade-through halves for phase-reset transitions: outgoing screen
// fades fully before the incoming one starts (90ms overlap gap).
private fun fadeThroughEnter(): EnterTransition = fadeIn(tween(200, delayMillis = 90))

private fun fadeThroughExit(): ExitTransition = fadeOut(tween(150))

/** Boot-time route for a session status. Pure — pinned by unit tests. */
fun startDestinationFor(status: FamilyStatus): String = when (status) {
    FamilyStatus.NO_SERVER -> Routes.SERVER_SETUP
    FamilyStatus.NO_TOKEN -> Routes.AUTH
    FamilyStatus.NONE -> Routes.FAMILY_GATE
    FamilyStatus.PENDING -> Routes.WAITING
    FamilyStatus.MEMBER, FamilyStatus.OWNER -> Routes.CHAT_LIST
}

/**
 * Whether the family UI is up NOW: what decides if picking a share target
 * opens that chat, if a call brings up the call screen, and if a push tap
 * is followed.
 *
 * The same status → route rule [startDestinationFor] pins, evaluated on
 * the CURRENT session status — never the frozen boot start destination:
 * someone who logged in, joined a family or was approved after boot has a
 * live chat UI even though the NavHost was composed with a gate route as
 * its start. Gating on the boot route stranded a share's targeted stash
 * with no visible outcome, and left every call and every notification tap
 * dead until the process died (#209). Null (no emission yet) is not the
 * family UI. Pure — pinned by unit tests.
 */
fun inFamilyUi(status: FamilyStatus?): Boolean =
    status != null && startDestinationFor(status) == Routes.CHAT_LIST

/**
 * Whether a chat opened from outside the list — a notification, a share, a
 * call-back, a name on the Board — is selected in the tablet's right-hand
 * pane rather than pushed full-screen (#258, a15). Never with a call screen
 * in the stack: reaching the pane unwinds the stack, and that would pop the
 * screen of a call that goes on. Pure — pinned by unit tests.
 */
fun opensInPane(twoPane: Boolean, callScreenInStack: Boolean): Boolean = twoPane && !callScreenInStack

/** What a push tap does, given the session status NOW. */
enum class PendingRouteGate {
    /** No status yet: keep the tap until there is one. */
    WAIT,

    /** In a family: follow it. */
    FOLLOW,

    /**
     * Signed out, without a family, or waiting for approval: the tap opened
     * the app, which is all such a person can get. Consumed — replaying a
     * stale tap after a later login would be surprising, not helpful.
     */
    DROP,
}

/** [PendingRouteGate] for a status. Pure — pinned by unit tests. */
fun pendingRouteGate(status: FamilyStatus?): PendingRouteGate = when {
    status == null -> PendingRouteGate.WAIT
    inFamilyUi(status) -> PendingRouteGate.FOLLOW
    else -> PendingRouteGate.DROP
}

/**
 * The share flow as the overlay draws it: NOTHING while the video recorder
 * is open (#79, S4 — "a notification tap or shared item waits until it
 * closes"). The sheets are windows of their own that would rise over the
 * recorder's layer, and a pick would move the screen under a clip waiting
 * in REVIEW for another chat. Only the drawing waits: the import goes on
 * (the read grants on shared Uris are transient), and the sheet comes the
 * moment the recorder closes.
 */
fun shownShareFlow(share: MainViewModel.ShareFlow?, recorderOpen: Boolean): MainViewModel.ShareFlow? =
    share.takeUnless { recorderOpen }

@Composable
fun AppNavHost(
    startDestination: String,
    sessionEvents: SharedFlow<SessionEvent>,
    pendingRoute: PendingRoute? = null,
    onPendingRouteConsumed: () -> Unit = {},
    /** The one voice call this device can be on; the call screen follows it. */
    callState: StateFlow<CallState>? = null,
    /** The OS-share flow — null when no share is in progress (MainViewModel). */
    shareFlow: StateFlow<MainViewModel.ShareFlow?>? = null,
    /** The picker chose a chat: the stash is aimed, then this navigates. */
    onShareChatChosen: (Long) -> Unit = {},
    /** The Phone app's call log asked for a call back: place it (MainViewModel). */
    onCallBack: (PendingRoute.CallBack) -> Unit = {},
    /** The picker was dismissed: the share (and its cache files) is discarded. */
    onShareCancelled: () -> Unit = {},
    /**
     * LIVE session status — whether the family UI is up ([inFamilyUi]), for
     * calls, push taps and the share picker, and whether this is the owner.
     */
    sessionStatus: StateFlow<FamilyStatus?>? = null,
    /** The video recorder is open: the share sheets wait (see [shownShareFlow]). */
    holdShare: Boolean = false,
) {
    val navController = rememberNavController()
    // The session as it is NOW, not as it was at boot (#209): someone who
    // signs in, joins or is approved after the app started has the family
    // UI, and owns or does not own the family shown.
    val liveStatus = sessionStatus?.collectAsStateWithLifecycle()?.value
    val familyUi = inFamilyUi(liveStatus)
    val isOwner = liveStatus == FamilyStatus.OWNER

    // A chat opened from outside the list (#258, a15). On a phone it is
    // pushed, as ever; with two panes it is selected in the right-hand one
    // — the stack unwinds to the list, and the pane is handed the request —
    // rather than pushed full-screen over both.
    val twoPane = isTwoPaneWindow()
    var paneRequest by rememberSaveable { mutableStateOf<Long?>(null) }
    val openChat: (Long) -> Unit = { chatId ->
        // Never unwound past the call screen: the call goes on, and with its
        // screen popped the only way back to it would be the notification.
        // A chat opened during a call is pushed over it, as on a phone.
        val onCall = runCatching { navController.getBackStackEntry(Routes.CALL) }.isSuccess
        // popBackStack answers false when there is nothing to pop, so the
        // list already on top is asked about first.
        val onList = navController.currentBackStackEntry?.destination?.route == Routes.CHAT_LIST
        if (opensInPane(twoPane, callScreenInStack = onCall) &&
            (onList || navController.popBackStack(Routes.CHAT_LIST, inclusive = false))
        ) {
            paneRequest = chatId
        } else {
            navController.navigate(Routes.chat(chatId))
        }
    }

    // The call screen is pushed whenever a call exists and popped when it
    // is over — from wherever the person was, and only inside the family
    // UI: a call cannot reach a signed-out device.
    if (callState != null) {
        val call by callState.collectAsStateWithLifecycle()
        LaunchedEffect(call is CallState.Idle, familyUi) {
            val onCallScreen = navController.currentBackStackEntry?.destination?.route == Routes.CALL
            if (call !is CallState.Idle && !onCallScreen && familyUi) {
                navController.navigate(Routes.CALL) { launchSingleTop = true }
            } else if (call is CallState.Idle && onCallScreen) {
                navController.popBackStack(Routes.CALL, inclusive = true)
            }
        }
    }

    LaunchedEffect(Unit) {
        sessionEvents.collect { event ->
            when (event) {
                SessionEvent.Expired -> navController.navigate(Routes.AUTH) {
                    popUpTo(0) { inclusive = true }
                }
                SessionEvent.RemovedFromFamily -> navController.navigate(Routes.FAMILY_GATE) {
                    popUpTo(0) { inclusive = true }
                }
                // The family shown is gone and others remain: the app
                // already shows the next one, so whatever screen of the old
                // family is open makes way for the chat list.
                SessionEvent.CurrentFamilyGone ->
                    if (!navController.popBackStack(Routes.CHAT_LIST, inclusive = false)) {
                        navController.navigate(Routes.CHAT_LIST) { popUpTo(0) { inclusive = true } }
                    }
                // Only meaningful while the waiting screen is showing —
                // WaitingViewModel handles it; no global reroute.
                SessionEvent.JoinRequestRejected -> Unit
            }
        }
    }

    // Push-tap deep link, followed only while the family UI is up NOW
    // ([pendingRouteGate]); otherwise the tap still opened the app, which
    // is all a logged-out / pending user can get.
    val routeGate = pendingRouteGate(liveStatus)
    LaunchedEffect(pendingRoute, routeGate) {
        val route = pendingRoute ?: return@LaunchedEffect
        if (routeGate == PendingRouteGate.WAIT) return@LaunchedEffect
        if (routeGate == PendingRouteGate.FOLLOW) {
            when (route) {
                is PendingRoute.Chat -> openChat(route.chatId)
                PendingRoute.Board -> navController.navigate(Routes.BOARD)
                PendingRoute.JoinRequests ->
                    // join_request pushes go to the owner (protocol), but a
                    // stale/forged tap from a non-owner degrades to the list.
                    if (isOwner) {
                        navController.navigate(Routes.FAMILY_ADMIN)
                    } else {
                        navController.popBackStack(Routes.CHAT_LIST, inclusive = false)
                    }
                PendingRoute.Reports ->
                    // The inbox is a section of the family admin screen,
                    // so this is the same destination as a join request —
                    // and degrades the same way for a non-owner.
                    if (isOwner) {
                        navController.navigate(Routes.FAMILY_ADMIN)
                    } else {
                        navController.popBackStack(Routes.CHAT_LIST, inclusive = false)
                    }
                PendingRoute.ChatList ->
                    // Already the start destination — just unwind to it.
                    navController.popBackStack(Routes.CHAT_LIST, inclusive = false)
                PendingRoute.Invitations ->
                    // The banner over the chat list (and the switcher) is
                    // where an invitation is answered.
                    navController.popBackStack(Routes.CHAT_LIST, inclusive = false)
                is PendingRoute.FamilyPlan ->
                    // A paid family's deadline (docs/protocol.md, "Paid
                    // families"): its chat list, already switched to, where
                    // the banner says when — or, for one deleted, the chat
                    // list of what is left, whose switcher lists the
                    // families. With none left, the session's own teardown
                    // has already taken the app to the gate.
                    navController.popBackStack(Routes.CHAT_LIST, inclusive = false)
                is PendingRoute.Call ->
                    // The call state collector above shows the screen; a
                    // tap on a call notification only needs the app up.
                    if (navController.currentBackStackEntry?.destination?.route != Routes.CALL) {
                        navController.navigate(Routes.CALL) { launchSingleTop = true }
                    }
                is PendingRoute.CallBack -> {
                    // Into the chat first, so the call screen has the
                    // conversation to fall back onto when it ends.
                    openChat(route.chatId)
                    onCallBack(route)
                }
            }
        }
        onPendingRouteConsumed()
    }

    // The OS-share overlay: a holding sheet while the bytes copy, then
    // the chat picker. Sheets rather than destinations, because a share
    // is a question layered over wherever the person already is — and
    // dismissing it must leave them exactly there.
    if (shareFlow != null) {
        val share by shareFlow.collectAsStateWithLifecycle()
        when (shownShareFlow(share, recorderOpen = holdShare)) {
            MainViewModel.ShareFlow.Preparing ->
                SharePreparingSheet(onDismiss = onShareCancelled)
            is MainViewModel.ShareFlow.ChooseChat -> ShareTargetSheet(
                onPick = { chatId ->
                    onShareChatChosen(chatId)
                    // Gated on the CURRENT status, not the frozen boot
                    // start destination: onShared admits a share off a
                    // FRESH snapshot, so a login or family join after
                    // boot must not strand the targeted stash without
                    // navigation (see inFamilyUi).
                    if (familyUi) {
                        openChat(chatId)
                    }
                },
                onDismiss = onShareCancelled,
            )
            null -> Unit
        }
    }

    // The NavHost paints its own ground. Every transition below offsets
    // AND cross-fades two screens at once, so for ~300ms neither covers
    // the window opaquely; without a background here the platform
    // window shows through (and under dynamic color it would not match
    // the scheme even when its XML colour does).
    NavHost(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
        navController = navController,
        startDestination = startDestination,
        enterTransition = { if (isPhaseReset()) fadeThroughEnter() else sharedAxisEnter() },
        exitTransition = { if (isPhaseReset()) fadeThroughExit() else sharedAxisExit() },
        popEnterTransition = { if (isPhaseReset()) fadeThroughEnter() else sharedAxisPopEnter() },
        popExitTransition = { if (isPhaseReset()) fadeThroughExit() else sharedAxisPopExit() },
    ) {
        composable(Routes.SERVER_SETUP) {
            ServerSetupScreen(
                onSaved = {
                    navController.navigate(Routes.AUTH) {
                        popUpTo(0) { inclusive = true }
                    }
                },
            )
        }

        composable(Routes.AUTH) {
            AuthScreen(
                onAuthenticated = { status ->
                    navController.navigate(startDestinationFor(status)) {
                        popUpTo(0) { inclusive = true }
                    }
                },
                onChangeServer = {
                    navController.navigate(Routes.SERVER_SETUP) {
                        popUpTo(0) { inclusive = true }
                    }
                },
            )
        }

        composable(Routes.FAMILY_GATE) {
            FamilyGateScreen(
                onJoined = {
                    navController.navigate(Routes.CHAT_LIST) {
                        popUpTo(0) { inclusive = true }
                    }
                },
                onPending = {
                    navController.navigate(Routes.WAITING) {
                        popUpTo(0) { inclusive = true }
                    }
                },
                onLoggedOut = {
                    navController.navigate(Routes.AUTH) {
                        popUpTo(0) { inclusive = true }
                    }
                },
            )
        }

        composable(Routes.WAITING) {
            WaitingScreen(
                onApproved = {
                    navController.navigate(Routes.CHAT_LIST) {
                        popUpTo(0) { inclusive = true }
                    }
                },
                onBackToGate = {
                    navController.navigate(Routes.FAMILY_GATE) {
                        popUpTo(0) { inclusive = true }
                    }
                },
                onLoggedOut = {
                    navController.navigate(Routes.AUTH) {
                        popUpTo(0) { inclusive = true }
                    }
                },
            )
        }

        composable(Routes.CHAT_LIST) {
            // Two shapes, one route: a tablet (or a foldable open, or a
            // desktop window) shows the list beside the thread; a phone
            // pushes the thread over it. Chosen by the WINDOW, so a
            // split-screen half gets the phone's shape (see
            // isTwoPaneWindow) — the iPad client's two shapes.
            if (isTwoPaneWindow()) {
                ChatListDetailPane(
                    onOpenSettings = { navController.navigate(Routes.SETTINGS) },
                    onOpenBoard = { navController.navigate(Routes.BOARD) },
                    onNewFamily = { navController.navigate(Routes.NEW_FAMILY) },
                    onJoinFamily = { navController.navigate(Routes.JOIN_FAMILY) },
                    requestedChatId = paneRequest,
                    onRequestDone = { paneRequest = null },
                )
            } else {
                ChatListScreen(
                    onOpenChat = { chatId -> navController.navigate(Routes.chat(chatId)) },
                    onOpenSettings = { navController.navigate(Routes.SETTINGS) },
                    onOpenBoard = { navController.navigate(Routes.BOARD) },
                    onNewFamily = { navController.navigate(Routes.NEW_FAMILY) },
                    onJoinFamily = { navController.navigate(Routes.JOIN_FAMILY) },
                )
            }
        }

        // Another family, from inside the app. Either outcome lands on the
        // chat list: a family created or joined is already the one shown,
        // and a request waiting for approval is a row in the switcher.
        composable(Routes.NEW_FAMILY) {
            FamilyGateScreen(
                mode = FamilyGateMode.NEW_FAMILY,
                onJoined = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
                onPending = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
                onBack = { navController.popBackStack() },
            )
        }

        composable(Routes.JOIN_FAMILY) {
            FamilyGateScreen(
                mode = FamilyGateMode.JOIN_FAMILY,
                onJoined = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
                onPending = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
                onBack = { navController.popBackStack() },
            )
        }

        composable(
            route = Routes.CHAT,
            arguments = listOf(navArgument("chatId") { type = NavType.LongType }),
        ) {
            ChatScreen(
                onBack = { navController.popBackStack() },
                onOpenPolls = { chatId -> navController.navigate(Routes.openPolls(chatId)) },
                onOpenThread = { chatId, rootId -> navController.navigate(Routes.thread(chatId, rootId)) },
                onOpenChat = { chatId -> navController.navigate(Routes.chat(chatId)) },
                onOpenGroupInfo = { chatId -> navController.navigate(Routes.groupInfo(chatId)) },
            )
        }

        composable(
            Routes.GROUP_INFO,
            arguments = listOf(navArgument("chatId") { type = NavType.LongType }),
        ) {
            GroupInfoScreen(
                onBack = { navController.popBackStack() },
                // Left or deleted: the chat beneath is gone too, so out to
                // the list rather than back into an empty conversation.
                onGroupGone = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
            )
        }

        composable(Routes.BOARD) {
            BoardScreen(
                onBack = { navController.popBackStack() },
                // A name in an open note is a door (docs/protocol.md,
                // "Board"), and it leads where a name in a message does.
                onOpenChat = openChat,
            )
        }

        composable(
            Routes.OPEN_POLLS,
            arguments = listOf(navArgument("chatId") { type = NavType.LongType }),
        ) { entry ->
            OpenPollsScreen(
                chatId = entry.arguments?.getLong("chatId") ?: 0L,
                onBack = { navController.popBackStack() },
            )
        }

        composable(
            Routes.THREAD,
            arguments = listOf(
                navArgument("chatId") { type = NavType.LongType },
                navArgument("rootId") { type = NavType.LongType },
            ),
        ) { entry ->
            ThreadScreen(
                chatId = entry.arguments?.getLong("chatId") ?: 0L,
                rootId = entry.arguments?.getLong("rootId") ?: 0L,
                onBack = { navController.popBackStack() },
                // The chat beneath is gone too: out to the list.
                onChatGone = { navController.popBackStack(Routes.CHAT_LIST, inclusive = false) },
                onOpenChat = { chatId -> navController.navigate(Routes.chat(chatId)) },
            )
        }

        composable(Routes.STATISTICS) {
            StatisticsScreen(onBack = { navController.popBackStack() })
        }

        composable(Routes.CALL) {
            CallScreen()
        }

        composable(Routes.SETTINGS) {
            SettingsScreen(
                onBack = { navController.popBackStack() },
                onManageFamily = { navController.navigate(Routes.FAMILY_ADMIN) },
                onOpenStatistics = { navController.navigate(Routes.STATISTICS) },
                onNewFamily = { navController.navigate(Routes.NEW_FAMILY) },
                onJoinFamily = { navController.navigate(Routes.JOIN_FAMILY) },
                onLoggedOut = {
                    navController.navigate(Routes.AUTH) {
                        popUpTo(0) { inclusive = true }
                    }
                },
            )
        }

        composable(Routes.FAMILY_ADMIN) {
            FamilyAdminScreen(
                onBack = { navController.popBackStack() },
            )
        }
    }
}
