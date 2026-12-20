// SPDX-License-Identifier: MIT

import SwiftUI

struct ScheduleEventPanel: View {
    let schedule: ScheduleStore
    let accounts: [Account]
    @State private var deleting = false

    var body: some View {
        OverlayScrim(onClose: { if schedule.draft == nil { schedule.dismiss() } }) {
            VStack(alignment: .leading, spacing: 16) {
                if let draft = schedule.draft {
                    // AppKit may finish editing after dismissal. Ignore that late
                    // write and never redirect it to a subsequently opened draft.
                    let fields = Binding(get: {
                        guard let current = schedule.draft, current.id == draft.id else { return draft }
                        return current
                    }, set: { value in
                        if schedule.draft?.id == draft.id { schedule.draft = value }
                    })
                    EventEditor(draft: fields, schedule: schedule, accounts: accounts).id(draft.id)
                } else if let event = schedule.selected {
                    details(event)
                }
                if let error = schedule.saveError {
                    Text(error).foregroundStyle(AppPalette.statusError).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(22).frame(width: 486)
            .disabled(schedule.saving)
            .accessibilityIdentifier("calendar.event.panel")
        }
    }

    private func details(_ event: ScheduleEvent) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Circle().fill(Color(nsColor: event.source.tint)).frame(width: 10, height: 10)
                Text(event.source.name).mailTypography(13, .medium).lineLimit(1)
                if let account = accounts.first(where: { $0.id == event.source.accountID }),
                   account.email != event.source.name {
                    Text(account.email).foregroundStyle(AppPalette.textMuted).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let link = event.link {
                    Link(destination: link) {
                        Image(systemName: "arrow.up.forward.square").frame(width: 26, height: 26)
                    }
                    .buttonStyle(MailButtonStyle(.icon))
                    .help("Open in browser").accessibilityLabel("Open in browser")
                }
                Button { schedule.dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 26, height: 26)
                }
                .buttonStyle(MailButtonStyle(.icon)).accessibilityLabel("Close")
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 1) {
                    Text(event.start.formatted(.dateTime.month(.abbreviated)).uppercased())
                        .foregroundStyle(AppPalette.calendarTime).font(.system(size: 10, weight: .bold))
                    Text(event.start.formatted(.dateTime.day())).font(.system(size: 21, weight: .semibold))
                }
                .frame(width: 49, height: 52)
                .background(AppPalette.bgHover, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(AppPalette.border) }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(event.displayTitle).font(.system(size: 21, weight: .semibold))
                        .tracking(-0.3).lineLimit(3).textSelection(.enabled)
                    HStack(spacing: 5) {
                        if event.recurring { Image(systemName: "repeat").accessibilityLabel("Recurring") }
                        Text(when(event)).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(AppPalette.textSecondary)
                    if !event.location.isEmpty {
                        Label(event.location, systemImage: "mappin.and.ellipse").lineLimit(2)
                            .textSelection(.enabled).foregroundStyle(AppPalette.textSecondary)
                    }
                }
            }
            eventActions(event)
        }
    }

    @ViewBuilder private func eventActions(_ event: ScheduleEvent) -> some View {
        if let meeting = event.meeting {
            Link(destination: meeting) {
                HStack(spacing: 8) {
                    Image(systemName: "video.fill")
                    Text(event.source.accountID.hasPrefix("ms:") ? "Join meeting" : "Join Google Meet")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 12).frame(height: 36)
                .foregroundStyle(AppPalette.bgPrimary)
                .background(AppPalette.textPrimary, in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius))
            }
            .buttonStyle(MailButtonStyle(.action)).help(meeting.absoluteString)
        }
        if !event.guests.isEmpty || !event.notes.isEmpty {
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !event.guests.isEmpty {
                        Text("\(event.guests.count) \(event.guests.count == 1 ? "guest" : "guests")")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.textMuted)
                        ForEach(event.guests.indices, id: \.self) { index in
                            guestRow(event.guests[index])
                        }
                    }
                    if !event.notes.isEmpty {
                        Text(event.notes).textSelection(.enabled).foregroundStyle(AppPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 174).fixedSize(horizontal: false, vertical: true)
        }
        if !event.pending, event.ownEmail != nil, event.response != nil, event.source.writable, event.etag != nil {
            Divider()
            HStack(spacing: 6) {
                Text("Going?").font(.system(size: 14, weight: .semibold))
                Spacer()
                reply("Yes", "accepted", event)
                reply("Maybe", "tentative", event)
                reply("No", "declined", event)
            }
        }
        if event.editable && !event.pending {
            Divider()
            HStack {
                Button(role: .destructive) { deleting = true } label: {
                    Label("Delete", systemImage: "trash").foregroundStyle(AppPalette.statusError)
                        .padding(.horizontal, 6).frame(height: 30)
                }
                .buttonStyle(MailButtonStyle(.row))
                .alert(event.recurring ? "Delete this occurrence?" : "Delete this event?", isPresented: $deleting) {
                    Button("Cancel", role: .cancel) {}
                    Button("Delete", role: .destructive) {
                        Task { await schedule.submit(.delete(event)) }
                    }
                } message: {
                    Text(event.guests.isEmpty ? event.displayTitle : "Guests will be notified of the cancellation.")
                }
                Spacer()
                Button { schedule.edit(event) } label: {
                    Text(event.recurring ? "Edit occurrence" : "Edit event").eventAction(primary: true)
                }
                .buttonStyle(MailButtonStyle(.action))
            }
        }
    }

    private func guestRow(_ guest: ScheduleEvent.Guest) -> some View {
        HStack(spacing: 10) {
            Text(String((guest.name ?? guest.email).prefix(1)).uppercased())
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 24, height: 24).background(AvatarColor.fill(for: guest.email), in: Circle())
                .accessibilityHidden(true)
            if let name = guest.name { Text(name).mailTypography(13, .medium).lineLimit(1) }
            Text(guest.email).font(.system(size: 12)).foregroundStyle(AppPalette.textSecondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .help(guest.email)
    }

    private func reply(_ title: String, _ value: String, _ event: ScheduleEvent) -> some View {
        let active = event.response == value
        return Button {
            Task { await schedule.submit(.respond(event, value)) }
        } label: {
            HStack(spacing: 5) {
                if active { Image(systemName: "checkmark") }
                Text(title)
            }
            .eventAction(primary: active)
        }
        .buttonStyle(MailButtonStyle(.action))
        .disabled(active)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help("Send \(title) to the organizer")
    }

    private func when(_ event: ScheduleEvent) -> String {
        if event.allDay {
            let start = event.start.formatted(date: .abbreviated, time: .omitted)
            let last = event.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted)
            return (start == last ? start : "\(start) – \(last)") + " · All day"
        }
        return (event.start..<event.end).formatted(.interval.day().month().year().hour().minute())
    }
}

private extension View {
    func eventAction(primary: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
        return font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14).frame(height: 31)
            .foregroundStyle(primary ? AppPalette.bgPrimary : AppPalette.textPrimary)
            .background(primary ? AppPalette.textPrimary : AppPalette.bgHover, in: shape)
            .overlay { shape.strokeBorder(primary ? .clear : AppPalette.border) }
    }
}

private struct EventEditor: View {
    @Binding var draft: ScheduleDraft
    let schedule: ScheduleStore
    let accounts: [Account]
    @FocusState private var titleFocused: Bool
    private let calendar = Calendar.schedule

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(Color(nsColor: draft.source.tint)).frame(width: 10, height: 10)
                if draft.original == nil {
                    Picker("Calendar", selection: $draft.source) {
                        ForEach(schedule.writable) { source in
                            Text(calendarName(source)).tag(source)
                        }
                    }
                    .pickerStyle(.menu).labelsHidden().fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(calendarName(draft.source)).lineLimit(1).foregroundStyle(AppPalette.textSecondary)
                }
                Spacer(minLength: 8)
                Toggle("All day", isOn: allDay).toggleStyle(.switch).controlSize(.small)
                    .disabled(draft.original != nil).fixedSize()
            }
            TextField("Event title", text: $draft.title)
                .textFieldStyle(.plain).font(.system(size: 23, weight: .semibold)).tracking(-0.4)
                .focused($titleFocused).onAppear { titleFocused = true }
                .accessibilityIdentifier("calendar.event.title")
            Divider()
            timing
            Divider()
            VStack(spacing: 6) {
                if draft.original == nil {
                    field("person.2", "Add guests by email", $draft.guests)
                    HStack(spacing: 10) {
                        glyph("video")
                        Toggle(draft.source.accountID.hasPrefix("ms:") ? "Add Teams meeting" : "Add Google Meet", isOn: $draft.addMeeting)
                            .toggleStyle(.switch).controlSize(.small)
                        Spacer()
                    }
                    .frame(height: 30)
                }
                field("mappin.and.ellipse", "Location", $draft.location)
                HStack(alignment: .top, spacing: 10) {
                    glyph("text.alignleft").frame(height: 27)
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .textFieldStyle(.plain).lineLimit(1...3).padding(.vertical, 6)
                }
            }
            if let hint {
                Text(hint).font(.callout)
                    .foregroundStyle(draft.end <= draft.start || RecipientParsing.firstInvalid(in: draft.guests) != nil
                                     ? AppPalette.statusError : AppPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 8) {
                if draft.original?.recurring == true {
                    Label("This occurrence only", systemImage: "repeat").foregroundStyle(AppPalette.textMuted)
                }
                Spacer(minLength: 0)
                Button { schedule.dismiss() } label: { Text("Cancel").eventAction(primary: false) }
                    .buttonStyle(MailButtonStyle(.action))
                Button {
                    let change = ScheduleChange.save(draft)
                    Task { await schedule.submit(change) }
                } label: {
                    Text(schedule.saving ? "Saving…" : saveTitle).eventAction(primary: true)
                }
                .buttonStyle(MailButtonStyle(.action)).disabled(!draft.valid).opacity(draft.valid ? 1 : 0.5)
                .keyboardShortcut(.return, modifiers: [.command]).help("Save (⌘↩)")
            }
        }
    }

    private var timing: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(draft.start.formatted(.dateTime.weekday(.wide).month(.wide).day()), systemImage: "calendar")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !draft.allDay {
                    Text(TimeZone.current.abbreviation(for: draft.start) ?? TimeZone.current.identifier)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(AppPalette.textMuted)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Text("Starts").foregroundStyle(AppPalette.textSecondary)
                    DatePicker("Starts", selection: start, displayedComponents: components).labelsHidden()
                }
                GridRow {
                    Text("Ends").foregroundStyle(AppPalette.textSecondary)
                    DatePicker("Ends", selection: end, displayedComponents: components).labelsHidden()
                }
            }
            if !draft.allDay || draft.original == nil {
                HStack(spacing: 8) {
                    if !draft.allDay {
                        MailSegments(choices: [15, 30, 60, 120], selection: duration) { minutes in
                            Text(minutes >= 60 ? "\(minutes / 60)h" : "\(minutes)m")
                                .help("Set duration to \(minutes) minutes")
                        }
                        .frame(width: 190).accessibilityLabel("Duration")
                    }
                    Spacer(minLength: 0)
                    if draft.original == nil {
                        Picker("Repeat", selection: $draft.repeats) {
                            Text("Doesn’t repeat").tag("")
                            ForEach(["Daily", "Weekly", "Monthly", "Yearly"], id: \.self) { Text($0).tag($0.uppercased()) }
                        }
                        .labelsHidden().frame(width: 152)
                    }
                }
            }
        }
    }

    private var duration: Binding<Int> {
        Binding(get: { Int(draft.end.timeIntervalSince(draft.start) / 60) },
                set: { draft.end = draft.start.addingTimeInterval(Double($0) * 60) })
    }

    private func glyph(_ symbol: String) -> some View {
        Image(systemName: symbol).frame(width: 19).foregroundStyle(AppPalette.textMuted)
            .accessibilityHidden(true)
    }

    private func field(_ symbol: String, _ name: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 10) {
            glyph(symbol)
            TextField(name, text: text).textFieldStyle(.plain)
        }
        .frame(height: 30)
    }

    private var saveTitle: String {
        if draft.original != nil { return draft.original?.recurring == true ? "Save occurrence" : "Save" }
        return RecipientParsing.parse(draft.guests).isEmpty ? "Create event" : "Create and invite"
    }

    private var hint: String? {
        if draft.end <= draft.start { return "Choose an end after the start." }
        if let bad = RecipientParsing.firstInvalid(in: draft.guests) { return "Check the guest address \(bad)." }
        if draft.original?.guests.isEmpty == false || !RecipientParsing.parse(draft.guests).isEmpty {
            return "Guests will receive invitations or updates."
        }
        return nil
    }

    private func calendarName(_ source: ScheduleSource) -> String {
        guard let account = accounts.first(where: { $0.id == source.accountID }), source.name != account.email else {
            return source.name
        }
        return "\(source.name) · \(account.email)"
    }

    private var components: DatePickerComponents { draft.allDay ? .date : [.date, .hourAndMinute] }

    private var allDay: Binding<Bool> {
        Binding(get: { draft.allDay }, set: { value in
            draft.allDay = value
            let day = calendar.startOfDay(for: draft.start)
            draft.start = value ? day : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            draft.end = calendar.date(byAdding: value ? .day : .hour, value: 1, to: draft.start)!
        })
    }

    private var start: Binding<Date> {
        Binding(get: { draft.start }, set: { date in
            if draft.allDay {
                let count = calendar.dateComponents([.day], from: draft.start, to: draft.end).day ?? 1
                draft.start = calendar.startOfDay(for: date)
                draft.end = calendar.date(byAdding: .day, value: max(1, count), to: draft.start)!
            } else {
                draft.end = date.addingTimeInterval(max(60, draft.end.timeIntervalSince(draft.start)))
                draft.start = date
            }
        })
    }

    // The picker uses the last occupied day. Google uses the next midnight.
    private var end: Binding<Date> {
        Binding(get: {
            draft.allDay ? calendar.date(byAdding: .day, value: -1, to: draft.end)! : draft.end
        }, set: { date in
            draft.end = draft.allDay ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))! : date
        })
    }
}
