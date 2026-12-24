/*
 * SettingsDialogsTest.kt
 * Family Connect (Android)
 *
 * Change password, Leave family and Delete account keep their dialog open
 * while the request runs and say a refusal INSIDE it (#209) — not on the
 * page's error card at the top of a long page, out of view, after the
 * dialog had closed and taken a typed password with it. The assistant's
 * answers say theirs in a snackbar, for the same reason (#258).
 */

package me.nettrash.familyconnect.ui.settings

import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.db.AppDatabase
import me.nettrash.familyconnect.data.net.ApiClient
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.repo.AvatarSource
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeAvatarApi
import me.nettrash.familyconnect.testutil.FakeChatSocket
import me.nettrash.familyconnect.testutil.FakeFamilyApi
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.RecordingWiper
import me.nettrash.familyconnect.testutil.createTestDb
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class SettingsDialogsTest {

    private val dispatcher = StandardTestDispatcher()
    private val scope = CoroutineScope(SupervisorJob() + dispatcher)
    private lateinit var db: AppDatabase
    private val authApi = FakeAuthApi()
    private val familyApi = FakeFamilyApi()
    private val settings = FakeSettingsRepository(
        SettingsState(serverUrl = "https://chat.example.com", familyStatus = FamilyStatus.MEMBER, myUserId = 7),
    )
    private val app get() = RuntimeEnvironment.getApplication()

    @Before
    fun setUp() {
        Dispatchers.setMain(dispatcher)
        db = createTestDb(dispatcher)
    }

    @After
    fun tearDown() {
        scope.cancel()
        Dispatchers.resetMain()
        db.close()
    }

    private fun viewModel(): SettingsViewModel {
        val session = SessionRepository(
            authApi = authApi,
            tokenStore = FakeTokenStore("tok"),
            settings = settings,
            wiper = RecordingWiper(),
            unauthorizedEvents = MutableSharedFlow(),
            scope = scope,
        )
        return SettingsViewModel(
            appContext = app,
            sessionRepository = session,
            authApi = authApi,
            familyRepository = FamilyRepository(
                familyApi = familyApi,
                authApi = authApi,
                memberDao = db.memberDao(),
                settings = settings,
                sessionRepository = session,
                socket = FakeChatSocket(),
                scope = scope,
            ),
            settings = settings,
            avatarApi = FakeAvatarApi(),
            avatarSource = AvatarSource { null },
        )
    }

    @Test
    fun aWrongCurrentPasswordIsSaidInTheDialog() = runTest(dispatcher) {
        authApi.changePasswordHandler = { _, _ -> ApiResult.HttpError(401, "invalid_credentials", "wrong") }
        val viewModel = viewModel()
        runCurrent()

        viewModel.changePassword("old-typo", "new-password")
        runCurrent()

        val state = viewModel.state.value
        assertThat(state.dialogError).isEqualTo(app.getString(R.string.e_wrong_current_password))
        assertThat(state.error).isNull()
        assertThat(state.passwordChanged).isFalse()
        assertThat(state.busy).isFalse()

        viewModel.dismissDialogError()
        assertThat(viewModel.state.value.dialogError).isNull()
    }

    @Test
    fun aChangedPasswordClosesTheDialogOnce() = runTest(dispatcher) {
        val viewModel = viewModel()
        runCurrent()

        viewModel.changePassword("old-password", "new-password")
        runCurrent()
        assertThat(viewModel.state.value.passwordChanged).isTrue()
        assertThat(viewModel.state.value.dialogError).isNull()

        viewModel.acknowledgePasswordChanged()
        assertThat(viewModel.state.value.passwordChanged).isFalse()
    }

    @Test
    fun leavingOfflineIsSaidInTheDialog() = runTest(dispatcher) {
        familyApi.leaveResult = ApiResult.NetworkError(java.io.IOException("offline"))
        val viewModel = viewModel()
        runCurrent()

        viewModel.leaveFamily()
        runCurrent()

        val state = viewModel.state.value
        assertThat(state.dialogError).isEqualTo(app.getString(R.string.e_unreachable))
        assertThat(state.error).isNull()
        assertThat(state.leftFamily).isFalse()
        assertThat(state.busy).isFalse()
    }

    @Test
    fun aWrongPasswordForDeletingIsSaidInTheDialog() = runTest(dispatcher) {
        authApi.deleteAccountResult = ApiResult.HttpError(401, ApiClient.INVALID_CREDENTIALS, "wrong")
        val viewModel = viewModel()
        runCurrent()

        viewModel.deleteAccount("typo")
        runCurrent()

        val state = viewModel.state.value
        assertThat(state.dialogError).isEqualTo(app.getString(R.string.e_wrong_password))
        assertThat(state.error).isNull()
        assertThat(state.loggedOut).isFalse()
    }

    /**
     * #258 (a11): Stop sending my messages and Stop lookups sit far down
     * the page. A failure is said where the reader is — the snackbar —
     * not on the error card at the top, out of view.
     */
    @Test
    fun anAssistantAnswerThatDidNotSaveIsNotSentToTheTopOfThePage() = runTest(dispatcher) {
        authApi.assistantConsentResult = ApiResult.NetworkError(java.io.IOException("offline"))
        authApi.lookupConsentResult = ApiResult.NetworkError(java.io.IOException("offline"))
        val viewModel = viewModel()
        runCurrent()
        val couldNotSave = app.getString(R.string.s_couldnt_save_your_answer)

        viewModel.setAssistantConsent(false)
        runCurrent()
        assertThat(viewModel.state.value.assistantError).isEqualTo(couldNotSave)
        assertThat(viewModel.state.value.error).isNull()
        assertThat(viewModel.state.value.busy).isFalse()

        viewModel.dismissAssistantError()
        assertThat(viewModel.state.value.assistantError).isNull()

        viewModel.stopLookups()
        runCurrent()
        assertThat(viewModel.state.value.assistantError).isEqualTo(couldNotSave)
        assertThat(viewModel.state.value.error).isNull()
    }
}
