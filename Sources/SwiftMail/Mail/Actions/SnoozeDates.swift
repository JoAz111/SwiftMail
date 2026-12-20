// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func parseSnoozeDate(_ input: String) async throws -> SnoozeOption? {
        let phrase = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let now = now()
        let date: Date
        let label: String

        switch phrase {
        case "later today":
            date = SnoozePresets.laterToday(from: now, calendar: calendar)
            guard date > now, calendar.isDate(date, inSameDayAs: now) else {
                return nil
            }
            label = "Later today"
        case "tomorrow":
            date = SnoozePresets.tomorrowMorning(from: now, calendar: calendar)
            label = "Tomorrow morning"
        case "this weekend":
            date = SnoozePresets.thisWeekend(from: now, calendar: calendar)
            label = "This weekend"
        case "next week":
            date = SnoozePresets.nextWeek(from: now, calendar: calendar)
            label = "Next week"
        default:
            if let relative = relativeSnoozeDate(phrase, from: now) {
                date = relative.date
                label = relative.label
            } else if let weekday = Self.weekdays[phrase],
                      let parsedDate = calendar.nextDate(
                        after: now,
                        matching: DateComponents(hour: 8, minute: 0, second: 0, weekday: weekday),
                        matchingPolicy: .nextTime,
                        repeatedTimePolicy: .first,
                        direction: .forward
                      ) {
                date = parsedDate
                label = phrase.capitalized
            } else {
                return nil
            }
        }

        return SnoozeOption(
            timestamp: Int64(date.timeIntervalSince1970),
            label: label,
            detail: date.formatted(date: .abbreviated, time: .shortened)
        )
    }

    private func relativeSnoozeDate(_ phrase: String, from now: Date) -> (date: Date, label: String)? {
        let parts = phrase.split(separator: " ")
        guard parts.count == 3,
              parts[0] == "in",
              let value = Int(parts[1]),
              value > 0
        else { return nil }

        let component: Calendar.Component
        let singular: String
        switch parts[2] {
        case "hour", "hours":
            component = .hour
            singular = "hour"
        case "day", "days":
            component = .day
            singular = "day"
        default:
            return nil
        }
        guard let date = calendar.date(byAdding: component, value: value, to: now) else { return nil }
        let unit = value == 1 ? singular : "\(singular)s"
        return (date, "In \(value) \(unit)")
    }

    private static let weekdays: [String: Int] = [
        "sunday": 1,
        "monday": 2,
        "tuesday": 3,
        "wednesday": 4,
        "thursday": 5,
        "friday": 6,
        "saturday": 7,
    ]
}
