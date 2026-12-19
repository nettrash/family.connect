/*
 * FamilyGateScreen.kt
 * Family Connect (Android)
 *
 * Two cards: create a family (become owner) or join one by invite code.
 * The code field uppercases as you type — codes are displayed uppercase
 * everywhere.
 *
 * Also the screen behind "New family…" and "Join another family…" (#88;
 * docs/protocol.md, "Several families"): the same field and button, one
 * card each, under a back arrow — [FamilyGateMode].
 *
 * What stands in the create card's place — the card, a shut server, or the
 * paid-families sentence (#89) — is [CreateDoor]'s decision.
 *
 * iOS counterpart: ios/FamilyConnect/UI/FamilyGate/FamilyGateView.swift
 */

package me.nettrash.familyconnect.ui.familygate

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.Card
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import me.nettrash.familyconnect.ui.components.readableColumn
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.ui.auth.LogOutButton
import me.nettrash.familyconnect.ui.components.BusyButtonContent
import me.nettrash.familyconnect.ui.components.ErrorCard

/** Which card's action is in flight — the VM has one shared busy flag. */
private enum class GateAction { CREATE, JOIN }

/** Which doors the screen offers. */
enum class FamilyGateMode {
    /** No family at all: both cards, today's gate. */
    GATE,

    /** "New family…" from inside the app: the create card, with why. */
    NEW_FAMILY,

    /** "Join another family…": the join card. */
    JOIN_FAMILY,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FamilyGateScreen(
    onJoined: () -> Unit,
    onPending: () -> Unit,
    mode: FamilyGateMode = FamilyGateMode.GATE,
    /** The back arrow of the in-app modes; the gate has none. */
    onBack: () -> Unit = {},
    /** The gate's "Log out" has signed out (#209); the in-app modes have none. */
    onLoggedOut: () -> Unit = {},
    viewModel: FamilyGateViewModel = hiltViewModel(),
) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    // Pure UI state: remember which button was tapped so only that one
    // shows its spinner while the shared busy flag is up.
    var busyAction by remember { mutableStateOf<GateAction?>(null) }

    LaunchedEffect(state.outcome) {
        when (state.outcome) {
            FamilyGateViewModel.Outcome.JOINED -> onJoined()
            FamilyGateViewModel.Outcome.PENDING -> onPending()
            null -> Unit
        }
    }

    val createDoor = CreateDoor.of(mode, state.registrationEnabled, state.mustPayToStart)
    val showsCreate = createDoor != CreateDoor.HIDDEN
    val showsJoin = mode != FamilyGateMode.NEW_FAMILY
    Scaffold(
        topBar = {
            if (mode != FamilyGateMode.GATE) {
                TopAppBar(
                    title = {},
                    navigationIcon = {
                        IconButton(onClick = onBack) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = stringResource(R.string.s_back))
                        }
                    },
                )
            }
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .imePadding()
                .readableColumn()
                .padding(24.dp),
        ) {
            Text(
                text = stringResource(
                    when (mode) {
                        FamilyGateMode.GATE -> R.string.s_your_family
                        FamilyGateMode.NEW_FAMILY -> R.string.s_create_a_family
                        FamilyGateMode.JOIN_FAMILY -> R.string.s_join_with_an_invite_code
                    },
                ),
                style = MaterialTheme.typography.headlineMedium,
            )
            if (mode != FamilyGateMode.JOIN_FAMILY) {
                Spacer(Modifier.height(4.dp))
                Text(
                    text = stringResource(
                        if (mode == FamilyGateMode.NEW_FAMILY) {
                            R.string.s_new_family_explanation
                        } else {
                            R.string.s_start_a_new_family_space_or_join_one_you_were_invited_to
                        },
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            // Last message is remembered so the exit animation still has
            // content to draw while shrinking (same trick as OfflineBanner).
            val lastError = remember { mutableStateOf("") }
            state.generalError?.let { lastError.value = it }
            AnimatedVisibility(
                visible = state.generalError != null,
                enter = expandVertically() + fadeIn(),
                exit = shrinkVertically() + fadeOut(),
            ) {
                Column {
                    Spacer(Modifier.height(12.dp))
                    ErrorCard(message = lastError.value)
                }
            }

            Spacer(Modifier.height(24.dp))
            // A server closed to NEW families (docs/protocol.md, "Starting
            // a family") shows the door shut, and where to build one's own,
            // instead of a Create card that would end in a 403 after
            // somebody has typed a name. Joining stays: the families
            // already here are what the server is for.
            //
            // `registration` is about an account's FIRST family only: "New
            // Family…" is the separate `member_families` door, which the
            // switcher offers only while it is open (docs/protocol.md,
            // "Several families").
            //
            // A server that charges for families, to a caller with no active
            // subscription, gets the sentence in the same place — on the gate
            // and behind "New family…" alike (docs/protocol.md, "Paid
            // families"). CreateDoor holds the order.
            if (createDoor == CreateDoor.CLOSED_SERVER) {
                ClosedServerCard()
            } else if (createDoor == CreateDoor.CANNOT_START_HERE) {
                CannotStartHereCard()
            } else if (createDoor == CreateDoor.OPEN) Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(16.dp)) {
                    Text(stringResource(R.string.s_create_a_family), style = MaterialTheme.typography.titleMedium)
                    Spacer(Modifier.height(12.dp))
                    OutlinedTextField(
                        value = state.familyName,
                        onValueChange = viewModel::onFamilyNameChange,
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text(stringResource(R.string.s_family_name)) },
                        singleLine = true,
                        isError = state.nameError != null,
                        supportingText = state.nameError?.let { { Text(it) } },
                    )
                    Spacer(Modifier.height(12.dp))
                    Button(
                        onClick = {
                            busyAction = GateAction.CREATE
                            viewModel.createFamily()
                        },
                        enabled = !state.busy,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        BusyButtonContent(
                            label = stringResource(R.string.s_create),
                            busy = state.busy && busyAction == GateAction.CREATE,
                        )
                    }
                }
            }

            if (showsJoin) {
                if (showsCreate) Spacer(Modifier.height(16.dp))
                Card(modifier = Modifier.fillMaxWidth()) {
                    Column(modifier = Modifier.padding(16.dp)) {
                        Text(stringResource(R.string.s_join_with_an_invite_code), style = MaterialTheme.typography.titleMedium)
                        Spacer(Modifier.height(12.dp))
                        OutlinedTextField(
                            value = state.inviteCode,
                            onValueChange = viewModel::onInviteCodeChange,
                            modifier = Modifier.fillMaxWidth(),
                            label = { Text(stringResource(R.string.s_invite_code)) },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(
                                capitalization = KeyboardCapitalization.Characters,
                            ),
                            isError = state.codeError != null,
                            supportingText = state.codeError?.let { { Text(it) } },
                        )
                        Spacer(Modifier.height(12.dp))
                        // Tonal: creating is the primary path, joining the
                        // secondary one — same actions, quieter emphasis.
                        FilledTonalButton(
                            onClick = {
                                busyAction = GateAction.JOIN
                                viewModel.join()
                            },
                            enabled = !state.busy,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            BusyButtonContent(
                                label = stringResource(R.string.s_join),
                                busy = state.busy && busyAction == GateAction.JOIN,
                            )
                        }
                    }
                }
            }

            // The deadline, said before it is met: this server removes an
            // account that stays without a family past its grace
            // (docs/protocol.md, "Accounts without a family"). 0 is a
            // server that never does, and says nothing. Only on the gate:
            // an account already in a family has no deadline.
            if (mode == FamilyGateMode.GATE && state.familylessAccountTtlDays > 0) {
                Spacer(Modifier.height(12.dp))
                Text(
                    pluralStringResource(
                        R.plurals.s_familyless_grace,
                        state.familylessAccountTtlDays,
                        state.familylessAccountTtlDays,
                    ),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(horizontal = 4.dp),
                )
            }

            // The way out for the wrong account or the wrong server (#209),
            // as on iPhone — only on the gate: inside the app, Settings has it.
            if (mode == FamilyGateMode.GATE) {
                Spacer(Modifier.height(24.dp))
                LogOutButton(
                    onLoggedOut = onLoggedOut,
                    modifier = Modifier.align(Alignment.CenterHorizontally),
                )
            }
        }
    }
}

/**
 * What stands where "Create a family" would on a server that charges for
 * new families, to somebody without an active subscription (docs/protocol.md,
 * "Paid families"): the card's own heading, and the one sentence that a new
 * family cannot be started from this app. Nothing to tap and nowhere named —
 * Google Play's payments policy forbids steering a buyer to another way of
 * paying, so this says no more than that.
 */
@Composable
private fun CannotStartHereCard() {
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(modifier = Modifier.padding(16.dp)) {
            Text(stringResource(R.string.s_create_a_family), style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(8.dp))
            Text(
                stringResource(R.string.s_gate_cannot_start_here),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * The project's home — the server and its install notes. Shown by the
 * family gate when a server takes no new families, as the way to run
 * one's own. iOS counterpart: `AppVersion.repositoryURL`.
 */
internal const val PROJECT_REPOSITORY_URL = "https://github.com/nettrash/family.connect"

/**
 * What stands where "Create a family" would on a server that takes no
 * new families: why the door is shut, and the way to a server of one's
 * own — the project repository, which holds the server and how to run it.
 */
@Composable
private fun ClosedServerCard() {
    val uriHandler = LocalUriHandler.current
    Card(modifier = Modifier.fillMaxWidth()) {
        Column(modifier = Modifier.padding(16.dp)) {
            Text(stringResource(R.string.s_no_new_families_title), style = MaterialTheme.typography.titleMedium)
            Spacer(Modifier.height(8.dp))
            Text(
                stringResource(R.string.s_no_new_families_body),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(12.dp))
            Button(
                // A device with nothing to open a web link is not this
                // screen's problem to crash over; the address is also in
                // the body's spirit — the user can find the project by name.
                onClick = { val _ = runCatching { uriHandler.openUri(PROJECT_REPOSITORY_URL) } },
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(stringResource(R.string.s_run_your_own_server))
            }
        }
    }
}
