//
//  DayPillTextTests.swift
//  FamilyConnectTests
//
//  #221, the wording round of #137: the capsule between day sections said
//  "Mon, Dec 15" for last December and this December alike. It names the
//  year once the day is not in this one, on the phone and the Mac.
//

import Foundation
import Testing
@testable import FamilyConnect

@Suite("Day separators name the year when it is not this one (#221)")
struct DayPillTextTests {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func todayAndYesterdayAreWords() {
        let now = date(2026, 12, 19)
        #expect(DayPillText.label(for: date(2026, 12, 19, hour: 1), now: now, calendar: calendar)
                == String(localized: "Today"))
        #expect(DayPillText.label(for: date(2026, 12, 18), now: now, calendar: calendar)
                == String(localized: "Yesterday"))
    }

    @Test func aDayThisYearHasNoYear() {
        let label = DayPillText.label(for: date(2026, 3, 2), now: date(2026, 12, 19), calendar: calendar)
        #expect(!label.contains("2026"))
    }

    @Test func aDayInAnotherYearHasItsYear() {
        let now = date(2026, 12, 19)
        let lastYear = DayPillText.label(for: date(2025, 12, 15), now: now, calendar: calendar)
        let thisYear = DayPillText.label(for: date(2026, 12, 15), now: now, calendar: calendar)
        #expect(lastYear.contains("2025"))
        #expect(lastYear != thisYear)
    }

    @Test func yesterdayAcrossNewYearIsStillYesterday() {
        #expect(DayPillText.label(for: date(2025, 12, 31), now: date(2026, 1, 1), calendar: calendar)
                == String(localized: "Yesterday"))
    }
}
