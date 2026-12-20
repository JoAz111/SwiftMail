// SPDX-License-Identifier: MIT

import SwiftUI

struct OutboxView: View {
    let account: Account
    let store: MailStore
    let ui: AppUI
    @State private var entries = [OutboxEntry]()
    @State private var review: OutboxEntry?
    @State private var error: String?
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Outbox").mailTypography(20, .semibold)
            Text(account.email).foregroundStyle(.secondary)
            List(entries) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.subject.isEmpty ? "(No subject)" : item.subject)
                        Text(item.recipient).foregroundStyle(.secondary)
                    }.lineLimit(1)
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(item.label)
                        Text(item.date, style: .relative).foregroundStyle(.secondary)
                    }
                    if item.status == .pending {
                        Button("Cancel and edit") { edit(item) }
                    } else if item.status == .failedPermanent {
                        Button("Review") { review = item }
                    }
                }
                .disabled(editing)
                .padding(.vertical, 4)
            }
            .overlay { if entries.isEmpty && error == nil { Text("No queued or recent messages") } }
            HStack {
                Text(error ?? "Pending mail and the last 20 confirmed sends").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { ui.showOutbox = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 610, height: 420)
        .interactiveDismissDisabled(editing)
        .task {
            repeat {
                do { entries = try await store.outbox(accountID: account.id) }
                catch { self.error = "Couldn’t read the Outbox." }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            } while !Task.isCancelled && entries.contains { $0.status != .completed }
        }
        .alert(item: $review) { item in
            Alert(title: Text("Check Sent in Gmail first"),
                  message: Text("Delivery could not be confirmed. Restoring this message stops automatic reconciliation and opens it for editing. Sending again may create a duplicate."),
                  primaryButton: .default(Text("Restore to editor")) { edit(item) },
                  secondaryButton: .cancel())
        }
    }

    private func edit(_ item: OutboxEntry) {
        editing = true
        Task { @MainActor in
            defer { editing = false }
            do {
                try await store.editQueued(item, accountID: account.id)
                ui.showOutbox = false
                ui.overlay = .compose
            } catch {
                self.error = "Couldn’t reopen this message. Check Sent before retrying."
            }
        }
    }
}
