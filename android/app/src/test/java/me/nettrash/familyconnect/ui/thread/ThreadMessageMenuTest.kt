/*
 * ThreadMessageMenuTest.kt
 * Family Connect (Android)
 *
 * The chat's message menu, in the thread too (#209): an edit tells its
 * dialog whether it landed, and a refused block or report says so instead
 * of reading as done.
 */

package me.nettrash.familyconnect.ui.thread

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
import me.nettrash.familyconnect.data.db.DbTransactions
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.repo.AttachmentRepository
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.GallerySaver
import me.nettrash.familyconnect.data.repo.MediaStaging
import me.nettrash.familyconnect.data.repo.MessageRepository
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.data.repo.TranscriptRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.testutil.FakeAttachmentApi
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeChatApi
import me.nettrash.familyconnect.testutil.FakeChatSocket
import me.nettrash.familyconnect.testutil.FakeConnectivityObserver
import me.nettrash.familyconnect.testutil.FakeFamilyApi
import me.nettrash.familyconnect.testutil.FakePosterCache
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.FakeTranscriptApi
import me.nettrash.familyconnect.testutil.FakeTranscriptSound
import me.nettrash.familyconnect.testutil.RecordingWiper
import me.nettrash.familyconnect.testutil.createTestDb
import me.nettrash.familyconnect.testutil.testChatRepository
import me.nettrash.familyconnect.util.Clock
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class ThreadMessageMenuTest {

    private val dispatcher = StandardTestDispatcher()
    private val repoScope = CoroutineScope(SupervisorJob() + dispatcher)
    private lateinit var db: AppDatabase
    private val chatApi = FakeChatApi()
    private val familyApi = FakeFamilyApi()
    private val attachmentApi = FakeAttachmentApi()
    private val socket = FakeChatSocket()
    private val settings = FakeSettingsRepository(
        SettingsState(serverUrl = "https://chat.example.com", familyStatus = FamilyStatus.MEMBER, myUserId = ME),
    )
    private val app get() = RuntimeEnvironment.getApplication()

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

    private fun TestScope.viewModel(): ThreadViewModel {
        val chatRepository = testChatRepository(chatApi, db.chatDao(), db.messageDao(), socket, repoScope, settings)
        val familyRepository = FamilyRepository(
            familyApi = familyApi,
            authApi = FakeAuthApi(),
            memberDao = db.memberDao(),
            settings = settings,
            sessionRepository = SessionRepository(
                authApi = FakeAuthApi(),
                tokenStore = FakeTokenStore("tok"),
                settings = settings,
                wiper = RecordingWiper(),
                unauthorizedEvents = MutableSharedFlow(),
                scope = repoScope,
            ),
            socket = socket,
            scope = repoScope,
        )
        val messageRepository = MessageRepository(
            appContext = app,
            chatApi = chatApi,
            attachmentApi = attachmentApi,
            messageDao = db.messageDao(),
            chatDao = db.chatDao(),
            socket = socket,
            settings = settings,
            chatRepository = chatRepository,
            posterCache = FakePosterCache(),
            scope = repoScope,
            clock = Clock { NOON },
            pendingAttachmentDao = db.pendingAttachmentDao(),
            staging = MediaStaging(app),
            transactions = DbTransactions.of(db),
        )
        val viewModel = ThreadViewModel(
            appContext = app,
            messageRepository = messageRepository,
            messageDao = db.messageDao(),
            chatDao = db.chatDao(),
            memberDao = db.memberDao(),
            attachmentApi = attachmentApi,
            attachments = AttachmentRepository(
                context = app,
                attachmentApi = attachmentApi,
                settings = settings,
                connectivity = FakeConnectivityObserver(),
                scope = repoScope,
            ),
            gallerySaver = GallerySaver(),
            chatRepository = chatRepository,
            familyRepository = familyRepository,
            settings = settings,
            clock = Clock { NOON },
            transcriptRepository = TranscriptRepository(FakeTranscriptApi(), db.transcriptDao(), FakeTranscriptSound()),
            socket = socket,
            connectivity = FakeConnectivityObserver(),
        )
        viewModel.start(CHAT, ROOT)
        runCurrent()
        return viewModel
    }

    @Test
    fun anEditTellsItsDialogWhetherItLanded() = runTest(dispatcher) {
        val viewModel = viewModel()
        val heard = mutableListOf<Boolean>()

        viewModel.edit(messageId = 41, body = "fixed") { heard += it }
        runCurrent()
        chatApi.editHandler = { _, _ -> ApiResult.HttpError(403, "not_message_author", "no") }
        viewModel.edit(messageId = 41, body = "again") { heard += it }
        runCurrent()

        assertThat(chatApi.edits).containsExactly(41L to "fixed", 41L to "again").inOrder()
        assertThat(heard).containsExactly(true, false).inOrder()
    }

    @Test
    fun aRefusedBlockOrReportSaysSo() = runTest(dispatcher) {
        val viewModel = viewModel()
        val said = mutableListOf<String>()
        backgroundScope.launch { viewModel.transientMessages.collect { said += it } }
        runCurrent()

        familyApi.blockResult = ApiResult.HttpError(500, null, "down")
        viewModel.setBlocked(userId = 9, blocked = true)
        runCurrent()
        var reported = false
        familyApi.reportResult = ApiResult.NetworkError(java.io.IOException("offline"))
        viewModel.report(reportedUserId = 9, reason = "spam", messageId = 41) { reported = true }
        runCurrent()

        assertThat(said).containsExactly(
            app.getString(R.string.e_block_failed),
            app.getString(R.string.e_report_failed),
        ).inOrder()
        assertThat(reported).isFalse()
    }

    private companion object {
        const val ME = 7L
        const val CHAT = 3L
        const val ROOT = 40L
        const val NOON = 1_786_795_200_000L
    }
}
