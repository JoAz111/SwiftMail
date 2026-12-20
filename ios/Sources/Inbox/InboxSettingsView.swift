import SwiftUI

enum InboxPreferenceKey {
    static let selectedSplit = "zenmail.inbox.selectedSplit"
    static let leadingSwipe = "zenmail.inbox.leadingSwipe"
    static let trailingSwipe = "zenmail.inbox.trailingSwipe"
}

enum MailSwipeAction: String, CaseIterable, Identifiable {
    case archive
    case trash

    var id: Self { self }

    var title: String {
        switch self {
        case .archive: "Archive"
        case .trash: "Trash"
        }
    }

    var symbol: String {
        switch self {
        case .archive: "archivebox"
        case .trash: "trash"
        }
    }
}

struct InboxSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @AppStorage(InboxPreferenceKey.leadingSwipe)
    private var leadingSwipeRawValue = MailSwipeAction.archive.rawValue

    @AppStorage(InboxPreferenceKey.trailingSwipe)
    private var trailingSwipeRawValue = MailSwipeAction.trash.rawValue

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Swipe right", selection: leadingSwipeAction) {
                        swipeActionOptions
                    }

                    Picker("Swipe left", selection: trailingSwipeAction) {
                        swipeActionOptions
                    }
                } header: {
                    Text("Swipe actions")
                } footer: {
                    Text(
                        "A full swipe performs the selected action. You can undo from the Inbox."
                    )
                }

                Section("Inbox") {
                    LabeledContent("Default split", value: "Last viewed")

                    Label(
                        "Zen Mode keeps the card-by-card workflow separate from your regular Inbox.",
                        systemImage: "rectangle.stack"
                    )
                    .foregroundStyle(ZenMobilePalette.textSecondary)
                }
            }
            .navigationTitle("Inbox settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var swipeActionOptions: some View {
        ForEach(MailSwipeAction.allCases) { action in
            Label(action.title, systemImage: action.symbol)
                .tag(action)
        }
    }

    private var leadingSwipeAction: Binding<MailSwipeAction> {
        Binding(
            get: {
                MailSwipeAction(rawValue: leadingSwipeRawValue) ?? .archive
            },
            set: {
                leadingSwipeRawValue = $0.rawValue
            }
        )
    }

    private var trailingSwipeAction: Binding<MailSwipeAction> {
        Binding(
            get: {
                MailSwipeAction(rawValue: trailingSwipeRawValue) ?? .trash
            },
            set: {
                trailingSwipeRawValue = $0.rawValue
            }
        )
    }
}
