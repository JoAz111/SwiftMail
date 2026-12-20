import SwiftUI
import ZenMailCore

struct FocusedMailCard: View {
    let thread: CompanionThread

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(thread.subject)
                .font(ZenMobileType.rowSender)
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .textSelection(.enabled)

            SenderHeader(thread: thread)
                .padding(.top, 11)

            ScrollView {
                Text(thread.body)
                    .font(ZenMobileType.body)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .padding(.top, 13)

        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zenCard(shadow: true)
        .accessibilityElement(children: .contain)
    }
}

struct SenderHeader: View {
    let thread: CompanionThread

    var body: some View {
        HStack(spacing: 8) {
            ZenInitialsAvatar(
                initials: thread.senderInitials,
                color: avatarColor(for: thread.sender)
            )
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(thread.sender)
                    .font(ZenMobileType.rowSender)
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Text(recipientLine)
                    .font(ZenMobileType.micro)
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .lineLimit(1)
            }
        }
    }

    private var recipientLine: String {
        switch thread.recipients.count {
        case 0:
            return "To: You"
        case 1:
            return "To: \(thread.recipients[0])"
        case 2:
            return "To: \(thread.recipients[0]) and \(thread.recipients[1])"
        default:
            let leading = thread.recipients.dropLast().joined(separator: ", ")
            return "To: \(leading), and \(thread.recipients.last ?? "")"
        }
    }

    private func avatarColor(for sender: String) -> Color {
        let value = sender.unicodeScalars.reduce(0) {
            $0 + Int($1.value)
        }

        switch value % 3 {
        case 0:
            return Color(red: 0.91, green: 0.89, blue: 0.82)
        case 1:
            return Color(red: 0.86, green: 0.89, blue: 0.91)
        default:
            return Color(red: 0.90, green: 0.87, blue: 0.84)
        }
    }
}

struct MailListRow: View {
    let thread: CompanionThread

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Circle()
                .fill(
                    thread.isUnread
                        ? ZenMobilePalette.textPrimary
                        : Color.clear
                )
                .frame(width: 7, height: 7)
                .padding(.top, 6)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(thread.sender)
                        .font(
                            thread.isUnread
                                ? ZenMobileType.rowSender.weight(.bold)
                                : ZenMobileType.rowSender
                        )
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    Text(rowDate)
                        .font(ZenMobileType.micro.weight(.medium))
                        .foregroundStyle(ZenMobilePalette.textMuted)
                }

                Text(thread.subject)
                    .font(
                        thread.isUnread
                            ? ZenMobileType.rowSubject.weight(.semibold)
                            : ZenMobileType.rowSubject
                    )
                    .lineLimit(1)

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(thread.preview)
                        .font(ZenMobileType.rowPreview)
                        .foregroundStyle(ZenMobilePalette.textMuted)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    Text(thread.category.title)
                        .font(ZenMobileType.micro.weight(.semibold))
                        .foregroundStyle(ZenMobilePalette.textMuted)

                    if thread.isStarred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ZenMobilePalette.textSecondary)
                            .accessibilityLabel("Starred")
                    }
                }
            }
        }
        .foregroundStyle(ZenMobilePalette.textPrimary)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(thread.isUnread ? "Unread" : "Read")
    }

    private var rowDate: String {
        if Calendar.current.isDateInToday(thread.receivedAt) {
            return thread.receivedAt.formatted(
                date: .omitted,
                time: .shortened
            )
        }

        if Calendar.current.isDateInYesterday(thread.receivedAt) {
            return "Yesterday"
        }

        return thread.receivedAt.formatted(
            .dateTime.month(.abbreviated).day()
        )
    }
}
