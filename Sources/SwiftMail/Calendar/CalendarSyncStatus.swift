// SPDX-License-Identifier: MIT

import SwiftUI

extension ScheduleView {
    @ViewBuilder var syncStatus: some View {
        if schedule.incomplete || !schedule.pending.isEmpty || !schedule.errors.isEmpty {
            HStack(spacing: 10) {
                if schedule.incomplete {
                    Label("Some dates haven’t synced yet", systemImage: "icloud.and.arrow.down")
                } else if let date = schedule.lastRefresh, !schedule.errors.isEmpty {
                    Text("Last synced \(date, style: .relative) ago")
                }
                Spacer()
                if let edit = schedule.pending.first(where: { $0.failure != nil }) {
                    ReviewCalendarChange(schedule: schedule, edit: edit)
                } else if !schedule.pending.isEmpty {
                    Label("\(schedule.pending.count) pending", systemImage: "clock")
                }
            }
            .mailTypography(12).foregroundStyle(AppPalette.textSecondary)
            .padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}

private struct ReviewCalendarChange: View {
    let schedule: ScheduleStore
    let edit: ScheduleEdit
    @State private var reviewing = false

    var body: some View {
        Button("Review change") { reviewing = true }
            .popover(isPresented: $reviewing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(edit.title).font(.headline)
                    Text(edit.failure ?? "")
                    if let event = edit.overlay() {
                        Text(event.start.formatted())
                        if !event.location.isEmpty { Text(event.location) }
                        if !event.notes.isEmpty { Text(event.notes).lineLimit(8).textSelection(.enabled) }
                    } else {
                        Text("Requested deletion")
                    }
                    HStack {
                        Button("Discard local change", role: .destructive) {
                            reviewing = false
                            Task { await schedule.discard(edit) }
                        }
                        Button("Keep for review") { reviewing = false }
                    }
                }.padding(18).frame(width: 340)
            }
    }
}
