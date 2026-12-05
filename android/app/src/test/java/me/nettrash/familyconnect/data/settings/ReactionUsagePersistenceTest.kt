/*
 * ReactionUsagePersistenceTest.kt
 * Family Connect (Android)
 *
 * The reaction usage record (#135) written through the real settings store.
 */

package me.nettrash.familyconnect.data.settings

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ReactionUsagePersistenceTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val url = "https://first.example.invalid"
    private val owner = ReactionRecents.Scope(url, 1L)

    private fun <T> launch(
        block: suspend (DataStoreSettingsRepository, suspend (String) -> Unit) -> T,
    ): T = runBlocking {
        val job = Job()
        val store = PreferenceDataStoreFactory.create(scope = CoroutineScope(Dispatchers.IO + job)) {
            folder.root.resolve("settings.preferences_pb")
        }
        try {
            // The second argument plants a stored value as an older or a
            // damaged build could have left it.
            block(DataStoreSettingsRepository(store)) { raw ->
                store.edit { it[stringPreferencesKey("reaction_usage")] = raw }
            }
        } finally {
            job.cancelAndJoin()
        }
    }

    @Test
    fun usesAreCountedMostRecentFirstAndSurviveRestart() {
        launch { store, _ ->
            store.setServerUrl(url)
            store.setProfile(1, "one", "One", 0)
            for (emoji in listOf("🔥", "🚀", "🔥", "☀", "🔥")) store.recordReactionUse(owner, emoji)
            // The quick set is offered anyway, so it is never counted.
            store.recordReactionUse(owner, "👍")
            store.recordReactionUse(owner, "❤")
            store.recordReactionUse(owner, "not emoji")
        }

        val saved = launch { store, _ -> store.reactionUsage.first() }
        assertThat(saved).containsExactly(
            ReactionUse("🔥", 3),
            ReactionUse("☀️", 1),
            ReactionUse("🚀", 1),
        ).inOrder()
    }

    @Test
    fun aDamagedRecordReadsWithoutThrowingAndTheNextUseCleansIt() = launch { store, plant ->
        store.setServerUrl(url)
        store.setProfile(1, "one", "One", 0)
        plant("3 ☀\n\nnine x\n9 x\n4 👍\n0 🚀\n🔥\n-2 🎉\n99999999999999999999 🤖\n7 ☀️\n4294967295 🔥")
        // Read as stored, minus the lines that are not `<count> <emoji>`.
        assertThat(store.reactionUsage.first()).containsExactly(
            ReactionUse("☀", 3),
            ReactionUse("x", 9),
            ReactionUse("👍", 4),
            ReactionUse("🚀", 0),
            ReactionUse("🎉", -2),
            ReactionUse("☀️", 7),
            ReactionUse("🔥", 4_294_967_295),
        ).inOrder()

        store.recordReactionUse(owner, "🔥")
        // The largest count survives the round trip and does not wrap.
        assertThat(store.reactionUsage.first())
            .containsExactly(ReactionUse("🔥", 4_294_967_295), ReactionUse("☀️", 3)).inOrder()
    }

    @Test
    fun changingAccountOrServerClearsTheRecordAndRejectsWritesForTheOldOwner() = launch { store, _ ->
        store.setServerUrl(url)
        store.setProfile(1, "one", "One", 0)
        store.recordReactionUse(owner, "🔥")
        // The same account again (every GET /me) keeps it.
        store.setProfile(1, "one", "One", 3)
        store.setServerUrl(url)
        assertThat(store.reactionUsage.first()).containsExactly(ReactionUse("🔥", 1))

        store.setProfile(2, "two", "Two", 0)
        store.recordReactionUse(owner, "🚀")
        assertThat(store.reactionUsage.first()).isEmpty()
        val second = ReactionRecents.Scope(url, 2)
        store.recordReactionUse(second, "🧊")
        assertThat(store.reactionUsage.first()).containsExactly(ReactionUse("🧊", 1))

        store.setServerUrl("https://second.example.invalid")
        store.recordReactionUse(second, "🚀")
        assertThat(store.reactionUsage.first()).isEmpty()
    }
}
