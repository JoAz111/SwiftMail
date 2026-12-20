import SwiftUI
import ZenMailCore

struct ZenModeView: View {
    @Bindable var mailbox: MailboxStore
    let onOpenInbox: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState
    private var accessibilityFocusedThreadID: MailThreadID?

    @State private var replyThread: CompanionThread?
    @State private var dragOffset: CGFloat = 0
    @State private var dragAxis: ZenModeSwipeAxis?
    @State private var isSwipeArmed = false
    @State private var thresholdFeedbackToken = 0
    @State private var departingThread: CompanionThread?
    @State private var departureOffset: CGFloat = 0
    @State private var departureOpacity = 1.0
    @State private var departureTask: Task<Void, Never>?
    @State private var undoMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                header

                Group {
                    if mailbox.inboxThreads.isEmpty
                        && departingThread == nil
                    {
                        completeState
                    } else {
                        cardStack
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, ZenMobileMetrics.screenInset)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .background(ZenMobilePalette.surfaceSubtle.ignoresSafeArea())
            .toolbarVisibility(.hidden, for: .navigationBar)
            .overlay(alignment: .bottom) {
                if let undoMessage {
                    InboxUndoToast(message: undoMessage, onUndo: undo)
                        .padding(.horizontal, ZenMobileMetrics.screenInset)
                        .padding(.bottom, 12)
                        .transition(
                            .move(edge: .bottom).combined(with: .opacity)
                        )
                }
            }
            .fullScreenCover(item: $replyThread) { thread in
                NavigationStack {
                    VoiceReplyView(thread: thread, mailbox: mailbox)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Back", systemImage: "chevron.left") {
                                    replyThread = nil
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: thresholdFeedbackToken)
        .onChange(of: mailbox.inboxThreads.first?.id, initial: true) {
            _, threadID in
            guard departingThread == nil else { return }
            accessibilityFocusedThreadID = threadID
        }
        .onDisappear {
            departureTask?.cancel()
            departureTask = nil
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Zen Mode")
                .font(ZenMobileType.screenTitle)
                .foregroundStyle(ZenMobilePalette.textPrimary)

            Text("\(mailbox.inboxThreads.count) remaining")
                .font(ZenMobileType.metadata.weight(.medium))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .contentTransition(
                    reduceMotion
                        ? .identity
                        : .numericText(countsDown: true)
                )

            Spacer(minLength: 8)

            Button("Open Inbox", systemImage: "list.bullet") {
                onOpenInbox()
            }
            .labelStyle(.iconOnly)
            .frame(
                width: ZenMobileMetrics.minimumHitTarget,
                height: ZenMobileMetrics.minimumHitTarget
            )
            .foregroundStyle(ZenMobilePalette.interactiveInk)
            .zenGlassSurface(
                radius: ZenMobileMetrics.minimumHitTarget / 2,
                isInteractive: true
            )
            .buttonStyle(ZenModePressButtonStyle())
            .accessibilityIdentifier("zen-open-inbox")
        }
        .frame(height: ZenMobileMetrics.minimumHitTarget)
    }

    private var cardStack: some View {
        GeometryReader { proxy in
            if let displayThread = departingThread
                ?? mailbox.inboxThreads.first
            {
                VStack(spacing: 10) {
                    ZStack {
                        if let nextThread = mailbox.inboxThreads.first,
                           departingThread != nil
                        {
                            FocusedMailCard(thread: nextThread)
                            .scaleEffect(reduceMotion ? 1 : 0.985)
                            .offset(y: reduceMotion ? 0 : 6)
                            .opacity(0.94)
                        }

                        if let departingThread {
                            departingCard(departingThread)
                        } else if let thread = mailbox.inboxThreads.first {
                            interactiveCard(
                                thread,
                                width: proxy.size.width
                            )
                        }
                    }
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: ZenMobileMetrics.cardRadius,
                            style: .continuous
                        )
                    )
                    .frame(
                        height: cardHeight(
                            for: displayThread,
                            availableHeight: proxy.size.height
                        )
                    )

                    if let activeThread = mailbox.inboxThreads.first {
                        actionBar(
                            thread: activeThread,
                            width: proxy.size.width
                        )
                        .disabled(departingThread != nil)
                        .opacity(departingThread == nil ? 1 : 0.7)
                    }

                    if let nextThread = mailbox.inboxThreads.dropFirst().first {
                        upNext(nextThread)
                    }
                }
            }
        }
    }

    private func departingCard(
        _ thread: CompanionThread
    ) -> some View {
        FocusedMailCard(thread: thread)
            .offset(x: reduceMotion ? 0 : departureOffset)
            .rotationEffect(
                reduceMotion
                    ? .zero
                    : .degrees(departureOffset >= 0 ? 3.2 : -3.2),
                anchor: departureOffset >= 0
                    ? .bottomTrailing
                    : .bottomLeading
            )
            .opacity(departureOpacity)
            .allowsHitTesting(false)
    }

    private func interactiveCard(
        _ thread: CompanionThread,
        width: CGFloat
    ) -> some View {
        ZStack {
            actionPlane(width: width)

            FocusedMailCard(thread: thread)
            .offset(x: dragOffset)
            .rotationEffect(
                reduceMotion
                    ? .zero
                    : .degrees(
                        3.2
                            * dragProgress(in: width)
                            * (dragOffset >= 0 ? 1 : -1)
                    ),
                anchor: dragOffset >= 0
                    ? .bottomTrailing
                    : .bottomLeading
            )
            .shadow(
                color: .black.opacity(
                    0.07 + 0.07 * dragProgress(in: width)
                ),
                radius: 8 + 4 * dragProgress(in: width),
                y: 5
            )
            .simultaneousGesture(
                cardGesture(thread: thread, width: width)
            )
            .accessibilityAction(named: "Done") {
                commit(.done, thread: thread, width: width)
            }
            .accessibilityAction(named: "Later") {
                commit(.later, thread: thread, width: width)
            }
            .accessibilityFocused(
                $accessibilityFocusedThreadID,
                equals: thread.id
            )
        }
    }

    private func actionPlane(width: CGFloat) -> some View {
        RoundedRectangle(
            cornerRadius: ZenMobileMetrics.cardRadius,
            style: .continuous
        )
        .fill(
            dragOffset >= 0
                ? ZenMobilePalette.success
                : ZenMobilePalette.graphite
        )
        .overlay(alignment: dragOffset >= 0 ? .topLeading : .topTrailing) {
            if dragOffset != 0 {
                VStack(
                    alignment: dragOffset >= 0 ? .leading : .trailing,
                    spacing: 3
                ) {
                    Image(
                        systemName: dragOffset >= 0
                            ? "archivebox.fill"
                            : "clock.fill"
                    )
                    .font(.system(size: 28, weight: .medium))

                    Text(dragOffset >= 0 ? "Done" : "Later")
                        .font(.system(size: 19, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.top, 28)
                .padding(.horizontal, 28)
                .scaleEffect(isSwipeArmed ? 1.04 : 1)
                .opacity(max(0.2, dragProgress(in: width)))
            }
        }
    }

    private func actionBar(
        thread: CompanionThread,
        width: CGFloat
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                replyThread = thread
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
                    .font(ZenMobileType.metadata.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .zenModeActionCapsule()
            .accessibilityIdentifier("zen-action-reply")

            Button {
                commit(.later, thread: thread, width: width)
            } label: {
                Label("Later", systemImage: "clock")
                    .font(ZenMobileType.metadata.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .zenModeActionCapsule()
            .accessibilityIdentifier("zen-action-later")

            Button {
                commit(.done, thread: thread, width: width)
            } label: {
                Label("Done", systemImage: "archivebox")
                    .font(ZenMobileType.metadata.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .background(
                ZenMobilePalette.action,
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .accessibilityIdentifier("zen-action-done")

            Menu {
                ShareLink(item: thread.body) {
                    Label(
                        "Share message",
                        systemImage: "square.and.arrow.up"
                    )
                }

                Button(
                    "Move to Trash",
                    systemImage: "trash",
                    role: .destructive
                ) {
                    commitTrash(thread, width: width)
                }

                Button("Undo", systemImage: "arrow.uturn.backward") {
                    undo()
                }
                .disabled(!mailbox.canUndo)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 48)
            }
            .accessibilityLabel("More actions")
            .zenModeActionCapsule()
            .accessibilityIdentifier("zen-action-more")
        }
        .foregroundStyle(ZenMobilePalette.textSecondary)
        .buttonStyle(ZenModePressButtonStyle())
        .frame(height: 48)
    }

    private func upNext(_ thread: CompanionThread) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .frame(width: 28, height: 28)
                .background(ZenMobilePalette.surfaceSubtle, in: Circle())

            Text("\(thread.sender) · \(thread.subject)")
                .font(ZenMobileType.metadata.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 8)

            Text("\(max(0, mailbox.inboxThreads.count - 1)) queued")
                .font(ZenMobileType.micro.weight(.medium))
                .foregroundStyle(ZenMobilePalette.textMuted)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(
            ZenMobilePalette.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ZenMobilePalette.border, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "Up next, \(thread.sender), \(thread.subject)"
        )
    }

    private var completeState: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .frame(width: 54, height: 54)
                .background(ZenMobilePalette.surface, in: Circle())
                .overlay {
                    Circle()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }

            Text("Zen complete")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(ZenMobilePalette.textPrimary)

            Text("You handled every message in this session.")
                .font(.system(size: 14))
                .foregroundStyle(ZenMobilePalette.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func cardGesture(
        thread: CompanionThread,
        width: CGFloat
    ) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                if dragAxis == nil {
                    dragAxis = ZenModeSwipePolicy.lockedAxis(
                        horizontal: Double(value.translation.width),
                        vertical: Double(value.translation.height)
                    )
                }

                guard dragAxis == .horizontal else {
                    return
                }

                dragOffset = min(
                    width * 0.72,
                    max(-width * 0.72, value.translation.width)
                )

                let isNowArmed = ZenModeSwipePolicy.resolve(
                    translationX: Double(value.translation.width),
                    translationY: Double(value.translation.height),
                    predictedEndX: Double(
                        value.predictedEndTranslation.width
                    ),
                    containerWidth: Double(width)
                ) != .cancel
                if isNowArmed && !isSwipeArmed {
                    thresholdFeedbackToken += 1
                }
                isSwipeArmed = isNowArmed
            }
            .onEnded { value in
                let decision: ZenModeSwipeDecision
                if dragAxis == .horizontal {
                    decision = ZenModeSwipePolicy.resolve(
                        translationX: Double(value.translation.width),
                        translationY: Double(value.translation.height),
                        predictedEndX: Double(
                            value.predictedEndTranslation.width
                        ),
                        containerWidth: Double(width)
                    )
                } else {
                    decision = .cancel
                }
                dragAxis = nil
                isSwipeArmed = false

                if decision == .cancel {
                    withAnimation(
                        reduceMotion
                            ? .easeOut(duration: 0.1)
                            : .snappy(duration: 0.22)
                    ) {
                        dragOffset = 0
                    }
                } else {
                    commit(decision, thread: thread, width: width)
                }
            }
    }

    private func dragProgress(in width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return min(1, max(0, abs(dragOffset) / (width * 0.45)))
    }

    private func cardHeight(
        for thread: CompanionThread,
        availableHeight: CGFloat
    ) -> CGFloat {
        let estimatedLines = ceil(
            Double(max(1, thread.body.count)) / 38
        )
        let bodyHeight = CGFloat(min(14, max(3, estimatedLines))) * 18
        let desiredHeight = 205 + bodyHeight
        let maximumHeight = max(280, availableHeight - 110)

        return min(maximumHeight, max(320, desiredHeight))
    }

    private func commit(
        _ decision: ZenModeSwipeDecision,
        thread: CompanionThread,
        width: CGFloat
    ) {
        guard decision != .cancel, departingThread == nil else {
            return
        }

        departingThread = thread
        departureOffset = dragOffset
        departureOpacity = 1
        dragOffset = 0
        dragAxis = nil
        isSwipeArmed = false

        switch decision {
        case .done:
            mailbox.markDone(thread.id)
            undoMessage = "Archived"
        case .later:
            mailbox.markLater(thread.id)
            undoMessage = "Moved to Later"
        case .cancel:
            return
        }

        let direction: CGFloat = decision == .done ? 1 : -1
        withAnimation(departureAnimation) {
            if reduceMotion {
                departureOpacity = 0
            } else {
                departureOffset = direction * max(width * 1.28, 430)
            }
        }

        finishDeparture(
            after: reduceMotion
                ? .milliseconds(120)
                : .milliseconds(220)
        )
    }

    private func commitTrash(
        _ thread: CompanionThread,
        width: CGFloat
    ) {
        guard departingThread == nil else { return }

        departingThread = thread
        departureOffset = 0
        departureOpacity = 1
        mailbox.markTrash(thread.id)
        undoMessage = "Moved to Trash"

        withAnimation(departureAnimation) {
            if reduceMotion {
                departureOpacity = 0
            } else {
                departureOffset = -max(width * 1.28, 430)
            }
        }

        finishDeparture(
            after: reduceMotion
                ? .milliseconds(120)
                : .milliseconds(220)
        )
    }

    private var departureAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.12)
            : .timingCurve(0.22, 1, 0.36, 1, duration: 0.22)
    }

    private func finishDeparture(after delay: Duration) {
        departureTask?.cancel()
        departureTask = Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }

            departingThread = nil
            departureOffset = 0
            departureOpacity = 1
            accessibilityFocusedThreadID = mailbox.inboxThreads.first?.id
        }
    }

    private func undo() {
        withAnimation(
            reduceMotion
                ? .easeOut(duration: 0.1)
                : .snappy(duration: 0.22)
        ) {
            mailbox.undoLastAction()
            dragOffset = 0
            undoMessage = nil
        }
    }
}

private extension View {
    func zenModeActionCapsule() -> some View {
        frame(minWidth: 44, minHeight: 48)
            .zenGlassSurface(radius: 15, isInteractive: true)
    }
}

private struct ZenModePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(
                reduceMotion || !configuration.isPressed ? 1 : 0.97
            )
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(
                reduceMotion ? nil : .linear(duration: 0.06),
                value: configuration.isPressed
            )
    }
}
