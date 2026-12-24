//
//  ChatRowTimeTests.swift
//  FamilyConnectTests
//
//  #256 (i25): a chat row's time is the clock today, "Yesterday", the
//  weekday within a week and the date before that — the web's and Linux's
//  rule — and it is redrawn at midnight instead of saying "1 minute ago"
//  for as long as the list stays open.
//

import Foundation
import SwiftUI
import Testing
@testable import FamilyConnect

@Suite("A chat row's time: clock, Yesterday, weekday, date (#256)")
struct ChatRowTimeTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func kind(_ sent: Date, now: Date) -> ChatRowTime.Kind {
        ChatRowTime.kind(for: sent, now: now, calendar: calendar)
    }

    @Test func todayIsTheClock() {
        let now = date(2026, 12, 24, hour: 9)
        #expect(kind(date(2026, 12, 24, hour: 0, minute: 1), now: now) == .clock)
        #expect(kind(date(2026, 12, 24, hour: 8, minute: 59), now: now) == .clock)
        // A device clock behind the server's: not "tomorrow", today.
        #expect(kind(date(2026, 12, 24, hour: 10), now: now) == .clock)
    }

    @Test func yesterdayIsTheWordEvenAMinuteBeforeMidnight() {
        let now = date(2026, 12, 24, hour: 0, minute: 1)
        #expect(kind(date(2026, 12, 23, hour: 23, minute: 59), now: now) == .yesterday)
        #expect(kind(date(2026, 12, 23, hour: 0), now: now) == .yesterday)
        #expect(ChatRowTime.text(for: date(2026, 12, 23), now: now, calendar: calendar)
                == String(localized: "Yesterday"))
    }

    @Test func theLastWeekIsItsWeekdays() {
        let now = date(2026, 12, 24)
        for daysAgo in 2...6 {
            #expect(kind(date(2026, 12, 24 - daysAgo), now: now) == .weekday, "\(daysAgo) days ago")
        }
        #expect(kind(date(2026, 12, 17), now: now) == .date, "a week ago is a date, not today's weekday")
        #expect(kind(date(2025, 6, 1), now: now) == .date)
    }

    @Test func aCompactWeekdayIsTheAbbreviation() {
        let now = date(2026, 12, 24)
        let monday = date(2026, 12, 21)
        #expect(ChatRowTime.text(for: monday, now: now, calendar: calendar) == "Monday")
        #expect(ChatRowTime.text(for: monday, now: now, calendar: calendar, compact: true) == "Mon")
    }

    @Test func olderIsANumericDateWithItsYear() {
        let text = ChatRowTime.text(for: date(2025, 3, 7), now: date(2026, 12, 24), calendar: calendar)
        #expect(text.contains("25"))
        #expect(text.contains("3"))
        #expect(text.contains("7"))
        #expect(!text.contains("ago"))
    }

    @Test func acrossNewYearYesterdayIsStillYesterday() {
        #expect(kind(date(2025, 12, 31, hour: 22), now: date(2026, 1, 1, hour: 1)) == .yesterday)
    }

    /// The row is redrawn when its words can change, which is only at
    /// midnight: now first, then each midnight after it.
    @Test func theScheduleIsNowThenEveryMidnight() {
        let start = date(2026, 12, 24, hour: 15, minute: 30)
        let entries = Array(ChatRowTime.Midnights(calendar: calendar)
            .entries(from: start, mode: .normal).prefix(3))
        #expect(entries == [start, date(2026, 12, 25, hour: 0), date(2026, 12, 26, hour: 0)])
    }
}
