// SPDX-License-Identifier: MIT

// Calculates the local-calendar wake times and labels shown by the snooze picker.
// It does not persist snoozes or schedule Gmail mutations; the engine consumes the
// selected Unix timestamp.

import Foundation

/// A concrete snooze target: wake-up time plus the label/detail shown in the picker.
struct SnoozeOption: Identifiable, Equatable, Sendable {
    let timestamp: Int64
    let label: String
    let detail: String

    var id: String { "\(label)-\(timestamp)" }
}

/// Quick-pick snooze times, mirroring the Svelte SnoozePicker semantics:
/// "Later today" (+3h, on the hour, only before 5 PM), tomorrow / coming
/// Saturday / coming Monday at 8:00 AM local. Same-day never counts as
/// "coming" — Saturday rolls a full week, as does Monday.
enum SnoozePresets {
    static func laterToday(from now: Date, calendar: Calendar = .current) -> Date {
        let startOfHour = calendar.dateInterval(of: .hour, for: now)?.start ?? now
        return calendar.date(byAdding: .hour, value: 3, to: startOfHour) ?? now
    }

    static func tomorrowMorning(from now: Date, calendar: Calendar = .current) -> Date {
        morning(daysAhead: 1, from: now, calendar: calendar)
    }

    static func thisWeekend(from now: Date, calendar: Calendar = .current) -> Date {
        morning(daysAhead: daysUntil(weekday: 7, from: now, calendar: calendar), from: now, calendar: calendar)
    }

    static func nextWeek(from now: Date, calendar: Calendar = .current) -> Date {
        morning(daysAhead: daysUntil(weekday: 2, from: now, calendar: calendar), from: now, calendar: calendar)
    }

    static func quickOptions(now: Date, calendar: Calendar = .current) -> [SnoozeOption] {
        var options: [SnoozeOption] = []
        if calendar.component(.hour, from: now) < 17 {
            let date = laterToday(from: now, calendar: calendar)
            options.append(SnoozeOption(
                timestamp: Int64(date.timeIntervalSince1970),
                label: "Later today",
                detail: date.formatted(date: .omitted, time: .shortened)
            ))
        }
        options.append(SnoozeOption(
            timestamp: Int64(tomorrowMorning(from: now, calendar: calendar).timeIntervalSince1970),
            label: "Tomorrow morning",
            detail: "Tomorrow 8:00 AM"
        ))
        options.append(SnoozeOption(
            timestamp: Int64(thisWeekend(from: now, calendar: calendar).timeIntervalSince1970),
            label: "This weekend",
            detail: "Sat 8:00 AM"
        ))
        options.append(SnoozeOption(
            timestamp: Int64(nextWeek(from: now, calendar: calendar).timeIntervalSince1970),
            label: "Next week",
            detail: "Mon 8:00 AM"
        ))
        return options
    }

    /// Days until the coming `weekday` (Calendar convention: 1 = Sunday … 7 =
    /// Saturday); today rolls a full week rather than returning 0.
    private static func daysUntil(weekday: Int, from now: Date, calendar: Calendar) -> Int {
        let today = calendar.component(.weekday, from: now)
        let days = (weekday - today + 7) % 7
        return days == 0 ? 7 : days
    }

    private static func morning(daysAhead: Int, from now: Date, calendar: Calendar) -> Date {
        let day = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now)) ?? now
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? day
    }
}
