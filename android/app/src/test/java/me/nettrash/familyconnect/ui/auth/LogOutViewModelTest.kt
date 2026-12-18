/*
 * LogOutViewModelTest.kt
 * Family Connect (Android)
 *
 * "Log out" on "Your family" and "Waiting for approval" (#209): the session
 * is gone when it says DONE, and a second tap while it runs asks nothing
 * more of the server.
 */

package me.nettrash.familyconnect.ui.auth

import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.RecordingWiper
import org.junit.After
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class LogOutViewModelTest {

    private val dispatcher = StandardTestDispatcher()
    private val authApi = FakeAuthApi()
    private val tokenStore = FakeTokenStore("tok")
    private val settings = FakeSettingsRepository(
        SettingsState(serverUrl = "https://chat.example.com", familyStatus = FamilyStatus.PENDING),
    )

    @Before
    fun setUp() {
        Dispatchers.setMain(dispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun newViewModel() = LogOutViewModel(
        SessionRepository(
            authApi = authApi,
            tokenStore = tokenStore,
            settings = settings,
            wiper = RecordingWiper(),
            unauthorizedEvents = MutableSharedFlow(),
            scope = CoroutineScope(dispatcher),
        ),
    )

    @Test
    fun logOutForgetsTheSessionAndThenSaysDone() = runTest(dispatcher) {
        val viewModel = newViewModel()
        assertThat(viewModel.phase.value).isEqualTo(LogOutViewModel.Phase.IDLE)

        viewModel.logout()
        assertThat(viewModel.phase.value).isEqualTo(LogOutViewModel.Phase.LOGGING_OUT)
        advanceUntilIdle()

        assertThat(viewModel.phase.value).isEqualTo(LogOutViewModel.Phase.DONE)
        assertThat(tokenStore.token).isNull()
        assertThat(authApi.logoutCalls).isEqualTo(1)
    }

    @Test
    fun aSecondTapWhileLoggingOutDoesNothingMore() = runTest(dispatcher) {
        val viewModel = newViewModel()

        viewModel.logout()
        viewModel.logout()
        advanceUntilIdle()
        viewModel.logout()
        advanceUntilIdle()

        assertThat(authApi.logoutCalls).isEqualTo(1)
        assertThat(viewModel.phase.value).isEqualTo(LogOutViewModel.Phase.DONE)
    }
}
