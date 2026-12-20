import SwiftUI
import ZenMailCore

struct PriorityBriefSummaryCard: View {
    let headline: String
    let explanation: String
    let onExplain: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Text("ZENMAIL BRIEF")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(red: 191 / 255, green: 196 / 255, blue: 206 / 255))
                    .frame(width: 150, height: 13, alignment: .leading)
                    .position(x: 93, y: 22.5)

                Text(headline)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(0)
                    .frame(
                        width: max(180, proxy.size.width - 36),
                        height: 58,
                        alignment: .topLeading
                    )
                    .position(
                        x: 18 + max(180, proxy.size.width - 36) / 2,
                        y: 66
                    )

                HStack(alignment: .center, spacing: 10) {
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(
                            Color(
                                red: 215 / 255,
                                green: 215 / 255,
                                blue: 220 / 255
                            )
                        )
                        .lineLimit(2)
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        )

                    Button("Why?", action: onExplain)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 30)
                        .background(
                            ZenMobilePalette.graphite,
                            in: Capsule()
                        )
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("priorityBrief.why")
                }
                .frame(
                    width: max(180, proxy.size.width - 36),
                    height: 38
                )
                .position(x: proxy.size.width / 2, y: 119)
            }
        }
        .frame(height: 151)
        .background(
            ZenMobilePalette.action,
            in: RoundedRectangle(
                cornerRadius: ZenMobileMetrics.cardRadius,
                style: .continuous
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("priorityBrief.summary")
    }
}

struct PriorityBriefListCard: View {
    let threads: [CompanionThread]
    let onOpenThread: (CompanionThread) -> Void
    let onHandleFirst: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Handle these first")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Spacer()

                Text(threads.count, format: .number)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ZenMobilePalette.textMuted)
            }
            .padding(.horizontal, 4)
            .padding(.top, 16)
            .frame(height: 52, alignment: .top)

            if threads.isEmpty {
                Spacer(minLength: 0)

                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(ZenMobilePalette.success)

                    Text("Nothing needs your attention.")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ZenMobilePalette.textMuted)
                }

                Spacer(minLength: 11)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(threads.prefix(3).enumerated()), id: \.element.id) { entry in
                        Button {
                            onOpenThread(entry.element)
                        } label: {
                            PriorityBriefRow(
                                thread: entry.element,
                                position: entry.offset
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier(
                            "priorityBrief.row.\(entry.element.id)"
                        )
                    }
                }

                Spacer(minLength: 11)
            }

            Button(action: onHandleFirst) {
                Text("Handle first")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 33)
                    .background(
                        ZenMobilePalette.action,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
            .disabled(threads.isEmpty)
            .opacity(threads.isEmpty ? 0.45 : 1)
            .accessibilityIdentifier("priorityBrief.handleFirst")

            Spacer()
                .frame(height: 12)
        }
        .padding(.horizontal, 12)
        .frame(height: 397)
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(
                cornerRadius: ZenMobileMetrics.cardRadius,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: ZenMobileMetrics.cardRadius,
                style: .continuous
            )
            .stroke(ZenMobilePalette.border, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("priorityBrief.list")
    }
}

private struct PriorityBriefRow: View {
    let thread: CompanionThread
    let position: Int

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZenInitialsAvatar(
                initials: thread.senderInitials,
                color: avatarColor,
                size: 34
            )
            .padding(.top, 3)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 4) {
                    Text(displaySender)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ZenMobilePalette.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(reason.label)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(
                            reason.isPrimary
                                ? ZenMobilePalette.interactiveInk
                                : ZenMobilePalette.textMuted
                        )
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .frame(width: 101, alignment: .trailing)
                }
                .frame(height: 20, alignment: .top)

                Text(displaySubject)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(1)
                    .frame(height: 21, alignment: .top)

                Text(thread.preview)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .lineLimit(1)
                    .frame(height: 15, alignment: .top)
            }
            .padding(.top, 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 91, alignment: .top)
        .background(
            ZenMobilePalette.row,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .contentShape(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens a reply to this message")
    }

    private var avatarColor: Color {
        switch position {
        case 0:
            Color(red: 231 / 255, green: 223 / 255, blue: 200 / 255)
        case 1:
            Color(red: 221 / 255, green: 231 / 255, blue: 255 / 255)
        default:
            Color(red: 255 / 255, green: 231 / 255, blue: 181 / 255)
        }
    }

    private var displaySender: String {
        thread.sender
    }

    private var displaySubject: String {
        thread.subject
    }

    private var reason: (label: String, isPrimary: Bool) {
        let source = thread.urgencyReason?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        if source?.localizedCaseInsensitiveContains("today") == true {
            return (source?.uppercased() ?? "PRIORITY · TODAY", true)
        }

        if let source, !source.isEmpty {
            return (source.uppercased(), false)
        }

        return ("NEEDS YOU", false)
    }
}
