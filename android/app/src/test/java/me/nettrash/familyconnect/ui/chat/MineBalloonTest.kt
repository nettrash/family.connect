/*
 * MineBalloonTest.kt
 * Family Connect (Android)
 *
 * My own balloon (#261, b24): the brand blue with white words in both themes,
 * whatever the wallpaper's colours, and the accent drawn on it white — the
 * theme's primary there was blue on blue. Quiet words on it stay readable,
 * on the balloon and on the boxes drawn on it.
 */

package me.nettrash.familyconnect.ui.chat

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.test.junit4.v2.createComposeRule
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
class MineBalloonTest {

    @get:Rule
    val compose = createComposeRule()

    private fun contrast(a: Color, b: Color): Float {
        val (light, dark) = listOf(a.luminance(), b.luminance()).sortedDescending()
        return (light + 0.05f) / (dark + 0.05f)
    }

    @Test
    fun whiteWordsReadOnTheBalloonInBothThemes() {
        // Windows' own figures for the same pair (Palette.cs): 8.5 and 6.2.
        assertTrue(contrast(OnMineBalloon, MineBalloonLight) > 8.4f)
        assertTrue(contrast(OnMineBalloon, MineBalloonDark) > 6.1f)
        // And an error on it is still read (the theme's red is not).
        assertTrue(contrast(MineBalloonError, MineBalloonLight) > 4.5f)
        assertTrue(contrast(MineBalloonError, MineBalloonDark) > 4.5f)
    }

    @Test
    fun quietWordsReadOnTheDarkBlueAndOnABoxDrawnOnIt() {
        val quiet = OnMineBalloon.copy(alpha = QUIET_ON_MINE)
        for (ground in listOf(MineBalloonLight, MineBalloonDark)) {
            // The quote's box is 8 %, a file's 10 %, a poll's two layers at most 12 %.
            for (box in listOf(0f, 0.08f, 0.10f, 1 - (1 - POLL_GROUND_ON_MINE) * (1 - POLL_FILL_ON_MINE))) {
                val under = OnMineBalloon.copy(alpha = box).compositeOver(ground)
                val words = quiet.compositeOver(under)
                assertTrue("$ground under $box: ${contrast(words, under)}", contrast(words, under) >= 4.5f)
            }
        }
    }

    @Test
    fun quietInkIsRaisedOnlyOnMyBalloon() {
        var onMine = Color.Unspecified
        var elsewhere = Color.Unspecified
        var alreadyLoud = Color.Unspecified
        compose.setContent {
            CompositionLocalProvider(LocalOnMineBalloon provides true) {
                onMine = quietInk(0.72f, Color.White)
                alreadyLoud = quietInk(1f, Color.White)
            }
            elsewhere = quietInk(0.72f, Color.Black)
        }
        compose.waitForIdle()
        assertEquals(QUIET_ON_MINE, onMine.alpha, 0.002f)
        assertEquals(1f, alreadyLoud.alpha, 0.002f)
        assertEquals(0.72f, elsewhere.alpha, 0.002f)
    }

    @Test
    fun theBalloonIsTheBrandBlueWhateverThePrimary() {
        // A wallpaper's green primary, as dynamic colour hands out.
        val green = Color(0xFF386A20)
        var light = Color.Unspecified
        var dark = Color.Unspecified
        compose.setContent {
            MaterialTheme(colorScheme = lightColorScheme(primary = green)) {
                light = mineBalloonColor()
            }
            MaterialTheme(colorScheme = darkColorScheme(primary = green)) {
                dark = mineBalloonColor()
            }
        }
        compose.waitForIdle()
        assertEquals(MineBalloonLight, light)
        assertEquals(MineBalloonDark, dark)
    }

    @Test
    fun theAccentIsWhiteOnlyOnMyBalloon() {
        val green = Color(0xFF386A20)
        var onMine = Color.Unspecified
        var onMineGlyph = Color.Unspecified
        var elsewhere = Color.Unspecified
        var elsewhereGlyph = Color.Unspecified
        compose.setContent {
            MaterialTheme(colorScheme = lightColorScheme(primary = green, onPrimary = Color.Black)) {
                CompositionLocalProvider(LocalOnMineBalloon provides true) {
                    onMine = balloonAccent()
                    onMineGlyph = onBalloonAccent()
                }
                elsewhere = balloonAccent()
                elsewhereGlyph = onBalloonAccent()
            }
        }
        compose.waitForIdle()
        assertEquals(OnMineBalloon, onMine)
        assertEquals(MineBalloonLight, onMineGlyph)
        assertEquals(green, elsewhere)
        assertEquals(Color.Black, elsewhereGlyph)
    }
}
