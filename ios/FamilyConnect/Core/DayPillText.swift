//
//  DayPillText.swift
//  FamilyConnect
//
//  The words of the capsule between day sections, shared by the phone's
//  DayPill and the Mac's MacDayPill (#221).
//

import Foundation

/// The words of the capsule between day sections, on the phone and the Mac
/// alike: "Today", "Yesterday", or the short weekday, month and day — with
/// the year when the day is not in this one, so last December's "Mon, Dec 15"
/// is not read as this December's (#221).
enum DayPillText {
    static func label(for day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return String(localized: "Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return String(localized: "Yesterday")
        }
        var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        style.calendar = calendar
        if calendar.isDate(day, equalTo: now, toGranularity: .year) {
            return day.formatted(style)
        }
        return day.formatted(style.year())
    }
}
