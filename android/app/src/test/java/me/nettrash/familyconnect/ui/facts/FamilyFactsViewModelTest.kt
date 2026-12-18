/*
 * FamilyFactsViewModelTest.kt
 * Family Connect (Android)
 *
 * The family's own assistant end to end on this device (docs/protocol.md,
 * "The family's own assistant", #168): the new keys decoded with the
 * compatibility defaults and written one at a time; the capability and the
 * owner's two settings mirrored for the chat's menu; the owner's screen
 * drawn from the server's answers; and the facts screen — read on every
 * opening, added to only after the assistant consent, removed from, and
 * every refusal said in words.
 */

package me.nettrash.familyconnect.ui.facts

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
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import me.nettrash.familyconnect.R
import me.nettrash.familyconnect.data.db.AppDatabase
import me.nettrash.familyconnect.data.net.ApiResult
import me.nettrash.familyconnect.data.net.dto.AssistantDto
import me.nettrash.familyconnect.data.net.dto.AssistantFactDto
import me.nettrash.familyconnect.data.net.dto.AssistantFactResponse
import me.nettrash.familyconnect.data.net.dto.AssistantFactsResponse
import me.nettrash.familyconnect.data.net.dto.FamilyDto
import me.nettrash.familyconnect.data.net.dto.FamilyMineResponse
import me.nettrash.familyconnect.data.net.dto.FamilyResponse
import me.nettrash.familyconnect.data.net.dto.PatchFamilyRequest
import me.nettrash.familyconnect.data.repo.FamilyRepository
import me.nettrash.familyconnect.data.repo.FamilyStatus
import me.nettrash.familyconnect.data.repo.SessionRepository
import me.nettrash.familyconnect.data.settings.SettingsState
import me.nettrash.familyconnect.testutil.FakeAuthApi
import me.nettrash.familyconnect.testutil.FakeChatSocket
import me.nettrash.familyconnect.testutil.FakeFamilyApi
import me.nettrash.familyconnect.testutil.FakeSettingsRepository
import me.nettrash.familyconnect.testutil.FakeTokenStore
import me.nettrash.familyconnect.testutil.RecordingWiper
import me.nettrash.familyconnect.testutil.createTestDb
import me.nettrash.familyconnect.testutil.memberDto
import me.nettrash.familyconnect.ui.familyadmin.FamilyAdminViewModel
import org.junit.After
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class FamilyFactsViewModelTest {

    private companion object {
        const val ME = 7L
        const val ANNA = 8L
        const val PROCESSOR = "Microsoft — Azure OpenAI (Sweden Central)"
    }

    private val dispatcher = StandardTestDispatcher()
    private val repoScope = CoroutineScope(dispatcher + SupervisorJob())
    private lateinit var db: AppDatabase
    private val familyApi = FakeFamilyApi()
    private val authApi = FakeAuthApi()
    private val settings = FakeSettingsRepository(
        SettingsState(
            serverUrl = "https://chat.example.com",
            familyStatus = FamilyStatus.MEMBER,
            myUserId = ME,
            assistantProcessor = PROCESSOR,
            assistantFacts = true,
            familyAiFactsEditors = "members",
        ),
    )
    private val app = RuntimeEnvironment.getApplication()

    private val json = Json { ignoreUnknownKeys = true }
    private val houseJson = Json {
        ignoreUnknownKeys = true
        classDiscriminator = "type"
        encodeDefaults = false
    }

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

    private val assistant = AssistantDto(
        userId = 1,
        displayName = "Assistant",
        mention = "@ai",
        processor = PROCESSOR,
        instructions = true,
        facts = true,
    )

    private fun family(
        instructions: String = "",
        facts: Boolean = false,
        editors: String = "owner",
    ) = FamilyDto(
        id = 3,
        name = "The Smiths",
        joinPolicy = "open",
        aiInstructions = instructions,
        aiFacts = facts,
        aiFactsEditors = editors,
    )

    private fun mine(family: FamilyDto, assistant: AssistantDto? = this.assistant) = ApiResult.Ok(
        FamilyMineResponse(
            family = family,
            members = listOf(memberDto(ME, "me", role = "owner"), memberDto(ANNA, "anna")),
            assistant = assistant,
        ),
    )

    private fun fact(id: Long, text: String, by: Long = ME) =
        AssistantFactDto(id = id, text = text, addedBy = by, createdAt = "2026-12-13T10:00:00Z")

    private fun facts(vararg all: AssistantFactDto) = ApiResult.Ok(AssistantFactsResponse(all.toList()))

    private fun familyRepository() = FamilyRepository(
        familyApi = familyApi,
        authApi = authApi,
        memberDao = db.memberDao(),
        settings = settings,
        sessionRepository = SessionRepository(
            authApi = authApi,
            tokenStore = FakeTokenStore("tok"),
            settings = settings,
            wiper = RecordingWiper(),
            unauthorizedEvents = MutableSharedFlow(),
            scope = repoScope,
        ),
        socket = FakeChatSocket(),
        scope = repoScope,
    )

    private fun factsViewModel() = FamilyFactsViewModel(
        appContext = app,
        familyRepository = familyRepository(),
        settings = settings,
    )

    private fun adminViewModel() = FamilyAdminViewModel(
        appContext = app,
        familyRepository = familyRepository(),
        settings = settings,
    )

    // -- The wire ----------------------------------------------------------------------

    @Test
    fun `an older server's family and assistant decode as no instructions and no facts`() {
        val family = json.decodeFromString<FamilyDto>("""{"id": 3, "name": "The Smiths", "join_policy": "open"}""")
        assertThat(family.aiInstructions).isEmpty()
        assertThat(family.aiFacts).isFalse()
        assertThat(family.aiFactsEditors).isEqualTo("owner")
        val old = json.decodeFromString<AssistantDto>("""{"user_id": 1, "display_name": "Assistant", "mention": "@ai"}""")
        assertThat(old.instructions).isFalse()
        assertThat(old.facts).isFalse()
    }

    @Test
    fun `a current server's keys decode`() {
        val family = json.decodeFromString<FamilyDto>(
            """{"id": 3, "name": "The Smiths", "join_policy": "open", "ai_instructions": "Be brief.",
               "ai_facts": true, "ai_facts_editors": "members"}""",
        )
        assertThat(family.aiInstructions).isEqualTo("Be brief.")
        assertThat(family.aiFacts).isTrue()
        assertThat(family.aiFactsEditors).isEqualTo("members")
        val answer = json.decodeFromString<AssistantFactsResponse>(
            """{"facts": [{"id": 9, "text": "Mia is allergic to peanuts.", "added_by": 7,
               "created_at": "2026-12-11T09:00:00Z", "some_future_key": 1}]}""",
        )
        assertThat(answer.facts).containsExactly(
            AssistantFactDto(9, "Mia is allergic to peanuts.", 7, "2026-12-11T09:00:00Z"),
        )
    }

    @Test
    fun `each write sends exactly its own key, and empty instructions are sent to clear them`() {
        assertThat(houseJson.encodeToString(PatchFamilyRequest.aiInstructions("Be brief.")))
            .isEqualTo("""{"ai_instructions":"Be brief."}""")
        assertThat(houseJson.encodeToString(PatchFamilyRequest.aiInstructions("")))
            .isEqualTo("""{"ai_instructions":""}""")
        assertThat(houseJson.encodeToString(PatchFamilyRequest.aiFacts(false)))
            .isEqualTo("""{"ai_facts":false}""")
        assertThat(houseJson.encodeToString(PatchFamilyRequest.aiFactsEditors("members")))
            .isEqualTo("""{"ai_facts_editors":"members"}""")
        assertThat(houseJson.encodeToString(PatchFamilyRequest.aiLookups(true))).doesNotContain("ai_facts")
    }

    // -- The mirror --------------------------------------------------------------------

    @Test
    fun `the family read mirrors the capability and the owner's two settings`() = runTest(dispatcher) {
        settings.setAssistant(null, null)
        familyApi.mineResult = mine(family(facts = true, editors = "members"))

        familyRepository().refreshMine()
        runCurrent()

        assertThat(settings.current.assistantFacts).isTrue()
        assertThat(settings.current.familyAiFacts).isTrue()
        assertThat(settings.current.familyAiFactsEditors).isEqualTo("members")
    }

    @Test
    fun `narrowed elsewhere, or a server without facts, reaches this device`() = runTest(dispatcher) {
        val repository = familyRepository()
        familyApi.mineResult = mine(family(facts = false, editors = "owner"), assistant.copy(facts = false))

        repository.refreshMine()
        runCurrent()

        assertThat(settings.current.assistantFacts).isFalse()
        assertThat(settings.current.familyAiFactsEditors).isEqualTo("owner")

        familyApi.mineResult = mine(family(), assistant = null)
        repository.refreshMine()
        runCurrent()
        assertThat(settings.current.assistantFacts).isFalse()
    }

    // -- The owner's settings ----------------------------------------------------------

    @Test
    fun `the owner's screen reads the instructions, the switch and who may add`() = runTest(dispatcher) {
        settings.setFamilyStatus(FamilyStatus.OWNER)
        familyApi.mineResult = mine(family(instructions = "Be brief.", facts = true, editors = "members"))
        val viewModel = adminViewModel()
        runCurrent()

        val state = viewModel.state.value
        assertThat(state.aiInstructions).isEqualTo("Be brief.")
        assertThat(state.assistantInstructions).isTrue()
        assertThat(state.aiFacts).isTrue()
        assertThat(state.aiFactsEditors).isEqualTo("members")
        assertThat(state.assistantFacts).isTrue()
    }

    @Test
    fun `saving the instructions shows what the server kept`() = runTest(dispatcher) {
        settings.setFamilyStatus(FamilyStatus.OWNER)
        familyApi.mineResult = mine(family())
        val viewModel = adminViewModel()
        runCurrent()
        familyApi.createResult = ApiResult.Ok(FamilyResponse(family(instructions = "Be brief.")))

        viewModel.setAiInstructions("Be brief.")
        runCurrent()

        assertThat(familyApi.aiInstructionsSet).containsExactly("Be brief.")
        assertThat(viewModel.state.value.aiInstructions).isEqualTo("Be brief.")
        assertThat(viewModel.state.value.busy).isFalse()
        assertThat(viewModel.state.value.error).isNull()
    }

    @Test
    fun `the switch and the editors are written one at a time and mirrored`() = runTest(dispatcher) {
        settings.setFamilyStatus(FamilyStatus.OWNER)
        familyApi.mineResult = mine(family())
        val viewModel = adminViewModel()
        runCurrent()

        familyApi.createResult = ApiResult.Ok(FamilyResponse(family(facts = true)))
        viewModel.setAiFacts(true)
        runCurrent()
        familyApi.createResult = ApiResult.Ok(FamilyResponse(family(facts = true, editors = "members")))
        viewModel.setAiFactsEditors("members")
        runCurrent()

        assertThat(familyApi.aiFactsSet).containsExactly(true)
        assertThat(familyApi.aiFactsEditorsSet).containsExactly("members")
        assertThat(viewModel.state.value.aiFacts).isTrue()
        assertThat(viewModel.state.value.aiFactsEditors).isEqualTo("members")
        assertThat(settings.current.familyAiFacts).isTrue()
        assertThat(settings.current.familyAiFactsEditors).isEqualTo("members")
    }

    @Test
    fun `refused instructions are said, and the stored ones stay`() = runTest(dispatcher) {
        settings.setFamilyStatus(FamilyStatus.OWNER)
        familyApi.mineResult = mine(family(instructions = "Be brief."))
        val viewModel = adminViewModel()
        runCurrent()
        familyApi.createResult = ApiResult.HttpError(400, "validation", "too long")

        viewModel.setAiInstructions("x")
        runCurrent()

        assertThat(viewModel.state.value.aiInstructions).isEqualTo("Be brief.")
        assertThat(viewModel.state.value.error).isEqualTo(app.getString(R.string.e_instructions_too_long))
    }

    // -- The facts screen --------------------------------------------------------------

    @Test
    fun `the list is read on every opening, oldest first as the server sent it`() = runTest(dispatcher) {
        familyApi.factsResult = facts(fact(1, "Mia is 7."), fact(2, "No nuts.", by = ANNA))
        val viewModel = factsViewModel()

        viewModel.load()
        runCurrent()
        viewModel.load()
        runCurrent()

        assertThat(familyApi.factsReads).isEqualTo(2)
        assertThat(viewModel.state.value.loaded).isTrue()
        assertThat(viewModel.state.value.facts.map { it.id }).containsExactly(1L, 2L).inOrder()
    }

    @Test
    fun `the rules follow the mirrored settings`() = runTest(dispatcher) {
        val viewModel = factsViewModel()
        runCurrent()

        val member = viewModel.rules.value
        assertThat(member.mayAdd).isTrue()
        assertThat(member.mayRemove(fact(1, "mine"))).isTrue()
        assertThat(member.mayRemove(fact(2, "Anna's", by = ANNA))).isFalse()
        assertThat(member.mayRemoveAll(2)).isFalse()
        assertThat(member.factsOn).isFalse()

        settings.setFamilyAiFacts(enabled = true, editors = "owner")
        runCurrent()
        assertThat(viewModel.rules.value.mayAdd).isFalse()
        assertThat(viewModel.rules.value.factsOn).isTrue()

        settings.setFamilyStatus(FamilyStatus.OWNER)
        runCurrent()
        assertThat(viewModel.rules.value.mayAdd).isTrue()
        assertThat(viewModel.rules.value.mayRemove(fact(2, "Anna's", by = ANNA))).isTrue()
        assertThat(viewModel.rules.value.mayRemoveAll(2)).isTrue()
    }

    @Test
    fun `a failed read is said, and goes once a read answers`() = runTest(dispatcher) {
        familyApi.factsResult = ApiResult.HttpError(403, "not_in_family", null)
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        assertThat(viewModel.state.value.notice).isEqualTo(app.getString(R.string.e_facts_load_failed))
        assertThat(viewModel.state.value.loaded).isTrue()

        familyApi.factsResult = facts(fact(1, "Mia is 7."))
        viewModel.load()
        runCurrent()
        assertThat(viewModel.state.value.notice).isNull()
    }

    /**
     * A failed read is never "No facts yet" (#209): the two said opposite
     * things at once. Retry reads again, and an empty answer then IS empty.
     */
    @Test
    fun `a failed read shows no empty state, and Retry reads again`() = runTest(dispatcher) {
        familyApi.factsResult = ApiResult.NetworkError(java.io.IOException("offline"))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        assertThat(viewModel.state.value.loadFailed).isTrue()
        assertThat(viewModel.state.value.showsEmpty).isFalse()
        val readsBefore = familyApi.factsReads

        familyApi.factsResult = facts()
        viewModel.retry()
        assertThat(viewModel.state.value.loaded).isFalse()
        runCurrent()

        assertThat(familyApi.factsReads).isEqualTo(readsBefore + 1)
        assertThat(viewModel.state.value.loadFailed).isFalse()
        assertThat(viewModel.state.value.showsEmpty).isTrue()
    }

    @Test
    fun `adding without the assistant consent asks first and sends nothing`() = runTest(dispatcher) {
        val viewModel = factsViewModel()
        viewModel.startAdding()

        viewModel.add("  Mia is allergic to peanuts.  ")
        runCurrent()

        assertThat(familyApi.factsAdded).isEmpty()
        assertThat(viewModel.consentAsk.value?.processor).isEqualTo(PROCESSOR)

        // "Not now" leaves it unsent.
        viewModel.dismissConsent()
        runCurrent()
        assertThat(viewModel.consentAsk.value).isNull()
        assertThat(familyApi.factsAdded).isEmpty()
        assertThat(authApi.assistantConsentAnswers).isEmpty()
    }

    @Test
    fun `agreeing records the consent and then adds the fact, trimmed`() = runTest(dispatcher) {
        familyApi.addFactResult = ApiResult.Ok(AssistantFactResponse(fact(9, "Mia is allergic to peanuts.")))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        familyApi.factsResult = facts(fact(9, "Mia is allergic to peanuts."))
        viewModel.startAdding()
        viewModel.add("  Mia is allergic to peanuts.  ")
        runCurrent()

        viewModel.agreeToTheAssistant()
        runCurrent()

        assertThat(authApi.assistantConsentAnswers).containsExactly(true)
        assertThat(settings.current.assistantConsentAt).isNotNull()
        assertThat(familyApi.factsAdded).containsExactly("Mia is allergic to peanuts.")
        assertThat(viewModel.adding.value.added).isTrue()
        // Read again behind it: somebody else may have changed the list too.
        assertThat(viewModel.state.value.facts.map { it.id }).containsExactly(9L)
    }

    @Test
    fun `with the consent given the fact goes at once`() = runTest(dispatcher) {
        settings.setAssistantConsentAt("2026-09-19T19:34:43Z")
        familyApi.addFactResult = ApiResult.Ok(AssistantFactResponse(fact(9, "Dinner at 7.")))
        val viewModel = factsViewModel()
        viewModel.startAdding()

        viewModel.add("Dinner at 7.\r\n")
        runCurrent()

        assertThat(viewModel.consentAsk.value).isNull()
        assertThat(familyApi.factsAdded).containsExactly("Dinner at 7.")
        assertThat(viewModel.adding.value.added).isTrue()
        // From a message's menu there is no list on screen to read again.
        assertThat(familyApi.factsReads).isEqualTo(0)
        // The next Add starts clean.
        viewModel.startAdding()
        assertThat(viewModel.adding.value).isEqualTo(FamilyFactsViewModel.AddState())
    }

    @Test
    fun `a fact that cannot be kept is never sent`() = runTest(dispatcher) {
        settings.setAssistantConsentAt("2026-09-19T19:34:43Z")
        val viewModel = factsViewModel()

        viewModel.add("   ")
        viewModel.add("a".repeat(501))
        runCurrent()

        assertThat(familyApi.factsAdded).isEmpty()
    }

    @Test
    fun `a consent withdrawn elsewhere is asked for again`() = runTest(dispatcher) {
        settings.setAssistantConsentAt("2026-09-19T19:34:43Z")
        familyApi.addFactResult = ApiResult.HttpError(403, "assistant_consent_required", null)
        val viewModel = factsViewModel()
        viewModel.startAdding()

        viewModel.add("Dinner at 7.")
        runCurrent()

        assertThat(settings.current.assistantConsentAt).isNull()
        assertThat(viewModel.consentAsk.value).isNotNull()
        assertThat(viewModel.adding.value.saving).isFalse()
        assertThat(viewModel.adding.value.error).isNull()
    }

    @Test
    fun `a full family is told so beside the field`() = runTest(dispatcher) {
        settings.setAssistantConsentAt("2026-09-19T19:34:43Z")
        familyApi.addFactResult = ApiResult.HttpError(409, "facts_full", null)
        val viewModel = factsViewModel()
        viewModel.startAdding()

        viewModel.add("Dinner at 7.")
        runCurrent()

        assertThat(viewModel.adding.value.error).isEqualTo(app.getString(R.string.e_facts_full))
        assertThat(viewModel.adding.value.added).isFalse()
        assertThat(viewModel.adding.value.saving).isFalse()
    }

    @Test
    fun `removing one takes it out and reads the list again`() = runTest(dispatcher) {
        familyApi.factsResult = facts(fact(1, "Mia is 7."), fact(2, "No nuts."))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        familyApi.factsResult = facts(fact(2, "No nuts."))

        viewModel.remove(viewModel.state.value.facts.first())
        runCurrent()

        assertThat(familyApi.factsRemoved).containsExactly(1L)
        assertThat(viewModel.state.value.facts.map { it.id }).containsExactly(2L)
        assertThat(viewModel.state.value.busy).isFalse()
        assertThat(familyApi.factsReads).isEqualTo(2)
    }

    @Test
    fun `a fact somebody already removed is no error`() = runTest(dispatcher) {
        familyApi.factsResult = facts(fact(1, "Mia is 7."))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        familyApi.removeFactResult = ApiResult.HttpError(404, "fact_not_found", null)
        familyApi.factsResult = facts()

        viewModel.remove(fact(1, "Mia is 7."))
        runCurrent()

        assertThat(viewModel.state.value.notice).isNull()
        assertThat(viewModel.state.value.facts).isEmpty()
    }

    @Test
    fun `somebody else's fact is refused in words`() = runTest(dispatcher) {
        familyApi.factsResult = facts(fact(2, "No nuts.", by = ANNA))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        familyApi.removeFactResult = ApiResult.HttpError(403, "not_fact_author", null)

        viewModel.remove(fact(2, "No nuts.", by = ANNA))
        runCurrent()

        assertThat(viewModel.state.value.notice).isEqualTo(app.getString(R.string.e_not_fact_author))
        assertThat(viewModel.state.value.facts.map { it.id }).containsExactly(2L)
    }

    @Test
    fun `removing all empties the list`() = runTest(dispatcher) {
        settings.setFamilyStatus(FamilyStatus.OWNER)
        familyApi.factsResult = facts(fact(1, "Mia is 7."), fact(2, "No nuts."))
        val viewModel = factsViewModel()
        viewModel.load()
        runCurrent()
        familyApi.factsResult = facts()

        viewModel.removeAll()
        runCurrent()

        assertThat(familyApi.removeAllFactsCalls).isEqualTo(1)
        assertThat(viewModel.state.value.facts).isEmpty()
        assertThat(viewModel.state.value.notice).isNull()
    }
}
