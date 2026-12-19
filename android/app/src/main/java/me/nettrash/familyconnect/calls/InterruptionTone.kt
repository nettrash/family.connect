package me.nettrash.familyconnect.calls

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.roundToInt
import kotlin.math.sin

/** Sample 3 from issue #225, synthesised locally as 16-bit mono PCM. */
internal object InterruptionTone {
    const val SAMPLE_RATE = 24_000
    const val DURATION_MILLIS = 760L
    private const val FRAMES_PER_MILLISECOND = SAMPLE_RATE / 1000

    fun pcm(): ShortArray = ShortArray(DURATION_MILLIS.toInt() * FRAMES_PER_MILLISECOND).apply {
        note(startMillis = 80, durationMillis = 125, hz = 783.991, level = 0.28, attack = 16, release = 48)
        note(startMillis = 225, durationMillis = 140, hz = 659.255, level = 0.245, attack = 16, release = 50)
        note(startMillis = 385, durationMillis = 225, hz = 493.883, level = 0.215, attack = 20, release = 85)
    }

    private fun ShortArray.note(
        startMillis: Int,
        durationMillis: Int,
        hz: Double,
        level: Double,
        attack: Int,
        release: Int,
    ) {
        val start = startMillis * FRAMES_PER_MILLISECOND
        val frames = durationMillis * FRAMES_PER_MILLISECOND
        for (frame in 0 until frames) {
            val millis = frame.toDouble() / FRAMES_PER_MILLISECOND
            val phase = 2.0 * PI * hz * frame / SAMPLE_RATE
            val envelope = ramp(millis / attack) * ramp((durationMillis - millis) / release) *
                exp(-0.7 * millis / durationMillis)
            val sample = sin(phase) + 0.23 * sin(2 * phase) + 0.05 * sin(3 * phase)
            this[start + frame] = (Short.MAX_VALUE * level * envelope * sample).roundToInt().toShort()
        }
    }

    private fun ramp(fraction: Double): Double =
        0.5 * (1.0 - cos(PI * fraction.coerceIn(0.0, 1.0)))
}
