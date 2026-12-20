// SPDX-License-Identifier: MIT

import SwiftUI

struct ScheduleView: View {
    @Bindable var schedule: ScheduleStore
    let auth: AuthState
    let leadingInset: CGFloat
    @Environment(\.scenePhase) private var scenePhase
    @FocusState var searchFocused: Bool
    let cal = Calendar.schedule

    private struct Request: Equatable {
        let accounts: [String]
        let interval: DateInterval
        let revision: Int
    }

    var body: some View {
        let days = schedule.days
        let accounts = auth.accounts.map(\.id)
        let request = Request(accounts: accounts, interval: schedule.interval, revision: schedule.revision)
        VStack(spacing: 0) {
            toolbar
            Divider()
            syncStatus
            if let error = schedule.errors.sorted(by: { $0.key < $1.key }).first?.value {
                HStack {
                    Image(systemName: "exclamationmark.triangle")
                    Text(error).lineLimit(2)
                    Spacer()
                    Button("Retry") { schedule.refresh() }
                }
                .mailTypography(12).padding(10).background(AppPalette.bgSecondary)
            }
            if schedule.loaded && schedule.sources.isEmpty && !auth.accounts.isEmpty {
                setup
            } else if schedule.searching || schedule.mode == .agenda {
                agenda(days)
            } else if schedule.mode == .month {
                month(days)
            } else {
                header(days)
                Divider()
                TimelineView(.everyMinute) { _ in
                    ScheduleTimeline(days: days, events: schedule.events, now: schedule.now,
                                     revealToday: schedule.revealToday, store: schedule)
                }
            }
        }
        .background(AppPalette.bgPrimary)
        .foregroundStyle(AppPalette.textPrimary)
        .accessibilityIdentifier("calendar.workspace")
        .task(id: request) {
            await schedule.load(accountIDs: accounts, discover: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: .calendarSnapshotChanged)) { _ in
            Task { await schedule.load(accountIDs: accounts, discover: false, localOnly: true) }
        }
        .onDisappear { Task { await schedule.leaveCalendar() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { schedule.refresh() } }
        .onChange(of: schedule.searching) { _, value in
            searchFocused = value
            if !value { schedule.search = "" }
        }
    }

    private var setup: some View {
        VStack(spacing: 16) {
            VStack(spacing: 1) {
                Text(schedule.date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(AppPalette.calendarTime)
                Text(schedule.date.formatted(.dateTime.day())).font(.system(size: 30, weight: .medium))
            }
            .frame(width: 66, height: 66)
            .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 15))
            .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(AppPalette.border) }
            .accessibilityHidden(true)
            Text("Connect your calendars").font(.system(size: 23, weight: .semibold)).tracking(-0.4)
            Text("Choose which Google and Microsoft accounts to connect. For Google, enable the Calendar API in your project.")
                .mailTypography(14).foregroundStyle(AppPalette.textSecondary).lineSpacing(2)
                .multilineTextAlignment(.center).frame(maxWidth: 365).fixedSize(horizontal: false, vertical: true)
            if auth.accounts.contains(where: { !$0.isMicrosoft }) {
                Link(destination: URL(string: "https://console.cloud.google.com/apis/library/calendar-json.googleapis.com")!) {
                    HStack(spacing: 5) {
                        Text("Open Google Cloud")
                        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .medium))
                    }
                    .mailTypography(13, .medium).foregroundStyle(AppPalette.textPrimary)
                }
                .buttonStyle(MailButtonStyle(.action))
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(auth.accounts) { account in
                        if account.id != auth.accounts.first?.id { Divider() }
                        HStack(spacing: 11) {
                            Text(String((account.displayName ?? account.email).prefix(1)).uppercased())
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 30, height: 30).background(AccountAvatar.color(for: account), in: Circle())
                                .accessibilityHidden(true)
                            Text(account.email).mailTypography(13, .medium).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            ConnectCalendar(account: account, auth: auth, compact: true)
                        }
                        .padding(14)
                    }
                }
            }
            .frame(maxHeight: 204).fixedSize(horizontal: false, vertical: true)
            .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(AppPalette.border) }
            .frame(width: 422).padding(.top, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if schedule.searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(AppPalette.textMuted)
                    TextField("Search events, guests and places", text: $schedule.search)
                        .textFieldStyle(.plain).focused($searchFocused)
                    Text((schedule.interval.start..<schedule.interval.end.addingTimeInterval(-1))
                            .formatted(.interval.day().month().year()))
                        .font(.system(size: 12)).foregroundStyle(AppPalette.textMuted).fixedSize()
                    if !schedule.search.isEmpty {
                        icon("xmark.circle.fill", "Clear search") { schedule.search = ""; searchFocused = true }
                    }
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(AppPalette.bgActive, in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
                Button("Done") { schedule.searching = false }
                    .buttonStyle(MailButtonStyle(.action)).mailTypography(13, .medium)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(schedule.date.formatted(.dateTime.month(.wide)))
                        .font(.system(size: 20, weight: .semibold))
                    Text(schedule.date.formatted(.dateTime.year()))
                        .font(.system(size: 20, weight: .regular)).foregroundStyle(AppPalette.textMuted)
                }
                .tracking(-0.45).lineLimit(1).minimumScaleFactor(0.76)
                .accessibilityElement(children: .combine)
                HStack(spacing: 1) {
                    icon("chevron.left", "Previous (←)") { schedule.step(-1) }
                    Button { schedule.today() } label: {
                        Text("Today").mailTypography(13, .medium)
                            .padding(.horizontal, 10).frame(height: 28)
                            .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 7))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(AppPalette.border) }
                    }
                    .buttonStyle(MailButtonStyle(.row)).help("Today (T)")
                    icon("chevron.right", "Next (→)") { schedule.step(1) }
                }
                .fixedSize()
                Spacer(minLength: 0)
                if schedule.loaded && schedule.sources.isEmpty {
                    icon("arrow.clockwise", "Refresh (⌘R)") { schedule.refresh() }
                } else {
                    viewControls
                }
            }
        }
        .padding(.leading, leadingInset + 4).padding(.trailing, 18)
        .frame(height: 58)
    }

    @ViewBuilder
    private var viewControls: some View {
        MailSegments(choices: ScheduleMode.allCases, selection: $schedule.mode) { mode in
            Text(mode.rawValue).help("\(mode.rawValue) (\(mode.rawValue.prefix(1)))")
        }
        .frame(width: 246)
        .accessibilityLabel("Calendar view")
        HStack(spacing: 4) {
            icon("arrow.clockwise", "Refresh (⌘R)") { schedule.refresh() }
            icon("magnifyingglass", "Search events (⌘F)") { schedule.searching = true }
        }
        Button { schedule.create() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                Text("New event").font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 12).frame(height: 30)
            .background(AppPalette.textPrimary, in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
            .foregroundStyle(AppPalette.bgPrimary)
        }
        .buttonStyle(MailButtonStyle(.action)).fixedSize()
        .disabled(schedule.writable.isEmpty)
        .opacity(schedule.writable.isEmpty ? 0.45 : 1).help("New event (N)")
    }

    private func icon(_ name: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 13, weight: .medium))
                .foregroundStyle(AppPalette.textSecondary).frame(width: 28, height: 28)
        }
        .buttonStyle(MailButtonStyle(.icon)).help(help).accessibilityLabel(help)
    }

    func showDay(_ day: Date) {
        schedule.searching = false
        schedule.date = day
        schedule.mode = .day
    }

    private func header(_ days: [Date]) -> some View {
        let end = cal.date(byAdding: .day, value: 1, to: days.last!)!
        let allDay = schedule.events.filter { $0.allDay && $0.end > days[0] && $0.start < end }
        let now = schedule.now
        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                Text(TimeZone.current.abbreviation(for: schedule.date) ?? "Local")
                    .lineLimit(1).minimumScaleFactor(0.8).frame(height: 50)
                    .help(TimeZone.current.identifier)
                if !allDay.isEmpty { Text("All day").frame(height: 21) }
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(AppPalette.textMuted)
            .frame(width: ScheduleTimeline.gutter)
            ForEach(days, id: \.self) { day in
                let today = cal.isDate(day, inSameDayAs: now)
                let chosen = cal.isDate(day, inSameDayAs: schedule.date)
                let items = schedule.events(on: day, calendar: cal, from: allDay)
                VStack(spacing: 0) {
                    Button { showDay(day) } label: {
                        HStack(spacing: 5) {
                            Text(day.formatted(.dateTime.weekday(days.count == 1 ? .wide : .abbreviated)))
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(today ? AppPalette.calendarTime : AppPalette.textMuted)
                            Text(day.formatted(.dateTime.day()))
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 30, height: 30)
                                .background(today ? AppPalette.calendarDate : chosen ? AppPalette.navActive : .clear, in: Circle())
                                .foregroundStyle(today ? Color.white : AppPalette.textPrimary)
                        }
                        .frame(maxWidth: .infinity).frame(height: 42)
                    }
                    .buttonStyle(MailButtonStyle(.row))
                    .accessibilityLabel("Show " + day.formatted(date: .complete, time: .omitted))
                    .padding(.vertical, 4)
                    if !items.isEmpty {
                        VStack(spacing: 3) {
                            if days.count == 1 && items.count > 3 {
                                ScrollView {
                                    LazyVStack(spacing: 3) { ForEach(items) { chip($0) } }
                                }
                                .frame(height: 69)
                            } else {
                                ForEach(items.prefix(days.count == 1 ? 3 : 2)) { chip($0) }
                            }
                            if days.count > 1 && items.count > 2 {
                                Button("+\(items.count - 2) more") { showDay(day) }
                                    .buttonStyle(.plain).font(.caption)
                            }
                        }
                        .padding(.bottom, 6)
                    }
                }
                .padding(.horizontal, 3).frame(maxWidth: .infinity)
            }
        }
    }

    private func chip(_ event: ScheduleEvent, on day: Date? = nil) -> some View {
        let tint = Color(nsColor: event.source.tint)
        return Button { schedule.open(event) } label: {
            HStack(spacing: 5) {
                Capsule().fill(tint).frame(width: 3, height: 13)
                if !event.allDay, let day, event.start >= day {
                    Text(event.start.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11)).monospacedDigit()
                        .foregroundStyle(AppPalette.textSecondary).fixedSize()
                }
                Text(event.displayTitle).mailTypography(12, .medium)
                    .strikethrough(event.response == "declined")
                Spacer(minLength: 0)
            }
            .lineLimit(1).padding(.horizontal, 5).frame(height: 21)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(MailButtonStyle(.row))
        .help(event.displayTitle + " · " + event.source.name)
    }

    private func month(_ days: [Date]) -> some View {
        GeometryReader { geometry in
            let height = (geometry.size.height - 32) / CGFloat(days.count / 7)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(days.prefix(7), id: \.self) { day in
                        Text(day.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.textMuted)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 32)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(days, id: \.self) { day in monthCell(day, height: max(60, height)) }
                }
            }
        }
    }

    private func monthCell(_ day: Date, height: CGFloat) -> some View {
        let items = schedule.events(on: day, calendar: cal)
        let capacity = max(1, Int((height - 37) / 24))
        let limit = items.count > capacity ? capacity - 1 : capacity
        let today = cal.isDate(day, inSameDayAs: schedule.now)
        let chosen = cal.isDate(day, inSameDayAs: schedule.date)
        let inside = cal.isDate(day, equalTo: schedule.date, toGranularity: .month)
        return VStack(alignment: .leading, spacing: 3) {
            Button { showDay(day) } label: {
                HStack(spacing: 4) {
                    Text(day.formatted(.dateTime.day())).font(.system(size: 13, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(today ? AppPalette.calendarDate : chosen ? AppPalette.navActive : .clear, in: Circle())
                        .foregroundStyle(today ? .white : inside ? AppPalette.textPrimary : AppPalette.textMuted)
                    if cal.component(.day, from: day) == 1 {
                        Text(day.formatted(.dateTime.month(.abbreviated))).foregroundStyle(AppPalette.textMuted)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(MailButtonStyle(.row))
            .accessibilityLabel("Show " + day.formatted(date: .complete, time: .omitted))
            ForEach(items.prefix(limit)) { event in chip(event, on: day) }
            if items.count > limit {
                Button("+\(items.count - limit) more") { showDay(day) }
                    .mailTypography(12, .medium).foregroundStyle(AppPalette.textSecondary)
                    .buttonStyle(MailButtonStyle(.row)).padding(.leading, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(5).frame(height: height)
        .background {
            Button { schedule.create(at: day, allDay: true) } label: {
                Rectangle().fill(cal.isDateInWeekend(day) || !inside ? AppPalette.bgHover : Color.clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MailButtonStyle(.row))
            .disabled(schedule.writable.isEmpty)
            .accessibilityLabel("New all-day event on " + day.formatted(date: .complete, time: .omitted))
        }
        .overlay { Rectangle().strokeBorder(AppPalette.border, lineWidth: 0.5).allowsHitTesting(false) }
    }
}
