import SwiftUI
import ZenMailCore

struct UrgentInboxView: View {
    @Bindable var mailbox: MailboxStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedThreadID: MailThreadID?

    var body: some View {
        NavigationStack {
            if mailbox.urgentThreads.isEmpty {
                ContentUnavailableView(
                    "All clear",
                    systemImage: "checkmark.circle",
                    description: Text("Urgent mail will appear here.")
                )
                .accessibilityIdentifier("watch.urgent.empty")
            } else {
                TabView(selection: $selectedThreadID) {
                    ForEach(
                        Array(mailbox.urgentThreads.enumerated()),
                        id: \.element.id
                    ) { index, thread in
                        UrgentThreadPage(
                            thread: thread,
                            position: index + 1,
                            total: mailbox.urgentThreads.count,
                            mailbox: mailbox,
                            onDone: {
                                markDone(thread.id)
                            }
                        )
                        .tag(Optional(thread.id))
                    }
                }
                .tabViewStyle(.verticalPage)
            }
        }
        .background(WatchDesign.canvas.ignoresSafeArea())
        .onChange(of: urgentThreadIDs, initial: true) { _, threadIDs in
            guard !threadIDs.isEmpty else {
                selectedThreadID = nil
                return
            }

            if let selectedThreadID,
               threadIDs.contains(selectedThreadID)
            {
                return
            }

            selectedThreadID = threadIDs.first
        }
    }

    private var urgentThreadIDs: [MailThreadID] {
        mailbox.urgentThreads.map(\.id)
    }

    private func markDone(_ id: MailThreadID) {
        let threadIDs = urgentThreadIDs
        guard let index = threadIDs.firstIndex(of: id) else {
            return
        }

        let nextSelection: MailThreadID?
        if threadIDs.indices.contains(index + 1) {
            nextSelection = threadIDs[index + 1]
        } else if index > threadIDs.startIndex {
            nextSelection = threadIDs[index - 1]
        } else {
            nextSelection = nil
        }

        withAnimation(
            reduceMotion ? nil : .snappy(duration: 0.18)
        ) {
            selectedThreadID = nextSelection
            mailbox.markDone(id)
        }
    }
}

private struct UrgentThreadPage: View {
    let thread: CompanionThread
    let position: Int
    let total: Int
    @Bindable var mailbox: MailboxStore
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isReplyPresented = false
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: WatchSwipeAxis?

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView {
                    pageContent
                }
                .scrollIndicators(.hidden)
            } else {
                pageContent
            }
        }
        .navigationDestination(isPresented: $isReplyPresented) {
            WatchReplyView(thread: thread, mailbox: mailbox)
        }
        .background(WatchDesign.canvas)
    }

    private var pageContent: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Urgent")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("watch.urgent.title")

                Spacer(minLength: 4)

                Text("\(position) of \(total)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(WatchDesign.secondaryText)
                    .accessibilityIdentifier(
                        "watch.urgent.count.\(thread.id.providerID)"
                    )
            }
            .frame(minHeight: 20)

            ZStack(alignment: .trailing) {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(WatchDesign.done)
                    .overlay(alignment: .trailing) {
                        VStack(spacing: 2) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 20, weight: .bold))

                            Text("Done")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.trailing, 12)
                    }
                    .accessibilityHidden(true)

                UrgentMessageCard(thread: thread)
                    .offset(x: dragOffset)
                    .simultaneousGesture(doneGesture)
                    .accessibilityAction(named: "Done", onDone)
            }
            .clipShape(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .frame(maxWidth: .infinity, minHeight: 98, maxHeight: .infinity)

            actionButtons
        }
        .scenePadding(.horizontal)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var actionButtons: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 6) {
                replyButton
                doneButton
            }
        } else {
            HStack(spacing: 8) {
                replyButton
                doneButton
            }
        }
    }

    private var replyButton: some View {
        Button {
            isReplyPresented = true
        } label: {
            actionLabel(
                "Reply",
                systemImage: "arrowshape.turn.up.left.fill"
            )
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.capsule)
        .tint(WatchDesign.accent)
        .accessibilityIdentifier(
            "watch.urgent.reply.\(thread.id.providerID)"
        )
    }

    private var doneButton: some View {
        Button(action: onDone) {
            actionLabel("Done", systemImage: "checkmark")
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .tint(WatchDesign.done)
        .accessibilityIdentifier(
            "watch.urgent.done.button.\(thread.id.providerID)"
        )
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

    private var doneGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if dragAxis == nil {
                    dragAxis = WatchDoneSwipePolicy.axis(
                        horizontal: Double(value.translation.width),
                        vertical: Double(value.translation.height)
                    )
                }

                guard dragAxis == .horizontal else {
                    return
                }

                dragOffset = CGFloat(
                    WatchDoneSwipePolicy.revealOffset(
                        horizontal: Double(value.translation.width),
                        vertical: Double(value.translation.height)
                    )
                )
            }
            .onEnded { value in
                let completesDone = dragAxis == .horizontal
                    && WatchDoneSwipePolicy.shouldComplete(
                        horizontal: Double(value.translation.width),
                        vertical: Double(value.translation.height),
                        predictedHorizontal: Double(
                            value.predictedEndTranslation.width
                        ),
                        predictedVertical: Double(
                            value.predictedEndTranslation.height
                        )
                    )
                dragAxis = nil

                if completesDone {
                    dragOffset = 0
                    onDone()
                } else {
                    withAnimation(
                        reduceMotion ? nil : .snappy(duration: 0.2)
                    ) {
                        dragOffset = 0
                    }
                }
            }
    }
}

private struct UrgentMessageCard: View {
    let thread: CompanionThread

    private var usesWaitingStyle: Bool {
        thread.urgencyReason?.localizedCaseInsensitiveContains("waiting") == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(thread.sender)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Text(displaySubject)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)

            Text(displayPreview)
                .font(.caption2)
                .foregroundStyle(WatchDesign.messageText)
                .lineLimit(2)
                .frame(maxHeight: .infinity, alignment: .top)
                .layoutPriority(1)

            if let urgencyReason = displayUrgencyReason {
                Text(urgencyReason)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(
                        usesWaitingStyle
                            ? WatchDesign.messageText
                            : WatchDesign.urgencyText
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .background(
                        usesWaitingStyle
                            ? WatchDesign.neutralPill
                            : WatchDesign.urgencyBackground,
                        in: Capsule()
                    )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .background(
            WatchDesign.card,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityHint("Swipe left or use Actions to mark Done")
        .accessibilityIdentifier("watch.urgent.card.\(thread.id.providerID)")
    }

    private var displaySubject: String {
        thread.subject
    }

    private var displayPreview: String {
        thread.preview
    }

    private var displayUrgencyReason: String? {
        thread.urgencyReason
    }
}

enum WatchDesign {
    static let canvas = Color(
        red: 4.0 / 255.0,
        green: 4.0 / 255.0,
        blue: 5.0 / 255.0
    )

    static let card = Color(
        red: 27.0 / 255.0,
        green: 27.0 / 255.0,
        blue: 29.0 / 255.0
    )

    static let secondaryText = Color(
        red: 173.0 / 255.0,
        green: 173.0 / 255.0,
        blue: 184.0 / 255.0
    )

    static let messageText = Color(
        red: 199.0 / 255.0,
        green: 199.0 / 255.0,
        blue: 209.0 / 255.0
    )

    static let accent = Color(
        red: 52.0 / 255.0,
        green: 52.0 / 255.0,
        blue: 56.0 / 255.0
    )

    static let neutralTint = Color(
        red: 224.0 / 255.0,
        green: 224.0 / 255.0,
        blue: 229.0 / 255.0
    )

    static let done = Color(
        red: 13.0 / 255.0,
        green: 122.0 / 255.0,
        blue: 79.0 / 255.0
    )

    static let urgencyBackground = Color(
        red: 41.0 / 255.0,
        green: 41.0 / 255.0,
        blue: 43.0 / 255.0
    )

    static let urgencyText = Color(
        red: 224.0 / 255.0,
        green: 224.0 / 255.0,
        blue: 229.0 / 255.0
    )

    static let neutralPill = Color(
        red: 41.0 / 255.0,
        green: 41.0 / 255.0,
        blue: 43.0 / 255.0
    )

    static let dictationStatus = Color(
        red: 199.0 / 255.0,
        green: 199.0 / 255.0,
        blue: 209.0 / 255.0
    )
}
