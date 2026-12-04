/*
 * SessionRepositoryTest.kt
 * Family Connect (Android)
 *
 * Session semantics: snapshot → start-route mapping, the protocol's
 * "wipe local state but KEEP the server URL" rule, the global 401 →
 * Expired propagation, and the predefined-default-server adoption (store
 * builds boot straight to AUTH; a stored URL always beats the default).
 * Plain JVM — every dependency is a fake.
 */

package me.nettrash.familyconnect.data.repo

import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.dto.AuthResponse
import me.nettrash.familyconnect.data.net.dto.FamilyDto
import me.nettrash.familyconnect.data.net.dto.MeResponse
import me.nettrash.familyconnect.data.net.dto.PendingJoinRequestDto
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.navigation.Routes
import me.nettrash.familyconnect.navigation.startDestinationFor
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.RecordingWiper
import me.nettrash.familyconnect.testutil.userDto
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import me.nettrash.familyconnect.data.settings.DataStoreSettingsRepository
import me.nettrash.familyconnect.data.settings.ReactionRecents
import me.nettrash.familyconnect.data.settings.ReactionUse
import me.nettrash.familyconnect.data.settings.SettingsRepository

@OptIn(ExperimentalCoroutinesApi::class)
class SessionRepositoryTest {
    @get:Rule
    val folder = TemporaryFolder()


    private val dispatcher = StandardTestDispatcher()

    // Foreground scope, not backgroundScope — advanceUntilIdle skips
    // background-only work, which would starve the 401 collector.
    private val repoScope = CoroutineScope(dispatcher + SupervisorJob())
    private val authApi = FakeAuthApi()
    private val tokenStore = FakeTokenStore()
    private val settings = FakeSettingsRepository()
    private val wiper = RecordingWiper()
    private val unauthorized = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

    private fun TestScope.newRepository(
        defaultServerUrl: String? = null,
        settingsRepository: SettingsRepository = settings,
    ): SessionRepository {
        val repository = SessionRepository(
            authApi = authApi,
            tokenStore = tokenStore,
            settings = settingsRepository,
            wiper = wiper,
            unauthorizedEvents = unauthorized,
            scope = repoScope,
            defaultServerUrl = { defaultServerUrl },
        )
        runCurrent() // let the 401 collector subscribe
        return repository
    }

    private val family = FamilyDto(id = 3, name = "The Smiths", joinPolicy = "approval")

    // -- Snapshot → route mapping ------------------------------------------------

    @Test
    fun snapshotStatusIsDerivedAndMapsToStartRoutes() = runTest(dispatcher) {
        val repository = newRepository()

        // No server URL saved at all.
        assertThat(repository.snapshot().status).isEqualTo(FamilyStatus.NO_SERVER)
        assertThat(startDestinationFor(FamilyStatus.NO_SERVER)).isEqualTo(Routes.SERVER_SETUP)

        // URL but no token.
        settings.setServerUrl("https://chat.example.com")
        assertThat(repository.snapshot().status).isEqualTo(FamilyStatus.NO_TOKEN)
        assertThat(startDestinationFor(FamilyStatus.NO_TOKEN)).isEqualTo(Routes.AUTH)

        // Token, no family.
        tokenStore.save("tok")
        assertThat(repository.snapshot().status).isEqualTo(FamilyStatus.NONE)
        assertThat(startDestinationFor(FamilyStatus.NONE)).isEqualTo(Routes.FAMILY_GATE)

        settings.setFamilyStatus(FamilyStatus.PENDING)
        assertThat(startDestinationFor(repository.snapshot().status)).isEqualTo(Routes.WAITING)

        settings.setFamilyStatus(FamilyStatus.MEMBER)
        assertThat(startDestinationFor(repository.snapshot().status)).isEqualTo(Routes.CHAT_LIST)

        settings.setFamilyStatus(FamilyStatus.OWNER)
        assertThat(startDestinationFor(repository.snapshot().status)).isEqualTo(Routes.CHAT_LIST)
    }

    @Test
    fun canChatRequiresTokenAndMembership() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        tokenStore.save("tok")

        settings.setFamilyStatus(FamilyStatus.PENDING)
        assertThat(repository.snapshot().canChat).isFalse()

        settings.setFamilyStatus(FamilyStatus.MEMBER)
        assertThat(repository.snapshot().canChat).isTrue()

        tokenStore.clear()
        assertThat(repository.snapshot().canChat).isFalse()
    }

    // -- Predefined default server (store builds) ----------------------------------

    @Test
    fun bootAdoptsTheCompiledInDefaultServerWhenNothingIsStored() = runTest(dispatcher) {
        val repository = newRepository(defaultServerUrl = "https://fc.nettrash.me")

        val snapshot = repository.snapshot()

        // Straight past server setup: only the token is missing now.
        assertThat(snapshot.status).isEqualTo(FamilyStatus.NO_TOKEN)
        assertThat(startDestinationFor(snapshot.status)).isEqualTo(Routes.AUTH)
        assertThat(snapshot.serverUrl).isEqualTo("https://fc.nettrash.me")
        // Persisted, not just reported — the next boot reads it from settings.
        assertThat(settings.state.first().serverUrl).isEqualTo("https://fc.nettrash.me")
    }

    @Test
    fun compiledInDefaultIsNormalizedExactlyLikeTypedInput() = runTest(dispatcher) {
        val repository = newRepository(defaultServerUrl = "fc.nettrash.me/")

        assertThat(repository.snapshot().serverUrl).isEqualTo("https://fc.nettrash.me")
    }

    @Test
    fun withoutACompiledInDefaultFirstRunStillGoesToServerSetup() = runTest(dispatcher) {
        val repository = newRepository() // generic source build

        val snapshot = repository.snapshot()

        assertThat(snapshot.status).isEqualTo(FamilyStatus.NO_SERVER)
        assertThat(startDestinationFor(snapshot.status)).isEqualTo(Routes.SERVER_SETUP)
        assertThat(settings.state.first().serverUrl).isNull()
    }

    @Test
    fun anUnparseableCompiledInDefaultIsIgnored() = runTest(dispatcher) {
        val repository = newRepository(defaultServerUrl = "http://") // normalize() → null

        assertThat(repository.snapshot().status).isEqualTo(FamilyStatus.NO_SERVER)
        assertThat(settings.state.first().serverUrl).isNull()
    }

    @Test
    fun storedUrlAlwaysWinsOverTheCompiledInDefault() = runTest(dispatcher) {
        settings.setServerUrl("https://my-own-box.example.com")
        val repository = newRepository(defaultServerUrl = "https://fc.nettrash.me")

        val snapshot = repository.snapshot()

        assertThat(snapshot.serverUrl).isEqualTo("https://my-own-box.example.com")
        assertThat(settings.state.first().serverUrl).isEqualTo("https://my-own-box.example.com")
    }

    @Test
    fun changingTheServerAfterAdoptionOverridesTheDefaultPersistently() = runTest(dispatcher) {
        val repository = newRepository(defaultServerUrl = "https://fc.nettrash.me")
        repository.snapshot() // boot: adopts the default

        // The server-setup save path (what "Use a different server" leads to).
        settings.setServerUrl("https://my-own-box.example.com")

        assertThat(repository.snapshot().serverUrl).isEqualTo("https://my-own-box.example.com")
        assertThat(settings.state.first().serverUrl).isEqualTo("https://my-own-box.example.com")
    }

    // -- clearSession -------------------------------------------------------------

    @Test
    fun clearSessionWipesEverythingButKeepsTheServerUrl() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        settings.setProfile(7, "anna", "Anna", 0)
        settings.setFamilyStatus(FamilyStatus.OWNER)
        settings.setFamilyName("The Smiths")
        tokenStore.save("tok")

        repository.clearSession()

        assertThat(tokenStore.token).isNull()
        assertThat(wiper.wipeCount).isEqualTo(1)
        val state = settings.state.first()
        assertThat(state.serverUrl).isEqualTo("https://chat.example.com") // kept!
        assertThat(state.myUserId).isNull()
        assertThat(state.familyName).isNull()
        assertThat(state.familyStatus).isEqualTo(FamilyStatus.NONE)
    }

    // -- 401 propagation --------------------------------------------------------------

    @Test
    fun unauthorizedEventClearsTheSessionAndEmitsExpired() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        tokenStore.save("tok")

        val event = async { repository.sessionEvents.first() }
        runCurrent()

        unauthorized.tryEmit(Unit)
        advanceUntilIdle()

        assertThat(event.await()).isEqualTo(SessionEvent.Expired)
        assertThat(tokenStore.token).isNull()
        assertThat(wiper.wipeCount).isEqualTo(1)
        assertThat(settings.state.first().serverUrl).isEqualTo("https://chat.example.com")
    }

    @Test
    fun signOutClearsPersistedReactionRecents() = runTest(dispatcher) {
        checkRecentReactionsClearOnSessionEnd(expire = false)
    }

    @Test
    fun unauthorizedEventClearsPersistedReactionRecents() = runTest(dispatcher) {
        checkRecentReactionsClearOnSessionEnd(expire = true)
    }

    private suspend fun TestScope.checkRecentReactionsClearOnSessionEnd(expire: Boolean) {
        val store = PreferenceDataStoreFactory.create(scope = backgroundScope) {
            folder.root.resolve("reaction-settings.preferences_pb")
        }
        val settings = DataStoreSettingsRepository(store)
        val repository = newRepository(settingsRepository = settings)
        val url = "https://chat.example.com"
        val owner = ReactionRecents.Scope(url, 7)
        settings.setServerUrl(url)
        settings.setProfile(7, "anna", "Anna", 0)
        tokenStore.save("tok")
        settings.recordRecentReaction(owner, "🔥")
        assertThat(settings.reactionRecents.first().choices).containsExactly("🔥")
        // The usage record (#135) is the same person's, and goes the same way.
        settings.recordReactionUse(owner, "🔥")
        assertThat(settings.reactionUsage.first()).containsExactly(ReactionUse("🔥", 1))

        if (expire) {
            val expired = async { repository.sessionEvents.first() }
            runCurrent()
            unauthorized.emit(Unit)
            assertThat(expired.await()).isEqualTo(SessionEvent.Expired)
        } else {
            repository.logout()
        }

        settings.recordRecentReaction(owner, "👍")
        assertThat(settings.reactionRecents.first()).isEqualTo(ReactionRecents())
        settings.recordReactionUse(owner, "🚀")
        assertThat(settings.reactionUsage.first()).isEmpty()
        settings.setProfile(7, "anna", "Anna", 0)
        assertThat(settings.reactionRecents.first()).isEqualTo(ReactionRecents(owner))
        assertThat(settings.reactionUsage.first()).isEmpty()
    }

    // -- Auth flow ------------------------------------------------------------------------

    /**
     * `blocked_user_ids` is "the one read in this protocol where absence is
     * not allowed to mean 'leave what you hold alone'" (docs/protocol.md,
     * `GET /me`). A guard skipping the empty case is the bug that clause
     * exists to prevent: the last unblock would never reach a second
     * device, and the block would appear to be stuck on forever.
     */
    @Test
    fun refreshMeReplacesTheBlockListEvenWhenItArrivesEmpty() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        settings.setBlockedUserIds(setOf(11L, 14L))
        authApi.meResult = ApiResult.Ok(
            MeResponse(
                user = userDto(7, "anna"),
                family = family,
                role = "member",
                blockedUserIds = emptyList(),
            ),
        )

        repository.refreshMe()

        assertThat(settings.current.blockedUserIds).isEmpty()
        // And it was WRITTEN, not merely left alone by luck.
        assertThat(settings.blockedWrites.last()).isEmpty()
    }

    /** The ordinary direction, so the test above is pinned to emptiness. */
    @Test
    fun refreshMeStoresTheBlockListItIsGiven() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        authApi.meResult = ApiResult.Ok(
            MeResponse(
                user = userDto(7, "anna"),
                family = family,
                role = "member",
                blockedUserIds = listOf(11L, 14L),
            ),
        )

        repository.refreshMe()

        assertThat(settings.current.blockedUserIds).containsExactly(11L, 14L)
    }

    /**
     * `family_registration_enabled` (docs/protocol.md, "Starting a
     * family") is what the family gate reads to decide between a Create
     * card and directions to run one's own server, so `/me` has to land
     * it in settings in BOTH directions — a server that reopens must
     * bring Create back on the next refresh, not the next reinstall.
     */
    /**
     * The operator's half of the daily greeting. One line carries it from
     * the wire to the flag the family's switch is drawn against; dropping
     * that line disables the switch on every device with every other test
     * green, which is why it has one of its own.
     */
    @Test
    fun refreshMeRecordsWhetherTheServerPostsGreetings() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        assertThat(settings.current.greetingsEnabled).isFalse()

        authApi.meResult = ApiResult.Ok(
            MeResponse(user = userDto(7, "anna"), greetingsEnabled = true),
        )
        repository.refreshMe()
        assertThat(settings.current.greetingsEnabled).isTrue()

        // And off again: a server that stopped is a server that stopped.
        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7, "anna")))
        repository.refreshMe()
        assertThat(settings.current.greetingsEnabled).isFalse()
    }

    @Test
    fun refreshMeRecordsWhetherTheServerTakesNewFamilies() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        assertThat(settings.current.familyRegistrationEnabled).isTrue()

        authApi.meResult = ApiResult.Ok(
            MeResponse(user = userDto(7, "anna"), familyRegistrationEnabled = false),
        )
        repository.refreshMe()
        assertThat(settings.current.familyRegistrationEnabled).isFalse()

        authApi.meResult = ApiResult.Ok(
            MeResponse(user = userDto(7, "anna"), familyRegistrationEnabled = true),
        )
        repository.refreshMe()
        assertThat(settings.current.familyRegistrationEnabled).isTrue()
    }

    /** The grace an account without a family gets rides `/me` the same way, 0 meaning never. */
    @Test
    fun refreshMeRecordsTheGraceAnAccountWithoutAFamilyGets() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        assertThat(settings.current.familylessAccountTtlDays).isEqualTo(0)

        authApi.meResult = ApiResult.Ok(
            MeResponse(user = userDto(7, "anna"), familylessAccountTtlDays = 7),
        )
        repository.refreshMe()
        assertThat(settings.current.familylessAccountTtlDays).isEqualTo(7)

        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7, "anna")))
        repository.refreshMe()
        assertThat(settings.current.familylessAccountTtlDays).isEqualTo(0)
    }

    @Test
    fun loginStoresTokenRefreshesMeAndRegistersDevice() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        authApi.loginResult = ApiResult.Ok(AuthResponse(token = "fresh-token", user = userDto(7, "anna")))
        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7, "anna"), family = family, role = "member"))

        val result = repository.login("anna", "password123")

        assertThat(tokenStore.token).isEqualTo("fresh-token")
        assertThat(authApi.meCalls).isEqualTo(1)
        assertThat(authApi.deviceCalls).isEqualTo(1)
        // No Firebase in tests (provider yields null) → the protocol's
        // null-token device row; the returned device_id is persisted so
        // logout can DELETE /devices/{id}.
        assertThat(authApi.deviceRegistrations).containsExactly(null as String?)
        assertThat(settings.current.pushDeviceId).isEqualTo(1L)
        val snapshot = (result as ApiResult.Ok).value
        assertThat(snapshot.status).isEqualTo(FamilyStatus.MEMBER)
        assertThat(snapshot.familyName).isEqualTo("The Smiths")
    }

    @Test
    fun registerFailurePassesTheHttpErrorThrough() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        authApi.registerResult = ApiResult.HttpError(409, "username_taken", "username is already in use")

        val result = repository.register("anna", "Anna", "password123")

        assertThat(result).isInstanceOf(ApiResult.HttpError::class.java)
        assertThat((result as ApiResult.HttpError).code).isEqualTo("username_taken")
        assertThat(tokenStore.token).isNull()
        assertThat(authApi.deviceCalls).isEqualTo(0)
    }

    // -- refreshMe reconciliation ---------------------------------------------------------------

    @Test
    fun refreshMeMapsFamilyRoleAndPendingOntoStatus() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        tokenStore.save("tok")

        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7), family = family, role = "owner"))
        assertThat((repository.refreshMe() as ApiResult.Ok).value.status).isEqualTo(FamilyStatus.OWNER)

        authApi.meResult = ApiResult.Ok(
            MeResponse(
                user = userDto(7),
                pendingJoinRequest = PendingJoinRequestDto(3, "The Smiths", "2026-08-19T10:00:00Z"),
            ),
        )
        assertThat((repository.refreshMe() as ApiResult.Ok).value.status).isEqualTo(FamilyStatus.PENDING)
    }

    @Test
    fun pendingToNoneEmitsJoinRequestRejected() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        tokenStore.save("tok")
        settings.setFamilyStatus(FamilyStatus.PENDING)

        val event = async { repository.sessionEvents.first() }
        runCurrent()

        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7))) // no family, no request
        repository.refreshMe()
        advanceUntilIdle()

        assertThat(event.await()).isEqualTo(SessionEvent.JoinRequestRejected)
    }

    @Test
    fun memberToNoneEmitsRemovedFromFamilyAndWipes() = runTest(dispatcher) {
        val repository = newRepository()
        settings.setServerUrl("https://chat.example.com")
        tokenStore.save("tok")
        settings.setFamilyStatus(FamilyStatus.MEMBER)

        val event = async { repository.sessionEvents.first() }
        runCurrent()

        authApi.meResult = ApiResult.Ok(MeResponse(user = userDto(7)))
        repository.refreshMe()
        advanceUntilIdle()

        assertThat(event.await()).isEqualTo(SessionEvent.RemovedFromFamily)
        assertThat(wiper.wipeCount).isEqualTo(1)
    }
}
