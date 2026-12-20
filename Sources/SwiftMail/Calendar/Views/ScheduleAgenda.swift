// SPDX-License-Identifier: MIT

import SwiftUI

extension ScheduleView {
    func agenda(_ days: [Date]) -> some View {
        let window = schedule.interval
        let query = schedule.search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = schedule.events.filter { event in
            guard event.start < window.end, event.end > window.start else { return false }
            return query.isEmpty || [event.title, event.location, event.source.name].contains {
                $0.localizedCaseInsensitiveContains(query)
            } || event.guests.contains { guest in
                guest.email.localizedCaseInsensitiveContains(query) || guest.name?.localizedCaseInsensitiveContains(query) == true
            }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(days, id: \.self) { day in
                    let items = schedule.events(on: day, calendar: cal, from: matches)
                    if !items.isEmpty {
                        HStack(alignment: .top, spacing: 14) {
                            agendaDate(day)
                            VStack(spacing: 0) {
                                ForEach(items) { event in agendaRow(event, day: day) }
                            }
                        }
                        .padding(.vertical, 13)
                        Divider()
                    }
                }
            }
            .frame(maxWidth: 1024)
            .padding(.horizontal, 26)
            .frame(maxWidth: .infinity)
        }
        .id(days[0])
        .overlay {
            if matches.isEmpty && !schedule.loading {
                VStack(spacing: 12) {
                    Image(systemName: query.isEmpty ? "calendar" : "magnifyingglass")
                        .font(.system(size: 28, weight: .light)).foregroundStyle(AppPalette.textMuted)
                    Text(query.isEmpty ? "No events on these dates" : "No matching events")
                        .font(.system(size: 16, weight: .semibold))
                    Text((window.start..<window.end.addingTimeInterval(-1)).formatted(.interval.day().month().year()))
                        .foregroundStyle(AppPalette.textMuted)
                    if !query.isEmpty {
                        Button("Clear search") { schedule.search = ""; searchFocused = true }
                    }
                }
            }
        }
    }

    private func agendaDate(_ day: Date) -> some View {
        let today = cal.isDate(day, inSameDayAs: schedule.now)
        return Button { showDay(day) } label: {
            HStack(spacing: 9) {
                Text(day.formatted(.dateTime.day())).font(.system(size: 19, weight: .medium))
                    .frame(width: 35, height: 35)
                    .background(today ? AppPalette.calendarDate : .clear, in: Circle())
                    .foregroundStyle(today ? .white : AppPalette.textPrimary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.formatted(.dateTime.weekday(.wide)))
                        .font(.system(size: 13, weight: .semibold))
                    Text(day.formatted(.dateTime.month(.wide))).mailTypography(12).foregroundStyle(AppPalette.textMuted)
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1).frame(width: 148, height: 44)
        }
        .buttonStyle(MailButtonStyle(.row))
        .accessibilityLabel("Show " + day.formatted(date: .complete, time: .omitted))
    }

    private func agendaTime(_ event: ScheduleEvent, on day: Date) -> String {
        if event.allDay { return "All day" }
        let tomorrow = cal.date(byAdding: .day, value: 1, to: day)!
        if event.start < day {
            return event.end < tomorrow ? "Until " + event.end.formatted(date: .omitted, time: .shortened) : "Continues"
        }
        if event.end >= tomorrow { return "From " + event.start.formatted(date: .omitted, time: .shortened) }
        return (event.start..<event.end).formatted(.interval.hour().minute())
    }

    private func agendaRow(_ event: ScheduleEvent, day: Date) -> some View {
        let tint = Color(nsColor: event.source.tint)
        let time = agendaTime(event, on: day)
        return Button { schedule.open(event) } label: {
            HStack(spacing: 11) {
                Text(time).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(AppPalette.textSecondary).frame(width: 133, alignment: .leading)
                Capsule().fill(tint).frame(width: 3, height: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(event.displayTitle).font(.system(size: 14, weight: .medium))
                        .strikethrough(event.response == "declined")
                    if !event.location.isEmpty {
                        Text(event.location).mailTypography(12).foregroundStyle(AppPalette.textMuted)
                    }
                }
                .layoutPriority(1)
                if event.recurring { Image(systemName: "repeat").foregroundStyle(AppPalette.textMuted) }
                if event.meeting != nil { Image(systemName: "video").foregroundStyle(AppPalette.textMuted) }
                Spacer(minLength: 8)
                Text(event.source.name).mailTypography(12, .medium)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                    .frame(maxWidth: 160, alignment: .trailing)
            }
            .lineLimit(1).padding(.horizontal, 10).frame(height: event.location.isEmpty ? 44 : 54)
        }
        .buttonStyle(MailButtonStyle(.row))
        .help(event.displayTitle + " · " + event.source.name)
    }
}
