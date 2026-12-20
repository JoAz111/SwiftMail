import SwiftUI
import ZenMailCore

struct WatchReplyView: View {
    // Keep the reviewed message paired with this draft across inbox updates.
    @State private var thread: CompanionThread
    @Bindable var mailbox: MailboxStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isDraftFocused: Bool
    @State private var draft: String
    @State private var mode: ReplyMode
    @State private var isSending = false
    @State private var sendErrorMessage: String?

    init(thread: CompanionThread, mailbox: MailboxStore) {
        let initialDraft = Self.previewDraft(for: thread)
        _thread = State(initialValue: thread)
        self.mailbox = mailbox
        _draft = State(initialValue: initialDraft)
        _mode = State(initialValue: initialDraft.isEmpty ? .editing : .reviewing)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(thread.sender) · \(thread.subject)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(WatchDesign.secondaryText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("watch.reply.context")

                DictationResultCard(
                    draft: $draft,
                    mode: mode,
                    isDraftFocused: $isDraftFocused
                )
                .padding(.top, 10)

                HStack(spacing: 8) {
                    Button {
                        toggleEditing()
                    } label: {
                        actionLabel(
                            mode == .reviewing ? "Edit" : "Review",
                            systemImage: mode == .reviewing
                                ? "pencil"
                                : "checkmark"
                        )
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .tint(WatchDesign.accent)
                    .accessibilityIdentifier("watch.reply.edit")

                    Button {
                        send()
                    } label: {
                        actionLabel(
                            "Queue on iPhone",
                            systemImage: "paperplane.fill"
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .tint(WatchDesign.accent)
                    .disabled(isSendDisabled)
                    .opacity(isSendDisabled ? 0.45 : 1)
                    .accessibilityIdentifier("watch.reply.send")
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scenePadding(.horizontal)
        }
        .scrollIndicators(.hidden)
        .background(WatchDesign.canvas)
        .navigationTitle("")
        .accessibilityIdentifier("watch.reply.screen")
        .alert(
            "Reply unavailable",
            isPresented: Binding(
                get: { sendErrorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        sendErrorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sendErrorMessage ?? "")
        }
        .onAppear {
            focusDraftIfNeeded()
        }
    }

    @ViewBuilder
    private func actionLabel(
        _ title: String,
        systemImage: String
    ) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
        } else {
            VStack(spacing: 1) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))

                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func toggleEditing() {
        switch mode {
        case .reviewing:
            mode = .editing
            focusDraftIfNeeded()
        case .editing:
            isDraftFocused = false
            mode = .reviewing
        }
    }

    private func focusDraftIfNeeded() {
        guard mode == .editing else { return }
        Task { @MainActor in
            await Task.yield()
            isDraftFocused = true
        }
    }

    private func send() {
        guard !isSending else {
            return
        }
        isSending = true

        guard let transfer = mailbox.sendReply(draft, to: thread) else {
            isSending = false
            sendErrorMessage = "This email is no longer available to reply to."
            return
        }

        Task { @MainActor in
            await transfer.value
            isSending = false
            if let error = mailbox.actionErrorMessage {
                sendErrorMessage = error
            } else {
                dismiss()
            }
        }
    }

    private var isSendDisabled: Bool {
        isSending
            || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func previewDraft(for thread: CompanionThread) -> String {
        #if DEBUG
        guard thread.accountID == .preview,
              thread.id.providerID == "atlas-team-visit"
        else {
            return ""
        }
        return "Thursday works. Send me the prep."
        #else
        return ""
        #endif
    }
}

private struct DictationResultCard: View {
    @Binding var draft: String
    let mode: ReplyMode
    var isDraftFocused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 22, height: 22)
                    .accessibilityHidden(true)

                Text(mode == .reviewing ? "DICTATION COMPLETE" : "EDIT REPLY")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.14)
                    .foregroundStyle(WatchDesign.dictationStatus)
            }

            if mode == .reviewing {
                Text(draft)
                    .font(.body)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch.reply.draft.review")
            } else {
                TextField("Speak or type a reply", text: $draft, axis: .vertical)
                    .font(.body)
                    .textFieldStyle(.plain)
                    .focused(isDraftFocused)
                    .lineLimit(2...6)
                    .accessibilityHint("Opens the system text input and dictation interface")
                    .accessibilityIdentifier("watch.reply.draft.editor")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
        .background(
            WatchDesign.card,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }
}

private enum ReplyMode {
    case reviewing
    case editing
}
