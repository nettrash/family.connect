package me.nettrash.familyconnect.calls

import com.google.common.truth.Truth.assertThat
import kotlin.math.abs
import org.junit.Test

class InterruptionToneTest {
    @Test
    fun matchesTheReferenceTimingPitchAndLevel() {
        val pcm = InterruptionTone.pcm()
        val framesPerMs = InterruptionTone.SAMPLE_RATE / 1000
        assertThat(pcm.size).isEqualTo(760 * framesPerMs)
        for (silence in listOf(0 until 80, 205 until 225, 365 until 385, 610 until 760)) {
            assertThat(silence.all { ms ->
                pcm.sliceArray(ms * framesPerMs until (ms + 1) * framesPerMs).all { it.toInt() == 0 }
            }).isTrue()
        }

        val starts = listOf(80, 225, 385)
        val ends = listOf(205, 365, 610)
        val expectedCrossings = listOf(39, 33, 25)
        val peaks = starts.indices.map { note ->
            val start = starts[note] * framesPerMs
            val end = ends[note] * framesPerMs
            val window = (starts[note] + 35) * framesPerMs until (starts[note] + 85) * framesPerMs
            val crossings = window.count { pcm[it - 1] <= 0 && pcm[it] > 0 }
            assertThat(crossings).isIn((expectedCrossings[note] - 1)..(expectedCrossings[note] + 1))
            assertThat(abs(pcm[start].toInt())).isLessThan(10)
            assertThat(abs(pcm[end - 1].toInt())).isLessThan(10)
            pcm.sliceArray(start until end).maxOf { abs(it.toInt()) }
        }
        assertThat(peaks[0]).isIn(8800..9500)
        assertThat(peaks[1]).isIn(7600..8400)
        assertThat(peaks[2]).isIn(6800..7500)
    }
}
