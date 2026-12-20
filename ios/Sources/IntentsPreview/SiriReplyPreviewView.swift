import SwiftUI

struct SiriReplyConfirmation: Equatable, Sendable {
    let recipientName: String
    let recipientAddress: String
    let subject: String
    let body: String
    let sendingAccount: String
}

struct SiriReplyPreviewView: View {
    let recipientName: String
    let recipientAddress: String
    let subject: String
    let accounts: [String]
    let sendUnavailableReason: String?
    let onCancel: () -> Void
    let onConfirmSend: (SiriReplyConfirmation) -> Void

    @State private var draftBody: String
    @State private var selectedAccount: String
    @State private var isEditing = false

    init(
        recipientName: String,
        recipientAddress: String,
        subject: String,
        initialDraft: String,
        accounts: [String],
        initialAccount: String? = nil,
        sendUnavailableReason: String? = nil,
        onCancel: @escaping () -> Void,
        onConfirmSend: @escaping (SiriReplyConfirmation) -> Void
    ) {
        self.recipientName = recipientName
        self.recipientAddress = recipientAddress
        self.subject = subject
        self.accounts = accounts
        self.sendUnavailableReason = sendUnavailableReason
        self.onCancel = onCancel
        self.onConfirmSend = onConfirmSend
        _draftBody = State(initialValue: initialDraft)
        _selectedAccount = State(
            initialValue: initialAccount ?? accounts.first ?? ""
        )
    }

    init(
        recipient: String,
        subject: String,
        draft: String,
        account: String,
        onCancel: @escaping () -> Void,
        onSend: @escaping (String) -> Void
    ) {
        self.init(
            recipientName: recipient,
            recipientAddress: recipient,
            subject: subject,
            initialDraft: draft,
            accounts: account.isEmpty ? [] : [account],
            initialAccount: account,
            onCancel: onCancel,
            onConfirmSend: { confirmation in
                onSend(confirmation.body)
            }
        )
    }

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(
                        color: Color(
                            red: 232 / 255,
                            green: 240 / 255,
                            blue: 252 / 255
                        ),
                        location: 0
                    ),
                    .init(
                        color: Color(
                            red: 247 / 255,
                            green: 247 / 255,
                            blue: 250 / 255
                        ),
                        location: 0.55
                    ),
                    .init(
                        color: Color(
                            red: 224 / 255,
                            green: 240 / 255,
                            blue: 235 / 255
                        ),
                        location: 1
                    ),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 0) {
                    SiriRequestCard(recipientName: recipientName)
                        .frame(height: 62)
                        .accessibilityIdentifier("siriReplyPreview.request")

                    Spacer()
                        .frame(height: 17)

                    SiriReplySnippetCard(
                        recipientName: recipientName,
                        recipientAddress: recipientAddress,
                        subject: subject,
                        accounts: accounts,
                        draftBody: $draftBody,
                        selectedAccount: $selectedAccount,
                        isEditing: $isEditing,
                        sendUnavailableReason: sendUnavailableReason,
                        onCancel: onCancel,
                        onConfirmSend: confirmSend
                    )
                    .frame(height: 494)
                    .accessibilityIdentifier("siriReplyPreview.snippet")

                    Spacer()
                        .frame(height: 30)

                    SiriListeningBar()
                        .frame(width: 295, height: 54)
                        .accessibilityIdentifier("siriReplyPreview.listening")

                    Spacer(minLength: 20)
                }
                .frame(maxWidth: 361)
                .padding(.top, 17)
                .padding(.horizontal, ZenMobileMetrics.screenInset)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("siriReplyPreview.screen")
    }

    private var canConfirm: Bool {
        sendUnavailableReason == nil
            && !selectedAccount.isEmpty
            && !draftBody.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
    }

    private func confirmSend() {
        guard canConfirm else {
            return
        }

        onConfirmSend(
            SiriReplyConfirmation(
                recipientName: recipientName,
                recipientAddress: recipientAddress,
                subject: subject,
                body: draftBody.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
                sendingAccount: selectedAccount
            )
        )
    }
}

private struct SiriRequestCard: View {
    let recipientName: String

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text("Reply to \(recipientName) and say Thursday works")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(1)
                    .frame(height: 21, alignment: .top)

                Text("Asked with Siri")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .frame(height: 14, alignment: .top)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(red: 215 / 255, green: 220 / 255, blue: 231 / 255), lineWidth: 1)
        }
    }
}

private struct SiriReplySnippetCard: View {
    let recipientName: String
    let recipientAddress: String
    let subject: String
    let accounts: [String]
    @Binding var draftBody: String
    @Binding var selectedAccount: String
    @Binding var isEditing: Bool
    let sendUnavailableReason: String?
    let onCancel: () -> Void
    let onConfirmSend: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let innerWidth = max(0, proxy.size.width - 32)

            ZStack(alignment: .topLeading) {
                appHeader(width: proxy.size.width)

                Text("Reply to \(recipientName)")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(1)
                    .frame(width: innerWidth, height: 27, alignment: .leading)
                    .position(x: 16 + innerWidth / 2, y: 81.5)

                Text("Re: \(subject)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .lineLimit(1)
                    .frame(width: innerWidth, height: 16, alignment: .leading)
                    .position(x: 16 + innerWidth / 2, y: 106)

                generatedReply(width: innerWidth)
                    .frame(width: innerWidth, height: 153)
                    .position(x: 16 + innerWidth / 2, y: 207.5)

                sendingAccount(width: innerWidth)
                    .frame(width: innerWidth, height: 55)
                    .position(x: 16 + innerWidth / 2, y: 326.5)

                confirmationStatus(width: innerWidth)
                    .position(x: 16 + innerWidth / 2, y: 375.5)

                actionButtons(width: innerWidth)
                    .frame(width: innerWidth, height: 55)
                    .position(x: 16 + innerWidth / 2, y: 434.5)
            }
        }
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color(red: 215 / 255, green: 220 / 255, blue: 231 / 255), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func appHeader(width: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 9 / 255, green: 9 / 255, blue: 10 / 255))

            Image("ZenSharpZ")
                .resizable()
                .renderingMode(.template)
                .foregroundStyle(.white)
                .scaledToFit()
                .frame(width: 22, height: 22)
        }
        .frame(width: 36, height: 36)
        .position(x: 34, y: 34)
        .accessibilityHidden(true)

        Text("ZenMail")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(ZenMobilePalette.textPrimary)
            .frame(width: 130, height: 20, alignment: .leading)
            .position(x: 127, y: 28)

        Text("DRAFT")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(ZenMobilePalette.textSecondary)
            .frame(width: 78, height: 28)
            .background(ZenMobilePalette.brief, in: Capsule())
            .position(x: width - 55, y: 33)
            .accessibilityLabel("Draft reply")
    }

    private func generatedReply(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Text("TO")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(width: 30, height: 12, alignment: .leading)
                .position(x: 29, y: 19)

            Text("\(recipientName)  <\(recipientAddress)>")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: max(0, width - 59), height: 16, alignment: .leading)
                .position(x: 45 + max(0, width - 59) / 2, y: 19)

            if isEditing {
                TextEditor(text: $draftBody)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .scrollContentBackground(.hidden)
                    .writingToolsBehavior(.complete)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(width: width - 20, height: 103)
                    .position(x: width / 2, y: 91)
                    .accessibilityLabel("Reply draft")
                    .accessibilityIdentifier("siriReplyPreview.editor")
            } else {
                Text(draftBody)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(3)
                    .frame(
                        width: max(0, width - 28),
                        height: 60,
                        alignment: .topLeading
                    )
                    .position(x: width / 2, y: 72)

                Button("Edit reply") {
                    isEditing = true
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .frame(width: 102, height: 30)
                .background(
                    ZenMobilePalette.surface,
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }
                .buttonStyle(.plain)
                .position(x: width - 65, y: 126)
                .accessibilityIdentifier("siriReplyPreview.edit")
            }
        }
        .background(
            ZenMobilePalette.canvas,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func sendingAccount(width: CGFloat) -> some View {
        Menu {
            Picker("Send from", selection: $selectedAccount) {
                ForEach(accounts, id: \.self) { account in
                    Text(account)
                        .tag(account)
                }
            }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("SEND FROM")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ZenMobilePalette.textMuted)
                        .frame(height: 16, alignment: .top)

                    Text(selectedAccount.isEmpty ? "No account available" : selectedAccount)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ZenMobilePalette.textPrimary)
                        .lineLimit(1)
                        .frame(height: 16, alignment: .top)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .frame(width: 18, height: 18)
            }
            .padding(.horizontal, 12)
            .frame(width: width, height: 55)
            .contentShape(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(ZenMobilePalette.border, lineWidth: 1)
        }
        .accessibilityIdentifier("siriReplyPreview.accountPicker")
    }

    @ViewBuilder
    private func confirmationStatus(width: CGFloat) -> some View {
        if let sendUnavailableReason {
            Text(sendUnavailableReason)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(width: width, height: 32)
                .accessibilityIdentifier("siriReplyPreview.sendUnavailable")
        } else {
            Text("Siri prepared this. ZenMail will not send until you confirm.")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: width, height: 15)
        }
    }

    private func actionButtons(width: CGFloat) -> some View {
        HStack(spacing: 8) {
            Button("Cancel", action: onCancel)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .frame(width: min(104, width * 0.32), height: 55)
                .background(
                    ZenMobilePalette.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: 17, style: .continuous)
                )
                .buttonStyle(.plain)
                .accessibilityIdentifier("siriReplyPreview.cancel")

            Button("Send reply", action: onConfirmSend)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 55)
                .background(
                    ZenMobilePalette.action,
                    in: RoundedRectangle(cornerRadius: 17, style: .continuous)
                )
                .buttonStyle(.plain)
                .disabled(sendDisabled)
                .opacity(sendDisabled ? 0.45 : 1)
                .accessibilityIdentifier("siriReplyPreview.send")
        }
    }

    private var sendDisabled: Bool {
        sendUnavailableReason != nil
            || selectedAccount.isEmpty
            || draftBody.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
    }
}

private struct SiriListeningBar: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)

            Spacer(minLength: 0)

            Text("Ready for changes")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ZenMobilePalette.textSecondary)
        }
        .padding(.horizontal, 16)
        .background(
            ZenMobilePalette.surface,
            in: Capsule()
        )
        .overlay {
            Capsule()
                .stroke(Color(red: 215 / 255, green: 220 / 255, blue: 231 / 255), lineWidth: 1)
        }
    }
}
