/*
 * LogOut.kt
 * Family Connect (Android)
 *
 * "Log out" on the screens before the family UI — "Your family" and
 * "Waiting for approval" (#209). Without it somebody signed in to the wrong
 * account or server, or whose join request is never answered, could get
 * out only by clearing the app's data. As on iPhone, a plain button at the
 * bottom with no question first: nothing is lost here, since there is no
 * family and so no messages on this device yet — signing in again is all
 * it costs. Settings asks first, because there it removes the messages.
 *
 * iOS counterparts: the "Log out" buttons in
 * ios/FamilyConnect/Views/FamilyGateView.swift and PendingApprovalView.swift
 */

package me.nettrash.familyconnect.ui.auth

import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.ui.components.BusyButtonContent
import javax.inject.Inject

@HiltViewModel
class LogOutViewModel @Inject constructor(
    private val sessionRepository: SessionRepository,
) : ViewModel() {

    enum class Phase { IDLE, LOGGING_OUT, DONE }

    private val _phase = MutableStateFlow(Phase.IDLE)
    val phase: StateFlow<Phase> = _phase

    /**
     * Sign out: the server is told when it can be reached, and this device
     * forgets the session either way ([SessionRepository.logout]). A second
     * tap while that runs does nothing.
     */
    fun logout() {
        if (_phase.value != Phase.IDLE) return
        _phase.value = Phase.LOGGING_OUT
        viewModelScope.launch {
            sessionRepository.logout()
            _phase.value = Phase.DONE
        }
    }
}

/**
 * The button. [onLoggedOut] runs once the session is gone, to take the
 * app back to sign-in. Busy while the server is being told, which offline
 * can take a few seconds.
 */
@Composable
fun LogOutButton(
    onLoggedOut: () -> Unit,
    modifier: Modifier = Modifier,
    viewModel: LogOutViewModel = hiltViewModel(),
) {
    val phase by viewModel.phase.collectAsStateWithLifecycle()
    LaunchedEffect(phase) {
        if (phase == LogOutViewModel.Phase.DONE) onLoggedOut()
    }
    TextButton(
        onClick = viewModel::logout,
        enabled = phase == LogOutViewModel.Phase.IDLE,
        colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
        modifier = modifier,
    ) {
        BusyButtonContent(
            label = stringResource(R.string.s_log_out),
            busy = phase == LogOutViewModel.Phase.LOGGING_OUT,
        )
    }
}
