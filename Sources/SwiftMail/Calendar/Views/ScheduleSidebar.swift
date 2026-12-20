// SPDX-License-Identifier: MIT

import SwiftUI

struct ScheduleSidebar: View {
    let schedule: ScheduleStore
    let auth: AuthState
    @State private var collapsed = Set<String>()
    @Environment(\.decorativeMotionAllowed) private var motion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                MiniMonth(schedule: schedule)
                if !schedule.sources.isEmpty {
                    Divider().overlay(AppPalette.borderSolid).padding(.horizontal, 4)
                    ForEach(auth.accounts) { account in
                        accountGroup(account)
                    }
                }
                TimelineView(.everyMinute) { _ in upcoming }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
        }
        .frame(maxHeight: .infinity)
        .foregroundStyle(AppPalette.textPrimary)
    }

    private func accountGroup(_ account: Account) -> some View {
        let closed = collapsed.contains(account.id)
        return VStack(alignment: .leading, spacing: 1) {
            Button {
                if closed { collapsed.remove(account.id) } else { collapsed.insert(account.id) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                        .rotationEffect(.degrees(closed ? 0 : 90))
                        .animation(motion ? AppAnimation.settle : nil, value: closed)
                    Text(account.email)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5).frame(height: 25)
                .foregroundStyle(AppPalette.textSecondary)
            }
            .buttonStyle(MailButtonStyle(.row))
            .help(account.email)
            .accessibilityValue(closed ? "Collapsed" : "Expanded")
            if !closed {
                if schedule.disconnected.contains(account.id) {
                    ConnectCalendar(account: account, auth: auth).padding(.leading, 7)
                }
                ForEach(schedule.sources.filter { $0.accountID == account.id }) { source in
                    sourceButton(source)
                }
            }
        }
    }

    private func sourceButton(_ source: ScheduleSource) -> some View {
        let visible = schedule.isVisible(source)
        let color = Color(nsColor: source.tint)
        return Button { schedule.toggle(source) } label: {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(visible ? color : .clear)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(color, lineWidth: 1.4) }
                    .overlay {
                        if visible {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(LabelColorPresentation.ink(on: source.tint))
                        }
                    }
                    .frame(width: 14, height: 14)
                Text(source.name).mailTypography(13, .medium)
                    .foregroundStyle(visible ? AppPalette.textPrimary : AppPalette.textMuted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if !source.writable {
                    Image(systemName: "lock").font(.system(size: 11)).foregroundStyle(AppPalette.textMuted)
                }
            }
            .padding(.horizontal, 8).frame(height: 29)
        }
        .buttonStyle(MailButtonStyle(.row))
        .help(source.writable ? source.name : source.name + " · Read only")
        .accessibilityLabel(source.name + (source.writable ? "" : ", read only"))
        .accessibilityValue(visible ? "Shown" : "Hidden")
    }

    @ViewBuilder
    private var upcoming: some View {
        let cal = Calendar.schedule
        let now = schedule.now
        let upcoming = schedule.events.lazy.filter {
            !$0.allDay && $0.start > now && cal.isDate($0.start, inSameDayAs: now) && $0.response != "declined"
        }.prefix(2)
        let interval = schedule.interval
        if !upcoming.isEmpty && interval.start <= now && now < interval.end {
            Divider().overlay(AppPalette.borderSolid).padding(.horizontal, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text("Up next").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppPalette.textSecondary)
                    .padding(.leading, 7).padding(.bottom, 4)
                ForEach(Array(upcoming)) { event in
                    Button { schedule.open(event) } label: {
                        HStack(spacing: 9) {
                            Capsule().fill(Color(nsColor: event.source.tint)).frame(width: 3, height: 29)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(event.displayTitle).mailTypography(13, .medium)
                                Text(event.start.formatted(date: .omitted, time: .shortened))
                                    .monospacedDigit().font(.system(size: 12)).foregroundStyle(AppPalette.textSecondary)
                            }
                            Spacer(minLength: 0)
                            if event.meeting != nil { Image(systemName: "video").foregroundStyle(.secondary) }
                        }
                        .lineLimit(1).padding(.horizontal, 8).frame(height: 45)
                    }
                    .buttonStyle(MailButtonStyle(.row))
                    .help(event.displayTitle + " · " + event.source.name)
                }
            }
        }
    }
}

struct ConnectCalendar: View {
    let account: Account
    let auth: AuthState
    var compact = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                Task {
                    do {
                        var grant = try await auth.googleAccess(for: account)
                        grant.calendarEnabled = true
                        failed = !(await auth.runReconnect(account: account, access: grant)) && auth.lastError != nil
                    } catch { failed = true }
                }
            } label: {
                HStack(spacing: 5) {
                    if !compact { Image(systemName: "plus") }
                    Text(compact ? "Connect" : "Connect calendar").mailTypography(12, .medium)
                }
                .padding(.horizontal, compact ? 13 : 5).frame(height: 28)
                .foregroundStyle(compact ? AppPalette.bgPrimary : AppPalette.textPrimary)
                .background(compact ? AppPalette.textPrimary : AppPalette.bgHover,
                            in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
            }
            .buttonStyle(MailButtonStyle(.action))
            .disabled(auth.isAuthenticating)
            .help("Authorize calendars and events for \(account.email)")
            if failed {
                Text("Check Calendar API access and reconnect under Settings → Accounts.")
                    .font(.caption).foregroundStyle(AppPalette.statusError).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MiniMonth: View {
    let schedule: ScheduleStore
    private let calendar = Calendar.schedule

    var body: some View {
        let days = calendar.monthDays(schedule.date)
        let week = calendar.dateInterval(of: .weekOfYear, for: schedule.date)!
        VStack(spacing: 4) {
            HStack(spacing: 1) {
                Text(schedule.date.formatted(.dateTime.month(.wide).year()))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                ForEach([-1, 1], id: \.self) { delta in
                    Button {
                        schedule.date = calendar.date(byAdding: .month, value: delta, to: schedule.date) ?? schedule.date
                    } label: {
                        Image(systemName: delta == -1 ? "chevron.left" : "chevron.right")
                            .font(.system(size: 11, weight: .medium)).frame(width: 22, height: 25)
                    }
                    .buttonStyle(MailButtonStyle(.icon))
                    .accessibilityLabel(delta == -1 ? "Previous month" : "Next month")
                }
            }
            .padding(.leading, 5)
            HStack(spacing: 0) {
                ForEach(days.prefix(7), id: \.self) { day in
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppPalette.textMuted)
                        .frame(maxWidth: .infinity).frame(height: 19)
                }
            }
            ForEach(0..<(days.count / 7), id: \.self) { row in
                let start = row * 7
                HStack(spacing: 0) {
                    ForEach(days[start..<(start + 7)], id: \.self) { day in
                        dayButton(day)
                    }
                }
                .background(schedule.mode == .week && days[start] == week.start ? AppPalette.bgActive : .clear,
                            in: Capsule())
            }
        }
    }

    private func dayButton(_ day: Date) -> some View {
        let chosen = calendar.isDate(day, inSameDayAs: schedule.date)
        let today = calendar.isDate(day, inSameDayAs: schedule.now)
        let month = calendar.isDate(day, equalTo: schedule.date, toGranularity: .month)
        return Button { schedule.date = day } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 12, weight: chosen || today ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(today ? .white : chosen ? AppPalette.bgPrimary : month ? AppPalette.textPrimary : AppPalette.textMuted)
                .frame(maxWidth: .infinity).frame(height: 23)
                .background(today ? AppPalette.calendarDate : chosen ? AppPalette.textPrimary : .clear, in: Circle())
        }
        .buttonStyle(MailButtonStyle(.icon))
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
