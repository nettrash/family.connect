/*
 * RoundButtonTest.kt
 * Family Connect (Android)
 *
 * The call screen's Speaker disc (#258, a18): its label never changes, so
 * TalkBack must hear it as a switch that is on or off. It showed the state
 * only by colour. An action disc (Mute / Unmute) stays a button, since its
 * label already says what it does.
 */

package me.nettrash.familyconnect.ui.call

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.Mic
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class RoundButtonTest {

    @get:Rule
    val compose = createComposeRule()

    @Test
    fun theSpeakerIsASwitchThatSaysWhetherItIsOn() {
        var speaker by mutableStateOf(false)
        compose.setContent {
            RoundButton(
                icon = Icons.AutoMirrored.Filled.VolumeUp,
                label = "Speaker",
                container = Color.Gray,
                content = Color.White,
                isOn = speaker,
                onClick = { speaker = !speaker },
            )
        }

        val disc = compose.onNodeWithContentDescription("Speaker")
        disc.assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Switch))
        disc.assertIsOff()
        disc.performClick()
        disc.assertIsOn()
    }

    @Test
    fun anActionDiscStaysAButton() {
        compose.setContent {
            RoundButton(
                icon = Icons.Filled.Mic,
                label = "Mute",
                container = Color.Gray,
                content = Color.White,
                onClick = {},
            )
        }

        compose.onNodeWithContentDescription("Mute")
            .assert(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button))
            .assert(SemanticsMatcher.keyNotDefined(SemanticsProperties.ToggleableState))
    }
}
