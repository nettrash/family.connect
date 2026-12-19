/*
 * TimeWordsTest.kt
 * Family Connect (Android)
 *
 * #221, the wording round of #137: times on the phone's clock, and dates
 * in the reader's own order. The bubble and the chat list were "17:03"
 * on a 12-hour phone; the day separator was "14 March 2026" in a fixed
 * order whatever the language, with the year even in this one; the chat
 * list's older dates were "19.08.26" in every language.
 *
 * Plain JVM, like CalendarDayFormatTest.
 */

package me.nettrash.familyconnect.util

import com.google.common.truth.Truth.assertThat
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import org.junit.After
import org.junit.Test

class TimeWordsTest {

    private val now = Instant.parse("2026-12-19T12:00:00Z").toEpochMilli()

    private fun millis(iso: String): Long = Instant.parse(iso).toEpochMilli()

    /** The clock is the app's; every test leaves it as it found it. */
    @After
    fun backTo24Hours() = TimeFormat.useClock("HH:mm")

    @Test
    fun `the bubble follows the phone's clock`() {
        val at = millis("2026-12-19T17:03:00Z")
        assertThat(TimeFormat.bubbleTime(at, ZoneOffset.UTC)).isEqualTo("17:03")
        TimeFormat.useClock("h:mm a", Locale.US)
        assertThat(TimeFormat.bubbleTime(at, ZoneOffset.UTC)).isEqualTo("5:03 PM")
        assertThat(TimeFormat.listTime(at, now, ZoneOffset.UTC, Locale.US)).isEqualTo("5:03 PM")
    }

    @Test
    fun `a pattern java time cannot read keeps 24 hours`() {
        TimeFormat.useClock("{{not a pattern")
        assertThat(TimeFormat.bubbleTime(millis("2026-12-19T17:03:00Z"), ZoneOffset.UTC)).isEqualTo("17:03")
    }

    @Test
    fun `the separator is in the reader's order, the year only when it is not this one`() {
        val thisYear = TimeFormat.dateSeparator(millis("2026-03-14T09:00:00Z"), now, ZoneOffset.UTC, Locale.US)
        assertThat(thisYear).isEqualTo(TimeFormat.DayLabel.Date("March 14"))
        val japanese = TimeFormat.dateSeparator(
            millis("2026-03-14T09:00:00Z"), now, ZoneOffset.UTC, Locale.forLanguageTag("ja"),
        )
        assertThat(japanese).isEqualTo(TimeFormat.DayLabel.Date("3月14日"))
        val lastYear = TimeFormat.dateSeparator(millis("2025-12-15T09:00:00Z"), now, ZoneOffset.UTC, Locale.US)
        assertThat((lastYear as TimeFormat.DayLabel.Date).text).contains("2025")
        assertThat(TimeFormat.dateSeparator(millis("2026-12-18T09:00:00Z"), now, ZoneOffset.UTC, Locale.US))
            .isEqualTo(TimeFormat.DayLabel.Yesterday)
    }

    @Test
    fun `an older chat-list date is the language's short date`() {
        val older = millis("2026-08-19T09:00:00Z")
        assertThat(TimeFormat.listTime(older, now, ZoneOffset.UTC, Locale.US)).isEqualTo("8/19/26")
        assertThat(TimeFormat.listTime(older, now, ZoneOffset.UTC, Locale.GERMANY)).isEqualTo("19.08.26")
    }
}
