import SwiftUI
import ZenMailCore

struct InboxView: View {
    @Bindable var mailbox: MailboxStore
    @Binding var hidesTabBar: Bool
    let onOpenPriorityBrief: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(InboxPreferenceKey.selectedSplit)
    private var selectedSplitRawValue = InboxSplit.priority.rawValue

    @AppStorage(InboxPreferenceKey.leadingSwipe)
    private var leadingSwipeRawValue = MailSwipeAction.archive.rawValue

    @AppStorage(InboxPreferenceKey.trailingSwipe)
    private var trailingSwipeRawValue = MailSwipeAction.trash.rawValue

    @State private var showsSettings = false
    @State private var undoMessage: String?
    @State private var undoDismissTask: Task<Void, Never>?
    @State private var path: [MailThreadID] = []
    @Namespace private var splitSelectorNamespace

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header
                splitPicker

                if visibleThreads.isEmpty {
                    emptyState
                } else {
                    inboxList
                }
            }
            .background(ZenMobilePalette.surfaceSubtle.ignoresSafeArea())
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: MailThreadID.self) { threadID in
                if let thread = thread(for: threadID) {
                    MailThreadDetailView(
                        thread: thread,
                        mailbox: mailbox,
                        onArchive: {
                            quickSkip(thread, action: .archive)
                        },
                        onLater: {
                            quickSkip(thread, action: .later)
                        },
                        onTrash: {
                            quickSkip(thread, action: .trash)
                        },
                        onVisibilityChange: { isVisible in
                            hidesTabBar = isVisible || !path.isEmpty
                        }
                    )
                } else {
                    unavailableThread
                }
            }
            .sheet(isPresented: $showsSettings) {
                InboxSettingsView()
            }
            .onChange(of: path, initial: true) { _, newPath in
                withAnimation(
                    ZenMobileMotion.quick(reduceMotion: reduceMotion)
                ) {
                    hidesTabBar = !newPath.isEmpty
                }
            }
            .onDisappear {
                if path.isEmpty {
                    hidesTabBar = false
                }
            }
            .onChange(of: mailbox.actionErrorMessage) { _, errorMessage in
                if errorMessage != nil {
                    clearUndoReceipt()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let undoMessage {
                InboxUndoToast(
                    message: undoMessage,
                    onUndo: undo
                )
                .padding(.horizontal, ZenMobileMetrics.screenInset)
                .padding(.bottom, undoReceiptBottomPadding)
                .transition(
                    .move(edge: .bottom).combined(with: .opacity)
                )
                .zIndex(20)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Inbox")
                .font(ZenMobileType.screenTitle)
                .foregroundStyle(ZenMobilePalette.textPrimary)

            Text(mailbox.inboxCount, format: .number)
                .font(ZenMobileType.metadata.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(ZenMobilePalette.surface, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(ZenMobilePalette.border, lineWidth: 1)
                }

            Spacer(minLength: 8)

            Button("Priority brief", systemImage: "rectangle.stack") {
                onOpenPriorityBrief()
            }
            .labelStyle(.iconOnly)
            .zenHeaderButton()
            .buttonStyle(ZenQuietButtonStyle())
            .accessibilityIdentifier("inbox-priority-brief")

            Button("Inbox settings", systemImage: "gearshape") {
                showsSettings = true
            }
            .labelStyle(.iconOnly)
            .zenHeaderButton()
            .buttonStyle(ZenQuietButtonStyle())
            .accessibilityIdentifier("inbox-settings")
        }
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .frame(height: 58)
    }

    private var splitPicker: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                splitButtons(proxy: proxy)
                .padding(.horizontal, ZenMobileMetrics.screenInset)
                .padding(.vertical, 7)
            }
            .onAppear {
                proxy.scrollTo(selectedSplit.rawValue, anchor: .center)
            }
            .onChange(of: selectedSplitRawValue) {
                withAnimation(
                    ZenMobileMotion.quick(reduceMotion: reduceMotion)
                ) {
                    proxy.scrollTo(selectedSplit.rawValue, anchor: .center)
                }
            }
            .scrollIndicators(.hidden)
            .background(ZenMobilePalette.surfaceSubtle)
            .overlay(alignment: .bottom) {
                Divider()
                    .overlay(ZenMobilePalette.border)
            }
        }
    }

    @ViewBuilder
    private func splitButtons(proxy: ScrollViewProxy) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 7) {
                splitButtonRow(proxy: proxy, usesLiquidGlass: true)
            }
        } else {
            splitButtonRow(proxy: proxy, usesLiquidGlass: false)
        }
    }

    private func splitButtonRow(
        proxy: ScrollViewProxy,
        usesLiquidGlass: Bool
    ) -> some View {
        HStack(spacing: 7) {
            ForEach(InboxSplit.allCases) { split in
                Button {
                    withAnimation(
                        ZenMobileMotion.quick(
                            reduceMotion: reduceMotion
                        )
                    ) {
                        selectedSplitRawValue = split.rawValue
                        proxy.scrollTo(split.rawValue, anchor: .center)
                    }
                } label: {
                    splitButtonLabel(
                        for: split,
                        usesLiquidGlass: usesLiquidGlass
                    )
                }
                .id(split.rawValue)
                .buttonStyle(ZenQuietButtonStyle())
                .accessibilityLabel(
                    "\(split.title), \(count(for: split)) messages"
                )
                .accessibilityAddTraits(
                    split == selectedSplit ? .isSelected : []
                )
                .accessibilityIdentifier(
                    "inbox-split-\(split.rawValue)"
                )
            }
        }
    }

    @ViewBuilder
    private func splitButtonLabel(
        for split: InboxSplit,
        usesLiquidGlass: Bool
    ) -> some View {
        if split == selectedSplit,
           #available(iOS 26.0, *),
           usesLiquidGlass
        {
            splitButtonLabelContent(for: split)
                    .glassEffect(
                        .regular
                            .tint(ZenMobilePalette.graphite)
                            .interactive(),
                        in: Capsule()
                    )
                    .glassEffectID(
                        "inbox-split-selector",
                        in: splitSelectorNamespace
                    )
        } else {
            splitButtonLabelContent(for: split)
                .background(
                    split == selectedSplit
                        ? ZenMobilePalette.graphite
                        : ZenMobilePalette.surface,
                    in: Capsule()
                )
                .overlay {
                    if split != selectedSplit {
                        Capsule()
                            .stroke(
                                ZenMobilePalette.border,
                                lineWidth: 1
                            )
                    }
                }
        }
    }

    private func splitButtonLabelContent(
        for split: InboxSplit
    ) -> some View {
        HStack(spacing: 5) {
            Text(split.title)

            Text(count(for: split), format: .number)
                .foregroundStyle(
                    split == selectedSplit
                        ? Color.white.opacity(0.72)
                        : ZenMobilePalette.textMuted
                )
        }
        .font(ZenMobileType.metadata.weight(.semibold))
        .foregroundStyle(
            split == selectedSplit
                ? .white
                : ZenMobilePalette.textSecondary
        )
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var inboxList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(visibleThreads) { thread in
                    SwipeableInboxRow(
                        thread: thread,
                        leadingAction: leadingSwipeAction,
                        trailingAction: trailingSwipeAction,
                        onOpen: {
                            hidesTabBar = true
                            path.append(thread.id)
                        },
                        onLeadingAction: {
                            perform(leadingSwipeAction, on: thread)
                        },
                        onTrailingAction: {
                            perform(trailingSwipeAction, on: thread)
                        }
                    )
                    .accessibilityIdentifier(
                        "inbox-thread-\(thread.id.providerID)"
                    )

                    Divider()
                        .overlay(ZenMobilePalette.border)
                        .padding(.leading, 52)
                }
            }
            .padding(.top, 3)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(ZenMobilePalette.surface)
        .refreshable {
            await mailbox.refresh()
        }
        .accessibilityIdentifier("inbox-thread-list")
    }

    private var emptyState: some View {
        ContentUnavailableView(
            selectedSplit == .all ? "Inbox complete" : "No \(selectedSplit.title) mail",
            systemImage: selectedSplit == .all
                ? "checkmark.circle"
                : selectedSplit.symbol,
            description: Text(
                selectedSplit == .all
                    ? "New mail will appear here."
                    : "Messages in this split will appear here."
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var unavailableThread: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.title2)
                .foregroundStyle(ZenMobilePalette.textMuted)

            Text("This message is no longer in the Inbox.")
                .font(ZenMobileType.body)
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(ZenMobileMetrics.screenInset)
        .background(ZenMobilePalette.surface.ignoresSafeArea())
    }

    private func perform(
        _ action: MailSwipeAction,
        on thread: CompanionThread
    ) {
        switch action {
        case .archive:
            archive(thread)
        case .trash:
            trash(thread)
        }
    }

    private var selectedSplit: InboxSplit {
        InboxSplit(rawValue: selectedSplitRawValue) ?? .priority
    }

    private var undoReceiptBottomPadding: CGFloat {
        path.isEmpty
            ? 8
            : 76
    }

    private var visibleThreads: [CompanionThread] {
        threads(for: selectedSplit)
    }

    private var leadingSwipeAction: MailSwipeAction {
        MailSwipeAction(rawValue: leadingSwipeRawValue) ?? .archive
    }

    private var trailingSwipeAction: MailSwipeAction {
        MailSwipeAction(rawValue: trailingSwipeRawValue) ?? .trash
    }

    private func count(for split: InboxSplit) -> Int {
        threads(for: split).count
    }

    private func threads(for split: InboxSplit) -> [CompanionThread] {
        mailbox.threads(in: split)
    }

    private func thread(for id: MailThreadID) -> CompanionThread? {
        mailbox.inboxThreads.first { $0.id == id }
    }

    private func archive(_ thread: CompanionThread) {
        withAnimation(ZenMobileMotion.quick(reduceMotion: reduceMotion)) {
            mailbox.markDone(thread.id)
            showUndoReceipt("Archived")
        }
    }

    private func moveLater(_ thread: CompanionThread) {
        withAnimation(ZenMobileMotion.quick(reduceMotion: reduceMotion)) {
            mailbox.markLater(thread.id)
            showUndoReceipt("Moved to Later")
        }
    }

    private func trash(_ thread: CompanionThread) {
        withAnimation(ZenMobileMotion.quick(reduceMotion: reduceMotion)) {
            mailbox.markTrash(thread.id)
            showUndoReceipt("Moved to Trash")
        }
    }

    private func undo() {
        withAnimation(ZenMobileMotion.quick(reduceMotion: reduceMotion)) {
            mailbox.undoLastAction()
            clearUndoReceipt()
        }
    }

    private func showUndoReceipt(_ message: String) {
        undoDismissTask?.cancel()
        undoMessage = message
        undoDismissTask = Task {
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return
            }

            guard !Task.isCancelled else {
                return
            }

            withAnimation(
                ZenMobileMotion.quick(reduceMotion: reduceMotion)
            ) {
                undoMessage = nil
            }
            undoDismissTask = nil
        }
    }

    private func clearUndoReceipt() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        undoMessage = nil
    }

    private func quickSkip(
        _ thread: CompanionThread,
        action: InboxReaderAction
    ) {
        let currentThreads = visibleThreads
        let successorID = nextThreadID(
            after: thread.id,
            in: currentThreads
        )

        switch action {
        case .archive:
            archive(thread)
        case .later:
            moveLater(thread)
        case .trash:
            trash(thread)
        }

        withAnimation(
            ZenMobileMotion.quick(reduceMotion: reduceMotion)
        ) {
            if let successorID, !path.isEmpty {
                path[path.index(before: path.endIndex)] = successorID
                hidesTabBar = true
            } else {
                path.removeAll()
                hidesTabBar = false
            }
        }
    }

    private func nextThreadID(
        after currentID: MailThreadID,
        in threads: [CompanionThread]
    ) -> MailThreadID? {
        guard let index = threads.firstIndex(where: {
            $0.id == currentID
        }) else {
            return nil
        }

        if threads.indices.contains(index + 1) {
            return threads[index + 1].id
        }

        if index > threads.startIndex {
            return threads[index - 1].id
        }

        return nil
    }
}

private enum InboxReaderAction {
    case archive
    case later
    case trash
}

struct InboxUndoToast: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(ZenMobileType.metadata.weight(.medium))
                .foregroundStyle(.white)

            Spacer(minLength: 12)

            Button("Undo", action: onUndo)
                .font(ZenMobileType.metadata.weight(.semibold))
                .foregroundStyle(.white)
                .frame(minHeight: ZenMobileMetrics.minimumHitTarget)
                .buttonStyle(ZenQuietButtonStyle())
                .accessibilityIdentifier("undo-toast-action")
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 340, minHeight: 44)
        .background(
            ZenMobilePalette.graphite,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
        .accessibilityElement(children: .contain)
    }
}

private struct SwipeableInboxRow: View {
    let thread: CompanionThread
    let leadingAction: MailSwipeAction
    let trailingAction: MailSwipeAction
    let onOpen: () -> Void
    let onLeadingAction: () -> Void
    let onTrailingAction: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragAxis: Axis?
    @State private var horizontalOffset: CGFloat = 0

    var body: some View {
        ZStack {
            swipeBackground

            Button(action: onOpen) {
                MailListRow(thread: thread)
                    .padding(.horizontal, ZenMobileMetrics.screenInset)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .background(ZenMobilePalette.row)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ZenQuietButtonStyle())
            .offset(x: horizontalOffset)
            .accessibilityHint("Opens this email")
        }
        .frame(maxWidth: .infinity, minHeight: 72)
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(dragGesture)
        .accessibilityAction(named: Text(leadingAction.title)) {
            onLeadingAction()
        }
        .accessibilityAction(named: Text(trailingAction.title)) {
            onTrailingAction()
        }
    }

    @ViewBuilder
    private var swipeBackground: some View {
        if horizontalOffset > 0 {
            HStack {
                swipeLabel(for: leadingAction)
                    .padding(.leading, 22)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color(for: leadingAction))
        } else if horizontalOffset < 0 {
            HStack {
                Spacer()
                swipeLabel(for: trailingAction)
                    .padding(.trailing, 22)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(color(for: trailingAction))
        } else {
            ZenMobilePalette.row
        }
    }

    private func swipeLabel(for action: MailSwipeAction) -> some View {
        Label(action.title, systemImage: action.symbol)
            .font(ZenMobileType.metadata.weight(.semibold))
            .foregroundStyle(.white)
            .opacity(min(1, abs(horizontalOffset) / 54))
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if dragAxis == nil {
                    let horizontal = abs(value.translation.width)
                    let vertical = abs(value.translation.height)
                    guard max(horizontal, vertical) > 8 else {
                        return
                    }
                    dragAxis = horizontal > vertical * 1.15
                        ? .horizontal
                        : .vertical
                }

                guard dragAxis == .horizontal else {
                    return
                }

                let translation = value.translation.width
                horizontalOffset = min(118, max(-118, translation))
            }
            .onEnded { value in
                defer { dragAxis = nil }

                guard dragAxis == .horizontal else {
                    horizontalOffset = 0
                    return
                }

                let translation = value.translation.width
                let projected = value.predictedEndTranslation.width
                let sameDirection = translation != 0
                    && projected != 0
                    && (translation > 0) == (projected > 0)
                let commits = sameDirection
                    && (
                        abs(translation) >= 72
                            || (
                                abs(translation) >= 34
                                    && abs(projected) >= 118
                            )
                    )

                guard commits else {
                    withAnimation(
                        ZenMobileMotion.settle(reduceMotion: reduceMotion)
                    ) {
                        horizontalOffset = 0
                    }
                    return
                }

                withAnimation(
                    ZenMobileMotion.quick(reduceMotion: reduceMotion)
                ) {
                    horizontalOffset = translation > 0 ? 420 : -420
                }

                if translation > 0 {
                    onLeadingAction()
                } else {
                    onTrailingAction()
                }
            }
    }

    private func color(for action: MailSwipeAction) -> Color {
        switch action {
        case .archive:
            ZenMobilePalette.graphite
        case .trash:
            ZenMobilePalette.danger
        }
    }
}

private extension View {
    func zenHeaderButton() -> some View {
        frame(
            width: ZenMobileMetrics.minimumHitTarget,
            height: ZenMobileMetrics.minimumHitTarget
        )
        .foregroundStyle(ZenMobilePalette.interactiveInk)
        .zenGlassSurface(
            radius: ZenMobileMetrics.minimumHitTarget / 2,
            isInteractive: true
        )
    }
}

private extension InboxSplit {
    var symbol: String {
        switch self {
        case .priority:
            "exclamationmark.circle"
        case .personal:
            "person"
        case .transactions:
            "creditcard"
        case .newsletters:
            "newspaper"
        case .promotions:
            "tag"
        case .notifications:
            "bell"
        case .other:
            "tray"
        case .all:
            "tray.full"
        }
    }
}
