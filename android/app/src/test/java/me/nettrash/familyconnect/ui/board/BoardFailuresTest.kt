/*
 * BoardFailuresTest.kt
 * Family Connect (Android)
 *
 * The board says what did not happen (#209): a wall that could not be read
 * is not "The board is empty", a move the server refused says so, and a
 * write tells the dialog it came from whether it landed — so the dialog
 * can stay open with the typing in it instead of closing on a note that
 * never appears.
 */

package me.nettrash.familyconnect.ui.board

import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.db.AppDatabase
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.dto.FamilyDto
import me.nettrash.familyconnect.data.net.dto.FamilyMineResponse
import me.nettrash.familyconnect.data.repo.BoardRepository
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.MediaPrep
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.testutil.FakeAttachmentApi
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeBoardApi
import me.nettrash.familyconnect.testutil.FakeChatApi
import me.nettrash.familyconnect.testutil.FakeChatSocket
import me.nettrash.familyconnect.testutil.FakeConnectivityObserver
import me.nettrash.familyconnect.testutil.FakeFamilyApi
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.RecordingWiper
import me.nettrash.familyconnect.testutil.createTestDb
import me.nettrash.familyconnect.testutil.memberDto
import me.nettrash.familyconnect.testutil.testChatRepository
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class BoardFailuresTest {

    private val dispatcher = StandardTestDispatcher()
    private val repoScope = CoroutineScope(SupervisorJob() + dispatcher)
    private lateinit var db: AppDatabase
    private val boardApi = FakeBoardApi()
    private val familyApi = FakeFamilyApi()
    private val socket = FakeChatSocket()
    private val settings = FakeSettingsRepository(
        SettingsState(serverUrl = "https://chat.example.com", familyStatus = FamilyStatus.MEMBER, myUserId = 7),
    )

    @Before
    fun setUp() {
        Dispatchers.setMain(dispatcher)
        db = createTestDb(dispatcher)
    }

    @After
    fun tearDown() {
        repoScope.cancel()
        Dispatchers.resetMain()
        db.close()
    }

    private fun TestScope.viewModel(): BoardViewModel {
        val app = RuntimeEnvironment.getApplication()
        val session = SessionRepository(
            authApi = FakeAuthApi(),
            tokenStore = FakeTokenStore("tok"),
            settings = settings,
            wiper = RecordingWiper(),
            unauthorizedEvents = MutableSharedFlow(),
            scope = repoScope,
        )
        val viewModel = BoardViewModel(
            appContext = app,
            boardRepository = BoardRepository(boardApi, db.noteDao(), db.memberDao(), settings, socket, repoScope),
            familyRepository = FamilyRepository(
                familyApi = familyApi,
                authApi = FakeAuthApi(),
                memberDao = db.memberDao(),
                settings = settings,
                sessionRepository = session,
                socket = socket,
                scope = repoScope,
            ),
            chatRepository = testChatRepository(FakeChatApi(), db.chatDao(), db.messageDao(), socket, repoScope),
            memberDao = db.memberDao(),
            settings = settings,
            attachmentApi = FakeAttachmentApi(),
            mediaPrep = MediaPrep(app, app.contentResolver),
            appScope = repoScope,
            socket = socket,
            connectivity = FakeConnectivityObserver(),
        )
        runCurrent()
        return viewModel
    }

    @Test
    fun aWallThatCouldNotBeReadSaysSoUntilARetryReadsIt() = runTest(dispatcher) {
        familyApi.mineResult = ApiResult.NetworkError(java.io.IOException("offline"))
        boardApi.readFailure = ApiResult.NetworkError(java.io.IOException("offline"))
        val viewModel = viewModel()

        viewModel.refresh()
        runCurrent()
        assertThat(viewModel.loadFailed.value).isTrue()

        familyApi.mineResult = ApiResult.Ok(
            FamilyMineResponse(
                family = FamilyDto(id = 1, name = "Home", joinPolicy = "open", role = "member"),
                members = listOf(memberDto(7)),
            ),
        )
        boardApi.readFailure = null
        viewModel.refresh()
        runCurrent()
        assertThat(viewModel.loadFailed.value).isFalse()
    }

    @Test
    fun aRefusedMoveSaysSo() = runTest(dispatcher) {
        boardApi.patchFailure = ApiResult.HttpError(403, "forbidden", "no")
        val viewModel = viewModel()
        val said = mutableListOf<Int>()
        backgroundScope.launch { viewModel.notices.collect { said += it } }
        runCurrent()

        viewModel.moveNote(id = 3, x = 0.5, y = 0.5)
        runCurrent()

        assertThat(said).containsExactly(R.string.e_board_move_failed)
    }

    @Test
    fun aWriteTellsItsDialogWhetherItLanded() = runTest(dispatcher) {
        val viewModel = viewModel()
        val heard = mutableListOf<Boolean>()

        boardApi.createResult = { ApiResult.HttpError(400, "invalid", "no") }
        viewModel.addNote("milk", "yellow", "medium", "plain", 0.1, 0.1) { heard += it }
        runCurrent()
        boardApi.createResult = null
        viewModel.addNote("milk", "yellow", "medium", "plain", 0.1, 0.1) { heard += it }
        runCurrent()
        boardApi.deleteFailure = ApiResult.NetworkError(java.io.IOException("offline"))
        viewModel.deleteNote(1) { heard += it }
        runCurrent()

        assertThat(heard).containsExactly(false, true, false).inOrder()
    }
}
