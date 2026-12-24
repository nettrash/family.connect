//
//  ChatRowTime.swift
//  FamilyConnect
//
//  The time on a chat-list row, on the phone, the iPad's sidebar and the
//  Mac's (#256, i25).
//

import SwiftUI

/// The time on a chat-list row: the clock for today, "Yesterday", the
/// weekday within the last week, and the date before that — what the web
/// (`time::row_time`) and Linux (`RowTimeKind`) draw, and what Messages
/// draws on both Apple platforms.
///
/// It replaced a relative phrase ("3 weeks ago", "5m") that was formatted
/// once, when the row was drawn, so a list left open said "1 minute ago"
/// for as long as it stayed open. These words change only at midnight,
/// and `ChatRowTimeText` redraws them then.
nonisolated enum ChatRowTime {
    enum Kind: Equatable {
        case clock, yesterday, weekday, date
    }

    /// Which of the four a message sent at `date` shows at `now`. A date in
    /// the future — a device clock behind the server's — is today's clock.
    static func kind(for date: Date, now: Date = .now, calendar: Calendar = .current) -> Kind {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        if day >= today { return .clock }
        let days = calendar.dateComponents([.day], from: day, to: today).day ?? .max
        if days == 1 { return .yesterday }
        if days < 7 { return .weekday }
        return .date
    }

    /// The words. `compact` is the iPad's and the Mac's sidebar, where a
    /// weekday is abbreviated ("Tue") to sit beside a name.
    static func text(
        for date: Date, now: Date = .now, calendar: Calendar = .current, compact: Bool = false
    ) -> String {
        // A list's own capitalisation: the locale decides whether its
        // weekday opens with a capital the way a sentence would.
        var style = Date.FormatStyle(
            calendar: calendar, timeZone: calendar.timeZone, capitalizationContext: .listItem)
        if let locale = calendar.locale { style.locale = locale }
        switch kind(for: date, now: now, calendar: calendar) {
        case .clock:
            return date.formatted(style.hour().minute())
        case .yesterday:
            return String(localized: "Yesterday")
        case .weekday:
            return date.formatted(style.weekday(compact ? .abbreviated : .wide))
        case .date:
            return date.formatted(style.year(.twoDigits).month(.defaultDigits).day(.defaultDigits))
        }
    }

    /// The moments the words can change: now, then every midnight after it.
    nonisolated struct Midnights: TimelineSchedule {
        var calendar: Calendar = .current

        func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
            let calendar = self.calendar
            return AnySequence(sequence(first: startDate) { previous in
                calendar.nextDate(
                    after: previous,
                    matching: DateComponents(hour: 0, minute: 0, second: 0),
                    matchingPolicy: .nextTime)
            })
        }
    }
}

/// A chat row's time, redrawn at midnight so "Yesterday" does not stay
/// today's clock.
struct ChatRowTimeText: View {
    let date: Date
    var compact = false

    var body: some View {
        TimelineView(ChatRowTime.Midnights()) { _ in
            Text(verbatim: ChatRowTime.text(for: date, compact: compact))
        }
    }
}
